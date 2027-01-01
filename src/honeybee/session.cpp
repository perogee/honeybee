// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <cstdlib>
#include <condition_variable>
#include <exception>
#include <fstream>
#include <iterator>
#include <map>
#include <memory>
#include <mutex>
#include <thread>
#include <tuple>
#include <utility>
#ifdef __APPLE__
#include <pthread.h>
#endif
#include <json.hpp>
#include <lodepng.h>
#include "audio_core/dsp_interface.h"
#include "common/color.h"
#include "common/file_util.h"
#include "common/logging/backend.h"
#include "common/logging/log.h"
#include "common/math_util.h"
#include "common/param_package.h"
#include "common/settings.h"
#include "common/thread.h"
#include "common/vector_math.h"
#include "core/core.h"
#include "core/core_timing.h"
#include "core/frontend/applets/default_applets.h"
#include "core/frontend/applets/swkbd.h"
#include "core/frontend/emu_window.h"
#include "core/frontend/input.h"
#include "core/hle/kernel/kernel.h"
#include "core/hle/kernel/process.h"
#include "core/hle/service/service.h"
#include "core/loader/loader.h"
#include "core/memory.h"
#include "core/movie.h"
#include "core/savestate.h"
#include "honeybee/own_mii.h"
#include "honeybee/scout.h"
#include "honeybee/session.h"
#include "honeybee/value_finder.h"
#include "video_core/gpu.h"
#include "video_core/perf_counters.h"
#include "video_core/pica/element_finder.h"
#include "video_core/pica/pica_core.h"
#include "video_core/pixel_watch.h"
#include "video_core/rasterizer_interface.h"
#include "video_core/renderer_base.h"
#ifdef ENABLE_METAL
#include "video_core/renderer_metal/mtl_ahead.h"
#endif

namespace Honeybee {
namespace {

static_assert(static_cast<int>(Button::ZR) == Settings::NativeButton::ZR);
static_assert(static_cast<int>(Button::Home) == Settings::NativeButton::Home);

// ---------------------------------------------------------------------------------------------
// Input: the app writes these, the emulator reads them.

struct Stick {
    std::atomic<float> x{};
    std::atomic<float> y{};
};

std::array<std::atomic_bool, static_cast<std::size_t>(Button::Count)> g_buttons{};
std::array<Stick, Settings::NativeAnalog::NumAnalogs> g_sticks{};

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

std::mutex g_motion_mutex;
std::tuple<Common::Vec3<float>, Common::Vec3<float>> g_motion;

class MotionFactory final : public Input::Factory<Input::MotionDevice> {
    struct Device final : Input::MotionDevice {
        std::tuple<Common::Vec3<float>, Common::Vec3<float>> GetStatus() const override {
            std::scoped_lock lock{g_motion_mutex};
            return g_motion;
        }
    };

public:
    std::unique_ptr<Input::MotionDevice> Create(const Common::ParamPackage&) override {
        return std::make_unique<Device>();
    }
};

class StickFactory final : public Input::Factory<Input::AnalogDevice> {
    struct Device final : Input::AnalogDevice {
        explicit Device(std::size_t index_) : index{index_} {}
        std::tuple<float, float> GetStatus() const override {
            return {g_sticks[index].x, g_sticks[index].y};
        }
        std::size_t index;
    };

public:
    std::unique_ptr<Input::AnalogDevice> Create(const Common::ParamPackage& params) override {
        return std::make_unique<Device>(static_cast<std::size_t>(params.Get("index", 0)));
    }
};

std::mutex g_cell_touch_mutex;
std::optional<std::pair<float, float>> g_cell_touch;

/// Fingers on the bottom screen itself, and cells that touch it
class TouchFactory final : public Input::Factory<Input::TouchDevice> {
    struct Device final : Input::TouchDevice {
        std::tuple<float, float, bool> GetStatus() const override {
            const auto direct = window_touch->GetStatus();
            std::scoped_lock lock{g_cell_touch_mutex};
            // The one that was first counts until it lifts.
            cell_is_first = g_cell_touch && (cell_is_first || !std::get<2>(direct));
            return cell_is_first ? std::tuple{g_cell_touch->first, g_cell_touch->second, true}
                                 : direct;
        }
        std::unique_ptr<Input::TouchDevice> window_touch =
            Input::CreateDevice<Input::TouchDevice>("engine:emu_window");
        mutable bool cell_is_first{};
    };

public:
    std::unique_ptr<Input::TouchDevice> Create(const Common::ParamPackage&) override {
        return std::make_unique<Device>();
    }
};

// ---------------------------------------------------------------------------------------------

class Window final : public Frontend::EmuWindow {
public:
    Window(void* surface, const Screens& screens) {
#ifdef __APPLE__
        window_info.type = Frontend::WindowSystemType::MacOS;
#elif defined(_WIN32)
        window_info.type = Frontend::WindowSystemType::Windows;
#endif
        window_info.render_surface = surface;
        MoveScreens(screens);
    }

    /// Only where the frames are drawn (the PICA thread, when it's on): it reads the layout then.
    void MoveScreens(const Screens& screens) {
        Layout::FramebufferLayout layout{};
        layout.width = std::max(screens.width, 1U);
        layout.height = std::max(screens.height, 1U);
        const auto place = [](const std::optional<Screens::Box>& box, bool& enabled,
                              Common::Rectangle<u32>& screen) {
            enabled = box.has_value();
            if (box) {
                screen = {box->x, box->y, box->x + std::max(box->width, 1U),
                          box->y + std::max(box->height, 1U)};
            }
        };
        place(screens.top, layout.top_screen_enabled, layout.top_screen);
        place(screens.bottom, layout.bottom_screen_enabled, layout.bottom_screen);
        for (const Screens::Mirror& mirror : screens.mirrors) {
            if (layout.num_mirrors == layout.mirrors.size()) {
                break;
            }
            auto& added = layout.mirrors[layout.num_mirrors++];
            bool enabled{};
            place(mirror.box, enabled, added.place);
            added.part = {mirror.part[0], mirror.part[1], mirror.part[2], mirror.part[3]};
            added.opacity = mirror.opacity;
            added.round = mirror.round;
            added.top = mirror.top;
            added.radius = mirror.radius;
            added.fade = mirror.fade;
            added.mask = mirror.mask;
        }
        NotifyFramebufferLayoutChanged(layout);
    }

