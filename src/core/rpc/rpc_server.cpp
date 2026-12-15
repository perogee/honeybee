// Copyright 2019-2025 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstring>
#include <limits>
#include <mutex>
#include <thread>
#include <vector>
#ifdef _WIN32
#include <process.h>
#else
#include <unistd.h>
#endif
#include <fmt/format.h>
#include "common/file_util.h"
#include "common/logging/log.h"
#include "core/3ds.h"
#include "core/core.h"
#include "core/core_timing.h"
#include "core/frontend/framebuffer_layout.h"
#include "core/frontend/image_interface.h"
#include "core/hle/kernel/process.h"
#include "core/input_override.h"
#include "core/loader/loader.h"
#include "core/memory.h"
#include "core/movie.h"
#include "core/rpc/packet.h"
#include "core/rpc/rpc_server.h"
#include "core/savestate.h"
#include "video_core/gpu.h"
#include "video_core/perf_counters.h"
#include "video_core/renderer_base.h"

namespace Core::RPC {

namespace {

using namespace std::chrono_literals;

/// Save state slot used for save/load operations that target an arbitrary file path.
constexpr u32 PATH_SAVE_STATE_SLOT = 99;

std::mutex g_frontend_callbacks_mutex;
FrontendCallbacks g_frontend_callbacks;

std::function<void()> GetFrontendCallback(std::function<void()> FrontendCallbacks::* member) {
    std::scoped_lock lock{g_frontend_callbacks_mutex};
    return g_frontend_callbacks.*member;
}

/// Converts a path received from a client to the form FileUtil expects.
std::string NormalizePath(std::string path) {
    std::replace(path.begin(), path.end(), '\\', '/');
    return path;
}

/// Reads a string argument that fills the remainder of the packet.
std::string ReadStringArgument(std::span<const u8> data) {
    std::string result(reinterpret_cast<const char*>(data.data()), data.size());
    const auto end = result.find('\0');
    if (end != std::string::npos) {
        result.resize(end);
    }
    return result;
}

float ClampAxis(float value) {
    return std::isfinite(value) ? std::clamp(value, -1.0f, 1.0f) : 0.0f;
}

/// Lets clients check that they talk to the emulator process they started.
int GetProcessId() {
#ifdef _WIN32
    return _getpid();
#else
    return getpid();
#endif
}

} // Anonymous namespace

RPCServer::RPCServer(Core::System& system_) : system{system_} {
    LOG_INFO(RPC_Server, "Starting RPC server.");
    request_handler_thread =
        std::jthread([this](std::stop_token stop_token) { HandleRequestsLoop(stop_token); });
}

RPCServer::~RPCServer() {
    Stop();
}

void RPCServer::Stop() {
    request_handler_thread.request_stop();
    if (request_handler_thread.joinable()) {
        request_handler_thread.join();
    }
}

void RPCServer::SetFrontendCallbacks(FrontendCallbacks callbacks) {
    std::scoped_lock lock{g_frontend_callbacks_mutex};
    g_frontend_callbacks = std::move(callbacks);
}

void RPCServer::HandleReadMemory(Packet& packet, u32 address, u32 data_size) {
    if (data_size > MAX_READ_SIZE) {
        return;
    }
    u32 read_size = data_size;

    // Note: Memory read occurs asynchronously from the state of the emulator
    if (selected_pid == 0xFFFFFFFF) {
        LOG_ERROR(RPC_Server, "No target process selected, memory access may be invalid.");
        system.Memory().ReadBlock(address, packet.GetPacketData().data(), data_size);
    } else {
        auto process = system.Kernel().GetProcessById(selected_pid);
        if (process) {
            system.Memory().ReadBlock(*process, address, packet.GetPacketData().data(), data_size);
        } else {
            LOG_ERROR(RPC_Server, "Selected process does not exist.");
            read_size = 0;
        }
    }

    packet.SetPacketDataSize(read_size);
    packet.SendReply();
}

void RPCServer::HandleWriteMemory(Packet& packet, u32 address, std::span<const u8> data) {
    // Only allow writing to certain memory regions
    if ((address >= Memory::PROCESS_IMAGE_VADDR && address <= Memory::PROCESS_IMAGE_VADDR_END) ||
        (address >= Memory::HEAP_VADDR && address <= Memory::HEAP_VADDR_END) ||
        (address >= Memory::LINEAR_HEAP_VADDR && address <= Memory::LINEAR_HEAP_VADDR_END) ||
        (address >= Memory::N3DS_EXTRA_RAM_VADDR && address <= Memory::N3DS_EXTRA_RAM_VADDR_END)) {
        // Note: Memory write occurs asynchronously from the state of the emulator
        if (selected_pid == 0xFFFFFFFF) {
            LOG_ERROR(RPC_Server, "No target process selected, memory access may be invalid.");
            system.Memory().WriteBlock(address, data.data(), data.size());
        } else {
            auto process = system.Kernel().GetProcessById(selected_pid);
            if (process) {
                system.Memory().WriteBlock(*process, address, data.data(), data.size());
            } else {
                LOG_ERROR(RPC_Server, "Selected process does not exist.");
            }
        }

        // If the memory happens to be executable code, make sure the changes become visible

        // Is current core correct here?
        system.InvalidateCacheRange(address, data.size());
    }
    packet.SetPacketDataSize(0);
    packet.SendReply();
}

void RPCServer::HandleProcessList(Packet& packet, u32 start_index, u32 max_amount) {
    const auto process_list = system.Kernel().GetProcessList();
    const u32 start = std::min(start_index, static_cast<u32>(process_list.size()));
    const u32 end = std::min(start + max_amount, static_cast<u32>(process_list.size()));
    const u32 count = std::min(end - start, MAX_PROCESSES_IN_LIST);

    u8* out_data = packet.GetPacketData().data();
    u32 written_bytes = 0;

    memcpy(out_data + written_bytes, &count, sizeof(count));
    written_bytes += sizeof(count);

    for (u32 i = start; i < start + count; i++) {
        ProcessInfo info{};
        info.process_id = process_list[i]->process_id;
        info.title_id = process_list[i]->codeset->program_id;
        memcpy(info.process_name.data(), process_list[i]->codeset->name.data(),
               std::min(process_list[i]->codeset->name.size(), info.process_name.size()));

        memcpy(out_data + written_bytes, &info, sizeof(ProcessInfo));
        written_bytes += sizeof(ProcessInfo);
    }

    packet.SetPacketDataSize(written_bytes);
    packet.SendReply();
}

void RPCServer::HandleSetGetProcess(Packet& packet, u32 operation, u32 process_id) {
    u8* out_data = packet.GetPacketData().data();
    u32 written_bytes = 0;

    if (operation == 0) {
        // Get
        memcpy(out_data + written_bytes, &selected_pid, sizeof(selected_pid));
        written_bytes += sizeof(selected_pid);
    } else {
        // Set
        selected_pid = process_id;
    }

    packet.SetPacketDataSize(written_bytes);
    packet.SendReply();
}

bool RPCServer::Reply(Packet& packet, ResultCode result, std::string_view text) {
    // Note: The UDP server outlives the request handler thread (see Server::~Server), so replies
    // can always be sent from here, even while the server is stopping.
    const auto data = packet.GetPacketData();
    const u32 code = static_cast<u32>(result);
    std::memcpy(data.data(), &code, sizeof(code));
    const std::size_t text_size = std::min(text.size(), data.size() - sizeof(code));
    std::memcpy(data.data() + sizeof(code), text.data(), text_size);
    packet.SetPacketDataSize(static_cast<u32>(sizeof(code) + text_size));
    packet.SendReply();
    return true;
}

bool RPCServer::WaitFor(const std::function<bool()>& predicate, std::chrono::milliseconds timeout) {
    const auto deadline = std::chrono::steady_clock::now() + timeout;
    while (!predicate()) {
        if (handler_stop_token.stop_requested() || std::chrono::steady_clock::now() >= deadline) {
            return false;
        }
        std::this_thread::sleep_for(1ms);
    }
    return true;
}

u64 RPCServer::GetCurrentFrame() {
    // Thread-safe mirror of the renderer's frame counter.
    return VideoCore::g_perf_counters.frames_presented.load(std::memory_order_relaxed);
}

u64 RPCServer::GetTitleId() {
    u64 title_id = 0;
    system.GetAppLoader().ReadProgramId(title_id);
    return title_id;
}

bool RPCServer::HandleGetStatus(Packet& packet) {
    const auto stats = system.GetLastPerfStats();
    const auto savestate_ops = Core::GetSaveStateOpStatus();
    const std::string text = fmt::format(
        "powered_on={}\npaused={}\nframe={}\ntitle_id={:016X}\ninput_queue={}\n"
        "savestate_ops={}\nsavestate_last_ok={}\ngame_fps={:.2f}\nspeed_percent={:.1f}\npid={}\n",
        system.IsPoweredOn() ? 1 : 0, system.frame_limiter.IsFrameAdvancing() ? 1 : 0,
        GetCurrentFrame(), GetTitleId(), InputOverride::Instance().GetPendingPressCount(),
        savestate_ops.count, savestate_ops.success ? 1 : 0, stats.game_fps,
        stats.emulation_speed * 100.0, GetProcessId());
    return Reply(packet, ResultCode::Success, text);
}

bool RPCServer::HandleGetPerfStats(Packet& packet) {
    // Use the last computed statistics rather than GetAndResetPerfStats(), which would steal the
    // measurement interval from the frontend's status bar (which refreshes them every second).
    const auto stats = system.GetLastPerfStats();

    const auto now = std::chrono::steady_clock::now();
    const u64 frame = GetCurrentFrame();
    double interval_s = 0.0;
    u64 interval_frames = 0;
    if (last_perf_query_time != std::chrono::steady_clock::time_point{} &&
        frame >= last_perf_query_frame) {
        interval_s = std::chrono::duration<double>(now - last_perf_query_time).count();
        interval_frames = frame - last_perf_query_frame;
    }
    last_perf_query_time = now;
    last_perf_query_frame = frame;

    std::string text = fmt::format(
        "game_fps={:.2f}\nsystem_fps={:.2f}\nframetime_ms={:.3f}\nspeed_percent={:.1f}\n"
        "time_gpu_ms={:.3f}\ntime_swap_ms={:.3f}\ntime_hle_ipc_ms={:.3f}\n"
        "time_hle_svc_ms={:.3f}\ntime_remaining_ms={:.3f}\nframe={}\npaused={}\n"
        "interval_s={:.3f}\ninterval_frames={}\ninterval_fps={:.2f}\n",
        stats.game_fps, stats.system_fps, stats.time_vblank_interval * 1000.0,
        stats.emulation_speed * 100.0, stats.time_gpu * 1000.0, stats.time_swap * 1000.0,
        stats.time_hle_ipc * 1000.0, stats.time_hle_svc * 1000.0, stats.time_remaining * 1000.0,
        frame, system.frame_limiter.IsFrameAdvancing() ? 1 : 0, interval_s, interval_frames,
        interval_s > 0.0 ? static_cast<double>(interval_frames) / interval_s : 0.0);

    // Renderer counters (monotonic totals, see video_core/perf_counters.h)
    VideoCore::ForEachCounter([&text](const char* name, u64 value) {
        text += fmt::format("counter.{}={}\n", name, value);
    });

    return Reply(packet, ResultCode::Success, text);
}

bool RPCServer::HandleInput(Packet& packet, bool timed_press) {
    InputRequest request{};
    std::memcpy(&request, packet.GetPacketData().data(),
                std::min<std::size_t>(packet.GetPacketDataSize(), sizeof(request)));

    InputOverride::State state;
    state.buttons = request.buttons & (InputOverride::HID_BUTTONS_MASK | InputOverride::BUTTON_ZL |
                                       InputOverride::BUTTON_ZR);
    if (request.flags & InputFlagCirclePad) {
        state.circle_pad =
            InputOverride::Stick{ClampAxis(request.circle_x), ClampAxis(request.circle_y)};
    }
    if (request.flags & InputFlagCStick) {
        state.c_stick =
            InputOverride::Stick{ClampAxis(request.cstick_x), ClampAxis(request.cstick_y)};
    }
    if (request.flags & InputFlagTouch) {
        if (request.touch_x >= Core::kScreenBottomWidth ||
            request.touch_y >= Core::kScreenBottomHeight) {
            return Reply(packet, ResultCode::InvalidArgument,
                         "error=touch position outside of the bottom screen (320x240)\n");
        }
        state.touch = InputOverride::Touch{request.touch_x, request.touch_y};
    }

    auto& input = InputOverride::Instance();
    if (!timed_press) {
        if (request.flags & InputFlagClearQueue) {
            input.ClearQueue();
        }
        input.SetHeld(state);
    } else {
        const auto to_ticks = [&request](u32 amount) -> u64 {
            if (static_cast<InputTimeUnit>(request.unit) == InputTimeUnit::Milliseconds) {
                return static_cast<u64>(amount) * BASE_CLOCK_RATE_ARM11 / 1000;
            }
            return static_cast<u64>(amount) * VideoCore::FRAME_TICKS;
        };
        if (request.hold == 0 || request.unit > static_cast<u32>(InputTimeUnit::Milliseconds)) {
            return Reply(packet, ResultCode::InvalidArgument,
                         "error=hold must be > 0 and unit must be 0 (frames) or 1 (ms)\n");
        }
        input.QueuePress(state, to_ticks(request.hold), to_ticks(request.release));
    }
    return Reply(packet, ResultCode::Success,
                 fmt::format("input_queue={}\n", input.GetPendingPressCount()));
}

bool RPCServer::HandleScreenshot(Packet& packet, u32 res_scale, std::string path) {
    if (path.empty()) {
        return Reply(packet, ResultCode::InvalidArgument, "error=missing path\n");
    }
    path = NormalizePath(std::move(path));

    auto& renderer = system.GPU().Renderer();
    if (renderer.IsScreenshotPending()) {
        return Reply(packet, ResultCode::Busy, "error=a screenshot is already pending\n");
    }
    if (res_scale == 0) {
        res_scale = renderer.GetResolutionScaleFactor();
    }
    res_scale = std::clamp(res_scale, 1u, 10u);
    const auto layout = Layout::FrameLayoutFromResolutionScale(res_scale);

    struct Capture {
        std::vector<u8> pixels;
        std::atomic_bool invert_y{false};
        std::atomic_bool done{false};
    };
    // Shared with the renderer's callback, which may outlive this request on timeout.
    auto capture = std::make_shared<Capture>();
    capture->pixels.resize(static_cast<std::size_t>(layout.width) * layout.height * 4);
    renderer.RequestScreenshot(
        capture->pixels.data(),
        [capture](bool invert_y) {
            capture->invert_y = invert_y;
            capture->done = true;
        },
        layout);

    // The screenshot is taken when the next frame is presented; let one frame through if paused.
    if (system.frame_limiter.IsFrameAdvancing()) {
        system.frame_limiter.AdvanceFrame();
    }
    if (!WaitFor([&capture] { return capture->done.load(); }, 10s)) {
        return Reply(packet, ResultCode::Timeout, "error=timed out waiting for a frame\n");
    }

    // The renderer produces BGRA pixels (QImage::Format_RGB32 layout), optionally bottom-up.
    const u32 width = layout.width;
    const u32 height = layout.height;
    const bool invert_y = capture->invert_y;
    std::vector<u8> rgba(capture->pixels.size());
    for (u32 y = 0; y < height; ++y) {
        const u8* src = capture->pixels.data() +
                        static_cast<std::size_t>(invert_y ? height - 1 - y : y) * width * 4;
        u8* dst = rgba.data() + static_cast<std::size_t>(y) * width * 4;
        for (u32 x = 0; x < width; ++x) {
            dst[x * 4 + 0] = src[x * 4 + 2];
            dst[x * 4 + 1] = src[x * 4 + 1];
            dst[x * 4 + 2] = src[x * 4 + 0];
            dst[x * 4 + 3] = 0xFF;
        }
    }

    auto image_interface = system.GetImageInterface();
    if (!FileUtil::CreateFullPath(path) || !image_interface ||
        !image_interface->EncodePNG(path, width, height, rgba)) {
        return Reply(packet, ResultCode::Failed,
                     fmt::format("error=failed to write PNG to {}\n", path));
    }
    LOG_INFO(RPC_Server, "Screenshot saved to {}", path);
    return Reply(packet, ResultCode::Success,
                 fmt::format("path={}\nwidth={}\nheight={}\nframe={}\n", path, width, height,
                             GetCurrentFrame()));
}

bool RPCServer::HandleSaveState(Packet& packet, u32 slot, std::string path) {
    if (path.empty() && slot >= Core::SaveStateSlotCount) {
        return Reply(packet, ResultCode::InvalidArgument,
                     fmt::format("error=slot must be below {}\n", Core::SaveStateSlotCount));
    }
    if (!path.empty()) {
        path = NormalizePath(std::move(path));
        slot = PATH_SAVE_STATE_SLOT;
    }

    const auto before = Core::GetSaveStateOpStatus();
    if (!system.SendSignal(Core::System::Signal::Save, slot)) {
        return Reply(packet, ResultCode::Busy, "error=another operation is pending\n");
    }
    // Same as the Qt frontend: if paused, let the emulation thread reach the save point.
    if (system.frame_limiter.IsFrameAdvancing()) {
        system.frame_limiter.AdvanceFrame();
    }
    if (!WaitFor([&before] { return Core::GetSaveStateOpStatus().count != before.count; }, 30s)) {
        return Reply(packet, ResultCode::Timeout, "error=timed out waiting for the save\n");
    }
    if (!Core::GetSaveStateOpStatus().success) {
        return Reply(packet, ResultCode::Failed, "error=saving failed, see the log\n");
    }

    const std::string state_path =
        Core::GetSaveStatePath(GetTitleId(), system.Movie().GetCurrentMovieID(), slot);
    if (!path.empty()) {
        const bool copied = FileUtil::CreateFullPath(path) && FileUtil::Copy(state_path, path);
        FileUtil::Delete(state_path);
        if (!copied) {
            return Reply(packet, ResultCode::Failed,
                         fmt::format("error=failed to copy the save state to {}\n", path));
        }
    }
    return Reply(packet, ResultCode::Success,
                 fmt::format("slot={}\npath={}\n", slot, path.empty() ? state_path : path));
}

bool RPCServer::HandleLoadState(Packet& packet, u32 slot, std::string path) {
    if (path.empty() && slot >= Core::SaveStateSlotCount) {
        return Reply(packet, ResultCode::InvalidArgument,
                     fmt::format("error=slot must be below {}\n", Core::SaveStateSlotCount));
    }

    const u64 title_id = GetTitleId();
    const u64 movie_id = system.Movie().GetCurrentMovieID();
    if (!path.empty()) {
        path = NormalizePath(std::move(path));
        slot = PATH_SAVE_STATE_SLOT;
        const std::string state_path = Core::GetSaveStatePath(title_id, movie_id, slot);
        if (!FileUtil::Exists(path) || !FileUtil::CreateFullPath(state_path) ||
            !FileUtil::Copy(path, state_path)) {
            return Reply(packet, ResultCode::InvalidArgument,
                         fmt::format("error=cannot read save state {}\n", path));
        }
    }

    // Validate up front: a failing load makes the frontend show a modal error dialog.
    const auto info = Core::GetSaveStateInfo(title_id, movie_id, slot);
    if (info.slot == std::numeric_limits<u32>::max()) {
        return Reply(packet, ResultCode::InvalidArgument,
                     "error=no valid save state for the running title in that slot\n");
    }
    if (info.status == Core::SaveStateInfo::ValidationStatus::BuildMismatch) {
        return Reply(packet, ResultCode::InvalidArgument,
                     fmt::format("error=save state was created by a different build ({})\n",
                                 info.build_name));
    }

    const auto before = Core::GetSaveStateOpStatus();
    if (!system.SendSignal(Core::System::Signal::Load, slot)) {
        return Reply(packet, ResultCode::Busy, "error=another operation is pending\n");
    }
    // Loading a state re-creates this server, so reply now. Clients wait for savestate_ops (see
    // GetStatus) to change from the value returned here.
    Reply(packet, ResultCode::Success,
          fmt::format("slot={}\nsavestate_ops={}\n", slot, before.count));
    if (system.frame_limiter.IsFrameAdvancing()) {
        system.frame_limiter.AdvanceFrame();
    }
    return true;
}

bool RPCServer::PauseAndWait() {
    if (system.frame_limiter.IsFrameAdvancing()) {
        return true;
    }
    if (const auto pause = GetFrontendCallback(&FrontendCallbacks::pause)) {
        pause();
    } else {
        system.frame_limiter.SetFrameAdvancing(true);
    }
    return WaitFor([this] { return system.frame_limiter.IsFrameAdvancing(); }, 5s);
}

bool RPCServer::HandlePause(Packet& packet) {
    if (!PauseAndWait()) {
        return Reply(packet, ResultCode::Timeout, "error=timed out waiting for pause\n");
    }
    return Reply(packet, ResultCode::Success,
                 fmt::format("paused=1\nframe={}\n", GetCurrentFrame()));
}

bool RPCServer::HandleResume(Packet& packet) {
    if (system.frame_limiter.IsFrameAdvancing()) {
        if (const auto resume = GetFrontendCallback(&FrontendCallbacks::resume)) {
            resume();
        } else {
            system.frame_limiter.SetFrameAdvancing(false);
        }
        if (!WaitFor([this] { return !system.frame_limiter.IsFrameAdvancing(); }, 5s)) {
            return Reply(packet, ResultCode::Timeout, "error=timed out waiting for resume\n");
        }
    }
    return Reply(packet, ResultCode::Success,
                 fmt::format("paused=0\nframe={}\n", GetCurrentFrame()));
}

bool RPCServer::HandleFrameAdvance(Packet& packet, u32 count) {
    if (count == 0 || count > 100000) {
        return Reply(packet, ResultCode::InvalidArgument, "error=count must be 1-100000\n");
    }
    if (!PauseAndWait()) {
        return Reply(packet, ResultCode::Timeout, "error=timed out waiting for pause\n");
    }
    for (u32 i = 0; i < count; ++i) {
        const u64 start_frame = GetCurrentFrame();
        system.frame_limiter.AdvanceFrame();
        if (!WaitFor([&] { return GetCurrentFrame() != start_frame; }, 10s)) {
            return Reply(packet, ResultCode::Timeout,
                         fmt::format("error=timed out waiting for a frame\nadvanced={}\n", i));
        }
    }
    return Reply(packet, ResultCode::Success,
                 fmt::format("advanced={}\nframe={}\n", count, GetCurrentFrame()));
}

bool RPCServer::HandleQuit(Packet& packet) {
    Reply(packet, ResultCode::Success, "quitting=1\n");
    if (const auto quit = GetFrontendCallback(&FrontendCallbacks::quit)) {
        quit();
    } else {
        system.RequestShutdown();
    }
    return true;
}

bool RPCServer::ValidatePacket(const PacketHeader& packet_header) {
    if (packet_header.version > CURRENT_VERSION) {
        return false;
    }
    const u32 size = packet_header.packet_size;
    switch (packet_header.packet_type) {
    case PacketType::ReadMemory:
    case PacketType::WriteMemory:
    case PacketType::ProcessList:
    case PacketType::SetGetProcess:
    case PacketType::SaveState:
    case PacketType::LoadState:
        return size >= sizeof(u32) * 2;
    case PacketType::Screenshot:
        return size > sizeof(u32) * 2;
    case PacketType::FrameAdvance:
        return size >= sizeof(u32);
    case PacketType::SetPadState:
        return size >= MIN_SET_PAD_STATE_SIZE;
    case PacketType::PressButtons:
        return size >= sizeof(InputRequest);
    case PacketType::GetStatus:
    case PacketType::GetPerfStats:
    case PacketType::Pause:
    case PacketType::Resume:
    case PacketType::Quit:
        return true;
    default:
        return false;
    }
}

void RPCServer::HandleSingleRequest(std::unique_ptr<Packet> request_packet) {
    bool success = false;
    const auto packet_data = request_packet->GetPacketData();

    if (ValidatePacket(request_packet->GetHeader())) {
        // Most request types start with two u32 arguments
        u32 arg1 = 0;
        u32 arg2 = 0;
        std::memcpy(&arg1, packet_data.data(), sizeof(arg1));
        std::memcpy(&arg2, packet_data.data() + sizeof(arg1), sizeof(arg2));
        const auto string_arg = [&] {
            const u32 size = request_packet->GetPacketDataSize();
            return size > sizeof(u32) * 2 ? ReadStringArgument(packet_data.subspan(
                                                sizeof(u32) * 2, size - sizeof(u32) * 2))
                                          : std::string{};
        };

        switch (request_packet->GetPacketType()) {
        case PacketType::ReadMemory:
            if (arg2 > 0 && arg2 <= MAX_READ_SIZE) {
                HandleReadMemory(*request_packet, arg1, arg2);
                success = true;
            }
            break;
        case PacketType::WriteMemory:
            if (arg2 > 0 && arg2 <= MAX_PACKET_DATA_SIZE - (sizeof(u32) * 2)) {
                const auto data = packet_data.subspan(sizeof(u32) * 2, arg2);
                HandleWriteMemory(*request_packet, arg1, data);
                success = true;
            }
            break;
        case PacketType::ProcessList:
            HandleProcessList(*request_packet, arg1, arg2);
            success = true;
            break;
        case PacketType::SetGetProcess:
            HandleSetGetProcess(*request_packet, arg1, arg2);
            success = true;
            break;
        case PacketType::GetStatus:
            success = HandleGetStatus(*request_packet);
            break;
        case PacketType::GetPerfStats:
            success = HandleGetPerfStats(*request_packet);
            break;
        case PacketType::SetPadState:
            success = HandleInput(*request_packet, false);
            break;
        case PacketType::PressButtons:
            success = HandleInput(*request_packet, true);
            break;
        case PacketType::Screenshot:
            success = HandleScreenshot(*request_packet, arg1, string_arg());
            break;
        case PacketType::SaveState:
            success = HandleSaveState(*request_packet, arg1, string_arg());
            break;
        case PacketType::LoadState:
            success = HandleLoadState(*request_packet, arg1, string_arg());
            break;
        case PacketType::Pause:
            success = HandlePause(*request_packet);
            break;
        case PacketType::Resume:
            success = HandleResume(*request_packet);
            break;
        case PacketType::FrameAdvance:
            success = HandleFrameAdvance(*request_packet, arg1);
            break;
        case PacketType::Quit:
            success = HandleQuit(*request_packet);
            break;
        default:
            break;
        }
    }

    if (!success) {
        // Send an empty reply, so as not to hang the client
        request_packet->SetPacketDataSize(0);
        request_packet->SendReply();
    }
}

void RPCServer::HandleRequestsLoop(std::stop_token stop_token) {
    std::unique_ptr<RPC::Packet> request_packet;
    handler_stop_token = stop_token;

    LOG_INFO(RPC_Server, "Request handler started.");

    while ((request_packet = request_queue.PopWait(stop_token))) {
        HandleSingleRequest(std::move(request_packet));
    }
}

void RPCServer::QueueRequest(std::unique_ptr<RPC::Packet> request) {
    request_queue.Push(std::move(request));
}

}; // namespace Core::RPC
