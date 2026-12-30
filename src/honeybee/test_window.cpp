// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

// Runs a game the way the iPhone app does, but in a plain window on Windows. For testing only:
//   honeybee_test <user folder> <game> [seconds] [jit] [honeycomb]...
// Prints what the app would show. Holding A for a moment every three seconds gets past menus.
// The window has the size of a phone. It switches to the next honeycomb, like the app does, every
// time that many seconds are over. Without honeycombs it only shows the two screens.

#include <algorithm>
#include <array>
#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iterator>
#include <mutex>
#include <optional>
#include <vector>
#include <windows.h>
#include "honeybee/asset_painter.h"
#include "honeybee/cell_input.h"
#include "honeybee/editor.h"
#include "honeybee/game_things.h"
#include "honeybee/honeycomb.h"
#include "honeybee/scout.h"
#include "honeybee/session.h"

namespace {
std::atomic_bool g_stopped{};
std::atomic_bool g_running{};
std::atomic_bool g_keyboard_open{};
std::atomic_bool g_state_done{};
std::mutex g_print_mutex;

struct Printer final : Honeybee::Listener {
    void OnProgress(Honeybee::Stage stage, std::size_t value, std::size_t total) override {
        static constexpr const char* names[] = {"Starting",  "Textures", "Shaders",
                                                "Compiling", "Decoding", "Launching"};
        std::scoped_lock lock{g_print_mutex};
        std::printf("%s %zu/%zu\n", names[static_cast<int>(stage)], value, total);
    }
    void OnGameRunning() override {
        std::puts("running");
        g_running = true;
    }
    void OnStopped(const std::string& error) override {
        std::printf("stopped: '%s'\n", error.c_str());
        g_stopped = true;
    }
    void OnKeyboard(const Honeybee::KeyboardRequest& request) override {
        std::printf("keyboard: '%s', up to %zu\n", request.hint.c_str(), request.max_length);
        g_keyboard_open = true;
    }
    void OnStateDone(bool loaded, const std::string& error) override {
        std::printf("%s: '%s'\n", loaded ? "loaded" : "saved", error.c_str());
        g_state_done = true;
    }
};

/// Pixels per point. An iPhone has three, but that doesn't fit on every monitor.
constexpr float Density = 2;
constexpr DWORD WindowStyle = WS_OVERLAPPEDWINDOW;

Honeybee::Honeycomb Load(const char* path) {
    std::ifstream file{path, std::ios::binary};
    const std::string text{std::istreambuf_iterator<char>{file}, {}};
    std::string error;
    const auto honeycomb = Honeybee::ReadHoneycomb(text, error);
    if (!honeycomb) {
        std::printf("%s: %s\n", path, error.c_str());
        std::exit(1);
    }
    return *honeycomb;
}

/// The area next to the notch of a phone
Honeybee::Sheet FitToPhone(const Honeybee::Honeycomb& honeycomb) {
    const auto [width, height] = honeycomb.landscape ? std::pair{750, 390} : std::pair{390, 763};
    return {honeycomb, {0, 0, width * Density, height * Density}};
}

/// The window stands for the whole phone, so everything keeps its place there.
Honeybee::Screens PlaceOnPhone(const Honeybee::Honeycomb& honeycomb,
                               const Honeybee::CellInput& input,
                               const std::vector<Honeybee::GameReading>& readings) {
    auto [rect, screens] =
        Honeybee::PlaceScreens(honeycomb, FitToPhone(honeycomb), 1,
                               [&](std::size_t cell) { return input.GetStates()[cell].there; },
                               readings);
    const auto move = [x = static_cast<unsigned>(rect.x),
                       y = static_cast<unsigned>(rect.y)](Honeybee::Screens::Box& box) {
        box.x += x;
        box.y += y;
    };
    for (auto* screen : {&screens.top, &screens.bottom}) {
        if (*screen) {
            move(**screen);
        }
    }
    for (auto& mirror : screens.mirrors) {
        move(mirror.box);
    }
    screens.width = static_cast<unsigned>((honeycomb.landscape ? 750 : 390) * Density);
    screens.height = static_cast<unsigned>((honeycomb.landscape ? 390 : 763) * Density);
    return screens;
}

/**
 * Taps a cell the way a finger would: A, or one that's called "Lower screen". Games have buttons
 * in the middle or at the bottom there, so that takes turns.
 */
void Tap(Honeybee::CellInput& input, const Honeybee::Honeycomb& honeycomb, bool down, double now) {
    std::optional<std::size_t> target;
    for (std::size_t i = 0; i < honeycomb.cells.size(); ++i) {
        const auto& cell = honeycomb.cells[i];
        const bool is_a = std::ranges::any_of(cell.interactions, [](const auto& interaction) {
            return interaction.kind == Honeybee::InteractionKind::Press &&
                   interaction.roots[0].kind == Honeybee::RootKind::Button &&
                   interaction.roots[0].button == Honeybee::Button::A;
        });
        if (cell.name == "Lower screen") {
            target = i;
            break;
        }
        target = is_a ? i : target;
    }
    if (!down) {
        input.Up(1, now);
    } else if (target) {
        const Honeybee::Rect& rect = input.GetStates()[*target].rect;
        static bool low = false;
        low = !low;
        const bool screen = honeycomb.cells[*target].name == "Lower screen";
        input.Down(1, rect.x + rect.width / 2,
                   rect.y + rect.height * (screen && low ? 0.85f : 0.5f), now);
    }
}

void MirrorAsset(Honeybee::Honeycomb& honeycomb, bool top, float x, float y) {
    Honeybee::SetPaused(true);
    const auto look = Honeybee::LookAtGame();
    Honeybee::SetPaused(false);
    if (!look) {
        std::puts("asset: the game can't be looked at");
        return;
    }
    Honeybee::ElementPicker picker{{{0, 0, 400, 240}, {0, 240, 320, 240}}, look->screens};
    picker.Down(x, top ? y : 240 + y);
    picker.Up();
    const auto& choice = picker.GetChoice();
    if (!choice) {
        std::puts("asset: nothing there");
        return;
    }
    const std::size_t screen = choice->top ? 0 : 1;
    Honeybee::Editor editor;
    editor.Open(honeycomb, FitToPhone(honeycomb));
    editor.Add(Honeybee::CellType::AssetMirror);
    Honeybee::Cell cell = editor.Get().cells[editor.GetSelection()[0]];
    Honeybee::SetAsset(cell, editor.AddGameThing(Honeybee::MakeGameThing(
                                 choice->top, look->screens[screen].elements, choice->elements,
                                 choice->tapped, look->pixels[screen])),
                       editor.Get());
    editor.ChangeCell(cell);
    honeycomb = editor.Get();
    // One next to the other
    const auto count = std::ranges::count(honeycomb.cells, Honeybee::CellType::AssetMirror,
                                          &Honeybee::Cell::type);
    Honeybee::Rect& place = honeycomb.cells.back().place.rect;
    place.x = 5 + 130 * static_cast<float>((count - 1) % 3);
    place.y = 480 + 90 * static_cast<float>((count - 1) / 3);
    if (const char* file = std::getenv("HONEYBEE_ASSET_SAVE")) {
        std::ofstream{file, std::ios::binary} << Honeybee::WriteHoneycomb(honeycomb);
    }
    std::printf("asset: %zu parts at %.1f, %.1f, %.1f x %.1f\n", choice->elements.size(),
                cell.shows.x, cell.shows.y, cell.shows.width, cell.shows.height);
}

/// Shows a touch menu which square is selected now, by what the game draws at that spot.
void TeachSquare(Honeybee::Honeycomb& honeycomb, int column, int row, bool top, float x, float y) {
    const auto it = std::ranges::find(honeycomb.cells, Honeybee::CellType::TouchMenu,
                                      &Honeybee::Cell::type);
    Honeybee::SetPaused(true);
    const auto look = Honeybee::LookAtGame();
    Honeybee::SetPaused(false);
    if (it == honeycomb.cells.end() || !look) {
        std::puts("menu: there's no touch menu, or the game can't be looked at");
        return;
    }
    Honeybee::ElementPicker picker{{{0, 0, 400, 240}, {0, 240, 320, 240}}, look->screens};
    picker.Down(x, top ? y : 240 + y);
    picker.Up();
    const auto& choice = picker.GetChoice();
    if (!choice) {
        std::puts("menu: nothing there");
        return;
    }
    const std::size_t screen = choice->top ? 0 : 1;
    Honeybee::Editor editor;
    editor.Open(honeycomb, FitToPhone(honeycomb));
    const std::string name = editor.AddGameThing(
        Honeybee::MakeGameThing(choice->top, look->screens[screen].elements, choice->elements,
                                choice->tapped, look->pixels[screen]));
    honeycomb = editor.Get();
    auto& cell = *std::ranges::find(honeycomb.cells, Honeybee::CellType::TouchMenu,
                                    &Honeybee::Cell::type);
    const auto square = static_cast<std::size_t>((row - 1) * cell.columns + column - 1);
    if (square < cell.squares.size()) {
        cell.squares[square].checks = {{name, Honeybee::CheckKind::IsThere}};
    }
    if (const char* file = std::getenv("HONEYBEE_ASSET_SAVE")) {
        std::ofstream{file, std::ios::binary} << Honeybee::WriteHoneycomb(honeycomb);
    }
    std::printf("menu: square %d,%d is %zu parts\n", column, row, choice->elements.size());
}

/// Touches a square of the touch menu.
void TouchSquare(Honeybee::CellInput& input, const Honeybee::Honeycomb& honeycomb, int column,
                 int row, double now) {
    for (std::size_t i = 0; i < honeycomb.cells.size(); ++i) {
        const Honeybee::Cell& cell = honeycomb.cells[i];
        if (cell.type == Honeybee::CellType::TouchMenu) {
            const Honeybee::Rect& rect = input.GetStates()[i].rect;
            const float x = (static_cast<float>(column) - 0.5f) / static_cast<float>(cell.columns);
            const float y = (static_cast<float>(row) - 0.5f) / static_cast<float>(cell.rows);
            input.Down(3, rect.x + rect.width * x, rect.y + rect.height * y, now);
            input.Up(3, now + 0.05);
            std::printf("menu: touched %d,%d\n", column, row);
        }
    }
}

/// Saves the pictures of all asset mirrors as <folder>/<second>-<number>.rgba: the width and the
/// height, then the pixels.
void SaveAssets(Honeybee::AssetPainter& painter, const Honeybee::GameThingReader& reader,
                const Honeybee::Honeycomb& honeycomb,
                const char* folder, int second) {
    painter.Finish();
    int number = 0;
    for (const Honeybee::Cell& cell : honeycomb.cells) {
        if (cell.type != Honeybee::CellType::AssetMirror) {
            continue;
        }
        const auto picture = painter.Get(cell.asset);
        ++number;
        if (const auto* const asset = reader.GetAsset(cell.asset)) {
            std::printf("%d s, asset %d: %zu parts, %zu with a look\n", second, number,
                        asset->parts.size(),
                        static_cast<std::size_t>(std::ranges::count_if(
                            asset->parts, [](const auto& part) { return part.look.recipe != nullptr; })));
        } else {
            std::printf("%d s, asset %d: gone\n", second, number);
        }
        if (!picture) {
            continue;
        }
        std::ofstream file{std::string{folder} + "/" + std::to_string(second) + "-" +
                               std::to_string(number) + ".rgba",
                           std::ios::binary};
        file.write(reinterpret_cast<const char*>(&picture->width), sizeof(picture->width));
        file.write(reinterpret_cast<const char*>(&picture->height), sizeof(picture->height));
        file.write(reinterpret_cast<const char*>(picture->pixels.data()),
                   static_cast<std::streamsize>(picture->pixels.size()));
    }
}

/// Uses a toggle by its name.
void Switch(Honeybee::CellInput& input, const Honeybee::Honeycomb& honeycomb, const char* name,
            double now) {
    if (const auto thing = Honeybee::FindThing(honeycomb, name)) {
        const Honeybee::Rect& rect = input.GetStates()[thing->index].rect;
        input.Down(2, rect.x + rect.width / 2, rect.y + rect.height / 2, now);
        input.Up(2, now);
    }
}

/// Prints where a crash happened, as module + offset for each frame, since there's no debugger.
LONG WINAPI OnCrash(EXCEPTION_POINTERS* info) {
    CONTEXT context = *info->ContextRecord;
    std::printf("crash %08lx at %p\n", info->ExceptionRecord->ExceptionCode,
                info->ExceptionRecord->ExceptionAddress);
    for (int i = 0; i < 32 && context.Rip != 0; ++i) {
        HMODULE module = nullptr;
        char name[MAX_PATH] = "?";
        if (GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS |
                                   GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                               reinterpret_cast<LPCSTR>(context.Rip), &module)) {
            GetModuleFileNameA(module, name, MAX_PATH);
        }
        const char* base = std::strrchr(name, '\\');
        std::printf("  %016llx %s+%llx\n", static_cast<unsigned long long>(context.Rip),
                    base ? base + 1 : name,
                    static_cast<unsigned long long>(context.Rip -
                                                    reinterpret_cast<DWORD64>(module)));
        DWORD64 image_base = 0;
        RUNTIME_FUNCTION* const entry = RtlLookupFunctionEntry(context.Rip, &image_base, nullptr);
        if (!entry) { // Generated code or a leaf function
            context.Rip = *reinterpret_cast<DWORD64*>(context.Rsp);
            context.Rsp += 8;
            continue;
        }
        void* handler_data = nullptr;
        DWORD64 frame = 0;
        RtlVirtualUnwind(UNW_FLAG_NHANDLER, image_base, context.Rip, entry, &context,
                         &handler_data, &frame, nullptr);
    }
    std::fflush(stdout);
    return EXCEPTION_EXECUTE_HANDLER;
}

} // Anonymous namespace

