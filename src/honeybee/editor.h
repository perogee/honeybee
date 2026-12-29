// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <cstdint>
#include <map>
#include <optional>
#include <string>
#include <utility>
#include <vector>
#include "common/common_types.h"
#include "honeybee/game_things.h"
#include "honeybee/honeycomb.h"

namespace Honeybee {

/// nullptr if the cell doesn't have that interaction
const std::vector<Root>* FindRoots(const Cell& cell, InteractionKind kind);

/**
 * Takes away or replaces whatever can't be there at the same time. Without roots, the interaction
 * goes away, unless the cell needs it.
 */
void SetRoots(Cell& cell, InteractionKind kind, std::vector<Root> roots);

/**
 * Replaces what an interaction presses in the game. What it does to other cells stays. Without
 * anything to press, only other cells can react to it.
 */
void SetPressed(Cell& cell, InteractionKind kind, std::vector<Root> pressed);

/// The steps of the macro that an interaction plays, if it plays one
std::vector<Step>* FindMacro(Cell& cell, InteractionKind kind);
/// Lets an interaction play a macro. Its first step presses what the interaction pressed, or A.
void MakeMacro(Cell& cell, InteractionKind kind);

/// Lets an asset mirror show a game thing of the honeycomb.
void SetAsset(Cell& cell, const std::string& name, const Honeycomb& honeycomb);

/// A button of a honeycomb, for showing them all to choose from. A D-pad has four of them.
struct Key {
    Button button;
    Rect rect; ///< On the phone
    std::string text;
    float text_size;
    bool round;
};
std::vector<Key> FindKeys(const Honeycomb& honeycomb, const Sheet& sheet);

/// The behavior triggers of a cell or a stack
struct Triggers {
    Hook show;
    std::vector<Trigger> toggles; ///< Only for cells that are toggles
    /// Only for touch menus: when the chosen square is where the game's menu is
    std::optional<Hook> square{};
};

/// What a trigger's line calls a cell or a stack: what's written on it, or what it is
std::string GetLabel(const Honeycomb& honeycomb, Thing thing);

/**
 * The checks that make sense for a cell or a stack. Nothing can be there only if it's there
 * itself.
 * @param owner What has the trigger
 * @param show Whether it's the line that says when `owner` is there
 */
std::vector<CheckKind> GetChecks(const Honeycomb& honeycomb, Thing owner, bool show, Thing thing);

/// The same for anything that a check can be about, also for things in the game
std::vector<CheckKind> GetChecksByName(const Honeycomb& honeycomb, Thing owner, bool show,
                                       const std::string& name);

/// The one of them that a new line starts with
CheckKind ChooseCheck(const Honeycomb& honeycomb, Thing owner, bool show, Thing thing);

/// What has to be asked before a check is possible, because only someone who sees the game knows it
enum class Question { Nothing, Number, Bar };
Question WhatToAsk(const Honeycomb& honeycomb, const Check& check);
/// A number to start with, for checks that need one
int ChooseNumber(const Honeycomb& honeycomb, const Check& check);

/// Where both of the 3DS's screens are to choose something from them, as big as they fit
struct BothScreens {
    Rect top;
    Rect bottom;
};
BothScreens PlaceBothScreens(const Rect& area);

/// A pixel of one of the 3DS's screens
struct ScreenPixel {
    bool top = false;
    unsigned x = 0;
    unsigned y = 0;
    bool operator==(const ScreenPixel&) const = default;
};
/// The pixel at a spot of the phone, if a screen is there
std::optional<ScreenPixel> FindPixel(const BothScreens& places, float x, float y);
/// Where a pixel is on the phone
Rect PlaceOf(const BothScreens& places, const ScreenPixel& pixel);

/// Chooses something that the game draws, by touching it. Letters are chosen with the whole word.
class ElementPicker {
public:
    ElementPicker(const BothScreens& places, GameScreens screens);

    /// Chooses a game thing, if it can be seen.
    void Choose(const GameThing& thing);
    void Down(float x, float y);
    void Move(float x, float y);
    /// Touching the same spot again goes on to what's below or around it.
    void Up();

    struct Choice {
        bool top;
        std::vector<std::size_t> elements; ///< Of that screen
        std::size_t tapped;                ///< One of them
    };
    const std::optional<Choice>& GetChoice() const {
        return choice;
    }
    /// Where the choice is on the phone
    Rect GetRect() const;
    const GameScreens& GetScreens() const {
        return screens;
    }

private:
    std::vector<Choice> FindAt(float x, float y) const;
    Rect PlaceOf(bool top, const std::vector<std::size_t>& elements) const;