    void PollEvents() override;
    void OnFrameEnd() override;

    std::unique_ptr<Frontend::GraphicsContext> CreateSharedContext() const override {
        return std::make_unique<Frontend::GraphicsContext>();
    }
};

class Keyboard final : public Frontend::SoftwareKeyboard {
public:
    explicit Keyboard(Listener& listener_) : listener{listener_} {}

    void Execute(const Frontend::KeyboardConfig& config_) override {
        SoftwareKeyboard::Execute(config_);
        // For replays: answers at once with this text, so the game sees the same moment in every run.
        if (const char* text = std::getenv("HONEYBEE_SWKBD_TEXT"); text && *text) {
            Answer(text, true);
            return;
        }
        listener.OnKeyboard({config.hint_text, config.max_text_length,
                             config.button_config == Frontend::ButtonConfig::Dual ||
                                 config.button_config == Frontend::ButtonConfig::Triple});
    }

    void ShowError(const std::string& error) override {
        LOG_ERROR(Frontend, "The game refused the text: {}", error);
    }

    std::string Answer(const std::string& text, bool ok) {
        using Frontend::ValidationError;
        u8 button = 0;
        if (config.button_config == Frontend::ButtonConfig::Dual) {
            button = ok ? 1 : 0;
        } else if (config.button_config == Frontend::ButtonConfig::Triple) {
            button = ok ? 2 : 0;
        }
        switch (Finalize(text, button)) {
        case ValidationError::None:
            return {};
        case ValidationError::FixedLengthRequired:
            return fmt::format("This needs exactly {} characters.", config.max_text_length);
        case ValidationError::MaxLengthExceeded:
            return fmt::format("This can't be longer than {} characters.", config.max_text_length);
        case ValidationError::BlankInputNotAllowed:
        case ValidationError::EmptyInputNotAllowed:
            return "This can't be empty.";
        case ValidationError::MaxDigitsExceeded:
            return "This has too many digits.";
        default:
            return "The game doesn't accept this text.";
        }
    }

private:
    Listener& listener;
};

// ---------------------------------------------------------------------------------------------

std::atomic_bool g_stop{};
std::atomic_bool g_running{};
std::string g_perf_log; // For the next game, which starts later

std::mutex g_pause_mutex;
std::condition_variable g_pause_changed;
bool g_pause_wanted{};
bool g_standing_still{};

std::mutex g_objects_mutex; // Guards these against the app's calls.
std::unique_ptr<Window> g_window;
std::shared_ptr<Keyboard> g_keyboard;
std::optional<Screens> g_new_screens; // Where the app wants them from now on

std::atomic<u64> g_game_id{};

// ---------------------------------------------------------------------------------------------
// Numbers in the game's memory

std::mutex g_numbers_mutex;
std::vector<NumberToFind> g_wanted_numbers;
std::vector<FoundNumber> g_found_numbers;
std::vector<BarToFind> g_wanted_bars;
std::vector<FoundBar> g_found_bars;

// Only for the game's thread
std::map<u64, std::unique_ptr<ValueFinder>> g_value_finders;
std::map<u64, std::unique_ptr<BarFinder>> g_bar_finders;
double g_numbers_time{}; // Of the last update

std::optional<NumberToFind> g_number_to_search; // Guarded by pause_mutex
std::optional<int> g_number_told;               // The same, for TellNumber

/// What the game itself can write to
GameMemory GetGameMemory() {
    std::vector<MemoryBlock> blocks;
    for (const auto& process : Core::System::GetInstance().Kernel().GetProcessList()) {
        // The type of the title is in the other half. Updates have another one.
        if (static_cast<u32>(process->codeset->program_id) != static_cast<u32>(g_game_id.load())) {
            continue;
        }
        for (const auto& [address, area] : process->vm_manager.vma_map) {
            const bool is_writable = (static_cast<u32>(area.permissions) &
                                      static_cast<u32>(Kernel::VMAPermission::Write)) != 0;
            const bool is_device =
                address >= Memory::N3DS_EXTRA_RAM_VADDR && address < Memory::NEW_LINEAR_HEAP_VADDR;
            if (area.type == Kernel::VMAType::BackingMemory && is_writable && !is_device) {
                blocks.push_back({address, {area.backing_memory.GetPtr(), area.size}});
            }
        }
    }
    return GameMemory{std::move(blocks)};
}

/// Called once per frame by the game's thread.
void UpdateNumbers() {
    std::vector<NumberToFind> wanted;
    std::vector<BarToFind> bars;
    {
        std::scoped_lock lock{g_numbers_mutex};
        wanted = g_wanted_numbers;
        bars = g_wanted_bars;
    }
    const double now =
        static_cast<double>(Core::System::GetInstance().CoreTiming().GetGlobalTimeUs().count()) /
        1e6;
    if (!g_running || now == g_numbers_time) {
        return;
    }
    g_numbers_time = now;
    std::erase_if(g_value_finders, [&](const auto& finder) {
        return std::ranges::find(wanted, finder.first, &NumberToFind::id) == wanted.end();
    });
    std::erase_if(g_bar_finders, [&](const auto& finder) {
        return std::ranges::find(bars, finder.first, &BarToFind::id) == bars.end();
    });
    std::vector<FoundNumber> found;
    const GameMemory memory = wanted.empty() && bars.empty() ? GameMemory{} : GetGameMemory();
    for (const NumberToFind& number : wanted) {
        auto& finder = g_value_finders[number.id];
        if (!finder) {
            finder = std::make_unique<ValueFinder>(number.places, number.never_shown);
        }
        finder->Update(memory, number.seen, now);
        found.push_back({number.id, finder->GetNumber(), finder->GetPlaces(), finder->GetDigits()});
    }
    std::vector<FoundBar> found_now;
    for (const BarToFind& bar : bars) {
        auto& finder = g_bar_finders[bar.id];
        if (!finder) {
            finder = std::make_unique<BarFinder>(bar.places, bar.full, bar.precision);
        }
        finder->Update(memory, bar.level, now);
        found_now.push_back({bar.id, finder->GetLevel(), finder->GetPlaces(), finder->GetFull()});
    }
    std::scoped_lock lock{g_numbers_mutex};
    g_found_numbers = std::move(found);
    g_found_bars = std::move(found_now);
}

void ForgetNumbers() {
    g_value_finders.clear();
    g_bar_finders.clear();
    g_numbers_time = 0;
    std::scoped_lock lock{g_numbers_mutex};
    g_wanted_numbers.clear();
    g_found_numbers.clear();
    g_wanted_bars.clear();
    g_found_bars.clear();
}

// ---------------------------------------------------------------------------------------------

/// Called once per frame, where it's presented: the screens move between pictures.
void Window::PollEvents() {
    std::scoped_lock lock{g_objects_mutex};
    if (g_new_screens) {
        MoveScreens(*g_new_screens);
        g_new_screens.reset();
    }
}

/// Called once per frame on the emulation thread, which the numbers are read on.
void Window::OnFrameEnd() {
    std::scoped_lock lock{g_objects_mutex};
    UpdateNumbers();
}

bool NeedsRedraw() {
    std::scoped_lock lock{g_objects_mutex};
    return g_new_screens.has_value();
}

std::mutex g_elements_mutex;
std::vector<WatchedPiece> g_watched_pieces;
std::array<u64, 2> g_known_pictures{}; // The last ones that GetGameScreens returned

// Guarded by pause_mutex
bool g_look_wanted{};

struct StateRequest {
    bool load;
    unsigned slot;
    u64 play_seconds;
};
std::optional<StateRequest> g_state_request; // Under g_pause_mutex
std::optional<Look> g_finished_look;

Pica::ElementFinder& GetElementFinder() {
    return Core::System::GetInstance().GPU().PicaCore().element_finder;
}

Pica::TexturePiece ToPica(const TexturePiece& piece) {
    return {piece.texels,         piece.format, piece.texture_width,
            piece.texture_height, piece.width,  piece.height};
}

void WatchPieces() {
    std::vector<Pica::WantedPiece> wanted;
    for (const auto& [piece, any_length, with_look] : g_watched_pieces) {
        wanted.push_back({ToPica(piece), any_length, with_look});
    }
    g_known_pictures = {};
    GetElementFinder().Watch(std::move(wanted));
}

GameScreens GetScreensWithElements() {
    GameScreens result;
    const auto screens = GetElementFinder().GetScreens();
    for (std::size_t i = 0; i < screens.size(); ++i) {
        result[i].pictures = screens[i].pictures;
        for (const Pica::Element& from : screens[i].elements) {
            const auto& piece = from.piece;
            const auto& color = from.color;
            result[i].elements.push_back({
                .piece = {piece.texels, piece.format, piece.texture_width, piece.texture_height,
                          piece.width, piece.height},
                .x = from.box.left,
                .y = from.box.top,
                .width = from.box.right - from.box.left,
                .height = from.box.bottom - from.box.top,
                .is_flat = from.is_flat,
                .color = {color.x, color.y, color.z, color.w},
                .texture = from.texture,
                .texture_x = from.texture_x,
                .texture_y = from.texture_y,
                .look = from.look,
            });
        }
    }
    return result;
}

/// Reads what a screen shows from the 3DS's memory. Returns nothing if there's none.
std::string ReadScreen(std::size_t index) {
    using Format = Pica::PixelFormat;
    auto& gpu = Core::System::GetInstance().GPU();
    gpu.WaitForPicaThread(); // the shown buffer as the work sent so far leaves it
    const auto& config = gpu.PicaCore().regs.framebuffer_config[index];
    const PAddr address = config.second_fb_active ? config.address_left2 : config.address_left1;
    // The screens are on their side.
    const u32 rows = index == 0 ? 400 : 320;
    constexpr u32 columns = 240;
    const Format format = config.color_format;
    const u32 pixel_size = Pica::BytesPerPixel(format);
    if (address == 0 || config.stride < columns * pixel_size) {
        return {};
    }
    gpu.FlushRegion(address, config.stride * rows);
    const u8* const data = Core::System::GetInstance().Memory().GetPhysicalPointer(address);
    if (!data) {
        return {};
    }
    std::string pixels;
    pixels.reserve(rows * columns * 3);
    for (u32 y = 0; y < columns; ++y) {
        for (u32 x = 0; x < rows; ++x) {
            const u8* const pixel = data + x * config.stride + (columns - 1 - y) * pixel_size;
            Common::Vec4<u8> color;
            switch (format) {
            case Format::RGBA8:
                color = Common::Color::DecodeRGBA8(pixel);
                break;
            case Format::RGB8:
                color = Common::Color::DecodeRGB8(pixel);
                break;
            case Format::RGB565:
                color = Common::Color::DecodeRGB565(pixel);
                break;
            case Format::RGB5A1:
                color = Common::Color::DecodeRGB5A1(pixel);
                break;
            default:
                color = Common::Color::DecodeRGBA4(pixel);
                break;
            }
            for (const u8 part : {color.x, color.y, color.z}) {
                pixels.push_back(static_cast<char>(part));
            }
        }
    }
    return pixels;
}

/// Only for the game's thread
std::optional<Look> TakeLook() {
    // In the game's time. Some games draw a screen only about once a second.
    constexpr auto least = std::chrono::milliseconds{60};
    constexpr auto most = std::chrono::milliseconds{1500};
    Core::System& system = Core::System::GetInstance();
    GetElementFinder().WatchAll();
    const auto start = system.CoreTiming().GetGlobalTimeUs();
    auto now = start;
    while (!g_stop && now - start < most) {
        if (system.RunLoop() != Core::System::ResultStatus::Success) {
            return std::nullopt;
        }
        now = system.CoreTiming().GetGlobalTimeUs();
        const auto screens = GetElementFinder().GetScreens();
        if (now - start >= least &&
            std::ranges::all_of(screens, [](const auto& screen) { return screen.pictures > 0; })) {
            break;
        }
    }
    Look look{GetScreensWithElements(), {ReadScreen(0), ReadScreen(1)}};
    // While the game goes on, only what the honeycomb needs counts again.
    std::scoped_lock lock{g_elements_mutex};
    WatchPieces();
    return look;
}

std::string Describe(Core::System::ResultStatus status) {
    using Status = Core::System::ResultStatus;
    const std::string& details = Core::System::GetInstance().GetStatusDetails();
    switch (status) {
    case Status::ErrorGetLoader:
    case Status::ErrorLoader_ErrorInvalidFormat:
        return "This file isn't a 3DS game Honeybee can read.";
    case Status::ErrorLoader_ErrorEncrypted:
        return "This game is encrypted. It needs to be decrypted first.";
    case Status::ErrorLoader_ErrorGbaTitle:
        return "Game Boy Advance games for the 3DS aren't supported.";
    case Status::ErrorSystemFiles:
        return "The game needs 3DS system files that aren't there: " + details;
    case Status::ErrorN3DSApplication:
        return "This game needs a New 3DS.";
    default:
        return fmt::format("The game stopped with error {}. {}", static_cast<u32>(status), details);
    }
}

void ReportLoading(Listener& listener, VideoCore::LoadCallbackStage stage, std::size_t value,
                   std::size_t total) {
    using From = VideoCore::LoadCallbackStage;
    switch (stage) {
    case From::Preload:
        return listener.OnProgress(Stage::Textures, value, total);
    case From::Decompile:
    case From::Build:
        return listener.OnProgress(Stage::Shaders, value, total);
    default:
        return; // Prepare and Complete: there's more to do before and after.
    }
}

std::string StatePath(u64 game, unsigned slot) {
    return Core::GetSaveStatePath(game, 0, slot);
}

std::string SaveStateNow(unsigned slot, u64 play_seconds) {
    Core::System& system = Core::System::GetInstance();
    try {
        system.SaveState(slot);
    } catch (const std::exception& e) {
        LOG_ERROR(Frontend, "Saving state {} failed: {}", slot, e.what());
        return "The game couldn't be saved.";
    }
    const std::string path = StatePath(g_game_id, slot);

    // The middle of the top screen, as it's shown now
    constexpr unsigned Width = 400;
    constexpr unsigned Height = 240;
    const std::string pixels = ReadScreen(0);
    std::vector<unsigned char> square;
    if (pixels.size() == Width * Height * 3) {
        square.reserve(Height * Height * 3);
        const unsigned left = (Width - Height) / 2;
        for (unsigned y = 0; y < Height; ++y) {
            const auto row = pixels.begin() + (y * Width + left) * 3;
            square.insert(square.end(), row, row + Height * 3);
        }
    }
    std::vector<unsigned char> png;
    if (square.empty() || lodepng::encode(png, square, Height, Height, LCT_RGB) != 0) {
        png.clear();
    }
    std::ofstream{path + ".png", std::ios::binary | std::ios::trunc}.write(
        reinterpret_cast<const char*>(png.data()), static_cast<std::streamsize>(png.size()));

    const s64 now = std::chrono::duration_cast<std::chrono::seconds>(
                        std::chrono::system_clock::now().time_since_epoch())
                        .count();
    const nlohmann::json info{{"saved at", now}, {"play seconds", play_seconds}};
    std::ofstream{path + ".json", std::ios::trunc} << info.dump() << "\n";
    LOG_INFO(Frontend, "Saved state {}", slot);
    return {};
}

std::string LoadStateNow(unsigned slot, Listener& listener) {
    Core::System& system = Core::System::GetInstance();
    // To go back to if the state can't be read, from another version for example
    std::vector<u8> before;
    try {
        before = system.SaveStateBuffer();
    } catch (const std::exception& e) {
        LOG_ERROR(Frontend, "Keeping the game before loading failed: {}", e.what());
        return "The save state couldn't be loaded.";
    }
    std::string error;
    try {
        system.LoadState(slot);
        LOG_INFO(Frontend, "Loaded state {}", slot);
    } catch (const std::exception& e) {
        LOG_ERROR(Frontend, "Loading state {} failed: {}", slot, e.what());
        error = "This save state can't be loaded. It may be from another version of Honeybee.";
        if (!system.LoadStateBuffer(std::move(before))) {
            throw std::runtime_error("The game couldn't go back to where it was.");
        }
    }
    // Loading made a new CPU and GPU: the code is decoded again, and the elements are watched
    // again.
    system.StartBootCompile();
    system.WaitBootCompile(g_stop, [&listener](std::size_t percent) {
        listener.OnProgress(Stage::DecodingCode, percent, 100);
    });
    {
        std::scoped_lock lock{g_elements_mutex};
        WatchPieces();
    }
    system.DSP().SetPaused(true);
    return error;
}

/// Runs the game until it ends. Returns an error for the user, if any.
std::string Run(const Options& options, Listener& listener) {
    Core::System& system = Core::System::GetInstance();

    listener.OnProgress(Stage::Starting, 0, 0);
    ApplySettings(options);
    FileUtil::SetCurrentRomPath(options.path);
    system.ApplySettings();
    Settings::LogSettings();

    Frontend::RegisterDefaultApplets(system);
    {
        std::scoped_lock lock{g_objects_mutex};
        g_window = std::make_unique<Window>(options.surface, options.screens);
        g_keyboard = std::make_shared<Keyboard>(listener);
    }
    system.RegisterSoftwareKeyboard(g_keyboard);

    // For tests: plays recorded input, which also fixes the clock, so runs can be compared.
    const char* movie = std::getenv("HONEYBEE_MOVIE");
    if (movie && *movie) {
        // A movie plays on the kind of 3DS it was recorded on: HONEYBEE_MOVIE_NEW3DS=1 for a New 3DS.
        const char* new_3ds = std::getenv("HONEYBEE_MOVIE_NEW3DS");
        Settings::values.is_new_3ds = new_3ds && *new_3ds == '1';
        system.Movie().PrepareForPlayback(movie);
    }
    if (const auto status = system.Load(*g_window, options.path);
        status != Core::System::ResultStatus::Success) {
        return FileUtil::Exists(options.path) ? Describe(status) : "The game's file is missing.";
    }
    if (movie && *movie) {
        system.Movie().StartPlayback(movie);
    }
    GiveMiiToSystem();

    // Shaders first, then the game's code, and only then does it run.
    system.StartBootCompile();

    u64 program_id{};
    system.GetAppLoader().ReadProgramId(program_id);
    system.GPU().ApplyPerProgramSettings(program_id);
    system.GPU().Renderer().Rasterizer()->LoadDefaultDiskResources(
        g_stop,
        [&listener](VideoCore::LoadCallbackStage stage, std::size_t value, std::size_t total,
                    const std::string&) { ReportLoading(listener, stage, value, total); });

    system.GPU().Renderer().Rasterizer()->LoadShaderList(GetShaderListPath(program_id));

    const Stage code = options.use_jit ? Stage::CompilingCode : Stage::DecodingCode;
    system.WaitBootCompile(g_stop, [&listener, code](std::size_t percent) {
        listener.OnProgress(code, percent, 100);
    });
    system.GPU().Renderer().Rasterizer()->FinishStartupWork(
        g_stop,
        [&listener](VideoCore::LoadCallbackStage stage, std::size_t value, std::size_t total,
                    const std::string&) { ReportLoading(listener, stage, value, total); });

    if (g_stop) {
        return {};
    }
    listener.OnProgress(Stage::Launching, 0, 0);
    system.RegisterCoreLoopThreadId();
    g_game_id = program_id;
    g_running = true;
    {
        std::scoped_lock lock{g_elements_mutex};
        WatchPieces();
    }
    // Loading leaves the sound off, like a pause does.
    bool stood_still = options.load_slot != 0;
    const std::string load_error =
        options.load_slot != 0 ? LoadStateNow(options.load_slot, listener) : std::string{};
    listener.OnGameRunning();
    if (!load_error.empty()) {
        listener.OnStateDone(true, load_error);
    }

    while (!g_stop) {
        if (std::unique_lock lock{g_pause_mutex}; g_pause_wanted) {
            if (!stood_still) {
                system.DSP().SetPaused(true);
                stood_still = true;
            }
            g_standing_still = true;
            g_pause_changed.notify_all();
            g_pause_changed.wait(lock, [] {
                return !g_pause_wanted || g_stop || g_look_wanted || g_number_to_search ||
                       g_state_request || NeedsRedraw();
            });
            g_standing_still = false;
            if (g_pause_wanted && !g_stop && g_state_request) {
                const StateRequest request = *std::exchange(g_state_request, std::nullopt);
                lock.unlock();
                const std::string error = request.load
                                              ? LoadStateNow(request.slot, listener)
                                              : SaveStateNow(request.slot, request.play_seconds);
                listener.OnStateDone(request.load, error);
                lock.lock();
                continue;
            }
            if (g_pause_wanted && !g_stop && g_look_wanted) {
                lock.unlock();
                std::optional<Look> look = TakeLook();
                lock.lock();
                g_finished_look = std::move(look);
                g_look_wanted = false;
                continue;
            }
            if (g_pause_wanted && !g_stop && g_number_to_search) {
                const NumberToFind number = *g_number_to_search;
                const std::optional<int> told = g_number_told;
                lock.unlock();
                auto& finder = g_value_finders[number.id];
                if (told) {
                    if (!finder) {
                        finder = std::make_unique<ValueFinder>(number.places, true);
                    }
                    finder->Tell(GetGameMemory(), *told);
                } else {
                    finder = std::make_unique<ValueFinder>();
                    finder->Search(GetGameMemory(), number.seen);
                }
                {
                    // It's still wanted when the game goes on, before anyone says so again.
                    std::scoped_lock numbers_lock{g_numbers_mutex};
                    if (std::ranges::find(g_wanted_numbers, number.id, &NumberToFind::id) ==
                        g_wanted_numbers.end()) {
                        g_wanted_numbers.push_back(
                            {number.id, number.places, {}, number.never_shown});
                    }
                    std::erase_if(g_found_numbers,
                                  [&](const FoundNumber& found) { return found.id == number.id; });
                    g_found_numbers.push_back(
                        {number.id, finder->GetNumber(), finder->GetPlaces(), finder->GetDigits()});
                }
                lock.lock();
                g_number_to_search.reset();
                g_number_told.reset();
                continue;
            }
            if (g_pause_wanted && !g_stop) {
                lock.unlock();
                auto& renderer = system.GPU().Renderer(); // waits for the frame being shown
                g_window->PollEvents();
                renderer.SwapBuffers();
            }
            continue;
        }
        if (stood_still) {
            // The sound starts afresh, and the time it stood still doesn't count as slow.
            stood_still = false;
            system.DSP().SetPaused(false);
            static_cast<void>(system.GetAndResetPerfStats());
        }
        const auto status = system.RunLoop();
        if (status == Core::System::ResultStatus::ShutdownRequested) {
            return {};
        }
        if (status != Core::System::ResultStatus::Success) {
            return Describe(status);
        }
    }
    return {};
}

void EmulationThread(const Options& options, Listener& listener) {
    Common::SetCurrentThreadName("Emulation");
    WaitForScout();
    if (!g_perf_log.empty()) {
        VideoCore::RestartPerfLog(std::exchange(g_perf_log, {}));
    }
    std::string error;
    try {
        error = Run(options, listener);
    } catch (const std::exception& e) {
        LOG_CRITICAL(Frontend, "Stopped by an exception: {}", e.what());
        error = e.what();
    }
    g_running = false;
    g_game_id = 0;
    ForgetNumbers();

    Core::System& system = Core::System::GetInstance();
    system.Shutdown(); // Also cleans up what an exception left half done.
    system.RegisterSoftwareKeyboard(nullptr);
    {
        std::scoped_lock lock{g_objects_mutex};
        g_keyboard.reset();
        g_window.reset();
    }
    if (!error.empty()) {
        LOG_ERROR(Frontend, "{}", error);
    }
    TakeInstalledMiiData(); // It may have been a program that installs it.
    LOG_INFO(Frontend, "Game stopped");
#ifdef ENABLE_METAL
    Metal::PrepareAhead(); // For the next one
#endif
    HoldScouts(false);
    listener.OnStopped(error);
}

} // Anonymous namespace

void ApplySettings(const Options& options) {
    auto& values = Settings::values;
    values.use_cpu_jit = options.use_jit;
    values.use_shader_jit = options.use_jit;
#ifdef ENABLE_METAL
    values.graphics_api = Settings::GraphicsAPI::Metal;
#else
    values.graphics_api = Settings::GraphicsAPI::Vulkan;
#endif
#ifdef __APPLE__
    // Run at the screen's 60 Hz rather than the 3DS's 59.83 Hz, 0.3% faster, which audio stretching
    // absorbs. At two slightly different rates, one picture every ~6 s stayed up for two refreshes.
    // A hair above 60 Hz, so that the screen holds the game back rather than the game falling
    // behind.
    constexpr double screen_hz = 60.005;
    values.frame_limit = 100.0 * screen_hz * static_cast<double>(VideoCore::FRAME_TICKS) /
                         static_cast<double>(BASE_CLOCK_RATE_ARM11);
#endif
    // For tests: HONEYBEE_UNCAPPED=1 runs as fast as the device can.
    if (const char* uncapped = std::getenv("HONEYBEE_UNCAPPED"); uncapped && *uncapped == '1') {
        values.frame_limit = 0;
    }
    values.resolution_factor = options.resolution;
    // Phones can't show the 3DS's 3D, so games only draw one picture.
    values.render_3d = Settings::StereoRenderOption::Off;
    values.factor_3d = 0;
    // Nothing shows the right eye, but some games draw it anyway, which doubles the top screen's
    // cost.
    values.disable_right_eye_render = true;
    values.instant_debug_log = true; // A crash shouldn't take the last lines with it.

    auto& input = values.current_input_profile;
    for (std::size_t i = 0; i < static_cast<std::size_t>(Button::Count); ++i) {
        input.buttons[i] = fmt::format("engine:honeybee,index:{}", i);
    }
    for (std::size_t i = 0; i < g_sticks.size(); ++i) {
        input.analogs[i] = fmt::format("engine:honeybee,index:{}", i);
    }
    input.touch_device = "engine:honeybee";
    input.motion_device = "engine:honeybee";
}

void Initialize(const std::string& user_dir) {
    FileUtil::SetUserPath(user_dir);
    Common::Log::Initialize();
    Common::Log::Start();
    LOG_INFO(Frontend, "Honeybee starting, files are in {}", user_dir);

    for (const auto& service_module : Service::service_module_map) {
        Settings::values.lle_modules.emplace(service_module.name, false);
    }
    Settings::values.camera_name.fill("blank");

    Input::RegisterFactory<Input::ButtonDevice>("honeybee", std::make_shared<ButtonFactory>());
    Input::RegisterFactory<Input::AnalogDevice>("honeybee", std::make_shared<StickFactory>());
    Input::RegisterFactory<Input::MotionDevice>("honeybee", std::make_shared<MotionFactory>());
    Input::RegisterFactory<Input::TouchDevice>("honeybee", std::make_shared<TouchFactory>());
    StopMotion();
    TakeInstalledMiiData();
#ifdef ENABLE_METAL
    Metal::PrepareAhead();
#endif
}

void Log(const std::string& text) {
    LOG_INFO(Frontend, "{}", text);
}

bool ReadGameRegisters(std::array<u32, 16>& regs) {
    Core::System& system = Core::System::GetInstance();
    if (!system.IsPoweredOn()) {
        return false;
    }
    const Core::ARM_Interface& core = system.GetRunningCore();
    for (int i = 0; i < 15; ++i) {
        regs[i] = core.GetReg(i);
    }
    regs[15] = core.GetPC();
    return true;
}

void SetLogFolder(const std::string& dir) {
    Common::Log::SetLogFile(dir + "honeybee_log.txt");
    g_perf_log = dir + "frames.csv";
}

void Start(const Options& options, Listener& listener) {
    HoldScouts(true); // The game's thread waits for the one that's there.
    g_stop = false;
    {
        std::scoped_lock lock{g_pause_mutex};
        g_pause_wanted = false;
        g_standing_still = false;
        g_number_to_search.reset();
    }
    {
        std::scoped_lock lock{g_objects_mutex};
        g_new_screens.reset();
    }
    ReleaseAllButtons();

#ifdef __APPLE__
    // Other threads only get 512 KiB of stack, and this one should run on the fast cores.
    struct Arguments {
        Options options;
        Listener& listener;
    };
    pthread_attr_t attributes;
    pthread_attr_init(&attributes);
    pthread_attr_setstacksize(&attributes, 8 * 1024 * 1024);
    pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED);
    pthread_attr_set_qos_class_np(&attributes, QOS_CLASS_USER_INTERACTIVE, 0);
    pthread_t thread;
    pthread_create(
        &thread, &attributes,
        [](void* data) -> void* {
            const std::unique_ptr<Arguments> arguments{static_cast<Arguments*>(data)};
            EmulationThread(arguments->options, arguments->listener);
            return nullptr;
        },
        new Arguments{options, listener});
    pthread_attr_destroy(&attributes);
#else
    std::thread{[options, &listener] { EmulationThread(options, listener); }}.detach();
#endif
}

