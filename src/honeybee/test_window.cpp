// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

// Runs a game the way the iPhone app does, but in a plain window on Windows. For testing only:
//   honeybee_test <user folder> <game> [seconds] [jit] [honeycomb]...
// Prints what the app would show. Holding A for a moment every three seconds gets past menus.
// The window has the size of a phone. It switches to the next honeycomb, like the app does, every
// time that many seconds are over. Without honeycombs it only shows the two screens.

#include <algorithm>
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
#include "honeybee/cell_input.h"
#include "honeybee/honeycomb.h"
#include "honeybee/mii_head.h"
#include "honeybee/own_mii.h"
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

/// The area that an iPhone 13 Pro has next to its notch.
Honeybee::Sheet FitToPhone(const Honeybee::Honeycomb& honeycomb) {
    const auto [width, height] = honeycomb.landscape ? std::pair{750, 390} : std::pair{390, 763};
    return {honeycomb, {0, 0, width * Density, height * Density}};
}

/// The window stands for the whole phone, so everything keeps its place there.
Honeybee::Screens PlaceOnPhone(const Honeybee::Honeycomb& honeycomb,
                               const Honeybee::CellInput& input) {
    auto [rect, screens] =
        Honeybee::PlaceScreens(honeycomb, FitToPhone(honeycomb), 1,
                               [&](std::size_t cell) { return input.GetStates()[cell].there; });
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
        screens = PlaceOnPhone(honeycombs[0], input);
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
    // HONEYBEE_IMPORT_MII=<file> imports Mii data first, as the app's Choose File does.
    if (const char* mii_data = std::getenv("HONEYBEE_IMPORT_MII"); mii_data && *mii_data) {
        const std::string error = Honeybee::ImportMiiData(mii_data);
        std::printf("Mii data: %s\n", error.empty() ? "imported" : error.c_str());
    }
    // HONEYBEE_MII_HEAD=<file> writes the own Mii's head, as the Mii maker builds it, and stops.
    if (const char* head_file = std::getenv("HONEYBEE_MII_HEAD"); head_file && *head_file) {
        const auto head = Honeybee::BuildMiiHead(Honeybee::GetOwnMii());
        std::ofstream out(head_file);
        if (!head) {
            std::printf("Mii head: no Mii data\n");
            return 1;
        }
        out << "{\"meshes\":[";
        for (std::size_t m = 0; m < head->meshes.size(); m++) {
            const auto& mesh = head->meshes[m];
            out << (m ? "," : "") << "{\"look\":" << static_cast<int>(mesh.look)
                << ",\"image\":" << mesh.image << ",\"color\":[" << mesh.color[0] << ","
                << mesh.color[1] << "," << mesh.color[2] << "],\"positions\":[";
            for (std::size_t i = 0; i < mesh.shape.positions.size(); i++) {
                const auto& p = mesh.shape.positions[i];
                out << (i ? "," : "") << p[0] << "," << p[1] << "," << p[2];
            }
            out << "],\"normals\":[";
            for (std::size_t i = 0; i < mesh.shape.normals.size(); i++) {
                const auto& n = mesh.shape.normals[i];
                out << (i ? "," : "") << n[0] << "," << n[1] << "," << n[2];
            }
            out << "],\"uvs\":[";
            for (std::size_t i = 0; i < mesh.shape.uvs.size(); i++) {
                out << (i ? "," : "") << mesh.shape.uvs[i][0] << "," << mesh.shape.uvs[i][1];
            }
            out << "],\"triangles\":[";
            for (std::size_t i = 0; i < mesh.shape.triangles.size(); i++) {
                out << (i ? "," : "") << mesh.shape.triangles[i];
            }
            out << "]}";
        }
        out << "],\"images\":[";
        for (std::size_t m = 0; m < head->images.size(); m++) {
            const auto& image = head->images[m];
            out << (m ? "," : "") << "{\"width\":" << image.width << ",\"height\":" << image.height
                << ",\"rgba\":[";
            for (std::size_t i = 0; i < image.rgba.size(); i++) {
                out << (i ? "," : "") << static_cast<int>(image.rgba[i]);
            }
            out << "]}";
        }
        out << "]}";
        std::printf("Mii head: %zu shapes\n", head->meshes.size());
        return 0;
    }
    Printer printer;
    Honeybee::CellInput input;
    std::size_t current = 0;
    const auto use_honeycomb = [&](std::size_t index) {
        current = index;
        input.SetHoneycomb(honeycombs[index], FitToPhone(honeycombs[index]));
        screens = PlaceOnPhone(honeycombs[index], input);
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
        Honeybee::Start({argv[2], window, screens,
                         resolution ? static_cast<unsigned>(std::atoi(resolution)) : 2, jit},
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
        const bool playing_movie = movie && *movie;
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
                input.Tick(now);
                if (auto moved = PlaceOnPhone(honeycombs[current], input); moved != screens) {
                    screens = std::move(moved);
                    Honeybee::SetScreens(screens);
                }
            }
            if (g_keyboard_open.exchange(false)) {
                std::printf("answer: '%s'\n", Honeybee::AnswerKeyboard("Bee", true).c_str());
            }
            if (elapsed / 10 != last) {
                last = elapsed / 10;
                const auto stats = Honeybee::GetStats();
                std::printf("%d s: %.1f fps, %.0f%%\n", last, stats.fps, stats.speed * 100);
                if (!honeycombs.empty() && last % 4 == 2) {
                    Switch(input, honeycombs[current], "More",
                           static_cast<double>(GetTickCount64()) / 1000);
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