    BothScreens places;
    GameScreens screens;
    std::optional<Choice> choice;
    std::optional<Choice> before; ///< What was chosen when the finger came down
    float down_x = 0;
    float down_y = 0;
    bool moved = false;
};

/**
 * Changes a honeycomb with fingers: they select, move and resize what's on the sheet. It doesn't
 * draw anything. All places are on the phone, like those of the sheet.
 */
class Editor {
public:
    /// A cell's index, one of these two, or what StackItem returns
    using Item = std::size_t;
    static constexpr Item MenuItem = ~std::size_t{0};
    static constexpr Item StatsItem = MenuItem - 1;
    static constexpr Item FirstStackItem = 1000000;
    static constexpr Item StackItem(std::size_t stack) {
        return FirstStackItem + stack;
    }

    static constexpr float StackLine = 7; ///< How thick the outline of a stack is

    struct Point {
        float x;
        float y;
    };
    struct Line {
        Point from;
        Point to;
    };

    /// Starts over, without anything to undo.
    void Open(const Honeycomb& honeycomb, const Sheet& sheet);
    /// The phone was turned, or something like that.
    void SetSheet(const Sheet& sheet);
    /// Something drawn over the honeycomb (the editor's bar) that the handle, the menu's button
    /// and the arrows stay off, as they stay on the phone.
    void SetObstacle(std::optional<Rect> rect) {
        obstacle = rect;
    }

    /// Shows the layout for the model's arrangement (see SwitchLayout in honeycomb.h).
    void SwitchLayout(const Honeycomb& model, bool import);
    /**
     * Takes the model's layout. Keeps the name, the images and game things, and with `only_shown`
     * the layouts of the other arrangements.
     */
    void Reset(const Honeycomb& model, bool only_shown);
    /// See UseControllerLayouts in honeycomb.h. That can't be undone; it's a change to save.
    void UseControllerLayouts(bool controller, const Honeycomb& model);

    const Honeycomb& Get() const {
        return honeycomb;
    }
    bool HasChanged() const {
        return changed;
    }
    /// From now on only newer changes count for HasChanged. Saving can give it another name.
    void SetSaved(const std::string& name, u64 game) {
        honeycomb.name = name;
        honeycomb.game = game;
        changed = false;
    }
    /// After it was saved with that
    void SetSavedDescription(const std::string& description) {
        honeycomb.description = description;
    }

    // Fingers. One selects and drags. While one is on the screen, others select more.
    void Down(std::uintptr_t finger, float x, float y);
    void Move(std::uintptr_t finger, float x, float y);
    void Up(std::uintptr_t finger);
    void LetGo();
    bool IsDragging() const {
        return dragging;
    }

    const std::vector<Item>& GetSelection() const {
        return selection;
    }
    void Deselect();
    /// For a stack that's around its outline, which is always on the phone.
    Rect GetRect(Item item) const;
    /// The cell or the stack's outline there, in the whole honeycomb
    std::optional<Thing> FindThingAt(float x, float y) const;
    /// Around the whole selection
    std::optional<Rect> GetBounds() const;
    /// Where to draw the round handle for resizing and the button for the menu
    std::optional<Point> GetHandle() const;
    std::optional<Point> GetMenuButton() const;
    /// Where to draw the two arrows for ChangeLayer, the upper one in the upper half
    std::optional<Rect> GetArrows() const;
    /// What the selection is lined up with at the moment
    const std::vector<Line>& GetGuides() const {
        return guides;
    }

    bool CanUndo() const {
        return !history.empty();
    }
    void Undo();
    /// Moves the selection by a tiny step.
    void Nudge(int x, int y);

    // Stacks. While one is open, only what's in it can be selected, and new cells join it.

    std::optional<std::size_t> GetOpenStack() const {
        return open;
    }
    /// Whether a cell or a stack is in the open one. Without an open one everything is.
    bool IsInOpenStack(Thing thing) const;
    /// The selected stack, if it's the only thing that's selected
    std::optional<std::size_t> GetSelectedStack() const;
    /// Opens the selected one.
    void OpenStack();
    void CloseStack();
    bool CanAddStack() const;
    /// Makes an empty one in the middle.
    void AddStack();
    bool CanStack() const;
    /// Puts the selection into a new one.
    void StackSelection();
    /// The ones that the selection can be moved to
    std::vector<std::size_t> GetTargets() const;
    void MoveToStack(std::size_t stack);
    bool CanLeaveStack() const;
    /// Moves the selection out of its stack, right on top of that.
    void LeaveStack();
    bool CanUnstack() const;
    /// Takes the selected stack apart. What's in it stays.
    void Unstack();
    // What can be seen. Hidden cells and stacks can only be selected with the list, and then
    // they're there until something else is selected.