void Stop() {
    {
        std::scoped_lock lock{g_pause_mutex};
        g_stop = true;
    }
    g_pause_changed.notify_all();
}

void SetPaused(bool paused) {
    std::unique_lock lock{g_pause_mutex};
    g_pause_wanted = paused;
    g_pause_changed.notify_all();
    if (paused && g_running) {
        g_pause_changed.wait_for(lock, std::chrono::seconds{1},
                                 [] { return g_standing_still || g_stop; });
    }
}

void SetScreens(const Screens& screens) {
    {
        std::scoped_lock lock{g_pause_mutex, g_objects_mutex};
        g_new_screens = screens;
    }
    g_pause_changed.notify_all();
}

std::vector<SavedState> ListStates(u64 game, bool with_pictures) {
    std::vector<SavedState> states;
    for (unsigned slot = 1; slot <= StateSlots; ++slot) {
        const std::string path = StatePath(game, slot);
        if (!FileUtil::Exists(path)) {
            continue;
        }
        SavedState state{.slot = slot};
        std::ifstream info_file{path + ".json"};
        const nlohmann::json info = nlohmann::json::parse(info_file, nullptr, false);
        if (info.is_object()) {
            state.saved_at = info.value("saved at", s64{});
            state.play_seconds = info.value("play seconds", u64{});
        }
        if (with_pictures) {
            std::ifstream picture{path + ".png", std::ios::binary};
            state.picture.assign(std::istreambuf_iterator<char>{picture}, {});
        }
        states.push_back(std::move(state));
    }
    return states;
}

