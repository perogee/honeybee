// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <array>
#include <cstddef>
#include <cstdint>
#include <map>
#include <memory>
#include <optional>
#include <string>
#include <vector>
#include "common/common_types.h"
#include "video_core/pica/element_look.h"

// Runs one game at a time, without knowing anything about iOS: the app draws the interface and
// calls this. It builds on a PC too, so it can be tested there (see test_window.cpp).
namespace Honeybee {

enum class Stage {
    Starting,
    Textures,
    Shaders,
    CompilingCode, ///< JIT. Progress is in percent.
    DecodingCode,  ///< Interpreter. Progress is in percent.
    Launching,
};

struct KeyboardRequest {
    std::string hint;
    std::size_t max_length;
    bool can_cancel;
};

/// Called on the emulation thread: don't wait for that thread in here.
class Listener {
public:
    virtual ~Listener() = default;
    virtual void OnProgress(Stage stage, std::size_t value, std::size_t total) = 0;
    virtual void OnGameRunning() = 0;
    /// The last call of a session. `error` is empty if the game just ended or was stopped.
    virtual void OnStopped(const std::string& error) = 0;
    virtual void OnKeyboard(const KeyboardRequest& request) = 0;
    /// A save state was made, or loaded if `loaded`. `error` is empty if that worked.
    virtual void OnStateDone([[maybe_unused]] bool loaded,
                             [[maybe_unused]] const std::string& error) {}
};

/// Where the 3DS's screens are on the surface, in pixels.
struct Screens {
    struct Box {
        unsigned x;
        unsigned y;
        unsigned width;
        unsigned height;
        bool operator==(const Box&) const = default;
    };
    unsigned width{}; ///< Size of the surface
    unsigned height{};
    std::optional<Box> top; ///< Not every layout shows both.
    std::optional<Box> bottom;

    /// A piece of a screen that's shown somewhere else.
    struct Mirror {
        Box box;
        float part[4]; ///< Left, top, right and bottom, from 0 to 1
        float opacity = 1;
        bool round = false;     ///< An oval in the box
        bool top = false;       ///< It's a piece of the top screen, not of the bottom one.
        float radius = 0;       ///< Of the corners and soft edges, in pixels
        float fade = 0;         ///< How see-through the soft edges get, 0 to 1
        std::string mask_image; ///< The honeycomb's image for `mask`
        /// MirrorMaskSize x MirrorMaskSize, row by row from the top left: 255 shows it all.
        std::shared_ptr<const std::vector<u8>> mask;
        bool operator==(const Mirror&) const = default;
    };
    static constexpr std::size_t MaxMirrors = 16;
    std::vector<Mirror> mirrors;

