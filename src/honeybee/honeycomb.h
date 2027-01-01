// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <array>
#include <cstdint>
#include <functional>
#include <map>
#include <optional>
#include <string>
#include <string_view>
#include <utility>
#include <vector>
#include "common/common_types.h"
#include "honeybee/session.h"

// A honeycomb is the layout of a game: where the 3DS's screens are, and the cells, which are what
// one can touch. This reads and writes them, and fits them onto a phone. It doesn't draw anything.
namespace Honeybee {

struct Rect {
    float x{};
    float y{};
    float width{};
    float height{};

    bool operator==(const Rect&) const = default;
    bool Contains(float px, float py) const {
        return px >= x && py >= y && px < x + width && py < y + height;
    }
    /// Bigger by this much on every side.
    Rect Grown(float by) const {
        return {x - by, y - by, width + 2 * by, height + 2 * by};
    }
};

/// What something keeps its distance to if the phone has another shape than the honeycomb's sheet.
enum class Align { Start, Middle, End };

/// On the sheet, in units of about a point on a phone.
struct Place {
    Rect rect;
    Align horizontal = Align::Middle;
    Align vertical = Align::Middle;
    float opacity = 1;
};

enum class CellType {
    Button,
    DPad,
    Stick,            ///< Stays in its place
    SmartJoystick,    ///< Appears under the finger
    TrackpadJoystick, ///< Nothing to see. A swipe spins a ball, and that pushes a stick.
    TouchRegion,      ///< Stands for a section of the bottom screen, like a drawing tablet
    Mirror,           ///< A button that shows a live piece of the bottom screen
    Gestures,
    Image,
    Text,
    AssetMirror, ///< Only to look at: something the game draws, wherever that is on its screen
    TouchMenu,   ///< A grid. Touching a square lets the D-pad go to that place in a menu.
};

/// Whether the game's renderer draws it, below everything else
constexpr bool IsMirror(CellType type) {
    return type == CellType::Mirror || type == CellType::AssetMirror;
}

enum class InteractionKind {
    Press,     ///< From touching it to letting go
    Toggle,    ///< Until it's touched again
    Tap,       ///< Only for gestures, once it's clear that it's none of those below
    DoubleTap, ///< For buttons instead of Press, as soon as the second touch begins
    TripleTap,
    Hold, ///< Only for gestures
    SwipeUp,
    SwipeDown,
    SwipeLeft,
    SwipeRight,
    Drag, ///< All that takes the finger's position
    Count
};

enum class RootKind {
    Button,
    DPad,
    CirclePad,
    CStick,
    Touch,  ///< A spot or a section of the bottom screen
    Shown,  ///< The same, but whatever its mirror shows
    Itself, ///< Nothing in the game, but other cells can hook on to it.
    TurnOn, ///< Another cell, the same as if its toggle was used
    TurnOff,
    Macro,
};

struct Step;

/// What an interaction sets off.
struct Root {
    RootKind kind = RootKind::Button;
    Button button = Button::A; ///< Only for Button
    Rect touch;                ///< Only for Touch, in the bottom screen's 320 x 240 pixels
    std::string cell;          ///< Only for TurnOn and TurnOff
    std::vector<Step> macro;   ///< Only for Macro
};

/// Part of a macro. Without roots it just waits.
struct Step {
    std::vector<Root> roots;
    float seconds = 0;
};

struct Interaction {
    InteractionKind kind = InteractionKind::Press;
    std::vector<Root> roots; ///< All at once
};

enum class CheckKind {
    IsThere,
    IsNotThere,
    IsPressed, ///< For a stack: something in it
    IsOn,
    IsOff,
    // Only for game things. The last ones compare with a number.
    LooksTheSame,
    LooksDifferent,
    NumberIs,
    NumberIsAbove,
    NumberIsBelow,
    AmountIs,
    AmountIsAbove,
    AmountIsBelow,
    BarIsAbove, ///< In percent
    BarIsBelow,
};

constexpr bool NeedsNumber(CheckKind kind) {
    return kind >= CheckKind::NumberIs;
}

struct Check {
    std::string thing; ///< The name of a cell, a stack or a game thing
    CheckKind kind = CheckKind::IsThere;
    int number = 0;         ///< Only if the check needs one
    bool or_before = false; ///< "Or" instead of "and" between this one and the one before