void DeleteState(u64 game, unsigned slot) {
    const std::string path = StatePath(game, slot);
    for (const std::string& file : {path, path + ".png", path + ".json"}) {
        FileUtil::Delete(file);
    }
}

void SaveState(unsigned slot, u64 play_seconds) {
    {
        std::scoped_lock lock{g_pause_mutex};
        g_state_request = StateRequest{false, slot, play_seconds};
    }
    g_pause_changed.notify_all();
}

void LoadState(unsigned slot) {
    {
        std::scoped_lock lock{g_pause_mutex};
        g_state_request = StateRequest{true, slot, 0};
    }
    g_pause_changed.notify_all();
}

void WatchElements(const std::vector<WatchedPiece>& pieces) {
    std::scoped_lock lock{g_elements_mutex};
    g_watched_pieces = pieces;
    if (g_running) {
        WatchPieces();
    }
}

bool GetGameScreens(GameScreens& screens) {
    std::scoped_lock lock{g_elements_mutex};
    if (!g_running || g_watched_pieces.empty()) {
        return false;
    }
    GameScreens now = GetScreensWithElements();
    const std::array pictures{now[0].pictures, now[1].pictures};
    if (pictures == std::exchange(g_known_pictures, pictures)) {
        return false;
    }
    screens = std::move(now);
    return true;
}

