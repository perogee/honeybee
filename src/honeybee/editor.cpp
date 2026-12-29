// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <array>
#include <cmath>
#include <functional>
#include <iterator>
#include "honeybee/editor.h"

namespace Honeybee {
namespace {

// In points on the phone
constexpr float DragDistance = 6; ///< A finger that moves less only taps.
constexpr float FingerSize = 24;  ///< What's smaller than that is hard to hit.
constexpr float SnapDistance = 5;
constexpr float HandleDistance = 14; ///< From the selection's corner, to both sides
constexpr float HandleReach = 22;    ///< Where a finger still gets it
constexpr float ArrowsWidth = 32;
constexpr float ArrowsHeight = 64;
constexpr float ArrowsDistance = 6; ///< From the selection
constexpr float StackGap = 5;       ///< Between a stack's cells and its outline
constexpr float StackReach = 3;     ///< Where a finger still gets the outline, to both sides
constexpr float StackFarReach = 12; ///< The same if there's nothing else

// In units of the sheet
constexpr float SmallestSize = 20;
constexpr float CopyDistance = 8;
constexpr float StackWidth = 180; ///< Of an empty one
constexpr float StackHeight = 66;

constexpr std::size_t MaxHistory = 100;

Interaction Does(InteractionKind kind, Root root) {
    return {kind, {std::move(root)}};
}

float MiddleX(const Rect& rect) {
    return rect.x + rect.width / 2;
}

float MiddleY(const Rect& rect) {
    return rect.y + rect.height / 2;
}

/// Calls `visit` with all lists of roots, also those in macros.
template <typename Visit>
void ForEachRoots(std::vector<Root>& roots, const Visit& visit) {
    for (Root& root : roots) {
        for (Step& step : root.macro) {
            ForEachRoots(step.roots, visit);
        }
    }
    visit(roots);
}

bool Switches(const Root& root) {
    return root.kind == RootKind::TurnOn || root.kind == RootKind::TurnOff;
}

bool Overlap(const Rect& a, const Rect& b) {
    return a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height &&
           b.y < a.y + a.height;
}

Rect Around(const Rect& a, const Rect& b) {
    const float x = std::min(a.x, b.x);
    const float y = std::min(a.y, b.y);
    return {x, y, std::max(a.x + a.width, b.x + b.width) - x,
            std::max(a.y + a.height, b.y + b.height) - y};
}

/// Calls `visit` with all lists of nodes, the outer ones first.
template <typename Nodes, typename Visit>
void ForEachList(Nodes& nodes, const Visit& visit) {
    visit(nodes);
    for (auto& node : nodes) {
        if (node.is_stack) {
            ForEachList(node.children, visit);
        }
    }
}

template <typename Nodes>
std::size_t DepthOf(const Nodes& nodes) {
    std::size_t depth = 0;
    for (const auto& node : nodes) {
        depth = std::max(depth, node.is_stack ? 1 + DepthOf(node.children) : 0);
    }
    return depth;
}

/// Calls `visit` with all names of other cells and stacks that are in it.
template <typename Visit>
void ForEachName(Hook& hook, const Visit& visit) {
    for (Check& check : hook.checks) {
        visit(check.thing);
    }
}

template <typename Visit>
void ForEachName(Cell& cell, const Visit& visit) {
    ForEachName(cell.hook, visit);
    for (Hook& square : cell.squares) {
        ForEachName(square, visit);
    }
    for (Trigger& trigger : cell.triggers) {
        ForEachName(trigger.hook, visit);
    }
    for (Interaction& interaction : cell.interactions) {
        ForEachRoots(interaction.roots, [&](std::vector<Root>& roots) {
            for (Root& root : roots) {
                if (Switches(root)) {
                    visit(root.cell);
                }
            }
        });
    }
}

} // Anonymous namespace

Cell MakeCell(CellType type) {
    using Kind = InteractionKind;
    const auto button = [](Button which) { return Root{RootKind::Button, which, {}, {}, {}}; };
    const auto simple = [](RootKind kind) { return Root{kind, Button::A, {}, {}, {}}; };
    const Rect whole_screen{0, 0, 320, 240};
    Cell cell;
    cell.type = type;
    float width = 64;
    float height = 36;
    switch (type) {
    case CellType::Button:
        cell.interactions = {Does(Kind::Press, button(Button::A))};
        cell.text = "A";
        break;
    case CellType::DPad:
        cell.interactions = {Does(Kind::Press, simple(RootKind::DPad))};
        width = height = 108;
        break;
    case CellType::Stick:
        cell.interactions = {Does(Kind::Drag, simple(RootKind::CirclePad))};
        width = height = 120;
        break;
    case CellType::SmartJoystick:
        cell.interactions = {Does(Kind::Drag, simple(RootKind::CirclePad))};
        width = 200;
        height = 180;
        break;
    case CellType::TrackpadJoystick:
        cell.interactions = {Does(Kind::Drag, simple(RootKind::CStick))};
        width = 200;
        height = 180;
        break;
    case CellType::TouchRegion: {
        Root touch = simple(RootKind::Touch);
        touch.touch = whole_screen;
        cell.interactions = {Does(Kind::Drag, touch)};
        width = 160;
        height = 120;
        break;
    }
    case CellType::Mirror:
        cell.interactions = {Does(Kind::Drag, simple(RootKind::Shown))};
        cell.shows = whole_screen;
        width = 160;
        height = 120;
        break;
    case CellType::Gestures:
        cell.interactions = {Does(Kind::SwipeUp, button(Button::Up)),
                             Does(Kind::SwipeDown, button(Button::Down)),
                             Does(Kind::SwipeLeft, button(Button::Left)),
                             Does(Kind::SwipeRight, button(Button::Right))};
        width = 160;
        height = 120;
        break;
    case CellType::Image:
        width = height = 80;
        break;
    case CellType::Text:
        cell.text = "Text";
        width = 100;
        height = 30;
        break;
    case CellType::AssetMirror:
        cell.shows = {0, 0, 32, 32}; // Until something is chosen
        width = height = 80;
        break;
    case CellType::TouchMenu:
        SetGrid(cell, 4, 1);
        width = 240;
        height = 60;
        break;
    }
    cell.place.rect = {0, 0, width, height};
    return cell;
}

const std::vector<Root>* FindRoots(const Cell& cell, InteractionKind kind) {
    const auto it = std::ranges::find(cell.interactions, kind, &Interaction::kind);
    return it == cell.interactions.end() ? nullptr : &it->roots;
}

void SetRoots(Cell& cell, InteractionKind kind, std::vector<Root> roots) {
    const auto name_of = [](const std::vector<Root>& list) {
        const bool only_buttons = std::ranges::all_of(
            list, [](const Root& root) { return root.kind == RootKind::Button; });
        return only_buttons ? Describe(list) : std::string{};
    };
    const auto remove = [&cell](InteractionKind which) {
        std::erase_if(cell.interactions, [which](const Interaction& interaction) {
            return interaction.kind == which;
        });
    };

    // A button that only says what it presses should still be right.
    const std::vector<Root>* const old = FindRoots(cell, kind);
    const bool main = kind == InteractionKind::Press || kind == InteractionKind::Toggle;
    if (cell.type == CellType::Button && cell.image.empty() && main && old && !roots.empty() &&
        cell.text == name_of(*old)) {
        cell.text = name_of(roots);
    }

    remove(kind);
    if (!roots.empty()) {
        // A button or mirror either drags or presses. A trackpad and its kind do both.
        if (!KeepsDrag(cell.type)) {
            if (kind == InteractionKind::Drag) {
                cell.interactions.clear();
            } else {
                remove(InteractionKind::Drag);
            }
        }
        if (kind == InteractionKind::Press) {
            remove(InteractionKind::Toggle);
        } else if (kind == InteractionKind::Toggle) {
            remove(InteractionKind::Press);
            remove(InteractionKind::DoubleTap);
            remove(InteractionKind::TripleTap);
        } else if (kind == InteractionKind::DoubleTap || kind == InteractionKind::TripleTap) {
            remove(InteractionKind::Toggle);
        }
        // A touch region or trackpad has one tap modifier: tap and hold, or on-touch.
        if ((cell.type == CellType::TouchRegion || cell.type == CellType::TrackpadJoystick) &&
            kind != InteractionKind::Drag) {
            remove(InteractionKind::Press);
            remove(InteractionKind::DoubleTap);
            remove(InteractionKind::Toggle);
        }
        cell.interactions.push_back({kind, std::move(roots)});
        std::ranges::sort(cell.interactions, {}, &Interaction::kind);
    } else if (cell.interactions.empty() && cell.type != CellType::Button &&
               cell.type != CellType::Mirror) {
        cell.interactions = MakeCell(cell.type).interactions;
    }
    if (!FindRoots(cell, InteractionKind::Toggle)) {
        cell.triggers.clear();
    }
}

void SetPressed(Cell& cell, InteractionKind kind, std::vector<Root> pressed) {
    std::vector<Root> others;
    if (const std::vector<Root>* const old = FindRoots(cell, kind)) {
        std::ranges::copy_if(*old, std::back_inserter(others), Switches);
    }
    if (pressed.empty()) {
        pressed.emplace_back().kind = RootKind::Itself;
    }
    if (pressed.size() + others.size() > MaxRoots) {
        pressed.resize(MaxRoots - others.size());
    }
    std::ranges::move(others, std::back_inserter(pressed));
    SetRoots(cell, kind, std::move(pressed));
}

std::vector<Step>* FindMacro(Cell& cell, InteractionKind kind) {
    const auto interaction = std::ranges::find(cell.interactions, kind, &Interaction::kind);
    if (interaction == cell.interactions.end()) {
        return nullptr;
    }
    const auto root = std::ranges::find(interaction->roots, RootKind::Macro, &Root::kind);
    return root == interaction->roots.end() ? nullptr : &root->macro;
}

void MakeMacro(Cell& cell, InteractionKind kind) {
    Step step;
    step.seconds = 0.1f;
    if (const std::vector<Root>* const old = FindRoots(cell, kind)) {
        std::ranges::copy_if(*old, std::back_inserter(step.roots), [](const Root& root) {
            return root.kind == RootKind::Button || root.kind == RootKind::Touch;
        });
    }
    if (step.roots.empty()) {
        step.roots.emplace_back(); // A
    }
    Root macro;
    macro.kind = RootKind::Macro;
    macro.macro = {std::move(step)};
    SetPressed(cell, kind, {std::move(macro)});
}

void SetAsset(Cell& cell, const std::string& name, const Honeycomb& honeycomb) {
    const GameThing* const thing = FindGameThing(honeycomb, name);
    if (!thing || thing->parts.empty()) {
        return;
    }
    cell.asset = name;
    cell.shows = thing->parts.front().place;
    for (const GameThing::Part& part : thing->parts) {
        cell.shows = Around(cell.shows, part.place);
    }
    cell.shows.width = std::max(cell.shows.width, 1.0f);
    cell.shows.height = std::max(cell.shows.height, 1.0f);
}

std::vector<Key> FindKeys(const Honeycomb& honeycomb, const Sheet& sheet) {
    std::vector<Key> keys;
    for (const Cell& cell : honeycomb.cells) {
        const Rect rect = sheet.Fit(cell.place);
        if (cell.type == CellType::DPad) {
            const float width = rect.width / 3;
            const float height = rect.height / 3;
            const float size = cell.place.rect.width / 3 * 0.47f;
            keys.push_back({Button::Up, {rect.x + width, rect.y, width, height}, "▲", size, false});
            keys.push_back({Button::Down,
                            {rect.x + width, rect.y + 2 * height, width, height},
                            "▼",
                            size,
                            false});
            keys.push_back(
                {Button::Left, {rect.x, rect.y + height, width, height}, "◀", size, false});
            keys.push_back({Button::Right,
                            {rect.x + 2 * width, rect.y + height, width, height},
                            "▶",
                            size,
                            false});
        } else if (cell.type == CellType::Button && !cell.interactions.empty() &&
                   cell.interactions[0].roots[0].kind == RootKind::Button) {
            keys.push_back({cell.interactions[0].roots[0].button, rect, cell.text, cell.text_size,
                            cell.round});
        }
    }
    return keys;
}

std::string GetLabel(const Honeycomb& honeycomb, Thing thing) {
    if (thing.is_stack) {
        return honeycomb.stacks[thing.index].name;
    }
    const Cell& cell = honeycomb.cells[thing.index];
    if (cell.named && !cell.name.empty()) {
        return cell.name;
    }
    const std::string line = cell.text.substr(0, cell.text.find('\n'));
    return line.empty() ? NameOf(cell.type) : line;
}

std::vector<CheckKind> GetChecks(const Honeycomb& honeycomb, Thing owner, bool show, Thing thing) {
    std::vector<CheckKind> checks;
    if (!show || !DependsOn(honeycomb, thing, owner)) {
        checks = {CheckKind::IsThere, CheckKind::IsNotThere};
    }
    if (!thing.is_stack && FindRoots(honeycomb.cells[thing.index], InteractionKind::Toggle)) {
        checks.push_back(CheckKind::IsOn);
        checks.push_back(CheckKind::IsOff);
    } else if (thing.is_stack || !honeycomb.cells[thing.index].interactions.empty() ||
               honeycomb.cells[thing.index].type == CellType::TouchMenu) {
        checks.push_back(CheckKind::IsPressed);
    }
    return checks;
}

std::vector<CheckKind> GetChecksByName(const Honeycomb& honeycomb, Thing owner, bool show,
                                       const std::string& name) {
    if (const auto thing = FindThing(honeycomb, name)) {
        return GetChecks(honeycomb, owner, show, *thing);
    }
    const GameThing* const thing = FindGameThing(honeycomb, name);
    if (!thing) {
        return {};
    }
    if (thing->in_memory) {
        return {CheckKind::NumberIs, CheckKind::NumberIsAbove, CheckKind::NumberIsBelow};
    }
    if (thing->is_pixel) {
        return {CheckKind::IsThere, CheckKind::IsNotThere}; // Has its color, or not
    }
    std::vector checks{CheckKind::IsThere, CheckKind::IsNotThere, CheckKind::LooksTheSame,
                       CheckKind::LooksDifferent};
    if (CanBeNumber(*thing)) {
        checks.insert(checks.end(),
                      {CheckKind::NumberIs, CheckKind::NumberIsAbove, CheckKind::NumberIsBelow});
    }
    if (IsSinglePicture(*thing)) {
        checks.insert(checks.end(),
                      {CheckKind::AmountIs, CheckKind::AmountIsAbove, CheckKind::AmountIsBelow,
                       CheckKind::BarIsAbove, CheckKind::BarIsBelow});
    }
    return checks;
}

Question WhatToAsk(const Honeycomb& honeycomb, const Check& check) {
    const GameThing* const thing = FindGameThing(honeycomb, check.thing);
    if (thing && check.kind >= CheckKind::NumberIs && check.kind <= CheckKind::NumberIsBelow &&
        thing->digits.empty() && !thing->in_memory) {
        return Question::Number;
    }
    if (thing && check.kind >= CheckKind::BarIsAbove && thing->bar_level <= 0) {
        return Question::Bar;
    }
    return Question::Nothing;
}

int ChooseNumber(const Honeycomb& honeycomb, const Check& check) {
    const GameThing* const thing = FindGameThing(honeycomb, check.thing);
    if (!thing || !NeedsNumber(check.kind)) {
        return 0;
    }
    if (check.kind <= CheckKind::NumberIsBelow) {
        return GetShownNumber(*thing).value_or(0);
    }
    return check.kind <= CheckKind::AmountIsBelow ? 1 : 50;
}

CheckKind ChooseCheck(const Honeycomb& honeycomb, Thing owner, bool show, Thing thing) {
    const std::vector<CheckKind> checks = GetChecks(honeycomb, owner, show, thing);
    for (const CheckKind kind : {CheckKind::IsOn, show ? CheckKind::IsThere : CheckKind::IsPressed,
                                 CheckKind::IsPressed}) {
        if (std::ranges::find(checks, kind) != checks.end()) {
            return kind;
        }
    }
    return CheckKind::IsThere;
}

// Choosing something in the game --------------------------------------------------------------

BothScreens PlaceBothScreens(const Rect& area) {
    constexpr float margin = 6;
    const float width = area.width - 2 * margin;
    const float height = area.height - 2 * margin;
    const float side_by_side =
        std::min((width - margin) / (TopScreenWidth + BottomScreenWidth), height / ScreenHeight);
    const float stacked = std::min(width / TopScreenWidth, (height - margin) / (2 * ScreenHeight));
    const float scale = std::max(side_by_side, stacked);
    Rect top{0, 0, TopScreenWidth * scale, ScreenHeight * scale};
    Rect bottom{0, 0, BottomScreenWidth * scale, ScreenHeight * scale};
    if (side_by_side > stacked) {
        top.x = area.x + (area.width - top.width - margin - bottom.width) / 2;
        bottom.x = top.x + top.width + margin;
        top.y = bottom.y = area.y + (area.height - top.height) / 2;
    } else {
        top.x = area.x + (area.width - top.width) / 2;
        bottom.x = area.x + (area.width - bottom.width) / 2;
        top.y = area.y + (area.height - 2 * top.height - margin) / 2;
        bottom.y = top.y + top.height + margin;
    }
    return {top, bottom};
}

std::optional<ScreenPixel> FindPixel(const BothScreens& places, float x, float y) {
    for (const bool top : {true, false}) {
        const Rect& place = top ? places.top : places.bottom;
        const float width = top ? TopScreenWidth : BottomScreenWidth;
        if (place.Contains(x, y) && place.width > 0 && place.height > 0) {
            const float px = (x - place.x) / place.width * width;
            const float py = (y - place.y) / place.height * ScreenHeight;
            return ScreenPixel{top, static_cast<unsigned>(std::clamp(px, 0.0f, width - 1)),
                               static_cast<unsigned>(std::clamp(py, 0.0f, ScreenHeight - 1))};
        }
    }
    return std::nullopt;
}

Rect PlaceOf(const BothScreens& places, const ScreenPixel& pixel) {
    const Rect& place = pixel.top ? places.top : places.bottom;
    const float size = place.height / ScreenHeight;
    return {place.x + pixel.x * size, place.y + pixel.y * size, size, size};
}

ElementPicker::ElementPicker(const BothScreens& places_, GameScreens screens_)
    : places{places_}, screens{std::move(screens_)} {}

void ElementPicker::Choose(const GameThing& thing) {
    if (thing.is_pixel || thing.parts.empty()) {
        return; // Nothing that's drawn
    }
    const auto& elements = screens[thing.top ? 0 : 1].elements;
    const auto has_same_pieces = [&](const std::vector<std::size_t>& group) {
        return std::ranges::equal(
            group, thing.parts, {}, [&](std::size_t i) { return elements[i].piece; },
            &GameThing::Part::piece);
    };
    for (std::size_t i = 0; i < elements.size(); ++i) {
        const auto group = FindGroup(elements, i);
        if (has_same_pieces(group)) {
            choice = Choice{thing.top, group, group[std::min(thing.tapped, group.size() - 1)]};
            return;
        }
    }
}

Rect ElementPicker::PlaceOf(bool top, const std::vector<std::size_t>& elements) const {
    const Rect& screen = top ? places.top : places.bottom;
    const float scale = screen.height / ScreenHeight;
    float left = 1e9f;
    float upper = 1e9f;
    float right = -1e9f;
    float lower = -1e9f;
    for (const std::size_t i : elements) {
        const Element& element = screens[top ? 0 : 1].elements[i];
        left = std::min(left, element.x);
        upper = std::min(upper, element.y);
        right = std::max(right, element.x + element.width);
        lower = std::max(lower, element.y + element.height);
    }
    // Some hang over the edge.
    left = std::max(left, 0.0f);
    upper = std::max(upper, 0.0f);
    right = std::min(right, top ? TopScreenWidth : BottomScreenWidth);
    lower = std::min(lower, ScreenHeight);
    return {screen.x + left * scale, screen.y + upper * scale, (right - left) * scale,
            (lower - upper) * scale};
}

Rect ElementPicker::GetRect() const {
    return choice ? PlaceOf(choice->top, choice->elements) : Rect{};
}

/// The one that's meant most likely comes first.
std::vector<ElementPicker::Choice> ElementPicker::FindAt(float x, float y) const {
    struct Found {
        Choice choice;
        float rank;
    };
    std::vector<Found> found;
    for (const bool top : {true, false}) {
        const Rect& screen = top ? places.top : places.bottom;
        if (!screen.Contains(x, y)) {
            continue;
        }
        const float screen_size = screen.width * screen.height;
        const auto& elements = screens[top ? 0 : 1].elements;
        for (std::size_t i = elements.size(); i-- > 0;) { // Those on top first
            const Element& element = elements[i];
            const Rect rect = PlaceOf(top, {i});
            const float size = rect.width * rect.height;
            // Small ones are hard to hit.
            const float more = std::clamp((FingerSize - std::min(rect.width, rect.height)) / 2,
                                          0.0f, FingerSize / 4);
            if (rect.width <= 0 || rect.height <= 0 || size > 0.6f * screen_size ||
                !rect.Grown(more).Contains(x, y)) {
                continue;
            }
            // Small things go before what's around them, and corners of frames after what's inside.
            const float away = std::max(std::abs(x - rect.x - rect.width / 2) / rect.width,
                                        std::abs(y - rect.y - rect.height / 2) / rect.height);
            float rank = size * (0.5f + away);
            // What's behind something that's about as big can't be meant.
            const bool is_behind = std::any_of(
                elements.begin() + static_cast<std::ptrdiff_t>(i) + 1, elements.end(),
                [&](const Element& other) {
                    const float width = std::min(element.x + element.width, other.x + other.width) -
                                        std::max(element.x, other.x);
                    const float height =
                        std::min(element.y + element.height, other.y + other.height) -
                        std::max(element.y, other.y);
                    const float own = element.width * element.height;
                    return other.is_flat && width > 0 && height > 0 &&
                           width * height > 0.8f * own && other.width * other.height < 1.5f * own;
                });
            rank *= is_behind ? 4 : 1;
            if (!rect.Contains(x, y)) {
                rank += 2 * screen_size;
            }
            if (!elements[i].is_flat) {
                rank += 4 * screen_size; // Mostly rain, smoke and lights
            }
            Choice one{top, FindGroup(elements, i), i};
            const auto it = std::ranges::find_if(found, [&](const Found& other) {
                return other.choice.top == top && other.choice.elements == one.elements;
            });
            if (it == found.end()) {
                found.push_back({std::move(one), rank});
            } else if (rank < it->rank) {
                *it = {std::move(one), rank};
            }
        }
    }
    std::ranges::stable_sort(found, {}, &Found::rank);
    std::vector<Choice> choices;
    for (Found& one : found) {
        choices.push_back(std::move(one.choice));
    }
    return choices;
}

void ElementPicker::Down(float x, float y) {
    before = choice;
    down_x = x;
    down_y = y;
    moved = false;
    if (auto found = FindAt(x, y); !found.empty()) {
        choice = std::move(found.front());
    }
}

void ElementPicker::Move(float x, float y) {
    moved = moved || std::hypot(x - down_x, y - down_y) > DragDistance;
    if (!moved) {
        return;
    }
    if (auto found = FindAt(x, y); !found.empty()) {
        choice = std::move(found.front());
    }
}

void ElementPicker::Up() {
    if (moved || !before) {
        return;
    }
    const auto found = FindAt(down_x, down_y);
    const auto it = std::ranges::find_if(found, [this](const Choice& one) {
        return one.top == before->top && one.elements == before->elements;
    });
    if (it != found.end()) {
        choice = found[static_cast<std::size_t>(it - found.begin() + 1) % found.size()];
    }
    before.reset();
}

// ---------------------------------------------------------------------------------------------

void Editor::Open(const Honeycomb& new_honeycomb, const Sheet& new_sheet) {
    honeycomb = new_honeycomb;
    sheet = new_sheet;
    selection.clear();
    open.reset();
    history.clear();
    changed = false;
    nudging = false;
    LetGo();
    for (Stack& stack : honeycomb.stacks) {
        if (stack.name.empty()) {
            stack.name = NewName("Stack", true);
        }
        if (stack.begin == stack.end && !stack.place) {
            stack.place = Place{{(honeycomb.width - StackWidth) / 2,
                                 (honeycomb.height - StackHeight) / 2, StackWidth, StackHeight}};
        }
    }
}

void Editor::SetSheet(const Sheet& new_sheet) {
    LetGo();
    sheet = new_sheet;
}

void Editor::SwitchLayout(const Honeycomb& model, bool import) {
    LetGo();
    Remember();
    selection.clear();
    open.reset();
    Honeybee::SwitchLayout(honeycomb, model, import);
}

void Editor::Reset(const Honeycomb& model, bool only_shown) {
    LetGo();
    Remember();
    selection.clear();
    open.reset();
    Show(honeycomb, honeycomb.controller ? EmptyLayout(model) : LayoutOf(model));
    if (!only_shown) {
        honeycomb.layouts.clear();
        honeycomb.other_set.clear(); // The other way starts over too.
    }
}

void Editor::UseControllerLayouts(bool controller, const Honeycomb& model) {
    if (honeycomb.controller == controller) {
        return;
    }
    LetGo();
    selection.clear();
    open.reset();
    history.clear(); // Undo would bring back cells of the other way to play.
    nudging = false;
    Honeybee::UseControllerLayouts(honeycomb, controller, model);
    changed = true;
}

namespace {

/// The place of an item, as a const pointer for a const honeycomb.
template <typename HoneycombType>
auto PlaceIn(HoneycombType& honeycomb, Editor::Item item) -> decltype(&honeycomb.menu) {
    if (item == Editor::MenuItem) {
        return &honeycomb.menu;
    }
    if (item == Editor::StatsItem) {
        return honeycomb.stats ? &*honeycomb.stats : nullptr;
    }
    if (item >= Editor::FirstStackItem) {
        auto& stack = honeycomb.stacks[item - Editor::FirstStackItem];
        return stack.begin == stack.end && stack.place ? &*stack.place : nullptr;
    }
    return item < honeycomb.cells.size() ? &honeycomb.cells[item].place : nullptr;
}

} // namespace

Place* Editor::PlaceOf(Item item) {
    return PlaceIn(honeycomb, item);
}

const Place* Editor::PlaceOf(Item item) const {
    return PlaceIn(honeycomb, item);
}

Thing Editor::ThingOf(Item item) {
    const bool is_stack = item >= FirstStackItem;
    return {is_stack, is_stack ? item - FirstStackItem : item};
}

std::optional<std::size_t> Editor::OuterOf(Thing thing) const {
    return thing.is_stack ? honeycomb.stacks[thing.index].parent : StackOf(honeycomb, thing.index);
}

bool Editor::IsIn(Thing thing, std::size_t stack) const {
    auto outer = OuterOf(thing);
    while (outer && *outer != stack) {
        outer = honeycomb.stacks[*outer].parent;
    }
    return outer.has_value();
}

void Editor::SetHidden(std::vector<bool> cells, std::vector<bool> stacks) {
    hidden_cells = std::move(cells);
    hidden_stacks = std::move(stacks);
}

bool Editor::IsHidden(Thing thing) const {
    const std::vector<bool>& hidden = thing.is_stack ? hidden_stacks : hidden_cells;
    return thing.index < hidden.size() && hidden[thing.index];
}

bool Editor::IsShown(Thing thing) const {
    return !IsHidden(thing) || IsSelectedWithStack(thing);
}

std::vector<bool> Editor::GetShownAnyway() const {
    std::vector<bool> shown(honeycomb.cells.size());
    for (std::size_t i = 0; i < shown.size(); ++i) {
        shown[i] = IsHidden({false, i}) && IsSelectedWithStack({false, i});
    }
    return shown;
}

std::vector<Editor::ListRow> Editor::GetList() const {
    std::vector<ListRow> rows;
    const auto add = [&](std::optional<std::size_t> parent, std::size_t begin, std::size_t end,
                         std::size_t depth, const auto& self) -> void {
        std::vector<Item> items; // The one at the bottom first
        std::size_t cell = begin;
        for (std::size_t i = 0; i < honeycomb.stacks.size(); ++i) {
            const Stack& stack = honeycomb.stacks[i];
            if (stack.parent != parent) {
                continue;
            }
            for (; cell < stack.begin; ++cell) {
                items.push_back(cell);
            }
            items.push_back(StackItem(i));
            cell = stack.end;
        }
        for (; cell < end; ++cell) {
            items.push_back(cell);
        }
        for (auto item = items.rbegin(); item != items.rend(); ++item) {
            const Thing thing = ThingOf(*item);
            rows.push_back({*item, depth, GetLabel(honeycomb, thing), IsHidden(thing)});
            if (thing.is_stack) {
                const Stack& stack = honeycomb.stacks[thing.index];
                self(thing.index, stack.begin, stack.end, depth + 1, self);
            }
        }
    };
    add(std::nullopt, 0, honeycomb.cells.size(), 0, add);
    return rows;
}

void Editor::Select(Item item) {
    LetGo();
    nudging = false;
    if (item < StatsItem) {
        const Thing thing = ThingOf(item);
        const std::size_t count = thing.is_stack ? honeycomb.stacks.size() : honeycomb.cells.size();
        if (thing.index >= count) {
            return;
        }
        LeaveStacksFor(thing);
    }
    selection = {item};
}

void Editor::PickMore(Item item) {
    if (selection.empty() || item >= StatsItem) {
        Select(item);
        return;
    }
    const auto outer = [this](Item one) {
        return one < StatsItem ? OuterOf(ThingOf(one)) : std::nullopt;
    };
    if (outer(item) != outer(selection[0])) {
        return;
    }
    LetGo();
    nudging = false;
    Pick(item);
}

void Editor::LeaveStacksFor(Thing thing) {
    while (open && (!IsInOpenStack(thing) || (thing.is_stack && *open == thing.index))) {
        open = honeycomb.stacks[*open].parent;
    }
}

void Editor::MoveInList(Item item, std::size_t position) {
    if (item >= StatsItem) {
        return;
    }
    const Thing thing = ThingOf(item);
    if (thing.index >= (thing.is_stack ? honeycomb.stacks.size() : honeycomb.cells.size())) {
        return;
    }
    LetGo();
    const std::vector<Item> before = std::exchange(selection, {item});
    Nodes nodes = MakeNodes();
    bool found = false;
    bool moved = false;
    ForEachList(nodes, [&](Nodes& list) {
        for (std::size_t i = 0; i < list.size() && !found; ++i) {
            if (!list[i].selected) {
                continue;
            }
            found = true;
            // The list is the one at the bottom first.
            const std::size_t to = list.size() - 1 - std::min(position, list.size() - 1);
            if (to != i) {
                Node node = std::move(list[i]);
                list.erase(list.begin() + static_cast<std::ptrdiff_t>(i));
                list.insert(list.begin() + static_cast<std::ptrdiff_t>(to), std::move(node));
                moved = true;
            }
        }
    });
    if (moved) {
        selection = before;
        Remember();
        selection.clear();
        UseNodes(nodes); // It selects what moved.
    }
    if (!selection.empty()) {
        LeaveStacksFor(ThingOf(selection[0]));
    }
}

bool Editor::IsInOpenStack(Thing thing) const {
    return !open || IsIn(thing, *open);
}

bool Editor::IsSelectedWithStack(Thing thing) const {
    if (IsSelected(thing.is_stack ? StackItem(thing.index) : thing.index)) {
        return true;
    }
    const auto outer = OuterOf(thing);
    return outer && IsSelectedWithStack({true, *outer});
}

bool Editor::HasOnlyThings() const {
    return !selection.empty() &&
           std::ranges::all_of(selection, [](Item item) { return item < StatsItem; });
}

Rect Editor::GetContent(std::size_t index) const {
    const Stack& stack = honeycomb.stacks[index];
    std::optional<Rect> content;
    const auto add = [&content](const Rect& rect) {
        content = content ? Around(*content, rect) : rect;
    };
    for (std::size_t i = stack.begin; i < stack.end; ++i) {
        add(GetRect(i));
    }
    for (std::size_t i = index + 1; i < honeycomb.stacks.size(); ++i) {
        if (honeycomb.stacks[i].parent == index) {
            add(GetContent(i).Grown(StackGap + StackLine));
        }
    }
    return content.value_or(stack.place ? sheet.Fit(*stack.place) : Rect{});
}

Rect Editor::GetRect(Item item) const {
    if (item >= FirstStackItem && item < StatsItem) {
        const Rect rect = GetContent(item - FirstStackItem).Grown(StackGap + StackLine);
        const Rect area = sheet.GetArea();
        const float x = std::clamp(rect.x, area.x, area.x + area.width);
        const float y = std::clamp(rect.y, area.y, area.y + area.height);
        return {x, y, std::clamp(rect.x + rect.width, x, area.x + area.width) - x,
                std::clamp(rect.y + rect.height, y, area.y + area.height) - y};
    }
    const Place* const place = PlaceOf(item);
    return place ? sheet.Fit(*place) : Rect{};
}

/// Around all of them, without the outlines of empty stacks
Rect Editor::GetPlace(const std::vector<Item>& movables) const {
    Rect place = sheet.Fit(*PlaceOf(movables[0]));
    for (const Item item : movables) {
        place = Around(place, sheet.Fit(*PlaceOf(item)));
    }
    return place;
}

std::optional<Rect> Editor::GetBounds() const {
    if (selection.empty()) {
        return std::nullopt;
    }
    Rect bounds = GetRect(selection[0]);
    for (const Item item : selection) {
        bounds = Around(bounds, GetRect(item));
    }
    return bounds;
}

bool Editor::IsSelected(Item item) const {
    return std::ranges::find(selection, item) != selection.end();
}

void Editor::Deselect() {
    selection.clear();
    LetGo();
}

bool Editor::KeepsShape(Item item) const {
    if (item >= honeycomb.cells.size()) {
        return false;
    }
    const Cell& cell = honeycomb.cells[item];
    return cell.round || cell.type == CellType::Stick || cell.type == CellType::DPad ||
           IsMirror(cell.type) || cell.type == CellType::Image;
}

std::vector<Editor::Item> Editor::GetMovables(bool only_selected) const {
    std::vector<Item> items;
    for (std::size_t i = 0; i < honeycomb.cells.size(); ++i) {
        if (!only_selected || IsSelectedWithStack({false, i})) {
            items.push_back(i);
        }
    }
    for (std::size_t i = 0; i < honeycomb.stacks.size(); ++i) {
        const bool has_stacks = std::ranges::find(honeycomb.stacks, std::optional{i},
                                                  &Stack::parent) != honeycomb.stacks.end();
        if (!has_stacks && PlaceOf(StackItem(i)) &&
            (!only_selected || IsSelectedWithStack({true, i}))) {
            items.push_back(StackItem(i));
        }
    }
    for (const Item item : {StatsItem, MenuItem}) {
        if (PlaceOf(item) && (!only_selected || IsSelected(item))) {
            items.push_back(item);
        }
    }
    return items;
}

/// @param inside Only what's in this stack
std::vector<Editor::Item> Editor::FindItems(float x, float y,
                                            std::optional<std::size_t> inside) const {
    std::vector<Item> items;
    const auto is_on_outline = [&](std::size_t stack, float reach) {
        const Rect outline = GetRect(StackItem(stack));
        return (!inside || IsIn({true, stack}, *inside)) && IsShown({true, stack}) &&
               outline.Grown(reach).Contains(x, y) &&
               !outline.Grown(-StackLine - reach).Contains(x, y);
    };
    if (!inside) {
        for (const Item item : {MenuItem, StatsItem}) {
            if (GetRect(item).Contains(x, y)) {
                items.push_back(item);
            }
        }
    }
    const std::size_t begin = inside ? honeycomb.stacks[*inside].begin : 0;
    const std::size_t end = inside ? honeycomb.stacks[*inside].end : honeycomb.cells.size();
    for (std::size_t i = end + 1; i-- > begin;) {
        // The outline of a stack is right below its cells.
        for (std::size_t stack = honeycomb.stacks.size(); stack-- > 0;) {
            if (honeycomb.stacks[stack].begin == i && is_on_outline(stack, StackReach)) {
                items.push_back(StackItem(stack));
            }
        }
        if (i > begin && IsShown({false, i - 1}) && GetRect(i - 1).Contains(x, y)) {
            // An outline doesn't keep a finger from something small below it.
            const auto size = [this](Item item) {
                const Rect rect = GetRect(item);
                return rect.width * rect.height;
            };
            auto place = items.end();
            while (place != items.begin() && *std::prev(place) >= FirstStackItem &&
                   *std::prev(place) < StatsItem && size(*std::prev(place)) > size(i - 1)) {
                --place;
            }
            items.insert(place, i - 1);
        }
    }
    for (std::size_t stack = honeycomb.stacks.size(); items.empty() && stack-- > 0;) {
        if (is_on_outline(stack, StackFarReach)) {
            items.push_back(StackItem(stack));
        }
    }
    return items;
}

std::optional<Thing> Editor::FindThingAt(float x, float y) const {
    for (const Item item : FindItems(x, y, std::nullopt)) {
        if (item < StatsItem) {
            return ThingOf(item);
        }
    }
    return std::nullopt;
}

// The handle and the menu's button ------------------------------------------------------------

Editor::Point Editor::OutsideCorner(const Rect& bounds, Point corner) const {
    return {bounds.x + corner.x * bounds.width + (corner.x * 2 - 1) * HandleDistance,
            bounds.y + corner.y * bounds.height + (corner.y * 2 - 1) * HandleDistance};
}

std::pair<Editor::Point, Editor::Point> Editor::FindCorners() const {
    const Rect bounds = GetBounds().value_or(Rect{});
    const Rect room = sheet.GetArea().Grown(-HandleDistance / 2);
    const auto fits = [&](Point corner) {
        const Point place = OutsideCorner(bounds, corner);
        return room.Contains(place.x, place.y) &&
               !IsBlocked({place.x - HandleDistance / 2, place.y - HandleDistance / 2,
                           HandleDistance, HandleDistance});
    };
    const auto find = [&](std::array<Point, 4> corners, std::optional<Point> taken) {
        for (const Point corner : corners) {
            if (fits(corner) && !(taken && taken->x == corner.x && taken->y == corner.y)) {
                return corner;
            }
        }
        // It's as big as the phone, or almost. These two are never the same.
        return corners[0];
    };
    const Point menu = find({{{1, 0}, {0, 0}, {1, 1}, {0, 1}}}, {});
    const Point handle = find({{{1, 1}, {0, 1}, {1, 0}, {0, 0}}}, menu);
    return {handle, menu};
}

std::optional<Editor::Point> Editor::GetHandle() const {
    const auto bounds = GetBounds();
    if (!bounds) {
        return std::nullopt;
    }
    const Rect area = sheet.GetArea().Grown(-HandleDistance);
    const Point place = OutsideCorner(*bounds, FindCorners().first);
    return AvoidObstacle({std::clamp(place.x, area.x, area.x + area.width),
                          std::clamp(place.y, area.y, area.y + area.height)});
}

std::optional<Editor::Point> Editor::GetMenuButton() const {
    const auto bounds = GetBounds();
    if (!bounds) {
        return std::nullopt;
    }
    const Rect area = sheet.GetArea().Grown(-HandleDistance);
    const Point place = OutsideCorner(*bounds, FindCorners().second);
    return AvoidObstacle({std::clamp(place.x, area.x, area.x + area.width),
                          std::clamp(place.y, area.y, area.y + area.height)});
}

std::optional<Rect> Editor::GetArrows() const {
    if (std::ranges::none_of(selection, [](Item item) { return item < StatsItem; })) {
        return std::nullopt;
    }
    const Rect bounds = *GetBounds();
    const Point handle = *GetHandle();
    const Point menu = *GetMenuButton();
    const auto at = [](float x, float y) {
        return Rect{x - ArrowsWidth / 2, y - ArrowsHeight / 2, ArrowsWidth, ArrowsHeight};
    };
    const auto is_free = [&](const Rect& rect) {
        const auto distance = [&rect](Point point) {
            return std::hypot(point.x - std::clamp(point.x, rect.x, rect.x + rect.width),
                              point.y - std::clamp(point.y, rect.y, rect.y + rect.height));
        };
        return distance(handle) >= 17 && distance(menu) >= 17 && !IsBlocked(rect);
    };

    const float beside = ArrowsDistance + ArrowsWidth / 2;
    const float above = ArrowsDistance + ArrowsHeight / 2;
    const float left = bounds.x - beside;
    const float right = bounds.x + bounds.width + beside;
    const float top = bounds.y - above;
    const float bottom = bounds.y + bounds.height + above;
    const float further = HandleDistance + beside + 17;
    const std::array<Rect, 8> places{
        at(left, MiddleY(bounds)),
        at(right, MiddleY(bounds)),
        at(MiddleX(bounds), top),
        at(MiddleX(bounds), bottom),
        at(bounds.x - further, MiddleY(bounds)),
        at(bounds.x + bounds.width + further, MiddleY(bounds)),
        at(bounds.x + ArrowsWidth, MiddleY(bounds)), // On it, if it's as big as the phone
        at(bounds.x + bounds.width - ArrowsWidth, MiddleY(bounds)),
    };
    const std::size_t outside = places.size() - 2;
    for (std::size_t i = 0; i < places.size(); ++i) {
        Rect place = places[i];
        KeepOnPhone(place);
        // It can be a bit higher or lower than that, but not on the selection.
        const bool covers = place.x < bounds.x + bounds.width && bounds.x < place.x + place.width &&
                            place.y < bounds.y + bounds.height && bounds.y < place.y + place.height;
        if (place.x == places[i].x && is_free(place) && !(covers && i < outside)) {
            return place;
        }
    }
    Rect place = places[0];
    KeepOnPhone(place);
    return place;
}

// Undo ----------------------------------------------------------------------------------------

void Editor::Remember() {
    Snapshot snapshot{honeycomb, selection, open, changed};
    snapshot.honeycomb.images.clear();
    snapshot.honeycomb.fonts.clear();
    snapshot.honeycomb.game_things.clear();
    history.push_back(std::move(snapshot));
    if (history.size() > MaxHistory) {
        history.erase(history.begin());
    }
    changed = true;
    nudging = false;
}

void Editor::Undo() {
    if (history.empty()) {
        return;
    }
    LetGo();
    Snapshot& snapshot = history.back();
    snapshot.honeycomb.images = std::move(honeycomb.images);
    snapshot.honeycomb.fonts = std::move(honeycomb.fonts);
    snapshot.honeycomb.game_things = std::move(honeycomb.game_things);
    snapshot.honeycomb.name = honeycomb.name;
    snapshot.honeycomb.game = honeycomb.game;
    honeycomb = std::move(snapshot.honeycomb);
    selection = std::move(snapshot.selection);
    open = snapshot.open;
    // If it was saved in between, going back is a change as well.
    changed = changed ? snapshot.changed : true;
    history.pop_back();
    nudging = false;
}

// Fingers -------------------------------------------------------------------------------------

void Editor::LetGo() {
    fingers.clear();
    dragging = false;
    picked_more = false;
    guides.clear();
}

/// Selects it as well, or not anymore.
void Editor::Pick(Item item) {
    if (IsSelected(item)) {
        std::erase(selection, item);
        return;
    }
    selection.push_back(item);
    // What's in a selected stack already belongs to the selection.
    std::erase_if(selection, [this](Item one) {
        const auto outer = one < StatsItem ? OuterOf(ThingOf(one)) : std::nullopt;
        return outer && IsSelectedWithStack({true, *outer});
    });
}

void Editor::Down(std::uintptr_t id, float x, float y) {
    fingers.erase(id);
    nudging = false;
    if (!fingers.empty()) {
        fingers.emplace(id, Finger{{x, y}, Role::Hold, false});
        if (dragging) {
            return;
        }
        for (auto& [other_id, other] : fingers) {
            other.role = Role::Hold;
        }
        picked_more = true;
        if (const auto items = FindItems(x, y, open); !items.empty()) {
            Pick(items[0]);
        }
        return;
    }

    picked_more = false;
    Finger finger{{x, y}, Role::Nothing, false};
    if (const auto handle = GetHandle();
        handle && std::hypot(x - handle->x, y - handle->y) <= HandleReach) {
        finger.role = Role::Resize;
    } else {
        // A selected stack can be dragged at any place in it.
        const auto items = FindItems(x, y, open);
        finger.was_selected =
            std::ranges::any_of(items, [this](Item item) { return IsSelected(item); }) ||
            std::ranges::any_of(selection, [&](Item item) {
                return item < StatsItem && GetRect(item).Contains(x, y);
            });
        if (finger.was_selected) {
            finger.role = Role::Move;
        } else if (!items.empty()) {
            finger.role = Role::Move;
            selection = {items[0]};
        }
    }
    fingers.emplace(id, finger);
}

void Editor::Move(std::uintptr_t id, float x, float y) {
    const auto it = fingers.find(id);
    if (it == fingers.end() || (it->second.role != Role::Move && it->second.role != Role::Resize) ||
        selection.empty()) {
        return;
    }
    const float moved_x = x - it->second.start.x;
    const float moved_y = y - it->second.start.y;
    if (!dragging) {
        if (std::hypot(moved_x, moved_y) < DragDistance) {
            return;
        }
        BeginDrag();
    }
    if (it->second.role == Role::Move) {
        DragMove(moved_x, moved_y);
    } else {
        DragResize(moved_x, moved_y);
    }
}

void Editor::Up(std::uintptr_t id) {
    const auto it = fingers.find(id);
    if (it == fingers.end()) {
        return;
    }
    const Finger finger = it->second;
    fingers.erase(it);
    if (dragging) {
        if (finger.role == Role::Move || finger.role == Role::Resize) {
            dragging = false;
            guides.clear();
        }
        return;
    }
    if (picked_more || finger.role == Role::Hold) {
        return;
    }
    if (finger.role == Role::Nothing) {
        selection.clear();
    } else if (finger.role == Role::Move && finger.was_selected) {
        // Tapping again selects what's below.
        const auto items = FindItems(finger.start.x, finger.start.y, open);
        const auto current =
            std::ranges::find_if(items, [this](Item item) { return IsSelected(item); });
        if (current == items.end()) {
            // It was only in a stack that's selected.
            selection = items.empty() ? items : std::vector{items[0]};
            return;
        }
        const bool next = selection.size() == 1;
        const auto chosen = next ? std::next(current) : current;
        selection = {chosen == items.end() ? items[0] : *chosen};
    }
}

void Editor::BeginDrag() {
    Remember();
    dragging = true;
    moving = GetMovables(true);
    before.clear();
    for (const Item item : moving) {
        before.push_back({sheet.Fit(*PlaceOf(item)),
                          item < honeycomb.cells.size() ? honeycomb.cells[item].text_size : 0.0f});
    }
    bounds_before = GetPlace(moving);
    corner_before = FindCorners().first;
}

/**
 * Returns how far to go so that one of the edges lines up with something, and draws that.
 * `vertical`: the edges are heights.
 */
float Editor::Snap(const std::vector<float>& edges, bool vertical) {
    std::vector<Rect> others{sheet.GetArea()};
    for (const Item item : GetMovables(false)) {
        if (std::ranges::find(moving, item) == moving.end()) {
            others.push_back(sheet.Fit(*PlaceOf(item)));
        }
    }
    std::optional<float> best;
    float line = 0;
    for (const Rect& other : others) {
        const float begin = vertical ? other.y : other.x;
        const float size = vertical ? other.height : other.width;
        for (const float place : {begin, begin + size / 2, begin + size}) {
            for (const float edge : edges) {
                const float distance = place - edge;
                if (std::abs(distance) <= SnapDistance &&
                    (!best || std::abs(distance) < std::abs(*best))) {
                    best = distance;
                    line = place;
                }
            }
        }
    }
    if (best) {
        const Rect area = sheet.GetArea();
        guides.push_back(vertical ? Line{{area.x, line}, {area.x + area.width, line}}
                                  : Line{{line, area.y}, {line, area.y + area.height}});
    }
    return best.value_or(0);
}

bool Editor::IsBlocked(const Rect& rect) const {
    if (!obstacle) {
        return false;
    }
    const Rect& o = *obstacle;
    return rect.x < o.x + o.width && o.x < rect.x + rect.width && rect.y < o.y + o.height &&
           o.y < rect.y + rect.height;
}

Editor::Point Editor::AvoidObstacle(Point point) const {
    const float half = HandleDistance / 2;
    if (!IsBlocked({point.x - half, point.y - half, 2 * half, 2 * half})) {
        return point;
    }
    const Rect area = sheet.GetArea().Grown(-HandleDistance);
    const float below = obstacle->y + obstacle->height + half;
    const float above = obstacle->y - half;
    if (below <= area.y + area.height) {
        point.y = below;
    } else if (above >= area.y) {
        point.y = above;
    }
    return point;
}

void Editor::KeepOnPhone(Rect& rect) const {
    const Rect area = sheet.GetArea();
    rect.x = std::max(std::min(rect.x, area.x + area.width - rect.width), area.x);
    rect.y = std::max(std::min(rect.y, area.y + area.height - rect.height), area.y);
}

/// It keeps its distance to the closest edge of the phone.
Place Editor::PlaceAt(const Rect& rect) const {
    const Rect area = sheet.GetArea();
    const auto closest = [](float middle, float begin, float size) {
        const float part = (middle - begin) / size;
        return part < 1.0f / 3 ? Align::Start : part > 2.0f / 3 ? Align::End : Align::Middle;
    };
    Place place;
    place.horizontal = closest(MiddleX(rect), area.x, area.width);
    place.vertical = closest(MiddleY(rect), area.y, area.height);
    place.rect = sheet.ToSheet(rect, place.horizontal, place.vertical);
    return place;
}

/// @param new_align Keep the distance to the closest edge of the phone from now on
void Editor::MoveTo(Item item, const Rect& rect, bool new_align) {
    Place& place = *PlaceOf(item);
    if (new_align) {
        const float opacity = place.opacity;
        place = PlaceAt(rect);
        place.opacity = opacity;
    } else {
        place.rect = sheet.ToSheet(rect, place.horizontal, place.vertical);
    }
}

void Editor::DragMove(float x, float y) {
    guides.clear();
    Rect bounds = bounds_before;
    bounds.x += x;
    bounds.y += y;
    KeepOnPhone(bounds);
    bounds.x += Snap({bounds.x, MiddleX(bounds), bounds.x + bounds.width}, false);
    bounds.y += Snap({bounds.y, MiddleY(bounds), bounds.y + bounds.height}, true);
    KeepOnPhone(bounds);
    for (std::size_t i = 0; i < moving.size(); ++i) {
        Rect rect = before[i].rect;
        rect.x += bounds.x - bounds_before.x;
        rect.y += bounds.y - bounds_before.y;
        MoveTo(moving[i], rect, true);
    }
}

void Editor::DragResize(float x, float y) {
    guides.clear();
    const Rect area = sheet.GetArea();
    const Rect& old = bounds_before;
    // The corner on the other side stays where it is.
    const Point anchor{old.x + (1 - corner_before.x) * old.width,
                       old.y + (1 - corner_before.y) * old.height};
    const bool to_right = corner_before.x > 0;
    const bool to_bottom = corner_before.y > 0;
    const float room_x = to_right ? area.x + area.width - anchor.x : anchor.x - area.x;
    const float room_y = to_bottom ? area.y + area.height - anchor.y : anchor.y - area.y;
    const float grow_x = to_right ? x : -x;
    const float grow_y = to_bottom ? y : -y;

    float factor_x = 1;
    float factor_y = 1;
    if (moving.size() > 1 || KeepsShape(moving[0])) {
        // As far as the finger went along the diagonal
        float factor = 1 + (grow_x * old.width + grow_y * old.height) /
                               (old.width * old.width + old.height * old.height);
        float smallest = 0;
        for (const Before& item : before) {
            const float size = std::min(item.rect.width, item.rect.height);
            smallest = std::max(smallest, std::min(SmallestSize * sheet.Scale() / size, 1.0f));
        }
        factor = std::max(factor, smallest);
        factor = std::min({factor, room_x / old.width, room_y / old.height});
        factor_x = factor_y = factor;
    } else {
        const auto find = [&](float old_size, float grow, float room, float from, bool forward,
                              bool vertical) {
            const float smallest = std::min(SmallestSize * sheet.Scale(), old_size);
            float size = old_size + grow;
            const float edge = forward ? from + size : from - size;
            const float snapped = Snap({edge}, vertical);
            size += forward ? snapped : -snapped;
            return std::min(std::max(size, smallest), room) / old_size;
        };
        factor_x = find(old.width, grow_x, room_x, anchor.x, to_right, false);
        factor_y = find(old.height, grow_y, room_y, anchor.y, to_bottom, true);
    }

    for (std::size_t i = 0; i < moving.size(); ++i) {
        const Rect& rect = before[i].rect;
        MoveTo(moving[i],
               {anchor.x + (rect.x - anchor.x) * factor_x,
                anchor.y + (rect.y - anchor.y) * factor_y, rect.width * factor_x,
                rect.height * factor_y},
               false);
        if (moving[i] < honeycomb.cells.size()) {
            honeycomb.cells[moving[i]].text_size =
                std::clamp(before[i].text_size * std::min(factor_x, factor_y), 4.0f, 300.0f);
        }
    }
}

void Editor::Nudge(int x, int y) {
    if (selection.empty() || dragging) {
        return;
    }
    if (!nudging) {
        Remember();
        nudging = true;
    }
    const std::vector<Item> items = GetMovables(true);
    const Rect bounds = GetPlace(items);
    Rect moved = bounds;
    moved.x += static_cast<float>(x) * sheet.Scale();
    moved.y += static_cast<float>(y) * sheet.Scale();
    KeepOnPhone(moved);
    for (const Item item : items) {
        Rect rect = sheet.Fit(*PlaceOf(item));
        rect.x += moved.x - bounds.x;
        rect.y += moved.y - bounds.y;
        MoveTo(item, rect, true);
    }
}

// Order ---------------------------------------------------------------------------------------

Editor::Nodes Editor::MakeNodes() const {
    const auto make = [this](std::optional<std::size_t> parent, std::size_t cell, std::size_t end,
                             const auto& self) -> Nodes {
        Nodes nodes;
        const auto add_cells = [&](std::size_t until) {
            for (; cell < until; ++cell) {
                Node& node = nodes.emplace_back();
                node.selected = IsSelected(cell);
                node.cell = honeycomb.cells[cell];
            }
        };
        for (std::size_t i = 0; i < honeycomb.stacks.size(); ++i) {
            const Stack& stack = honeycomb.stacks[i];
            if (stack.parent != parent) {
                continue;
            }
            add_cells(stack.begin);
            Node& node = nodes.emplace_back();
            node.is_stack = true;
            node.selected = IsSelected(StackItem(i));
            node.open = open == i;
            node.stack = stack;
            node.stack.place = PlaceAt(GetContent(i));
            node.children = self(i, stack.begin, stack.end, self);
            cell = stack.end;
        }
        add_cells(end);
        return nodes;
    };
    return make(std::nullopt, 0, honeycomb.cells.size(), make);
}

void Editor::UseNodes(const Nodes& nodes) {
    std::erase_if(selection, [](Item item) { return item < StatsItem; });
    open.reset();
    honeycomb.cells.clear();
    honeycomb.stacks.clear();
    const auto use = [this](const Nodes& list, std::optional<std::size_t> parent,
                            const auto& self) -> void {
        for (const Node& node : list) {
            if (!node.is_stack) {
                if (node.selected) {
                    selection.push_back(honeycomb.cells.size());
                }
                honeycomb.cells.push_back(node.cell);
                continue;
            }
            const std::size_t index = honeycomb.stacks.size();
            if (node.selected) {
                selection.push_back(StackItem(index));
            }
            if (node.open) {
                open = index;
            }
            Stack& stack = honeycomb.stacks.emplace_back(node.stack);
            stack.parent = parent;
            stack.begin = honeycomb.cells.size();
            self(node.children, index, self);
            honeycomb.stacks[index].end = honeycomb.cells.size();
        }
    };
    use(nodes, std::nullopt, use);
}

/// Where its cells and the empty stacks in it are, except for those that are selected themselves
std::vector<Rect> Editor::GetRects(const Node& node) const {
    if (!node.is_stack) {
        return {sheet.Fit(node.cell.place)};
    }
    if (node.children.empty()) {
        return {sheet.Fit(*node.stack.place)};
    }
    std::vector<Rect> rects;
    for (const Node& child : node.children) {
        if (!child.selected) {
            std::ranges::copy(GetRects(child), std::back_inserter(rects));
        }
    }
    return rects;
}

/// The closest one over or below the selected ones that touches them
std::optional<std::size_t> Editor::FindNextLayer(const Nodes& nodes, bool up) const {
    std::vector<Rect> passed; // Of the selection
    if (std::ranges::none_of(nodes, &Node::selected)) {
        return std::nullopt;
    }
    for (std::size_t i = 0; i < nodes.size(); ++i) {
        const std::size_t index = up ? i : nodes.size() - 1 - i;
        const std::vector<Rect> rects = GetRects(nodes[index]);
        if (nodes[index].selected) {
            std::ranges::copy(rects, std::back_inserter(passed));
            continue;
        }
        for (const Rect& rect : rects) {
            if (std::ranges::any_of(passed,
                                    [&](const Rect& other) { return Overlap(rect, other); })) {
                return index;
            }
        }
    }
    return std::nullopt;
}

bool Editor::CanChangeLayer(bool up) const {
    bool can = false;
    const Nodes nodes = MakeNodes();
    ForEachList(nodes,
                [&](const Nodes& list) { can = can || FindNextLayer(list, up).has_value(); });
    return can;
}

void Editor::ChangeLayer(bool up) {
    if (dragging || !CanChangeLayer(up)) {
        return;
    }
    LetGo();
    Remember();
    Nodes nodes = MakeNodes();
    ForEachList(nodes, [&](Nodes& list) {
        const auto next = FindNextLayer(list, up);
        if (!next) {
            return;
        }
        // All of the selection that's on the other side goes along, in the same order.
        const auto at = list.begin() + static_cast<std::ptrdiff_t>(*next);
        if (up) {
            std::stable_partition(list.begin(), at + 1,
                                  [](const Node& node) { return !node.selected; });
        } else {
            std::stable_partition(at, list.end(), [](const Node& node) { return node.selected; });
        }
    });
    UseNodes(nodes);
}

// Stacks --------------------------------------------------------------------------------------

std::optional<Thing> Editor::GetSelectedThing() const {
    return selection.size() == 1 && HasOnlyThings() ? std::optional{ThingOf(selection[0])}
                                                    : std::nullopt;
}

std::optional<std::size_t> Editor::GetSelectedStack() const {
    const auto thing = GetSelectedThing();
    return thing && thing->is_stack ? std::optional{thing->index} : std::nullopt;
}

void Editor::OpenStack() {
    if (const auto stack = GetSelectedStack()) {
        Deselect();
        open = stack;
        nudging = false;
    }
}

/// Goes back to the one that it's in.
void Editor::CloseStack() {
    if (open) {
        LetGo();
        selection = {StackItem(*open)};
        open = honeycomb.stacks[*open].parent;
        nudging = false;
    }
}

/// The selection can only be where one can get to it.
void Editor::CloseOtherStacks() {
    while (open && !std::ranges::all_of(
                       selection, [this](Item item) { return IsInOpenStack(ThingOf(item)); })) {
        open = honeycomb.stacks[*open].parent;
    }
}

/// Puts it on top of the others, in the open stack if there's one, and selects it.
void Editor::Insert(Node node) {
    Place& place = node.is_stack ? *node.stack.place : node.cell.place;
    Rect& size = place.rect;
    size.x = (honeycomb.width - size.width) / 2;
    size.y = (honeycomb.height - size.height) / 2;
    if (open) {
        const Rect around = GetContent(*open);
        Rect rect = sheet.Fit(place);
        rect.x = MiddleX(around) - rect.width / 2;
        rect.y = MiddleY(around) - rect.height / 2;
        KeepOnPhone(rect);
        const float opacity = place.opacity;
        place = PlaceAt(rect);
        place.opacity = opacity;
    }
    selection.clear();
    node.selected = true;
    Nodes nodes = MakeNodes();
    Nodes* list = &nodes;
    ForEachList(nodes, [&](Nodes& other) {
        const auto it = std::ranges::find(other, true, &Node::open);
        list = it == other.end() ? list : &it->children;
    });
    list->push_back(std::move(node));
    UseNodes(nodes);
}

bool Editor::CanAddStack() const {
    std::size_t depth = 1;
    for (auto outer = open; outer; outer = honeycomb.stacks[*outer].parent) {
        ++depth;
    }
    return honeycomb.stacks.size() < MaxStacks && depth <= MaxDepth;
}

void Editor::AddStack() {
    if (!CanAddStack()) {
        return;
    }
    LetGo();
    Remember();
    Node node;
    node.is_stack = true;
    node.stack.name = NewName("Stack", true);
    node.stack.place = Place{{0, 0, StackWidth, StackHeight}};
    Insert(std::move(node));
}

bool Editor::CanStack() const {
    return HasOnlyThings() && honeycomb.stacks.size() < MaxStacks &&
           DepthOf(MakeNodes()) < MaxDepth;
}

void Editor::StackSelection() {
    if (!CanStack()) {
        return;
    }
    LetGo();
    Remember();
    Nodes nodes = MakeNodes();
    Node made;
    made.is_stack = true;
    made.selected = true;
    made.stack.name = NewName("Stack", true);

    // If all of them are in the same one, it takes the place of the one on top there.
    Nodes* around = nullptr;
    Nodes* opened = &nodes;
    std::size_t lists = 0;
    ForEachList(nodes, [&](Nodes& list) {
        if (std::ranges::any_of(list, &Node::selected)) {
            around = &list;
            ++lists;
        }
        const auto it = std::ranges::find(list, true, &Node::open);
        opened = it == list.end() ? opened : &it->children;
    });
    around = lists == 1 ? around : opened;
    std::size_t place = around->size();
    while (lists == 1 && !(*around)[place - 1].selected) {
        --place;
    }
    place -= static_cast<std::size_t>(std::ranges::count(*around, true, &Node::selected));

    // What's around that list isn't selected, so it stays where it is in memory.
    ForEachList(nodes, [&](Nodes& list) {
        std::ranges::copy_if(list, std::back_inserter(made.children), &Node::selected);
        std::erase_if(list, [](const Node& node) { return node.selected; });
    });
    for (Node& node : made.children) {
        node.selected = false;
    }
    around->insert(around->begin() + static_cast<std::ptrdiff_t>(place), std::move(made));
    UseNodes(nodes);
}

std::vector<std::size_t> Editor::GetTargets() const {
    std::vector<std::size_t> targets;
    if (!HasOnlyThings()) {
        return targets;
    }
    std::vector<Thing> moved; // With what's in selected stacks
    std::size_t height = 0;
    for (std::size_t i = 0; i < honeycomb.cells.size(); ++i) {
        if (IsSelectedWithStack({false, i})) {
            moved.push_back({false, i});
        }
    }
    for (std::size_t i = 0; i < honeycomb.stacks.size(); ++i) {
        if (IsSelectedWithStack({true, i})) {
            moved.push_back({true, i});
            std::size_t depth = 1;
            for (std::size_t stack = i; !IsSelected(StackItem(stack)); ++depth) {
                stack = *honeycomb.stacks[stack].parent;
            }
            height = std::max(height, depth);
        }
    }
    for (std::size_t i = 0; i < honeycomb.stacks.size(); ++i) {
        std::size_t depth = 1;
        for (auto outer = honeycomb.stacks[i].parent; outer;
             outer = honeycomb.stacks[*outer].parent) {
            ++depth;
        }
        // A stack can't have something in it that has to be there before the stack is.
        const bool fits =
            depth + height <= MaxDepth && std::ranges::none_of(moved, [&](Thing thing) {
                return DependsOn(honeycomb, {true, i}, thing);
            });
        const bool moves =
            std::ranges::any_of(selection, [&](Item item) { return OuterOf(ThingOf(item)) != i; });
        if (fits && moves) {
            targets.push_back(i);
        }
    }
    return targets;
}

void Editor::MoveToStack(std::size_t stack) {
    const std::vector<std::size_t> targets = GetTargets();
    if (std::ranges::find(targets, stack) == targets.end()) {
        return;
    }
    LetGo();
    Remember();
    const std::string name = honeycomb.stacks[stack].name;
    Nodes nodes = MakeNodes();
    Nodes moved;
    ForEachList(nodes, [&](Nodes& list) {
        std::ranges::copy_if(list, std::back_inserter(moved), &Node::selected);
        std::erase_if(list, [](const Node& node) { return node.selected; });
    });
    Nodes* target = nullptr;
    ForEachList(nodes, [&](Nodes& list) {
        for (Node& node : list) {
            if (node.is_stack && node.stack.name == name) {
                target = &node.children;
            }
        }
    });
    std::ranges::move(moved, std::back_inserter(*target));
    UseNodes(nodes);
    CloseOtherStacks();
}

bool Editor::CanLeaveStack() const {
    return HasOnlyThings() && std::ranges::all_of(selection, [this](Item item) {
               return OuterOf(ThingOf(item)).has_value();
           });
}

void Editor::LeaveStack() {
    if (!CanLeaveStack()) {
        return;
    }
    LetGo();
    Remember();
    const auto leave = [](const Nodes& list, const auto& self) -> Nodes {
        Nodes result;
        for (Node node : list) {
            Nodes left;
            std::ranges::copy_if(node.children, std::back_inserter(left), &Node::selected);
            std::erase_if(node.children, [](const Node& child) { return child.selected; });
            node.children = self(node.children, self);
            result.push_back(std::move(node));
            std::ranges::move(left, std::back_inserter(result));
        }
        return result;
    };
    UseNodes(leave(MakeNodes(), leave));
    CloseOtherStacks();
}

bool Editor::CanUnstack() const {
    return GetSelectedStack().has_value();
}

void Editor::Unstack() {
    const auto stack = GetSelectedStack();
    if (!stack) {
        return;
    }
    LetGo();
    Remember();
    const std::string name = honeycomb.stacks[*stack].name;
    const float opacity = honeycomb.stacks[*stack].opacity;
    Nodes nodes = MakeNodes();
    bool found = false;
    ForEachList(nodes, [&](Nodes& list) {
        const auto it = std::ranges::find(list, true, &Node::selected);
        if (it == list.end() || found) {
            return;
        }
        found = true;
        Nodes children = std::move(it->children);
        for (Node& child : children) {
            child.selected = true;
            (child.is_stack ? child.stack.opacity : child.cell.place.opacity) *= opacity;
        }
        const auto after = list.erase(it);
        list.insert(after, children.begin(), children.end());
    });
    UseNodes(nodes);
    RemoveReferences({name});
}

std::vector<std::string> Editor::GetOrder() const {
    std::vector<std::string> names;
    const auto selected = GetSelectedStack();
    if (!selected) {
        return names;
    }
    const Stack& stack = honeycomb.stacks[*selected];
    std::size_t cell = stack.begin;
    const auto add_cells = [&](std::size_t end) {
        for (; cell < end; ++cell) {
            names.push_back(GetLabel(honeycomb, {false, cell}));
        }
    };
    for (std::size_t i = *selected + 1; i < honeycomb.stacks.size(); ++i) {
        if (honeycomb.stacks[i].parent == *selected) {
            add_cells(honeycomb.stacks[i].begin);
            names.push_back(GetLabel(honeycomb, {true, i}));
            cell = honeycomb.stacks[i].end;
        }
    }
    add_cells(stack.end);
    std::ranges::reverse(names);
    return names;
}

void Editor::ChangeOrder(std::size_t from, std::size_t to) {
    const std::size_t count = GetOrder().size();
    if (from >= count || to >= count || from == to) {
        return;
    }
    LetGo();
    Remember();
    Nodes nodes = MakeNodes();
    ForEachList(nodes, [&](Nodes& list) {
        for (Node& node : list) {
            if (!node.selected) {
                continue;
            }
            const auto at = [&](std::size_t index) {
                return node.children.rbegin() + static_cast<std::ptrdiff_t>(index);
            };
            if (from < to) {
                std::rotate(at(from), at(from + 1), at(to + 1));
            } else {
                std::rotate(at(to), at(from), at(from + 1));
            }
        }
    });
    UseNodes(nodes);
}

// Triggers ------------------------------------------------------------------------------------

bool Editor::IsTaken(const std::string& name) const {
    return FindThing(honeycomb, name) || FindGameThing(honeycomb, name);
}

/// Game things are in all layouts, so their names can't be anywhere else.
bool Editor::IsTakenAnywhere(const std::string& name) const {
    return IsTaken(name) ||
           std::ranges::any_of(HiddenLayouts(honeycomb), [&name](const Layout* layout) {
               return std::ranges::find(layout->cells, name, &Cell::name) != layout->cells.end() ||
                      std::ranges::find(layout->stacks, name, &Stack::name) != layout->stacks.end();
           });
}

std::string Editor::AddGameThing(GameThing thing) {
    const auto is_same = [&](const GameThing& other) {
        if (thing.is_pixel || other.is_pixel) {
            return thing.is_pixel == other.is_pixel && thing.top == other.top &&
                   thing.pixel_x == other.pixel_x && thing.pixel_y == other.pixel_y &&
                   thing.color == other.color && thing.precision == other.precision;
        }
        return thing.top == other.top &&
               std::ranges::equal(thing.parts, other.parts, [](const auto& a, const auto& b) {
                   return a.piece == b.piece && a.color == b.color &&
                          std::abs(a.place.x - b.place.x) < 1 &&
                          std::abs(a.place.y - b.place.y) < 1;
               });
    };
    if (const auto it = std::ranges::find_if(honeycomb.game_things, is_same);
        it != honeycomb.game_things.end()) {
        return it->name;
    }
    const auto used = std::ranges::count_if(
        honeycomb.game_things, [this](const GameThing& one) { return IsUsed(honeycomb, one); });
    if (used >= static_cast<std::ptrdiff_t>(MaxGameThings)) {
        return {};
    }
    for (int number = 1; thing.name.empty() || IsTakenAnywhere(thing.name); ++number) {
        thing.name = "Game " + std::to_string(number);
    }
    for (const GameThing& other : honeycomb.game_things) {
        Honeybee::LearnNumber(thing, other);
    }
    honeycomb.game_things.push_back(std::move(thing));
    return honeycomb.game_things.back().name;
}

std::string Editor::AddMemoryThing() {
    GameThing thing;
    thing.in_memory = true;
    const auto used = std::ranges::count_if(
        honeycomb.game_things, [this](const GameThing& one) { return IsUsed(honeycomb, one); });
    if (used >= static_cast<std::ptrdiff_t>(MaxGameThings)) {
        return {};
    }
    for (int number = 1; thing.name.empty() || IsTakenAnywhere(thing.name); ++number) {
        thing.name = "Memory " + std::to_string(number);
    }
    honeycomb.game_things.push_back(std::move(thing));
    return honeycomb.game_things.back().name;
}

void Editor::FindTextures(const GameScreens& screens) {
    for (GameThing& thing : honeycomb.game_things) {
        Honeybee::FindTextures(thing, screens);
    }
}

bool Editor::LearnNumber(const std::string& name, const std::string& text,
                         const PieceFinder& find) {
    auto& things = honeycomb.game_things;
    const auto it = std::ranges::find(things, name, &GameThing::name);
    if (it == things.end() || !Honeybee::LearnNumber(*it, text, find)) {
        return false;
    }
    for (GameThing& other : things) {
        if (&other != &*it) {
            ShareDigits(*it, other);
            ShareDigits(other, *it);
        }
    }
    changed = true;
    return true;
}

void Editor::LearnBar(const std::string& name, float part) {
    const auto it = std::ranges::find(honeycomb.game_things, name, &GameThing::name);
    if (it != honeycomb.game_things.end()) {
        Honeybee::LearnBar(*it, part);
        changed = true;
    }
}

void Editor::SetPrecision(const std::string& name, int precision) {
    const auto it = std::ranges::find(honeycomb.game_things, name, &GameThing::name);
    if (it != honeycomb.game_things.end() && it->is_pixel) {
        it->precision = std::clamp(precision, MinPrecision, 100);
        changed = true;
    }
}

void Editor::Remember(const std::vector<GameThing>& things) {
    if (Honeybee::Remember(honeycomb, things)) {
        changed = true;
    }
}

/// @param can_be_same It can be exactly this name if nothing else has it.
std::string Editor::NewName(const std::string& name, bool can_be_same) const {
    std::string result = can_be_same ? name : std::string{};
    for (int number = 2; result.empty() || IsTaken(result); ++number) {
        result = name + " " + std::to_string(number);
    }
    return result;
}

void Editor::NameCell(std::size_t index, const std::string& wanted) {
    const auto first = wanted.find_first_not_of(" \t\n");
    const std::string trimmed =
        first == std::string::npos
            ? std::string{}
            : CutText(wanted.substr(first, wanted.find_last_not_of(" \t\n") - first + 1), 60);
    Cell& cell = honeycomb.cells[index];
    if (trimmed.empty()) {
        cell.named = false; // The name stays for what refers to it.
        return;
    }
    // Names nobody sees make room.
    if (const auto other = FindThing(honeycomb, trimmed); other && !other->is_stack &&
                                                          other->index != index &&
                                                          !honeycomb.cells[other->index].named) {
        Rename(trimmed, NewName(trimmed, false));
    }
    const auto taken = [&](const std::string& name) {
        const auto thing = FindThing(honeycomb, name);
        return (thing && (thing->is_stack || thing->index != index)) ||
               FindGameThing(honeycomb, name) != nullptr;
    };
    std::string name = trimmed;
    for (int number = 2; taken(name); ++number) {
        name = trimmed + " " + std::to_string(number);
    }
    Cell& named = honeycomb.cells[index];
    if (named.name.empty()) {
        named.name = name;
    } else if (named.name != name) {
        const std::string old = named.name; // Rename changes it while it goes.
        Rename(old, name);
    }
    named.named = true;
}

/// Also wherever a trigger uses it
void Editor::Rename(const std::string& from, const std::string& to) {
    const auto rename = [&](std::string& name) {
        if (name == from) {
            name = to;
        }
    };
    for (Cell& cell : honeycomb.cells) {
        rename(cell.name);
        ForEachName(cell, rename);
    }
    for (Stack& stack : honeycomb.stacks) {
        rename(stack.name);
        ForEachName(stack.hook, rename);
    }
}

std::string Editor::NameThing(Thing thing) {
    if (thing.is_stack) {
        return honeycomb.stacks[thing.index].name;
    }
    std::string& name = honeycomb.cells[thing.index].name;
    if (name.empty()) {
        name = NewName(GetLabel(honeycomb, thing), true);
    }
    return name;
}

void Editor::ChangeStack(const Stack& stack) {
    const auto selected = GetSelectedStack();
    if (!selected) {
        return;
    }
    LetGo();
    Remember();
    Stack& mine = honeycomb.stacks[*selected];
    mine.hook = stack.hook;
    mine.opacity = stack.opacity;
    const std::string old = mine.name;
    if (stack.name == old) {
        return;
    }
    // Names of cells that nobody sees make room.
    const std::string name = stack.name.empty() ? "Stack" : stack.name;
    if (const auto other = FindThing(honeycomb, name);
        other && !other->is_stack && !honeycomb.cells[other->index].named) {
        Rename(name, NewName(name, false));
    }
    if (name != old) {
        Rename(old, NewName(name, true));
    }
}

Triggers Editor::GetTriggers() const {
    const auto thing = GetSelectedThing();
    if (!thing) {
        return {};
    }
    if (thing->is_stack) {
        return {honeycomb.stacks[thing->index].hook, {}};
    }
    const Cell& cell = honeycomb.cells[thing->index];
    Triggers triggers{cell.hook, cell.triggers};
    if (!cell.squares.empty()) {
        triggers.square = cell.squares[GetSquare()];
    }
    return triggers;
}

void Editor::ChooseSquare(std::size_t square_) {
    square = square_;
}

std::size_t Editor::GetSquare() const {
    const auto thing = GetSelectedThing();
    if (!thing || thing->is_stack || honeycomb.cells[thing->index].squares.empty()) {
        return 0;
    }
    return std::min(square, honeycomb.cells[thing->index].squares.size() - 1);
}

void Editor::ChangeTriggers(const Triggers& triggers) {
    const auto thing = GetSelectedThing();
    if (!thing) {
        return;
    }
    LetGo();
    Remember();
    if (thing->is_stack) {
        honeycomb.stacks[thing->index].hook = triggers.show;
    } else {
        Cell& cell = honeycomb.cells[thing->index];
        cell.hook = triggers.show;
        cell.triggers = triggers.toggles;
        if (triggers.square && !cell.squares.empty()) {
            cell.squares[GetSquare()] = *triggers.square;
        }
    }
}

// Add, copy and delete ------------------------------------------------------------------------

bool Editor::HasRoomFor(CellType type, std::size_t count) const {
    const auto mirrors = static_cast<std::size_t>(
        std::ranges::count_if(honeycomb.cells, IsMirror, &Cell::type));
    return honeycomb.cells.size() + count <= MaxCells &&
           (!IsMirror(type) || mirrors + count <= Screens::MaxMirrors);
}

void Editor::Add(CellType type, bool invisible) {
    if (!HasRoomFor(type)) {
        return;
    }
    LetGo();
    Remember();
    Node node;
    node.cell = MakeCell(type);
    node.cell.invisible = invisible && type == CellType::Button;
    if (honeycomb.landscape && !honeycomb.bottom_screen && type != CellType::Text) {
        node.cell.place.opacity = 0.6f; // It lies over the game there.
    }
    Insert(std::move(node));
}

bool Editor::HasRoomForImage(const std::string& image) const {
    // They're kept as Base64, and saved as they were before that.
    std::size_t size = image.size();
    for (const auto& files : {&honeycomb.images, &honeycomb.fonts}) {
        for (const auto& [name, data] : *files) {
            size += data.size();
        }
    }
    return size / 4 * 3 <= MaxFileSize - MaxFileSize / 16; // The rest is for the cells.
}

void Editor::AddFont(const std::string& name, const std::string& font) {
    if (!name.empty()) {
        honeycomb.fonts.insert_or_assign(name, font);
    }
}

void Editor::AddImage(const std::string& image) {
    if (HasRoomFor(CellType::Image)) {
        Add(CellType::Image);
        honeycomb.cells[selection[0]].image = StoreImage(image);
    }
}

std::string Editor::StoreImage(const std::string& image) {
    std::string name;
    for (int number = 1; name.empty() || honeycomb.images.contains(name); ++number) {
        name = "Image " + std::to_string(number);
    }
    honeycomb.images[name] = image;
    return name;
}

void Editor::AddStats() {
    if (honeycomb.stats) {
        return;
    }
    LetGo();
    Remember();
    Place place;
    place.rect = {(honeycomb.width - 130) / 2, (honeycomb.height - 34) / 2, 130, 34};
    honeycomb.stats = place;
    selection = {StatsItem};
}

bool Editor::CanCopy() const {
    if (!HasOnlyThings()) {
        return false;
    }
    std::size_t cells = 0;
    std::size_t mirrors = 0;
    std::size_t stacks = honeycomb.stacks.size();
    for (std::size_t i = 0; i < honeycomb.cells.size(); ++i) {
        if (IsSelectedWithStack({false, i})) {
            ++cells;
            mirrors += IsMirror(honeycomb.cells[i].type) ? 1 : 0;
        }
    }
    for (std::size_t i = 0; i < honeycomb.stacks.size(); ++i) {
        stacks += IsSelectedWithStack({true, i}) ? 1 : 0;
    }
    return HasRoomFor(CellType::Button, cells) && stacks <= MaxStacks &&
           (mirrors == 0 || HasRoomFor(CellType::Mirror, mirrors));
}

void Editor::Copy() {
    if (!CanCopy()) {
        return;
    }
    LetGo();
    Remember();
    const Rect area = sheet.GetArea();
    const Rect bounds = *GetBounds();
    const float distance = CopyDistance * sheet.Scale();
    Point shift{0, 0};
    if (bounds.x + 2 * bounds.width + distance <= area.x + area.width) {
        shift.x = bounds.width + distance;
    } else if (bounds.x - bounds.width - distance >= area.x) {
        shift.x = -bounds.width - distance;
    } else if (bounds.y + 2 * bounds.height + distance <= area.y + area.height) {
        shift.y = bounds.height + distance;
    } else if (bounds.y - bounds.height - distance >= area.y) {
        shift.y = -bounds.height - distance;
    } else {
        // There's no room next to it, so it's a bit further to the middle.
        shift.x = MiddleX(bounds) < MiddleX(area) ? distance * 2 : -distance * 2;
        shift.y = MiddleY(bounds) < MiddleY(area) ? distance * 2 : -distance * 2;
    }

    // Copies that belong together hook on to each other, and not to the originals.
    std::map<std::string, std::string> new_names;
    const auto add_name = [&](const std::string& name) {
        if (name.empty()) {
            return;
        }
        std::string& other = new_names[name];
        for (int number = 2; other.empty(); ++number) {
            std::string free = name + " " + std::to_string(number);
            const bool taken =
                IsTaken(free) || std::ranges::any_of(new_names, [&](const auto& pair) {
                    return pair.second == free;
                });
            other = taken ? std::string{} : std::move(free);
        }
    };
    for (std::size_t i = 0; i < honeycomb.cells.size(); ++i) {
        if (IsSelectedWithStack({false, i})) {
            add_name(honeycomb.cells[i].name);
        }
    }
    for (std::size_t i = 0; i < honeycomb.stacks.size(); ++i) {
        if (IsSelectedWithStack({true, i})) {
            add_name(honeycomb.stacks[i].name);
        }
    }
    const auto rename = [&](std::string& name) {
        if (const auto it = new_names.find(name); it != new_names.end()) {
            name = it->second;
        }
    };
    const auto move = [&](Place& place) {
        Rect rect = sheet.Fit(place);
        rect.x += shift.x;
        rect.y += shift.y;
        KeepOnPhone(rect);
        const float opacity = place.opacity;
        place = PlaceAt(rect);
        place.opacity = opacity;
    };
    const auto change = [&](Node& node, const auto& self) -> void {
        if (node.is_stack) {
            rename(node.stack.name);
            ForEachName(node.stack.hook, rename);
            move(*node.stack.place);
            for (Node& child : node.children) {
                self(child, self);
            }
        } else {
            rename(node.cell.name);
            ForEachName(node.cell, rename);
            move(node.cell.place);
        }
    };

    Nodes nodes = MakeNodes();
    ForEachList(nodes, [&](Nodes& list) {
        Nodes copies;
        for (Node& node : list) {
            if (node.selected) {
                change(copies.emplace_back(node), change);
                node.selected = false;
            }
        }
        std::ranges::move(copies, std::back_inserter(list));
    });
    UseNodes(nodes);
}

bool Editor::CanDelete() const {
    return !selection.empty() && !IsSelected(MenuItem);
}

bool Editor::IsNeeded(bool only_stacks) const {
    std::vector<std::string> names;
    for (std::size_t i = 0; i < honeycomb.cells.size() && !only_stacks; ++i) {
        if (IsSelectedWithStack({false, i})) {
            names.push_back(honeycomb.cells[i].name);
        }
    }
    for (std::size_t i = 0; i < honeycomb.stacks.size(); ++i) {
        if (only_stacks ? IsSelected(StackItem(i)) : IsSelectedWithStack({true, i})) {
            names.push_back(honeycomb.stacks[i].name);
        }
    }
    bool needed = false;
    const auto look = [&](const std::string& name) {
        needed |= !name.empty() && std::ranges::find(names, name) != names.end();
    };
    for (std::size_t i = 0; i < honeycomb.cells.size(); ++i) {
        if (only_stacks || !IsSelectedWithStack({false, i})) {
            Cell cell = honeycomb.cells[i];
            ForEachName(cell, look);
        }
    }
    for (std::size_t i = 0; i < honeycomb.stacks.size(); ++i) {
        if (only_stacks ? !IsSelected(StackItem(i)) : !IsSelectedWithStack({true, i})) {
            Hook hook = honeycomb.stacks[i].hook;
            ForEachName(hook, look);
        }
    }
    return needed;
}

/// Takes cells and stacks that don't exist anymore out of all the others.
void Editor::RemoveReferences(const std::vector<std::string>& names) {
    const auto is_gone = [&](const std::string& name) {
        return std::ranges::find(names, name) != names.end();
    };
    const auto clean = [&](Hook& hook) {
        for (std::size_t i = hook.checks.size(); i-- > 0;) {
            if (is_gone(hook.checks[i].thing)) {
                RemoveCheck(hook, i);
            }
        }
    };
    for (Stack& stack : honeycomb.stacks) {
        clean(stack.hook);
    }
    for (Cell& cell : honeycomb.cells) {
        clean(cell.hook);
        std::ranges::for_each(cell.squares, clean);
        for (Trigger& trigger : cell.triggers) {
            clean(trigger.hook);
        }
        std::erase_if(cell.triggers,
                      [](const Trigger& trigger) { return trigger.hook.checks.empty(); });
        const bool did_something = !cell.interactions.empty();
        for (Interaction& interaction : cell.interactions) {
            ForEachRoots(interaction.roots, [&](std::vector<Root>& roots) {
                std::erase_if(
                    roots, [&](const Root& root) { return Switches(root) && is_gone(root.cell); });
            });
        }
        std::erase_if(cell.interactions,
                      [](const Interaction& interaction) { return interaction.roots.empty(); });
        if (did_something && cell.interactions.empty() && IsRegion(MakeCell(cell.type))) {
            cell.interactions = MakeCell(cell.type).interactions;
        }
        if (!FindRoots(cell, InteractionKind::Toggle)) {
            cell.triggers.clear();
        }
    }
}

void Editor::Delete() {
    if (!CanDelete()) {
        return;
    }
    LetGo();
    Remember();
    std::vector<std::string> names;
    for (std::size_t i = 0; i < honeycomb.cells.size(); ++i) {
        if (const std::string& name = honeycomb.cells[i].name;
            !name.empty() && IsSelectedWithStack({false, i})) {
            names.push_back(name);
        }
    }
    for (std::size_t i = 0; i < honeycomb.stacks.size(); ++i) {
        if (IsSelectedWithStack({true, i})) {
            names.push_back(honeycomb.stacks[i].name);
        }
    }
    if (IsSelected(StatsItem)) {
        honeycomb.stats.reset();
    }
    Nodes nodes = MakeNodes();
    ForEachList(nodes, [](Nodes& list) {
        std::erase_if(list, [](const Node& node) { return node.selected; });
    });
    UseNodes(nodes);
    selection.clear();
    RemoveReferences(names);
}

// Settings ------------------------------------------------------------------------------------

void Editor::ChangeCell(const Cell& cell) {
    if (selection.size() != 1 || selection[0] >= honeycomb.cells.size()) {
        return;
    }
    LetGo();
    Remember();
    Cell& mine = honeycomb.cells[selection[0]];
    const Cell old = std::exchange(mine, cell);
    const float opacity = cell.place.opacity;
    mine.place = old.place;
    mine.place.opacity = opacity;
    // Triggers refer to the name, so it changes everywhere at once.
    mine.name = old.name;
    mine.named = old.named;
    if (cell.named != old.named || (cell.named && cell.name != old.name)) {
        NameCell(selection[0], cell.named ? cell.name : std::string{});
    }

    if (cell.type == CellType::TouchMenu &&
        (cell.columns != old.columns || cell.rows != old.rows)) {
        // Its squares stay as big as they are, if there's room.
        const Rect area = sheet.GetArea();
        const Rect rect = GetRect(selection[0]);
        const auto part = [](int now, int before) {
            return static_cast<float>(now) / static_cast<float>(before);
        };
        Rect grid{rect.x, rect.y,
                  std::min(rect.width * part(cell.columns, old.columns), area.width),
                  std::min(rect.height * part(cell.rows, old.rows), area.height)};
        KeepOnPhone(grid);
        MoveTo(selection[0], grid, false);
        return;
    }

    const bool new_shape =
        IsMirror(cell.type) && cell.shows.height > 0 && old.shows.height > 0 &&
        cell.shows.width / cell.shows.height != old.shows.width / old.shows.height;
    const bool new_round = cell.round && !old.round;
    if (!new_shape && !new_round) {
        return;
    }
    // About as big as before
    const Rect area = sheet.GetArea();
    const Rect rect = GetRect(selection[0]);
    const float shape = new_shape ? cell.shows.width / cell.shows.height : 1;
    const float size =
        new_shape ? std::sqrt(rect.width * rect.height) : std::min(rect.width, rect.height);
    Rect changed_rect{0, 0, size * std::sqrt(shape), size / std::sqrt(shape)};
    const float shrink =
        std::min({1.0f, area.width / changed_rect.width, area.height / changed_rect.height});
    changed_rect.width *= shrink;
    changed_rect.height *= shrink;
    changed_rect.x = MiddleX(rect) - changed_rect.width / 2;
    changed_rect.y = MiddleY(rect) - changed_rect.height / 2;
    KeepOnPhone(changed_rect);
    MoveTo(selection[0], changed_rect, false);
}

float Editor::GetOpacity() const {
    if (const auto stack = GetSelectedStack()) {
        return honeycomb.stacks[*stack].opacity;
    }
    const Place* const place = selection.empty() ? nullptr : PlaceOf(selection[0]);
    return place ? place->opacity : 1;
}

void Editor::SetOpacity(float opacity) {
    if (selection.size() == 1) {
        LetGo();
        Remember();
        const auto stack = GetSelectedStack();
        (stack ? honeycomb.stacks[*stack].opacity : PlaceOf(selection[0])->opacity) = opacity;
    }
}

} // namespace Honeybee