    bool operator==(const Check&) const = default;
};

/**
 * When something is there. Without checks always. Checks with "or" between them go together first:
 * "A or B and C" means "(A or B) and C".
 */
struct Hook {
    std::vector<Check> checks;
};

/// Whether a line of checks like those of a Hook is true
template <typename Checks, typename IsTrue>
bool IsLineTrue(const Checks& checks, const IsTrue& is_true) {
    bool all = true;
    bool group = false;
    for (std::size_t i = 0; i < checks.size(); ++i) {
        if (i > 0 && !checks[i].or_before) {
            all = all && group;
            group = false;
        }
        group = is_true(checks[i]) || group;
    }
    return checks.empty() || (all && group);
}

/// Takes a check out of a line. The ones around it stay together if both of them were.
void RemoveCheck(Hook& hook, std::size_t check);

/// Switches a toggle at the moment its line becomes true.
struct Trigger {
    bool on = false; ///< Or off
    Hook hook;       ///< With at least one check
};

struct Cell {
    CellType type = CellType::Button;
    std::string name;   ///< If something refers to it, or the person named it
    bool named = false; ///< The name is one the person gave, so the list shows it.
    std::vector<Interaction> interactions; ///< None: it's only there to look at.
    Hook hook;
    std::vector<Trigger> triggers; ///< Only for toggles
    Place place;
    std::string text;
    float text_size = 17;
    std::string font; ///< Empty for the phone's own. One of the honeycomb's fonts, or the phone's
    bool round = false;
    bool invisible = false;     ///< Only for buttons: only the editor shows where it is.
    bool no_background = false; ///< Only for buttons that can be seen: just the text or image
    std::string image;          ///< One of the honeycomb's images
    /// Only for mirrors, in the bottom screen's pixels. For asset mirrors it's where the asset was
    /// on its screen when it was chosen.
    Rect shows;
    // Only for mirrors
    float softness = 0; ///< How far in the edges fade and how round the corners get: 0 to 1 of
                        ///< half the shorter side
    float fade = 1;     ///< How see-through the soft edges get, 0 to 1
    std::string mask;   ///< One of the honeycomb's images: where it's bright or opaque, it shows.
    float joystick_size = 120; ///< Only for smart joysticks
    // Only for sticks and joysticks
    float curve = 1; ///< How far a push goes: its part of a full one, to this power
    // Only for trackpad joysticks
    float sensitivity = 1;  ///< How fast the finger has to be for a full push, 1 = normal
    float bleed_off = 0.3f; ///< Seconds until the ball has about a third of its speed left
    std::string asset;      ///< Only for asset mirrors: the game thing, or empty until it's chosen
    // Only for touch menus
    int columns = 1;
    int rows = 1;
    std::vector<Hook> squares; ///< Row by row, when the game's menu is at each. Can be unknown.
};

/// Gives a touch menu another size. The squares keep their column and row.
void SetGrid(Cell& cell, int columns, int rows);

/// A folder of cells with a hook of its own.
struct Stack {
    std::string name;
    Hook hook;
    std::optional<std::size_t> parent; ///< The stack it's in, which comes before it
    std::size_t begin = 0;             ///< Its cells, with those of the stacks in it
    std::size_t end = 0;
    float opacity = 1;          ///< Its cells have that on top of their own.
    std::optional<Place> place; ///< Only while it's empty. Otherwise it's where its cells are.
};

/// Something that the game draws, like an icon, a word, a number or a bar
struct GameThing {
    struct Part {
        TexturePiece piece;
        Rect place;        ///< Where it was on the 3DS's screen when it was chosen
        int texture_x = 0; ///< Where the piece is in its texture
        int texture_y = 0;
        unsigned texture = 0; ///< Only until the game goes on, see FindOtherPiece
        std::array<unsigned char, 4> color{};