void WatchPixels(const std::vector<WatchedPixel>& pixels) {
    std::vector<VideoCore::PixelSpot> spots;
    for (const WatchedPixel& pixel : pixels) {
        spots.push_back({pixel.top, pixel.x, pixel.y});
    }
    VideoCore::GetPixelWatch().Watch(std::move(spots));
}

bool GetPixelColors(std::vector<std::optional<Color>>& colors) {
    static u64 seen = 0;
    std::vector<std::optional<VideoCore::PixelColor>> got;
    if (!VideoCore::GetPixelWatch().GetColors(got, seen)) {
        return false;
    }
    colors.assign(got.begin(), got.end());
    return true;
}

std::optional<Look> LookAtGame() {
    std::unique_lock lock{g_pause_mutex};
    if (!g_running || !g_pause_wanted) {
        return std::nullopt;
    }
    g_look_wanted = true;
    g_finished_look.reset();
    g_pause_changed.notify_all();
    g_pause_changed.wait_for(lock, std::chrono::seconds{5},
                             [] { return (!g_look_wanted && g_standing_still) || g_stop; });
    g_look_wanted = false;
    return std::exchange(g_finished_look, std::nullopt);
}

std::optional<OtherPiece> FindOtherPiece(const TexturePiece& piece, unsigned texture, int texture_x,
                                         int texture_y) {
    if (!g_running || texture == 0) {
        return std::nullopt;
    }
    const auto found = GetElementFinder().LookAt(ToPica(piece), texture, texture_x, texture_y);
    return found
               ? std::optional{OtherPiece{found->texels, found->across, found->down, found->holes}}
               : std::nullopt;
}

