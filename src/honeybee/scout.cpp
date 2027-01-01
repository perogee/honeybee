// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <array>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <exception>
#include <memory>
#include <mutex>
#include <utility>
#include <fmt/format.h>
#include "common/file_util.h"
#include "common/logging/log.h"
#include "common/param_package.h"
#include "common/settings.h"
#include "common/thread.h"
#include "common/work_thread.h"
#include "core/core.h"
#include "core/core_timing.h"
#include "core/frontend/applets/default_applets.h"
#include "core/frontend/applets/swkbd.h"
#include "core/frontend/emu_window.h"
#include "core/frontend/input.h"
#include "core/loader/loader.h"
#include "honeybee/scout.h"
#include "honeybee/session.h"
#include "video_core/gpu.h"
#include "video_core/perf_counters.h"
#include "video_core/rasterizer_interface.h"
#include "video_core/renderer_base.h"
#ifdef ENABLE_METAL
#include "video_core/renderer_metal/mtl_ahead.h"
#endif

namespace Honeybee {
namespace {

std::mutex g_mutex;
std::condition_variable g_changed;
bool g_scouting{}; // Under g_mutex, like the next one
bool g_held{};
std::atomic_bool g_stop{};

/// The buttons it presses itself
std::array<std::atomic_bool, static_cast<std::size_t>(Button::Count)> g_buttons{};

class ButtonFactory final : public Input::Factory<Input::ButtonDevice> {
    struct Device final : Input::ButtonDevice {
        explicit Device(std::size_t index_) : index{index_} {}
        bool GetStatus() const override {
            return g_buttons[index];
        }
        std::size_t index;
    };

public:
    std::unique_ptr<Input::ButtonDevice> Create(const Common::ParamPackage& params) override {
        return std::make_unique<Device>(static_cast<std::size_t>(params.Get("index", 0)));
    }
};

class Unseen final : public Frontend::EmuWindow {
public:
    explicit Unseen(void* surface) {
#ifdef _WIN32
        window_info.type = Frontend::WindowSystemType::Windows;
#endif
        window_info.render_surface = surface;
        Layout::FramebufferLayout layout{};
        layout.width = 400;
        layout.height = 480;
        layout.top_screen_enabled = true;
        layout.top_screen = {0, 0, 400, 240};
        layout.bottom_screen_enabled = true;
        layout.bottom_screen = {40, 240, 360, 480};
        NotifyFramebufferLayoutChanged(layout);
    }

    /// From now on, no pictures are made for it.
    void Hide() {
        window_info.render_surface = nullptr;
    }

    void PollEvents() override {}

    std::unique_ptr<Frontend::GraphicsContext> CreateSharedContext() const override {
        return std::make_unique<Frontend::GraphicsContext>();
    }
};

/// Answers with the first text the game takes.
class Keyboard final : public Frontend::SoftwareKeyboard {
public:
    void Execute(const Frontend::KeyboardConfig& config_) override {
        using Frontend::ButtonConfig;
        SoftwareKeyboard::Execute(config_);
        const u8 ok = config.button_config == ButtonConfig::Triple ? 2
                      : config.button_config == ButtonConfig::Dual ? 1
                                                                   : 0;
        const std::size_t length = config.max_text_length;
        for (const std::string& text :
             {std::string{"Bee"}, std::string{"1"}, std::string(length, 'a'),
              std::string(length, '1')}) {
            if (Finalize(text, ok) == Frontend::ValidationError::None) {
                return;
            }
        }
        Finalize({}, 0);
    }