    /// What isn't there because of triggers, as CellInput finds it. Missing ones are there.
    void SetHidden(std::vector<bool> cells, std::vector<bool> stacks);
    bool IsHidden(Thing thing) const;
    /// Not hidden, or selected
    bool IsShown(Thing thing) const;
    /// The hidden cells that are selected, also those in selected stacks
    std::vector<bool> GetShownAnyway() const;

    /**
     * Everything in the honeycomb, the one that gets touches first at the top. What's in a stack
     * comes right after it.
     */
    struct ListRow {
        Item item;
        std::size_t depth; ///< How many stacks it's in
        std::string label;
        bool hidden;
    };
    std::vector<ListRow> GetList() const;
    /// Selects only that. A stack that it isn't in is closed.
    void Select(Item item);
    /// Adds it to the selection, or takes it out, as a second finger does. Only those next to
    /// what's selected (in the same stack) can be added; with nothing selected, it's Select.
    void PickMore(Item item);
    /**
     * Moves a cell or a stack among those next to it in the list, and selects it.
     * @param position 0 = at the top
     */
    void MoveInList(Item item, std::size_t position);

    /// What's directly in the selected stack, the one on top first
    std::vector<std::string> GetOrder() const;
    void ChangeOrder(std::size_t from, std::size_t to);
    /**
     * Changes the name, the trigger and the opacity of the selected stack. If something else
     * already has that name, it gets a similar one.
     */
    void ChangeStack(const Stack& stack);

    /**
     * Adds a game thing that has no name yet and returns its name, or that of one that's the same.
     * Like images, it stays until the honeycomb is opened again, but only those that a trigger
     * uses are saved. Empty if there are too many.
     */
    std::string AddGameThing(GameThing thing);
    /// One that's never on the screen. Empty if there can't be more.
    std::string AddMemoryThing();
    /// Answers for the questions of WhatToAsk. False if it can't be that number.
    bool LearnNumber(const std::string& name, const std::string& text, const PieceFinder& find);
    /// Has to be done before LearnNumber if the game went on since it was chosen.
    void FindTextures(const GameScreens& screens);
    void LearnBar(const std::string& name, float part);
    /// Takes over what was found out while trying the honeycomb.
    void Remember(const std::vector<GameThing>& things);
    /// Of a game thing that's a pixel's color
    void SetPrecision(const std::string& name, int precision);

    /// Returns the name that triggers use for it. A cell gets one if it doesn't have any.
    std::string NameThing(Thing thing);
    /// The selected cell or stack, if it's the only thing that's selected
    std::optional<Thing> GetSelectedThing() const;
    Triggers GetTriggers() const;
    /// The square of the selected touch menu that its triggers are about
    void ChooseSquare(std::size_t square);
    std::size_t GetSquare() const;
    void ChangeTriggers(const Triggers& triggers);

    /**
     * Whether the selection touches a cell that lies on it, or below it. Stacks stay together, so
     * for a cell in a stack only the others in there count.
     */
    bool CanChangeLayer(bool up) const;
    /// Moves the selection over the next cell that it touches, or below it.
    void ChangeLayer(bool up);

    /// False if there are too many cells, or too many mirrors.
    bool HasRoomFor(CellType type, std::size_t count = 1) const;
    /**
     * Puts a new cell in the middle, on top of all others, and selects it. If a stack is open,
     * that's its middle and its top.
     */
    void Add(CellType type, bool invisible = false);
    /**
     * False if the file would get too big. The images that were deleted count until it's opened
     * again, because that can be undone.
     */
    bool HasRoomForImage(const std::string& image) const;
    /// Keeps a font for ChangeCell, the same way as images. Check HasRoomForImage first.
    void AddFont(const std::string& name, const std::string& font);
    /// @param image A file in Base64
    void AddImage(const std::string& image);
    /// Keeps an image for ChangeCell and returns its name.
    std::string StoreImage(const std::string& image);
    bool HasStats() const {
        return honeycomb.stats.has_value();
    }
    void AddStats();

    bool CanCopy() const;
    /// Puts copies next to the selection, on top of the others, and selects them.
    void Copy();
    bool CanDelete() const;
    /**
     * Whether something that isn't selected hooks on to the selection, or switches it.
     * @param only_stacks Not to the cells in selected stacks
     */
    bool IsNeeded(bool only_stacks = false) const;
    void Delete();