void FindNumbers(std::vector<NumberToFind> numbers) {
    std::scoped_lock lock{g_numbers_mutex};
    g_wanted_numbers = std::move(numbers);
}

std::vector<FoundNumber> GetFoundNumbers() {
    std::scoped_lock lock{g_numbers_mutex};
    return g_found_numbers;
}

void FindBars(std::vector<BarToFind> bars) {
    std::scoped_lock lock{g_numbers_mutex};
    g_wanted_bars = std::move(bars);
}

std::vector<FoundBar> GetFoundBars() {
    std::scoped_lock lock{g_numbers_mutex};
    return g_found_bars;
}

void SearchNumber(NumberToFind number) {
    {
        std::scoped_lock lock{g_pause_mutex};
        if (!g_running || !g_pause_wanted) {
            return;
        }
        g_number_to_search = std::move(number);
        g_number_told.reset();
    }
    g_pause_changed.notify_all();
}

void TellNumber(NumberToFind number, int told) {
    {
        std::scoped_lock lock{g_pause_mutex};
        if (!g_running || !g_pause_wanted) {
            return;
        }
        g_number_to_search = std::move(number);
        g_number_told = told;
    }
    g_pause_changed.notify_all();
}

bool IsSearchingNumber() {
    std::scoped_lock lock{g_pause_mutex};
    return g_running && g_pause_wanted && g_number_to_search.has_value();
}