        bool operator==(const Part&) const = default;
    };
    struct Digit {
        TexturePiece piece;
        int value = 0; ///< -1 for what isn't a digit
        bool operator==(const Digit&) const = default;
    };
    std::string name;        ///< Only for checks, nobody sees it.
    bool top = false;        ///< Which of the 3DS's screens it's on
    bool in_memory = false;  ///< It's on no screen. The player tells what number it is.
    std::vector<Part> parts; ///< Letters from left to right, or just one
    std::size_t tapped = 0;  ///< The part that was chosen

    std::vector<Digit> digits; ///< Only once it's read as a number
    Rect number_place;
    std::vector<ValuePlace> value_places; ///< Where the number was found in the memory
    float bar_level = 0;                  ///< Only once it's read as a bar, in pixels
    float bar_full = 0;                   ///< What its value in the memory is when it's full

    unsigned picture_width = 0;
    unsigned picture_height = 0;
    std::string pixels; ///< What it looked like: red, green and blue

    // Instead of all that, a color at one spot of the screen
    bool is_pixel = false;
    unsigned pixel_x = 0; ///< On the 3DS's screen, from its top left
    unsigned pixel_y = 0;
    Color color{};
    int precision = 90; ///< In percent, see IsColorClose

    bool operator==(const GameThing&) const = default;
};

/// What a game thing is like at the moment
struct GameReading {
    bool known = false; ///< Nothing else counts before that.
    bool there = false;
    std::optional<bool> same_look; ///< Only if it's there, and not right after it changes
    int amount = 0;                ///< In how many places it is
    std::optional<int> number;     ///< Only if it's a number, and there
    std::optional<float> level;    ///< Of a bar, 0 to 1
    /// How far it is from where it was chosen, in the 3DS's pixels. Only if it's there
    std::optional<float> away;
    /// Where it is on its screen, for asset mirrors. There's also one if only its number, its
    /// length or its picture is another one now.
    std::optional<Rect> place;
    /// Whether it's known how it's drawn. If not, a mirror can only show that place of the screen.
    bool has_look = false;