    /// Only if just one thing is selected
    bool HasSettings() const {
        return selection.size() == 1;
    }
    /**
     * Replaces the selected cell. Its place can only be changed by fingers, except for mirrors
     * that show something with another shape.
     */
    /// The name is only used if `cell.named` changed, or it's named and the name did.
    void ChangeCell(const Cell& cell);
    float GetOpacity() const;
    void SetOpacity(float opacity);

private:
    enum class Role { Nothing, Move, Resize, Hold };
    struct Finger {
        Point start;
        Role role;
        bool was_selected; ///< Before it touched that
    };
    struct Snapshot {
        Honeycomb honeycomb; ///< Without images and game things, because they never go away
        std::vector<Item> selection;
        std::optional<std::size_t> open;
        bool changed;
    };
    /// A cell, or a stack with what's in it, for changing their order
    struct Node {
        bool is_stack = false;
        bool selected = false;
        bool open = false;
        Cell cell;
        Stack stack; ///< Its place is where its cells are.
        std::vector<Node> children;
    };
    using Nodes = std::vector<Node>;
    struct Before {
        Rect rect;
        float text_size;
    };

    Place* PlaceOf(Item item);
    const Place* PlaceOf(Item item) const;
    bool IsSelected(Item item) const;
    bool KeepsShape(Item item) const;
    static Thing ThingOf(Item item); ///< Not for the menu button and the speed
    std::optional<std::size_t> OuterOf(Thing thing) const;
    /// Also in one that's in that stack
    bool IsIn(Thing thing, std::size_t stack) const;
    /// Also if it's in a stack that is
    bool IsSelectedWithStack(Thing thing) const;
    bool HasOnlyThings() const; ///< The selection
    /// Everything that can be moved: cells, the menu button, the speed and empty stacks
    std::vector<Item> GetMovables(bool only_selected) const;
    Rect GetPlace(const std::vector<Item>& movables) const;
    /// Around what's in a stack, or where it is if it's empty
    Rect GetContent(std::size_t stack) const;
    /// The one on top first
    std::vector<Item> FindItems(float x, float y, std::optional<std::size_t> inside) const;
    void Pick(Item item);
    /// The corners for the handle and the menu button: right and bottom, as 0 or 1
    std::pair<Point, Point> FindCorners() const;
    Point OutsideCorner(const Rect& bounds, Point corner) const;

    void Remember();
    void BeginDrag();
    void DragMove(float x, float y);
    void DragResize(float x, float y);
    float Snap(const std::vector<float>& edges, bool vertical);
    void MoveTo(Item item, const Rect& rect, bool new_align);
    void KeepOnPhone(Rect& rect) const;
    bool IsBlocked(const Rect& rect) const;
    /// Off the obstacle, below it or else above it, if it's on it.
    Point AvoidObstacle(Point point) const;
    Place PlaceAt(const Rect& rect) const;
    Nodes MakeNodes() const;
    void UseNodes(const Nodes& nodes);
    std::vector<Rect> GetRects(const Node& node) const;
    std::optional<std::size_t> FindNextLayer(const Nodes& nodes, bool up) const;
    void Insert(Node node);
    void CloseOtherStacks();
    /// Closes open stacks until that can be selected.
    void LeaveStacksFor(Thing thing);
    bool IsTaken(const std::string& name) const;
    bool IsTakenAnywhere(const std::string& name) const;
    std::string NewName(const std::string& name, bool can_be_same) const;
    /// Gives it the name someone typed, with a number if another one has it. Empty: none.
    void NameCell(std::size_t index, const std::string& wanted);
    void Rename(const std::string& from, const std::string& to);
    void RemoveReferences(const std::vector<std::string>& names);

    Honeycomb honeycomb;
    Sheet sheet;
    std::optional<Rect> obstacle;
    std::vector<Item> selection;
    std::size_t square = 0; ///< Of a touch menu, see GetSquare
    std::optional<std::size_t> open;
    std::vector<Snapshot> history;
    bool changed = false;
    bool nudging = false; ///< Many small steps are one to undo.

    std::map<std::uintptr_t, Finger> fingers;
    bool dragging = false;
    bool picked_more = false;   ///< Since the first finger came down
    std::vector<Item> moving;   ///< All that the drag moves
    std::vector<Before> before; ///< The same, when it began
    Rect bounds_before;
    Point corner_before{};
    std::vector<Line> guides;
    std::vector<bool> hidden_cells;
    std::vector<bool> hidden_stacks;
};

/// A new cell of that type, with everything set to something that works
Cell MakeCell(CellType type);

} // namespace Honeybee