u64 GetGameId() {
    return g_game_id;
}

u64 ReadGameId(const std::string& path) {
    u64 id = 0;
    const auto loader = Loader::GetLoader(path);
    if (!loader || loader->ReadProgramId(id) != Loader::ResultStatus::Success) {
        return 0;
    }
    return id;
}

Stats GetStats() {
    if (!g_running) {
        return {};
    }
    const auto results = Core::System::GetInstance().GetAndResetPerfStats();
    return {results.game_fps, results.emulation_speed};
}

void SetButton(Button button, bool pressed) {
    g_buttons[static_cast<std::size_t>(button)] = pressed;
}

void SetCirclePad(float x, float y) {
    g_sticks[Settings::NativeAnalog::CirclePad].x = x;
    g_sticks[Settings::NativeAnalog::CirclePad].y = y;
}

void SetCStick(float x, float y) {
    g_sticks[Settings::NativeAnalog::CStick].x = x;
    g_sticks[Settings::NativeAnalog::CStick].y = y;
}

void ReleaseAllButtons() {
    for (auto& button : g_buttons) {
        button = false;
    }
    SetCirclePad(0, 0);
    SetCStick(0, 0);
    TouchUp();
    StopTouchWithCell();
}

void SetMotion(const Motion& new_motion) {
    // To the 3DS's directions: x to the left, y out of the screen, z to the top.
    const auto convert = [](const float (&from)[3], float scale) {
        return Common::Vec3<float>{-from[0], from[2], from[1]} * scale;
    };
    std::scoped_lock lock{g_motion_mutex};
    g_motion = {convert(new_motion.acceleration, 1.0f),
                convert(new_motion.rotation, 180.0f / Common::PI)};
}

