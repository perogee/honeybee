// Copyright 2018-2025 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <chrono>
#include <condition_variable>
#include <functional>
#include <memory>
#include <span>
#include <string>
#include <string_view>
#include "common/common_types.h"
#include "common/polyfill_thread.h"
#include "common/threadsafe_queue.h"

namespace Core {
class System;
}

namespace Core::RPC {

class Packet;
struct PacketHeader;
enum class ResultCode : u32;

/**
 * Hooks a frontend can register so that automation commands go through its own logic (keeping
 * menus and other UI state in sync). They are invoked from the RPC thread, so implementations
 * must not block on the emulation thread; they should post the work to the frontend's thread.
 * Unset callbacks fall back to driving the core directly.
 */
struct FrontendCallbacks {
    std::function<void()> pause;
    std::function<void()> resume;
    std::function<void()> quit;
};

class RPCServer {
public:
    explicit RPCServer(Core::System& system);
    ~RPCServer();

    void QueueRequest(std::unique_ptr<RPC::Packet> request);

    /// Stops the request handler thread. No replies are sent after this returns.
    void Stop();

    /// Registers frontend hooks (process-wide, survives emulation restarts).
    static void SetFrontendCallbacks(FrontendCallbacks callbacks);

private:
    void HandleReadMemory(Packet& packet, u32 address, u32 data_size);
    void HandleWriteMemory(Packet& packet, u32 address, std::span<const u8> data);
    void HandleProcessList(Packet& packet, u32 start_index, u32 max_amount);
    void HandleSetGetProcess(Packet& packet, u32 operation, u32 process_id);

    // Automation commands
    bool HandleGetStatus(Packet& packet);
    bool HandleGetPerfStats(Packet& packet);
    bool HandleInput(Packet& packet, bool timed_press);
    bool HandleScreenshot(Packet& packet, u32 res_scale, std::string path);
    bool HandleSaveState(Packet& packet, u32 slot, std::string path);
    bool HandleLoadState(Packet& packet, u32 slot, std::string path);
    bool HandlePause(Packet& packet);
    bool HandleResume(Packet& packet);
    bool HandleFrameAdvance(Packet& packet, u32 count);
    bool HandleQuit(Packet& packet);

    /// Sends a reply made of a result code followed by text. Returns false if stopping.
    bool Reply(Packet& packet, ResultCode result, std::string_view text);

    /// Pauses emulation (frame advancing mode) and waits until the core observes it.
    bool PauseAndWait();

    /// Waits until predicate() is true. Returns false on timeout or when the server is stopping.
    bool WaitFor(const std::function<bool()>& predicate, std::chrono::milliseconds timeout);

    /// Number of frames presented by the renderer so far.
    u64 GetCurrentFrame();

    u64 GetTitleId();

    bool ValidatePacket(const PacketHeader& packet_header);
    void HandleSingleRequest(std::unique_ptr<Packet> request);
    void HandleRequestsLoop(std::stop_token stop_token);

private:
    Core::System& system;
    Common::SPSCQueue<std::unique_ptr<Packet>, true> request_queue;
    std::jthread request_handler_thread;
    /// Stop token of request_handler_thread, only used from that thread.
    std::stop_token handler_stop_token;
    u32 selected_pid = 0xFFFFFFFF;

    /// Values of the previous GetPerfStats request, used to report per-interval deltas.
    std::chrono::steady_clock::time_point last_perf_query_time{};
    u64 last_perf_query_frame = 0;
};

} // namespace Core::RPC