    bool operator==(const Screens&) const = default;
};

struct Options {
    std::string path;
    void* surface; ///< CAMetalLayer on iOS, HWND on Windows.
    Screens screens;
    unsigned resolution;  ///< Times the 3DS's own resolution.
    bool use_jit = false; ///< Only for tests on a PC; iOS doesn't allow it.
    unsigned load_slot{}; ///< The save state to start from, or 0 for the game's beginning
};

/// Save states, per game. The first QuickSlots are the quick saves.
constexpr unsigned StateSlots = 6;
constexpr unsigned QuickSlots = 2;

struct SavedState {
    unsigned slot{};     ///< 1 to StateSlots
    s64 saved_at{};      ///< Seconds since 1970
    u64 play_seconds{};  ///< How long the game had been played when it was saved
    std::string picture; ///< PNG of the top screen, cut square. Can be empty.
};

/// Same order as Settings::NativeButton.
enum class Button {
    A,
    B,
    X,
    Y,
    Up,
    Down,
    Left,
    Right,
    L,
    R,
    Start,
    Select,
    Debug,
    Gpio14,
    ZL,
    ZR,
    Home,
    Count
};

/**
 * In the directions of a phone that's held upright, and of a controller that lies on a table: x to
 * the right, y to the top, z out of the screen.
 */
struct Motion {
    float acceleration[3]; ///< In g. At rest it's the direction of gravity.
    float rotation[3];     ///< Radians per second, by the right-hand rule.
};

/// The same motion, for someone who holds the phone turned to the left by a quarter.
inline void TurnLeft(Motion& motion) {
    const auto turn = [](float (&vector)[3]) {
        const float x = vector[0];
        vector[0] = -vector[1];
        vector[1] = x;
    };
    turn(motion.acceleration);
    turn(motion.rotation);
}

struct Stats {
    double fps;
    double speed; ///< 1 = full speed
};

/// Call once, before anything else. `user_dir` ends in a slash.
void Initialize(const std::string& user_dir);

/// Writes a line to the log.
void Log(const std::string& text);

/// Writes the log to `dir` from now on, and the next game's frame times (frames.csv).
void SetLogFolder(const std::string& dir);

/// For crash reports: the game's registers r0-r15 on the running core. False if no game runs.
/// Reads them without a lock; the PC can be a little behind.
bool ReadGameRegisters(std::array<u32, 16>& regs);

/// What every game runs with. Start does this itself.
void ApplySettings(const Options& options);

/// Starts a game on its own thread. `listener` has to live until OnStopped.
void Start(const Options& options, Listener& listener);

/// Asks the game to stop; OnStopped follows.
void Stop();

/// Pausing waits (up to a second) until the game really stands still.
void SetPaused(bool paused);

/// Moves the screens, at any time after Start. A paused game's picture is drawn again.
void SetScreens(const Screens& screens);

/// The save states of a game, by slot
std::vector<SavedState> ListStates(u64 game, bool with_pictures = true);

void DeleteState(u64 game, unsigned slot);

/**
 * While the game is paused: saves it into a slot, with how long it was played. The listener hears
 * OnStateDone when it's over.
 */
void SaveState(unsigned slot, u64 play_seconds);

/**
 * While the game is paused: loads a slot, then decodes the game's code again, which the listener
 * hears about with OnProgress. Then it hears OnStateDone. If the state can't be loaded, the game is
 * back where it was.
 */
void LoadState(unsigned slot);

/**
 * A piece of one of the game's textures. It's recognized by what's in it, not by where it is. What
 * has no texture is always the same piece, with only this format.
 */
struct TexturePiece {
    static constexpr unsigned NoTexture = 16;
    static constexpr u64 Drawn = 1; ///< See Pica::TexturePiece

    u64 texels = 0; ///< Hash of the colors, or Drawn
    unsigned format = 0;
    unsigned texture_width = 0;
    unsigned texture_height = 0;
    unsigned width = 0;
    unsigned height = 0;

    bool operator==(const TexturePiece&) const = default;
};

/// A rectangle that the game drew with one, like an icon or a letter
struct Element {
    TexturePiece piece;
    float x = 0; ///< On the 3DS's screen, in its pixels
    float y = 0;
    float width = 0;
    float height = 0;
    bool is_flat = true;                  ///< Not an effect somewhere in a 3D world
    std::array<unsigned char, 4> color{}; ///< How white is drawn
    unsigned texture = 0;                 ///< Its address in the game's memory
    int texture_x = 0;                    ///< Where the piece is in there, from the bottom left
    int texture_y = 0;
    Pica::ElementLook look{}; ///< Only if that's watched
};

struct GameScreen {
    u64 pictures = 0; ///< Goes up with every new one. 0: nothing is known yet.
    std::vector<Element> elements;
};
using GameScreens = std::array<GameScreen, 2>; ///< Top and bottom

struct WatchedPiece {
    TexturePiece piece;
    bool any_length = false; ///< Also what's as wide or about as high
    bool with_look = false;  ///< To draw it somewhere else

    bool operator==(const WatchedPiece&) const = default;
};

/// Which elements GetGameScreens has from now on. It's also possible without a game.
void WatchElements(const std::vector<WatchedPiece>& pieces);

/// False if there's nothing new since the last time.
bool GetGameScreens(GameScreens& screens);

/// One pixel of one of the 3DS's screens
struct WatchedPixel {
    bool top = false;
    unsigned x = 0; ///< In the screen's pixels, from its top left
    unsigned y = 0;

    bool operator==(const WatchedPixel&) const = default;
};

using Color = std::array<unsigned char, 3>; ///< Red, green and blue

/// Which pixels GetPixelColors has from now on. They're read with every picture.
void WatchPixels(const std::vector<WatchedPixel>& pixels);

/**
 * In the order of WatchPixels, a picture or two late. Nothing for one that isn't known yet. False
 * if nothing changed since the last time.
 */
bool GetPixelColors(std::vector<std::optional<Color>>& colors);

/// Everything that's on the screens of a paused game
struct Look {
    GameScreens screens;
    std::array<std::string, 2> pixels; ///< Red, green and blue, 400 x 240 and 320 x 240
};

/**
 * Lets a paused game go on for the moment it takes to draw both screens. After that, what to watch
 * has to be set again.
 */
std::optional<Look> LookAtGame();

/// What's at another place of a texture
struct OtherPiece {
    u64 texels = 0;
    unsigned across = 0; ///< How much there is in the first and the last column
    unsigned down = 0;   ///< The same for rows
    unsigned holes = 0;  ///< How many closed ones a letter has, like two in an 8
};
/**
 * Nothing if there isn't anything. Only for elements that LookAtGame returned, while the game is
 * still paused.
 */
std::optional<OtherPiece> FindOtherPiece(const TexturePiece& piece, unsigned texture, int texture_x,
                                         int texture_y);

/// How a number is stored
enum class ValueKind { Byte, Half, Word, RoundedDown, Rounded, RoundedUp, Float };

/// Where a number is in the game's memory
struct ValuePlace {
    u32 address = 0;
    /// If there are any, there's another address at that one. The step is added to it, and so on.
    std::vector<u32> steps;
    ValueKind kind = ValueKind::Word;