    bool operator==(const GameReading&) const = default;
};

/// A color the way eyes see it: lightness, then from green to red and from blue to yellow (Oklab)
using Lab = std::array<float, 3>;
Lab ToLab(const Color& color);
/// The nearest color that a screen can show
Color FromLab(const Lab& lab);

/// Precision goes from MinPrecision (much counts) to 100 (only the same color).
constexpr int MinPrecision = 50;
constexpr int DefaultPrecision = 90;
/// How far from the color others may be, as a distance between Labs
float ReachOf(int precision);
bool IsColorClose(const Color& color, const Color& target, int precision);

constexpr float TopScreenWidth = 400;
constexpr float BottomScreenWidth = 320;
constexpr float ScreenHeight = 240;

/// Mirrors at the same time, without asset mirrors. If there are more, those on top are shown.
constexpr std::size_t MaxShownMirrors = 16;

/// More can't be saved.
constexpr std::size_t MaxDescription = 300; ///< Characters
constexpr std::size_t MaxCells = 500;
constexpr std::size_t MaxRoots = 16;    ///< Of one interaction, also checks of one line
constexpr std::size_t MaxTriggers = 16; ///< Of one cell
constexpr std::size_t MaxStacks = 100;
constexpr std::size_t MaxDepth = 8; ///< Of stacks in each other
constexpr std::size_t MaxGameThings = MaxCells + 200; ///< Every asset mirror can have its own.
constexpr int MaxSquares = 12; ///< Of a touch menu, in each direction
constexpr std::size_t MaxParts = 40;       ///< Of one game thing
constexpr std::size_t MaxKnownDigits = 60; ///< With what stands next to them
constexpr std::size_t MaxValuePlaces = 24;
constexpr std::size_t MaxTrailSteps = 5; ///< Of a place in the memory
constexpr std::size_t MaxMacroSteps = 200;
constexpr int MaxNumber = 999999999; ///< For checks
constexpr float MaxPicturePixels = 4096;
constexpr std::size_t MaxFileSize = 64 * 1024 * 1024; ///< Unpacked

/// How the 3DS's screens are shown
enum class Arrangement {
    Portrait,
    OneScreen,  ///< Landscape, only the top screen
    SideBySide, ///< Landscape
    Stacked,    ///< Landscape, a big top screen over a small bottom one
};
constexpr std::size_t NumArrangements = 4;

/// Where everything is for one arrangement of the screens
struct Layout {
    bool landscape = false;
    float width = 0;
    float height = 0;
    std::optional<Place> top_screen;
    std::optional<Place> bottom_screen;
    Place menu;
    std::optional<Place> stats;
    std::vector<Cell> cells;
    std::vector<Stack> stacks;
};

/// Of each side of a mirror's mask, in pixels
constexpr int MirrorMaskSize = 256;

/**
 * How much of a mirror is seen at (x, y) in its box, from 0 to 1, without its mask. The game's
 * renderer works it out the same way.
 * @param radius Of the corners and the soft edge, in the same units as the box
 */
float MirrorEdge(float x, float y, float width, float height, float radius, float fade, bool round);

/// At most `count` characters of UTF-8 text, without cutting one in half
std::string CutText(const std::string& text, std::size_t count);

struct Honeycomb {
    std::string name;
    std::string description; ///< At most MaxDescription characters
    u64 game = 0;            ///< The title ID of the game it's for. 0 = any
    bool landscape = false;
    float width = 0; ///< Of the sheet
    float height = 0;
    std::optional<Place> top_screen;
    std::optional<Place> bottom_screen;
    Place menu; ///< The only thing that's always there
    std::optional<Place> stats;
    std::vector<Cell> cells; ///< The last ones lie on top.
    std::vector<Stack> stacks;
    std::map<std::string, std::string> images; ///< Files in Base64
    std::map<std::string, std::string> fonts;  ///< Files in Base64, by the name of the font
    std::vector<GameThing> game_things;        ///< That checks are about
    std::map<Arrangement, Layout> layouts;     ///< Of the other arrangements, as they were left
    /// Whether the layouts shown are those for playing with a controller
    bool controller = false;
    /// The layouts for playing the other way, by touch or with a controller. The first is the one
    /// that was shown last; there's at most one for each arrangement.
    std::vector<Layout> other_set;
};

Arrangement ArrangementOf(const Honeycomb& honeycomb);
Arrangement ArrangementOf(const Layout& layout);

/// All the layouts that aren't shown, of both sets
std::vector<const Layout*> HiddenLayouts(const Honeycomb& honeycomb);

/// Only the screens, the menu button and the speed of the model: a layout for a controller starts
/// so.
Layout EmptyLayout(const Honeycomb& model);

/**
 * Shows the layouts for playing with a controller, or by touch, as they were left. The first time
 * for a controller it's an empty layout of the arrangement shown now, on `model`'s screens.
 * `model` is the default honeycomb for the arrangement shown now; it's also used if a honeycomb
 * has no layouts for touch.
 */
void UseControllerLayouts(Honeycomb& honeycomb, bool controller, const Honeycomb& model);

/**
 * Shows the screens the way `model` does, on its size of sheet. When that's another size, the
 * cells keep their spot on it: one 80% across stays 80% across. The menu button and the speed do
 * the same, unless they'd lie on a screen; then they go where the model has them.
 */
void Arrange(Honeycomb& honeycomb, const Honeycomb& model);

/// What's shown now
Layout LayoutOf(const Honeycomb& honeycomb);
void Show(Honeycomb& honeycomb, Layout layout);

/**
 * Shows the layout for the arrangement of `model`, and keeps the one shown for later. If there's
 * none for it yet, it starts as the model's, or with `import` as the one shown now, moved onto the
 * model's screens.
 */
void SwitchLayout(Honeycomb& honeycomb, const Honeycomb& model, bool import);

/// Whether it has cells that `model` doesn't, wherever they are. They'd be gone with its layout.
bool HasOwnCells(const Honeycomb& honeycomb, const Honeycomb& model);

/// The buttons and what they're called, in a good order for lists
const std::vector<std::pair<std::string, Button>>& GetButtonNames();

/// Says what an interaction does, for example "L + R".
std::string Describe(const std::vector<Root>& roots);

/// What a type of cell is called
const char* NameOf(CellType type);

/// Something a hook can refer to.
struct Thing {
    bool is_stack;
    std::size_t index;
    bool operator==(const Thing&) const = default;
};
std::optional<Thing> FindThing(const Honeycomb& honeycomb, const std::string& name);

/// nullptr if there's none with that name
const GameThing* FindGameThing(const Honeycomb& honeycomb, const std::string& name);

/// Whether a check is about it, in any of the layouts
bool IsUsed(const Honeycomb& honeycomb, const GameThing& thing);
/// Only in the one that's shown
bool IsUsedHere(const Honeycomb& honeycomb, const GameThing& thing);

/// The stack a cell is in.
std::optional<std::size_t> StackOf(const Honeycomb& honeycomb, std::size_t cell);

/// Whether something can only be there if something else is, or isn't. That's also true for itself.
bool DependsOn(const Honeycomb& honeycomb, Thing thing, Thing other);

/// The part of a screen that an asset mirror shows now. Nothing while the game doesn't draw it.
std::optional<Rect> FindAsset(const Honeycomb& honeycomb, const Cell& cell,
                              const std::vector<GameReading>& readings);
/// The biggest place of that shape in the middle of another one
Rect FitInside(const Rect& rect, float width, float height);

/// Together with the stacks it's in
float OpacityOf(const Honeycomb& honeycomb, std::size_t cell);

/// Whether fingers that started in such a cell stay there
bool IsRegion(const Cell& cell);

/// Whether moving the finger in such a cell stays when it presses buttons too
bool KeepsDrag(CellType type);

constexpr u32 MaxImageSide = 1024; ///< In pixels. Honeybee makes them 384 at most.

/// Why these bytes can't be an image of a honeycomb, or nothing if they're a sound PNG
std::string ProblemWithImage(std::string_view bytes);

/// Why these bytes can't be a font of a honeycomb, or nothing if they look like a sound one
std::string ProblemWithFont(std::string_view bytes);

/// Reads a honeycomb file. Returns nothing if that's not possible, and why in `error`.
std::optional<Honeycomb> ReadHoneycomb(const std::string& text, std::string& error);

std::string WriteHoneycomb(const Honeycomb& honeycomb);

/// Which edges of a section of the bottom screen a handle moves
enum SectionEdges : unsigned { LeftEdge = 1, RightEdge = 2, TopEdge = 4, BottomEdge = 8 };
constexpr float SmallestSection = 8; ///< In pixels

/**
 * A section of the bottom screen after it was dragged, in its pixels. `grid` is what the edges snap
 * to, at least 1. It stays on the screen and doesn't get smaller than SmallestSection or the grid.
 */
Rect ResizeSection(const Rect& section, unsigned edges, float dx, float dy, float grid);
Rect MoveSection(const Rect& section, float dx, float dy, float grid);
/// From one corner to the other, or nothing if that's too small.
std::optional<Rect> DrawSection(float x0, float y0, float x1, float y1, float grid);

/// What's left of something below the holes, in pieces that don't overlap.
std::vector<Rect> CutOut(const Rect& rect, const std::vector<Rect>& holes);

/// Fits a honeycomb's sheet onto an area of the phone.
class Sheet {
public:
    Sheet() = default;
    Sheet(const Honeycomb& honeycomb, const Rect& area);

    Rect Fit(const Place& place) const;
    /// The other way around: what a place needs to be there on the phone
    Rect ToSheet(const Rect& rect, Align horizontal, Align vertical) const;

    const Rect& GetArea() const {
        return area;
    }

    /// How much bigger than on the sheet everything is.
    float Scale() const {
        return scale;
    }

private:
    Rect area;
    float scale = 1;
    float spare_width = 0;
    float spare_height = 0;
};

/// What the game is drawn on. It's only as big as the screens and the mirrors need it.
struct Surface {
    Rect rect; ///< On the phone
    Screens screens;
};

/**
 * @param density Pixels per point
 * @param is_shown Whether a mirror is there at the moment. The surface has room for all of them.
 * @param readings Where asset mirrors find what they show
 * @param whole_area For the editor: the surface has to stay the same while mirrors are moved.
 */
Surface PlaceScreens(const Honeycomb& honeycomb, const Sheet& sheet, float density,
                     const std::function<bool(std::size_t cell)>& is_shown,
                     const std::vector<GameReading>& readings, bool whole_area = false);

} // namespace Honeybee