int main(int argc, char** argv) {
    SetUnhandledExceptionFilter(&OnCrash);
    if (argc < 3) {
        std::puts("honeybee_test <user folder> <game> [seconds] [jit] [honeycomb]...");
        return 1;
    }
    std::setvbuf(stdout, nullptr, _IONBF, 0);
    const int seconds = argc > 3 ? std::atoi(argv[3]) : 20;
    const bool jit = argc > 4 && std::strcmp(argv[4], "jit") == 0;
    std::vector<Honeybee::Honeycomb> honeycombs;
    for (int i = jit ? 5 : 4; i < argc; ++i) {
        honeycombs.push_back(Load(argv[i]));
    }
    Honeybee::Screens screens{800, 960, Honeybee::Screens::Box{0, 0, 800, 480},
                              Honeybee::Screens::Box{80, 480, 640, 480}};
    if (!honeycombs.empty()) {
        Honeybee::CellInput input;
        input.SetHoneycomb(honeycombs[0], FitToPhone(honeycombs[0]));
        screens = PlaceOnPhone(honeycombs[0], input, {});
    }

    WNDCLASSA window_class{};
    window_class.lpfnWndProc = DefWindowProcA;
    window_class.hInstance = GetModuleHandleA(nullptr);
    window_class.lpszClassName = "HoneybeeTest";
    RegisterClassA(&window_class);
    SetProcessDPIAware();
    RECT size{0, 0, static_cast<LONG>(screens.width), static_cast<LONG>(screens.height)};
    AdjustWindowRect(&size, WindowStyle, FALSE);
    const HWND window =
        CreateWindowExA(WS_EX_NOACTIVATE, "HoneybeeTest", "Honeybee test", WindowStyle, 0, 0,
                        size.right - size.left, size.bottom - size.top, nullptr, nullptr,
                        window_class.hInstance, nullptr);
    ShowWindow(window, SW_SHOWNOACTIVATE);

    Honeybee::Initialize(argv[1]);
    // HONEYBEE_SCOUT=<seconds> scouts so much of the game first, and with HONEYBEE_SCOUT_FOR=<ms>
    // the game starts after so long, whether that's done or not.
    if (const char* scout = std::getenv("HONEYBEE_SCOUT")) {
        const char* const limit = std::getenv("HONEYBEE_SCOUT_FOR");
        const ULONGLONG longest = limit ? std::strtoull(limit, nullptr, 10) : ~0ULL;
        const Honeybee::ScoutOptions what{.path = argv[2],
                                          .surface = window,
                                          .use_jit = jit,
                                          .seconds = static_cast<unsigned>(std::atoi(scout))};
        static std::atomic_bool scouting{true};
        if (!Honeybee::Scout(what, [](bool finished) {
                std::printf("scout: %s\n", finished ? "finished" : "stopped");
                scouting = false;
            })) {
            scouting = false;
        }
        for (const ULONGLONG begin = GetTickCount64();
             scouting && GetTickCount64() - begin < longest;) {
            MSG message;
            while (PeekMessageA(&message, nullptr, 0, 0, PM_REMOVE)) {
                DispatchMessageA(&message);
            }
            Sleep(10);
        }
        if (seconds == 0) {
            Honeybee::WaitForScout();
            return 0;
        }
    }
    Printer printer;
    Honeybee::CellInput input;
    Honeybee::GameThingReader reader;
    Honeybee::AssetPainter painter;
    std::size_t current = 0;
    const auto use_honeycomb = [&](std::size_t index) {
        current = index;
        input.SetHoneycomb(honeycombs[index], FitToPhone(honeycombs[index]));
        reader.SetHoneycomb(honeycombs[index]);
        Honeybee::WatchElements(reader.GetWatched());
        screens = PlaceOnPhone(honeycombs[index], input, reader.GetReadings());
        RECT new_size{0, 0, static_cast<LONG>(screens.width), static_cast<LONG>(screens.height)};
        AdjustWindowRect(&new_size, WindowStyle, FALSE);
        SetWindowPos(window, nullptr, 0, 0, new_size.right - new_size.left,
                     new_size.bottom - new_size.top, SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
        std::printf("honeycomb: %s\n", honeycombs[index].name.c_str());
    };
    const auto play = [&](int play_seconds) {
        g_stopped = g_running = false;
        if (!honeycombs.empty()) {
            use_honeycomb(honeycombs.size() - 1);
        }
        // Like the app: the log and frames.csv go to a folder of the game's.
        if (const char* folder = std::getenv("HONEYBEE_LOG_FOLDER")) {
            Honeybee::SetLogFolder(folder);
        }
        const char* resolution = std::getenv("HONEYBEE_RESOLUTION");
        const char* load_slot = std::getenv("HONEYBEE_LOAD_SLOT");
        Honeybee::Start({argv[2], window, screens,
                         resolution ? static_cast<unsigned>(std::atoi(resolution)) : 2, jit,
                         load_slot ? static_cast<unsigned>(std::atoi(load_slot)) : 0},
                        printer);
        if (honeycombs.size() > 1) {
            use_honeycomb(0); // Like someone who picks one while the game still loads.
            Honeybee::SetScreens(screens);
        }
        ULONGLONG start = 0;
        int last = -1;
        bool was_pressed = false;
        // A movie brings its own input; pressing A on top would act after it ends.
        const char* movie = std::getenv("HONEYBEE_MOVIE");
        const char* const menu_steps = std::getenv("HONEYBEE_MENU");
        const bool playing_movie = (movie && *movie) || menu_steps;
        ULONGLONG let_go = 0;
        auto held = Honeybee::Button::A;
        std::array<bool, 4> arrows{};
        while (!g_stopped) {
            MSG message;
            while (PeekMessageA(&message, nullptr, 0, 0, PM_REMOVE)) {
                DispatchMessageA(&message);
            }
            Sleep(10);
            if (!g_running) {
                continue;
            }
            if (start == 0) {
                start = GetTickCount64();
            }
            const int elapsed = static_cast<int>((GetTickCount64() - start) / 100);
            if (const bool press = !playing_movie && elapsed % 30 < 2; honeycombs.empty()) {
                Honeybee::SetButton(Honeybee::Button::A, press);
            } else {
                const double now = static_cast<double>(GetTickCount64()) / 1000;
                if (press != was_pressed) {
                    Tap(input, honeycombs[current], press, now);
                    was_pressed = press;
                }
                if (Honeybee::GameScreens seen; Honeybee::GetGameScreens(seen)) {
                    reader.See(seen, now);
                }
                reader.Tick(now);
                input.SetGameReadings(reader.GetReadings());
                for (const Honeybee::Cell& cell : honeycombs[current].cells) {
                    if (const auto* const asset = reader.GetAsset(cell.asset)) {
                        painter.Show(cell.asset, *asset);
                    }
                }
                input.Tick(now);
                for (std::size_t i = 0; menu_steps && i < honeycombs[current].cells.size(); ++i) {
                    const auto& state = input.GetStates()[i];
                    if (honeycombs[current].cells[i].type == Honeybee::CellType::TouchMenu &&
                        state.arrows != arrows) {
                        arrows = state.arrows;
                        std::printf("menu: arrows %d%d%d%d\n", arrows[0], arrows[1], arrows[2],
                                    arrows[3]);
                    }
                }
                if (auto moved = PlaceOnPhone(honeycombs[current], input, reader.GetReadings()); moved != screens) {
                    screens = std::move(moved);
                    Honeybee::SetScreens(screens);
                }
            }
            if (g_keyboard_open.exchange(false)) {
                std::printf("answer: '%s'\n", Honeybee::AnswerKeyboard("Bee", true).c_str());
            }
            if (let_go != 0 && GetTickCount64() >= let_go) {
                Honeybee::SetButton(held, false);
                let_go = 0;
            }
            if (elapsed / 10 != last) {
                last = elapsed / 10;
                const auto stats = Honeybee::GetStats();
                std::printf("%d s: %.1f fps, %.0f%%\n", last, stats.fps, stats.speed * 100);
                if (!honeycombs.empty() && last % 4 == 2) {
                    Switch(input, honeycombs[current], "More",
                           static_cast<double>(GetTickCount64()) / 1000);
                }
                if (const char* folder = std::getenv("HONEYBEE_ASSET_DIR");
                    folder && !honeycombs.empty()) {
                    SaveAssets(painter, reader, honeycombs[current], folder, last);
                }
                // HONEYBEE_MENU=<seconds> press <a, up, down, left or right>|square <column>,<row>
                // <top or bottom> <x>,<y>|touch <column>,<row>[;...] tries out a touch menu.
                for (const char* step = menu_steps; step && !honeycombs.empty();
                     step = std::strchr(step, ';') ? std::strchr(step, ';') + 1 : nullptr) {
                    int when = 0;
                    int column = 0;
                    int row = 0;
                    char name[16] = "";
                    float x = 0;
                    float y = 0;
                    if (std::sscanf(step, "%d", &when) != 1 || when != last) {
                        continue;
                    }
                    if (std::sscanf(step, "%*d press %15[a-z]", name) == 1) {
                        held = std::strcmp(name, "up") == 0      ? Honeybee::Button::Up
                               : std::strcmp(name, "down") == 0  ? Honeybee::Button::Down
                               : std::strcmp(name, "left") == 0  ? Honeybee::Button::Left
                               : std::strcmp(name, "right") == 0 ? Honeybee::Button::Right
                                                                 : Honeybee::Button::A;
                        Honeybee::SetButton(held, true);
                        let_go = GetTickCount64() + 80;
                    } else if (std::sscanf(step, "%*d square %d,%d %15[a-z] %f,%f", &column, &row,
                                           name, &x, &y) == 5) {
                        TeachSquare(honeycombs[current], column, row,
                                    std::strcmp(name, "top") == 0, x, y);
                        use_honeycomb(current);
                        Honeybee::SetScreens(screens);
                    } else if (std::sscanf(step, "%*d touch %d,%d", &column, &row) == 2) {
                        TouchSquare(input, honeycombs[current], column, row,
                                    static_cast<double>(GetTickCount64()) / 1000);
                    }
                }
                // HONEYBEE_ASSET=<seconds>,<top or bottom>,<x>,<y>[;...] adds asset mirrors then, of
                // what the game draws at those spots.
                for (const char* asset = std::getenv("HONEYBEE_ASSET");
                     asset && !honeycombs.empty();
                     asset = std::strchr(asset, ';') ? std::strchr(asset, ';') + 1 : nullptr) {
                    int when = 0;
                    char name[16] = "";
                    float x = 0;
                    float y = 0;
                    if (std::sscanf(asset, "%d,%15[a-z],%f,%f", &when, name, &x, &y) == 4 &&
                        when == last) {
                        MirrorAsset(honeycombs[current], std::strcmp(name, "top") == 0, x, y);
                        use_honeycomb(current);
                        Honeybee::SetScreens(screens);
                    }
                }
                // HONEYBEE_STATE_TEST=<seconds> saves into slot 1 then and loads it 6 s later.
                static const int state_test = [] {
                    const char* value = std::getenv("HONEYBEE_STATE_TEST");
                    return value ? std::atoi(value) : 0;
                }();
                if (state_test > 0 && (last == state_test || last == state_test + 6)) {
                    const bool saving = last == state_test;
                    const ULONGLONG before = GetTickCount64();
                    Honeybee::SetPaused(true);
                    g_state_done = false;
                    if (saving) {
                        Honeybee::SaveState(1, 123);
                    } else {
                        Honeybee::LoadState(1);
                    }
                    while (!g_state_done && !g_stopped) {
                        Sleep(5);
                    }
                    std::printf("%s took %llu ms\n", saving ? "saving" : "loading",
                                GetTickCount64() - before);
                    for (const auto& state : Honeybee::ListStates(Honeybee::GetGameId())) {
                        std::printf("slot %u: saved at %lld, played %llu s, picture %zu bytes\n",
                                    state.slot, static_cast<long long>(state.saved_at),
                                    static_cast<unsigned long long>(state.play_seconds),
                                    state.picture.size());
                    }
                    Honeybee::SetPaused(false);
                }
                if (last == 3) { // Like switching to another app and back.
                    const ULONGLONG before = GetTickCount64();
                    Honeybee::SetPaused(true);
                    std::printf("paused after %llu ms\n", GetTickCount64() - before);
                    Sleep(500);
                    Honeybee::SetPaused(false);
                }
                if (last > 0 && last % play_seconds == 0) {
                    if (current + 1 >= honeycombs.size()) {
                        Honeybee::Stop();
                        continue;
                    }
                    Honeybee::SetPaused(true);
                    use_honeycomb(current + 1);
                    Honeybee::SetScreens(screens);
                    Sleep(1000); // The paused picture has to be in the new places already.
                    Honeybee::SetPaused(false);
                }
            }
        }
    };
    play(seconds);
    play(4); // Starting a second game has to work too.
    std::puts("done");
    std::fflush(stdout);
    return 0;
}