void StopMotion() {
    SetMotion({.acceleration = {0, 0, -1}, .rotation = {}});
}

void TouchDown(unsigned x, unsigned y) {
    std::scoped_lock lock{g_objects_mutex};
    if (g_window) {
        g_window->TouchPressed(x, y);
    }
}

void TouchMove(unsigned x, unsigned y) {
    std::scoped_lock lock{g_objects_mutex};
    if (g_window) {
        g_window->TouchMoved(x, y);
    }
}

void TouchUp() {
    std::scoped_lock lock{g_objects_mutex};
    if (g_window) {
        g_window->TouchReleased();
    }
}

void TouchWithCell(float x, float y) {
    // The place right behind the last pixel isn't on the screen anymore.
    const auto keep_on_screen = [](float part) { return std::clamp(part, 0.0f, 0.998f); };
    std::scoped_lock lock{g_cell_touch_mutex};
    g_cell_touch.emplace(keep_on_screen(x), keep_on_screen(y));
}

void StopTouchWithCell() {
    std::scoped_lock lock{g_cell_touch_mutex};
    g_cell_touch.reset();
}

bool FindOnBottomScreen(float x, float y, unsigned& surface_x, unsigned& surface_y) {
    std::scoped_lock lock{g_objects_mutex};
    if (!g_window) {
        return false;
    }
    const auto& layout = g_window->GetFramebufferLayout();
    if (!layout.bottom_screen_enabled) {
        return false;
    }
    const auto screen = layout.bottom_screen;
    const auto place = [](float part, unsigned begin, unsigned end) {
        // The last pixel still belongs to the screen, the one behind it doesn't.
        return begin + static_cast<unsigned>(std::clamp(part, 0.0f, 1.0f) *
                                             static_cast<float>(end - begin - 1));
    };
    surface_x = place(x, screen.left, screen.right);
    surface_y = place(y, screen.top, screen.bottom);
    return true;
}

std::string AnswerKeyboard(const std::string& text, bool ok) {
    std::shared_ptr<Keyboard> current;
    {
        std::scoped_lock lock{g_objects_mutex};
        current = g_keyboard;
    }
    return current ? current->Answer(text, ok) : std::string{};
}

} // namespace Honeybee