    bool operator==(const ValuePlace&) const = default;
};

/// One digit of a number that's on the screen
struct SeenDigit {
    u64 look = 0;   ///< The same for the same letters
    int value = -1; ///< -1 if it isn't known

    bool operator==(const SeenDigit&) const = default;
};
using SeenNumber = std::vector<SeenDigit>; ///< From left to right

/// A number that's on the screen, or was
struct NumberToFind {
    u64 id = 0;
    std::vector<ValuePlace> places; ///< Where it was found before
    SeenNumber seen;                ///< Empty while it isn't on the screen
    bool never_shown = false;       ///< Only TellNumber says what it is.
};

struct FoundNumber {
    u64 id = 0;
    std::optional<int> number;      ///< Also while it isn't on the screen
    std::vector<ValuePlace> places; ///< To find it again later
    std::map<u64, int> digits;      ///< What the looks have to be that weren't known
};

/// A bar that's on the screen, or was
struct BarToFind {
    u64 id = 0;
    std::vector<ValuePlace> places; ///< Where it was found before
    float full = 0;                 ///< What it was then when the bar was full
    float precision = 0.01f;        ///< How close what's drawn is to the value, from 0 to 1
    std::optional<float> level;     ///< How full it's drawn, from 0 to 1, if it is
};

struct FoundBar {
    u64 id = 0;
    std::optional<float> level;     ///< Also while it isn't drawn
    std::vector<ValuePlace> places; ///< To find it again later
    float full = 0;
};

/// The same for bars
void FindBars(std::vector<BarToFind> bars);
std::vector<FoundBar> GetFoundBars();

/**
 * Finds numbers in the game's memory while it runs. Has to be called again whenever something
 * changes on the screen, with all of them.
 */
void FindNumbers(std::vector<NumberToFind> numbers);
std::vector<FoundNumber> GetFoundNumbers();

/**
 * Looks through all of a paused game's memory for a number that's on the screen. That isn't
 * needed, but helps to find it sooner.
 */
void SearchNumber(NumberToFind number);
/// For a number that's never on the screen: what the player says it is now. Only while paused.
void TellNumber(NumberToFind number, int told);
/// Either of them
bool IsSearchingNumber();

/// Only between OnGameRunning and Stop.
Stats GetStats();

/// The title ID, which is another one for every region. 0 before OnGameRunning.
u64 GetGameId();
/// The same for a game that isn't running. 0 if the file can't tell.
u64 ReadGameId(const std::string& path);

void SetButton(Button button, bool pressed);
void SetCirclePad(float x, float y); ///< -1 to 1, y up
void SetCStick(float x, float y);
void ReleaseAllButtons();

/// The last one counts until there's a new one. Without any, the 3DS lies on a table.
void SetMotion(const Motion& motion);
void StopMotion();

/// Position on the surface in pixels. Outside of the bottom screen nothing happens.
void TouchDown(unsigned x, unsigned y);
void TouchMove(unsigned x, unsigned y);
void TouchUp();

/**
 * Touches the bottom screen without its picture, for cells. 0 to 1, from the top left. A finger
 * that's already on the screen goes first.
 */
void TouchWithCell(float x, float y);
void StopTouchWithCell();

/**
 * Where a place on the bottom screen is on the surface, in pixels. 0 to 1, from the top left.
 * False if there is no game, or if the layout doesn't show that screen.
 */
bool FindOnBottomScreen(float x, float y, unsigned& surface_x, unsigned& surface_y);

/// Answers OnKeyboard. Returns what's wrong with the text, or nothing if the game took it.
std::string AnswerKeyboard(const std::string& text, bool ok);

} // namespace Honeybee