    void ShowError(const std::string&) override {}
};

/// Puts the settings back that only a scout has.
class KeptSettings {
public:
    KeptSettings()
        : frame_limit{Settings::values.frame_limit.GetValue()},
          resolution{Settings::values.resolution_factor.GetValue()},
          output{Settings::values.output_type.GetValue()},
          input{Settings::values.input_type.GetValue()},
          profile{Settings::values.current_input_profile} {}
    ~KeptSettings() {
        Settings::values.frame_limit = frame_limit;
        Settings::values.resolution_factor = resolution;
        Settings::values.output_type = output;
        Settings::values.input_type = input;
        Settings::values.current_input_profile = profile;
    }
    KeptSettings(const KeptSettings&) = delete;
    KeptSettings& operator=(const KeptSettings&) = delete;

private:
    double frame_limit;
    u32 resolution;
    AudioCore::SinkType output;
    AudioCore::InputType input;
    Settings::InputProfile profile;
};

void SetUp(const ScoutOptions& options) {
    ApplySettings({.path = options.path,
                   .surface = options.surface,
                   .screens = {},
                   .resolution = 1,
                   .use_jit = options.use_jit});
    auto& values = Settings::values;
    values.frame_limit = 0;
    values.output_type = AudioCore::SinkType::Null;
    values.input_type = AudioCore::InputType::Null;
    auto& input = values.current_input_profile;
    for (std::size_t i = 0; i < g_buttons.size(); ++i) {
        input.buttons[i] = fmt::format("engine:honeybee_scout,index:{}", i);
    }
    for (std::string& analog : input.analogs) {
        analog.clear();
    }
    input.touch_device = "engine:emu_window";
    input.motion_device = "";
}

/// Presses A, and now and then Start, like someone who only wants to get on.
void PressButtons(std::chrono::microseconds time) {
    const auto tenths = time.count() / 100'000;
    const bool pressed = tenths % 10 < 2;
    const bool start = tenths / 10 % 4 == 3;
    g_buttons[static_cast<std::size_t>(Button::A)] = pressed && !start;
    g_buttons[static_cast<std::size_t>(Button::Start)] = pressed && start;
}

void Play(const ScoutOptions& options, Unseen& window) {
    // However slow the device is
    constexpr std::chrono::minutes Longest{3};
    Core::System& system = Core::System::GetInstance();
    const auto began = std::chrono::steady_clock::now();
    FileUtil::SetCurrentRomPath(options.path);
    system.ApplySettings();
    Frontend::RegisterDefaultApplets(system);
    system.RegisterSoftwareKeyboard(std::make_shared<Keyboard>());
    if (const auto status = system.Load(window, options.path);
        status != Core::System::ResultStatus::Success) {
        LOG_WARNING(Frontend, "The game can't be scouted: {}", static_cast<u32>(status));
        return;
    }
    window.Hide();
    system.StartBootCompile();
    u64 program_id{};
    system.GetAppLoader().ReadProgramId(program_id);
    system.GPU().ApplyPerProgramSettings(program_id);
    auto* const rasterizer = system.GPU().Renderer().Rasterizer();
    rasterizer->LoadDefaultDiskResources(
        g_stop, [](VideoCore::LoadCallbackStage, std::size_t, std::size_t, const std::string&) {});
    rasterizer->StartShaderList();
    system.WaitBootCompile(g_stop, [](std::size_t) {});
    rasterizer->FinishStartupWork(g_stop, {});
    system.RegisterCoreLoopThreadId();

    const std::chrono::seconds length{options.seconds};
    auto time = system.CoreTiming().GetGlobalTimeUs();
    const auto end = time + length;
    while (!g_stop && time < end && std::chrono::steady_clock::now() - began < Longest) {
        PressButtons(time);
        if (system.RunLoop() != Core::System::ResultStatus::Success) {
            break;
        }
        time = system.CoreTiming().GetGlobalTimeUs();
    }
    const auto seconds_since = [](auto from) {
        return std::chrono::duration<double>(std::chrono::steady_clock::now() - from).count();
    };
    LOG_INFO(Frontend, "Scouted {:.1f} s of the game in {:.1f} s",
             std::chrono::duration<double>(length - (end - time)).count(), seconds_since(began));
    if (program_id != 0 && FileUtil::Exists(options.path)) { // It can be deleted by now.
        const auto waited = std::chrono::steady_clock::now();
        const std::string path = GetShaderListPath(program_id);
        FileUtil::CreateFullPath(path);
        system.GPU().Renderer(); // Waits for the frame being shown
        rasterizer->SaveShaderList(path, g_stop);
        LOG_INFO(Frontend, "Its shaders took {:.1f} s more", seconds_since(waited));
    }
}

void ScoutThread(const ScoutOptions& options, const std::function<void(bool)>& done) {
    Common::SetCurrentThreadName("Scout");
    LOG_INFO(Frontend, "Scouting {}", FileUtil::GetFilename(options.path));
    Core::System& system = Core::System::GetInstance();
    const std::string folder = FileUtil::GetUserPath(FileUtil::UserPath::CacheDir) + "scout/";
    FileUtil::DeleteDirRecursively(folder);
    FileUtil::SetConsoleFolder(folder);
    VideoCore::RestartPerfLog({}); // The last game's is over.
    {
        const KeptSettings kept;
        SetUp(options);
        {
            Unseen window{options.surface};
            try {
                Play(options, window);
            } catch (const std::exception& e) {
                LOG_ERROR(Frontend, "Scouting ended with an exception: {}", e.what());
            }
            system.Shutdown();
        }
        system.RegisterSoftwareKeyboard(nullptr);
    }
    FileUtil::SetConsoleFolder({});
    FileUtil::DeleteDirRecursively(folder);
    for (auto& button : g_buttons) {
        button = false;
    }
#ifdef ENABLE_METAL
    Metal::PrepareAhead(); // For the next game
#endif
    const bool finished = !g_stop;
    LOG_INFO(Frontend, "Scouting {}", finished ? "finished" : "stopped");
    {
        std::scoped_lock lock{g_mutex};
        g_scouting = false;
    }
    g_changed.notify_all();
    done(finished);
}

} // Anonymous namespace

bool Scout(const ScoutOptions& options, std::function<void(bool)> done) {
    {
        std::scoped_lock lock{g_mutex};
        if (g_scouting || g_held) {
            return false;
        }
        g_scouting = true;
        g_stop = false;
    }
    static std::once_flag registered;
    std::call_once(registered, [] {
        Input::RegisterFactory<Input::ButtonDevice>("honeybee_scout",
                                                    std::make_shared<ButtonFactory>());
    });
    Common::WorkThread thread{[options, done = std::move(done)] { ScoutThread(options, done); }};
    if (!thread) {
        std::scoped_lock lock{g_mutex};
        g_scouting = false;
        g_changed.notify_all();
        return false;
    }
    thread.Detach();
    return true;
}

void StopScout() {
    g_stop = true;
}

void WaitForScout() {
    std::unique_lock lock{g_mutex};
    if (g_scouting) {
        g_stop = true;
        g_changed.wait(lock, [] { return !g_scouting; });
    }
}

void HoldScouts(bool hold) {
    std::scoped_lock lock{g_mutex};
    g_held = hold;
    if (hold) {
        g_stop = true;
    }
}

std::string GetShaderListPath(u64 game) {
    return fmt::format("{}metal/{:016X}.shaders",
                       FileUtil::GetUserPath(FileUtil::UserPath::ShaderDir), game);
}

} // namespace Honeybee
