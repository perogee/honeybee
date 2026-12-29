// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <cmath>
#include "honeybee/cell_input.h"

namespace Honeybee {
namespace {

constexpr std::array Arrows{Button::Up, Button::Down, Button::Left, Button::Right};
constexpr std::array TapKinds{InteractionKind::Tap, InteractionKind::DoubleTap,
                              InteractionKind::TripleTap};

/// Where a finger still counts. A bit more than what's drawn, so that it doesn't have to be exact.
constexpr float ButtonMargin = 4;

// Distances are in the sheet's units, so they have the same size on every phone.
constexpr float TapDistance = 12;   ///< A finger that moves further isn't tapping.
constexpr float SwipeDistance = 30; ///< One that moves this far swipes.

constexpr double NextTapTime = 0.28; ///< Between two taps that belong together
constexpr double HoldTime = 0.4;
constexpr double PulseTime = 0.08; ///< Long enough for games that look 30 times per second
constexpr double MacroGap = 0.05;  ///< So that pressing the same button twice is seen as that

constexpr double AnswerTime = 0.6; ///< How long a menu can take to go to the next place
constexpr double SearchTime = 1;   ///< The same for finding out where it is
constexpr int MostTries = 3;       ///< Before it's clear that a menu doesn't go there

/// How far a finger has to go on a stick for a full push, as a part of the stick's width.
constexpr float StickReach = 0.42f;

constexpr float FullPushSpeed = 90; ///< Of a finger on a trackpad joystick, per second
constexpr float MaxBallSpeed = 8;   ///< In full pushes
constexpr float StandingBallSpeed = 0.03f;
constexpr double SpeedWindow = 0.04; ///< The finger's speed is measured over this time.

/// Between two arrows both are pressed.
float ArrowMargin(const Rect& arrow) {
    return arrow.width * 0.35f;
}

} // Anonymous namespace

void CellInput::SetHoneycomb(const Honeycomb& new_honeycomb, const Sheet& sheet) {
    macros.clear(); // They point into the old one.
    honeycomb = new_honeycomb;
    scale = sheet.Scale();
    const auto& cells = honeycomb.cells;
    states.assign(cells.size(), {});
    for (std::size_t i = 0; i < cells.size(); ++i) {
        const Rect rect = sheet.Fit(cells[i].place);
        states[i].rect = rect;
        const float width = rect.width / 3;
        const float height = rect.height / 3;
        states[i].arrow_rects = {{
            {rect.x + width, rect.y, width, height},
            {rect.x + width, rect.y + 2 * height, width, height},
            {rect.x, rect.y + height, width, height},
            {rect.x + 2 * width, rect.y + height, width, height},
        }};
    }

    const auto resolve = [this](const Hook& hook) {
        ResolvedHook resolved;
        for (const Check& check : hook.checks) {
            if (const auto thing = FindThing(honeycomb, check.thing)) {
                resolved.checks.push_back({*thing, std::nullopt, check.kind, 0, check.or_before});
            } else if (const GameThing* const found = FindGameThing(honeycomb, check.thing)) {
                const std::ptrdiff_t index = found - honeycomb.game_things.data();
                resolved.checks.push_back({{},
                                           static_cast<std::size_t>(index),
                                           check.kind,
                                           check.number,
                                           check.or_before});
            }
        }
        return resolved;
    };
    hooks = {};
    stack_of.clear();
    for (std::size_t i = 0; i < cells.size(); ++i) {
        hooks[0].push_back(resolve(cells[i].hook));
        stack_of.push_back(StackOf(honeycomb, i));
    }
    for (const Stack& stack : honeycomb.stacks) {
        hooks[1].push_back(resolve(stack.hook));
    }
    triggers.clear();
    for (std::size_t i = 0; i < cells.size(); ++i) {
        for (const Trigger& trigger : cells[i].triggers) {
            triggers.push_back({i, trigger.on, resolve(trigger.hook), false});
        }
    }
    squares.assign(cells.size(), {});
    for (std::size_t i = 0; i < cells.size(); ++i) {
        for (const Hook& square : cells[i].squares) {
            squares[i].push_back({resolve(square), {}});
        }
    }
    ResolveSquares();
    game_readings.assign(honeycomb.game_things.size(), {});
    Reset();
}

void CellInput::SetGameReadings(const std::vector<GameReading>& readings) {
    if (readings.size() != game_readings.size() || readings == game_readings) {
        return;
    }
    const auto old = std::exchange(game_readings, readings);
    FindWhatsThere();
    // What was already true at the first look didn't just become true.
    for (ResolvedTrigger& trigger : triggers) {
        if (std::ranges::any_of(trigger.hook.checks, [&](const ResolvedCheck& check) {
                return check.game_thing && !old[*check.game_thing].known;
            })) {
            trigger.was_true = IsTrue(trigger.hook);
        }
    }
}

void CellInput::Reset() {
    memory.assign(honeycomb.cells.size(), {});
    LetGo();
}

std::vector<std::string> CellInput::GetSwitchedOn() const {
    std::vector<std::string> names;
    for (std::size_t i = 0; i < memory.size(); ++i) {
        if (memory[i].on && !honeycomb.cells[i].name.empty()) {
            names.push_back(honeycomb.cells[i].name);
        }
    }
    return names;
}

void CellInput::SwitchOn(const std::vector<std::string>& names) {
    for (std::size_t i = 0; i < memory.size(); ++i) {
        memory[i].on = std::ranges::find(names, honeycomb.cells[i].name) != names.end();
    }
    LetGo();
}

void CellInput::LetGo() {
    fingers.clear();
    macros.clear();
    pressed.fill(false);
    touch_owner.reset();
    last_update.reset();
    for (std::size_t i = 0; i < states.size(); ++i) {
        const bool on = memory[i].on;
        const std::optional<std::size_t> selected = memory[i].walk.selected;
        memory[i] = {};
        memory[i].on = on;
        memory[i].walk.selected = selected;
        // It goes on, so what only happens at the start shouldn't happen again.
        memory[i].active[static_cast<std::size_t>(InteractionKind::Toggle)] = on;
        State& state = states[i];
        state.pressed = on;
        state.arrows.fill(false);
        state.x = state.y = 0;
        state.joystick.reset();
    }
    FindWhatsThere();
    for (ResolvedTrigger& trigger : triggers) {
        trigger.was_true = IsTrue(trigger.hook);
    }
}

// ---------------------------------------------------------------------------------------------

bool CellInput::IsIdle(std::size_t cell) const {
    return honeycomb.cells[cell].interactions.empty() &&
           honeycomb.cells[cell].type != CellType::TouchMenu;
}

const Interaction* CellInput::Find(std::size_t cell, InteractionKind kind) const {
    const auto& interactions = honeycomb.cells[cell].interactions;
    const auto it = std::ranges::find(interactions, kind, &Interaction::kind);
    return it == interactions.end() ? nullptr : &*it;
}

bool CellInput::Hits(std::size_t cell, float x, float y, bool exactly) const {
    const State& state = states[cell];
    const CellType type = honeycomb.cells[cell].type;
    if (!state.there || IsIdle(cell)) {
        return false;
    }
    if (type == CellType::DPad) {
        return std::ranges::any_of(state.arrow_rects, [&](const Rect& arrow) {
            return arrow.Grown(exactly ? 0 : ArrowMargin(arrow)).Contains(x, y);
        });
    }
    return state.rect.Grown(exactly || IsRegion(honeycomb.cells[cell]) ? 0 : ButtonMargin)
        .Contains(x, y);
}

bool CellInput::IsOnCell(float x, float y) const {
    for (std::size_t i = 0; i < states.size(); ++i) {
        if (Hits(i, x, y, false)) {
            return true;
        }
    }
    return false;
}

/// Whether it's on for the cells that hook on to it
bool CellInput::IsOn(std::size_t cell) const {
    const Memory& mine = memory[cell];
    if (mine.on || Find(cell, InteractionKind::Toggle)) {
        return mine.on;
    }
    const auto& interactions = honeycomb.cells[cell].interactions;
    const auto is_for_others = [](const Interaction& interaction) {
        return std::ranges::find(interaction.roots, RootKind::Itself, &Root::kind) !=
               interaction.roots.end();
    };
    if (std::ranges::none_of(interactions, is_for_others)) {
        return IsPressed({false, cell});
    }
    return std::ranges::any_of(interactions, [&](const Interaction& interaction) {
        return mine.active[static_cast<std::size_t>(interaction.kind)] &&
               is_for_others(interaction);
    });
}

/// Whether a finger uses it, or something in it
bool CellInput::IsPressed(Thing thing) const {
    if (thing.is_stack) {
        const Stack& stack = honeycomb.stacks[thing.index];
        for (std::size_t i = stack.begin; i < stack.end; ++i) {
            if (IsPressed({false, i})) {
                return true;
            }
        }
        return false;
    }
    const auto& active = memory[thing.index].active;
    for (std::size_t kind = 0; kind < Kinds; ++kind) {
        if (active[kind] && static_cast<InteractionKind>(kind) != InteractionKind::Toggle) {
            return true;
        }
    }
    const auto& arrows = states[thing.index].arrows;
    return std::ranges::find(arrows, true) != arrows.end() ||
           (Find(thing.index, InteractionKind::Toggle) &&
            std::ranges::any_of(
                fingers, [&](const auto& entry) { return entry.second.cell == thing.index; }));
}

bool CellInput::IsSeen(const ResolvedCheck& check) const {
    const GameReading& reading = game_readings[*check.game_thing];
    if (!reading.known) {
        return false;
    }
    // In percent, without surprises from rounding
    const auto level =
        reading.level ? std::optional{std::lround(*reading.level * 1000)} : std::optional<long>{};
    switch (check.kind) {
    case CheckKind::IsThere:
        return reading.there;
    case CheckKind::IsNotThere:
        return !reading.there;
    case CheckKind::LooksTheSame:
        return reading.same_look == true;
    case CheckKind::LooksDifferent:
        return reading.same_look == false;
    case CheckKind::NumberIs:
        return reading.number == check.number;
    case CheckKind::NumberIsAbove:
        return reading.number && *reading.number > check.number;
    case CheckKind::NumberIsBelow:
        return reading.number && *reading.number < check.number;
    case CheckKind::AmountIs:
        return reading.amount == check.number;
    case CheckKind::AmountIsAbove:
        return reading.amount > check.number;
    case CheckKind::AmountIsBelow:
        return reading.amount < check.number;
    case CheckKind::BarIsAbove:
        return level && *level > check.number * 10L;
    case CheckKind::BarIsBelow:
        return level && *level < check.number * 10L;
    default:
        return false;
    }
}

bool CellInput::IsTrue(const ResolvedHook& hook) const {
    const auto is_true = [this](const ResolvedCheck& check) {
        if (check.game_thing) {
            return IsSeen(check);
        }
        const Thing thing = check.thing;
        const bool there = thing.is_stack ? stacks_there[thing.index] : states[thing.index].there;
        switch (check.kind) {
        case CheckKind::IsThere:
            return there;
        case CheckKind::IsNotThere:
            return !there;
        case CheckKind::IsPressed:
            return IsPressed(thing);
        case CheckKind::IsOn:
            return IsOn(thing.index);
        case CheckKind::IsOff:
            return !IsOn(thing.index);
        default:
            return false;
        }
    };
    return IsLineTrue(hook.checks, is_true);
}

/// Where in the cell the finger is, for sections of the bottom screen
void CellInput::Remember(std::size_t cell, const Finger& finger) {
    const Rect& rect = states[cell].rect;
    memory[cell].finger_x = std::clamp((finger.x - rect.x) / rect.width, 0.0f, 1.0f);
    memory[cell].finger_y = std::clamp((finger.y - rect.y) / rect.height, 0.0f, 1.0f);
}

bool CellInput::TapToggles(std::size_t cell) const {
    const CellType type = honeycomb.cells[cell].type;
    return (type == CellType::TouchRegion || type == CellType::TrackpadJoystick) &&
           Find(cell, InteractionKind::Toggle);
}

void CellInput::Pulse(std::size_t cell, InteractionKind kind) {
    if (Find(cell, kind)) {
        memory[cell].until[static_cast<std::size_t>(kind)] = time + PulseTime;
    }
}

// Fingers -------------------------------------------------------------------------------------

void CellInput::Down(std::uintptr_t id, float x, float y, double now) {
    time = std::max(time, now);
    fingers.erase(id);
    Finger finger{x, y, x, y, time, {}, false, false, false, {}, {}, {{time, x, y}}};
    for (const bool exactly : {true, false}) {
        for (std::size_t i = states.size(); i-- > 0 && !finger.cell;) { // The one on top first
            if (!Hits(i, x, y, exactly)) {
                continue;
            }
            const bool region = IsRegion(honeycomb.cells[i]);
            const bool taken = region && std::ranges::any_of(fingers, [i](const auto& other) {
                                   return other.second.cell == i;
                               });
            if (!taken) {
                finger.cell = i;
                finger.held = region;
            }
        }
    }

    if (finger.cell) {
        const std::size_t cell = *finger.cell;
        Memory& mine = memory[cell];
        Remember(cell, finger);
        if (honeycomb.cells[cell].type == CellType::TouchMenu) {
            GoTo(cell, mine.finger_x, mine.finger_y);
        }
        mine.speed_x = mine.speed_y = 0; // Touching the trackball stops it.
        mine.base_x = x;
        mine.base_y = y;
        // A touch region or trackpad switches with a double tap instead: touching it is for moving.
        const bool tap_toggles = TapToggles(cell);
        if (Find(cell, InteractionKind::Toggle) && !tap_toggles) {
            mine.on = !mine.on;
        }
        int most = tap_toggles ? 2 : 0;
        for (std::size_t i = 0; i < TapKinds.size(); ++i) {
            most = Find(cell, TapKinds[i]) ? static_cast<int>(i) + 1 : most;
        }
        mine.taps = mine.decide_at != 0 ? mine.taps + 1 : 1;
        mine.decide_at = 0;
        if (!finger.held) {
            // Buttons never wait, because a game needs them right away.
            const InteractionKind kind = TapKinds[static_cast<std::size_t>(mine.taps - 1)];
            if (mine.taps > 1 && Find(cell, kind)) {
                finger.active = kind;
                Pulse(cell, kind);
            }
            if (mine.taps >= most) {
                mine.taps = 0;
            }
        } else if (mine.taps > 1 && mine.taps >= most) {
            // There's nothing to wait for anymore, and it can be held.
            if (tap_toggles) {
                mine.on = !mine.on;
            } else {
                finger.active = TapKinds[static_cast<std::size_t>(most - 1)];
                Pulse(cell, *finger.active);
            }
            mine.taps = 0;
        }
    }
    fingers.emplace(id, std::move(finger));
    Update(now);
}

void CellInput::Move(std::uintptr_t id, float x, float y, double now) {
    const auto it = fingers.find(id);
    if (it == fingers.end()) {
        return;
    }
    time = std::max(time, now);
    Finger& finger = it->second;
    finger.x = x;
    finger.y = y;
    finger.samples.push_back({time, x, y});
    std::erase_if(finger.ignored, [&](std::size_t cell) { return !Hits(cell, x, y, false); });

    if (finger.cell && finger.held) {
        Remember(*finger.cell, finger);
        const float moved_x = x - finger.start_x;
        const float moved_y = y - finger.start_y;
        const float distance = std::hypot(moved_x, moved_y) / scale;
        finger.moved |= distance > TapDistance;
        if (distance > SwipeDistance && !finger.swiped && !finger.active) {
            finger.swiped = true;
            using Kind = InteractionKind;
            Pulse(*finger.cell, std::abs(moved_x) > std::abs(moved_y)
                                    ? (moved_x > 0 ? Kind::SwipeRight : Kind::SwipeLeft)
                                    : (moved_y > 0 ? Kind::SwipeDown : Kind::SwipeUp));
        }
    } else if (finger.cell) {
        if (states[*finger.cell].rect.Grown(2 * ButtonMargin * scale).Contains(x, y)) {
            Remember(*finger.cell, finger);
        } else {
            finger.cell.reset();
            finger.active.reset();
        }
    }
    Update(now);
}

void CellInput::Up(std::uintptr_t id, double now, bool cancelled) {
    const auto it = fingers.find(id);
    if (it == fingers.end()) {
        return;
    }
    time = std::max(time, now);
    const Finger finger = std::move(it->second);
    fingers.erase(it);
    if (finger.cell) {
        const std::size_t cell = *finger.cell;
        Memory& mine = memory[cell];
        if (cancelled) {
            mine.speed_x = mine.speed_y = 0;
        }
        if (cancelled || finger.moved || time - finger.start > HoldTime ||
            (finger.held && finger.active)) {
            mine.taps = 0;
        } else if (!finger.held) {
            mine.decide_at = mine.taps > 0 ? time + NextTapTime : 0;
        } else {
            const bool more = Find(cell, InteractionKind::DoubleTap) ||
                              Find(cell, InteractionKind::TripleTap) || TapToggles(cell);
            mine.decide_at = more ? time + NextTapTime : time;
        }
    }
    Update(now);
}

void CellInput::Tick(double now) {
    Update(now);
}

/// Holding, and taps that no other one followed
void CellInput::DecideTaps() {
    for (auto& [id, finger] : fingers) {
        if (finger.cell && !finger.active && !finger.moved && time - finger.start >= HoldTime &&
            Find(*finger.cell, InteractionKind::Hold)) {
            finger.active = InteractionKind::Hold;
            memory[*finger.cell].taps = 0;
        }
    }
    for (std::size_t i = 0; i < memory.size(); ++i) {
        Memory& mine = memory[i];
        if (mine.decide_at != 0 && time >= mine.decide_at) {
            if (IsRegion(honeycomb.cells[i])) {
                Pulse(i, TapKinds[static_cast<std::size_t>(std::clamp(mine.taps, 1, 3) - 1)]);
            }
            mine.decide_at = 0;
            mine.taps = 0;
        }
    }
}

// Sticks --------------------------------------------------------------------------------------

void CellInput::RollBall(const Cell& cell, Memory& ball, const Finger* finger,
                         double passed) const {
    if (!finger) {
        const double bleed_off = static_cast<double>(cell.bleed_off);
        const auto left = bleed_off > 0 ? static_cast<float>(std::exp(-passed / bleed_off)) : 0.0f;
        ball.speed_x *= left;
        ball.speed_y *= left;
        if (std::hypot(ball.speed_x, ball.speed_y) < StandingBallSpeed) {
            ball.speed_x = ball.speed_y = 0;
        }
        return;
    }

    // Where the finger was a moment ago. The phone doesn't report anything while it rests.
    const double when = time - SpeedWindow;
    const auto& samples = finger->samples;
    const auto next =
        std::ranges::find_if(samples, [when](const Sample& sample) { return sample.time > when; });
    Sample old = next == samples.begin() ? samples.front() : *std::prev(next);
    if (next != samples.begin() && next != samples.end()) {
        const auto part = static_cast<float>((when - old.time) / (next->time - old.time));
        old.x += (next->x - old.x) * part;
        old.y += (next->y - old.y) * part;
    }
    const float full =
        FullPushSpeed / std::max(cell.sensitivity, 0.01f) * static_cast<float>(SpeedWindow) * scale;
    ball.speed_x = (finger->x - old.x) / full;
    ball.speed_y = (finger->y - old.y) / full;
    if (const float speed = std::hypot(ball.speed_x, ball.speed_y); speed > MaxBallSpeed) {
        ball.speed_x *= MaxBallSpeed / speed;
        ball.speed_y *= MaxBallSpeed / speed;
    }
}

void CellInput::UpdateSticks(double passed) {
    for (std::size_t i = 0; i < states.size(); ++i) {
        const CellType type = honeycomb.cells[i].type;
        if (type != CellType::Stick && type != CellType::SmartJoystick &&
            type != CellType::TrackpadJoystick) {
            continue;
        }
        State& state = states[i];
        Memory& mine = memory[i];
        const auto it = std::ranges::find_if(
            fingers, [i](const auto& entry) { return entry.second.cell == i; });
        const Finger* const finger = it == fingers.end() ? nullptr : &it->second;
        state.joystick.reset();

        float x = 0;
        float y = 0;
        if (type == CellType::TrackpadJoystick) {
            RollBall(honeycomb.cells[i], mine, finger, passed);
            x = mine.speed_x;
            y = mine.speed_y;
        } else if (finger) {
            const bool smart = type == CellType::SmartJoystick;
            const float width = smart ? honeycomb.cells[i].joystick_size * scale : state.rect.width;
            const float reach = width * StickReach;
            if (!smart) {
                mine.base_x = state.rect.x + state.rect.width / 2;
                mine.base_y = state.rect.y + state.rect.height / 2;
            }
            x = (finger->x - mine.base_x) / reach;
            y = (finger->y - mine.base_y) / reach;
            if (const float length = std::hypot(x, y); smart && length > 1) {
                // The joystick comes along, so that turning around works right away.
                mine.base_x += x * reach * (1 - 1 / length);
                mine.base_y += y * reach * (1 - 1 / length);
            }
            if (smart) {
                state.joystick =
                    Rect{mine.base_x - width / 2, mine.base_y - width / 2, width, width};
            }
        }
        if (const float length = std::hypot(x, y); length > 1) {
            x /= length;
            y /= length;
        }
        if (const float length = std::hypot(x, y); length > 0 && honeycomb.cells[i].curve != 1) {
            const float curved = std::pow(length, honeycomb.cells[i].curve);
            x *= curved / length;
            y *= curved / length;
        }
        state.x = x;
        state.y = 0 - y;
    }

    for (auto& [id, finger] : fingers) {
        while (finger.samples.size() > 1 && finger.samples[1].time < time - SpeedWindow) {
            finger.samples.pop_front();
        }
    }
}

// Touch menus ---------------------------------------------------------------------------------

/// Finds out which squares can only be told apart by where something is, like a cursor.
void CellInput::ResolveSquares() {
    const auto look_the_same = [](const GameThing& a, const GameThing& b) {
        return a.top == b.top && !a.parts.empty() &&
               std::ranges::equal(a.parts, b.parts, {}, &GameThing::Part::piece,
                                  &GameThing::Part::piece);
    };
    for (std::vector<ResolvedSquare>& menu : squares) {
        for (ResolvedSquare& square : menu) {
            for (const ResolvedCheck& check : square.hook.checks) {
                if (!check.game_thing) {
                    continue;
                }
                const GameThing& mine = honeycomb.game_things[*check.game_thing];
                for (const ResolvedSquare& other : menu) {
                    for (const ResolvedCheck& its : other.hook.checks) {
                        if (&other == &square || !its.game_thing ||
                            !look_the_same(mine, honeycomb.game_things[*its.game_thing])) {
                            continue;
                        }
                        const Rect& a = mine.parts.front().place;
                        const Rect& b =
                            honeycomb.game_things[*its.game_thing].parts.front().place;
                        const float half = std::hypot(a.x - b.x, a.y - b.y) / 2;
                        square.reach = std::min(square.reach.value_or(half), half);
                    }
                }
            }
        }
    }
}

/// Where the game's menu is now. Nothing if that isn't clear.
std::optional<std::size_t> CellInput::FindSquare(std::size_t cell) const {
    constexpr float other_look = 1000; ///< What isn't chosen often only has another color.
    constexpr float clear = 1;
    std::optional<std::size_t> best;
    float least = 0;
    bool is_clear = true;
    for (std::size_t i = 0; i < squares[cell].size(); ++i) {
        const ResolvedSquare& square = squares[cell][i];
        if (square.hook.checks.empty() || !IsTrue(square.hook)) {
            continue;
        }
        float away = 0;
        bool too_far = false;
        for (const ResolvedCheck& check : square.hook.checks) {
            if (!check.game_thing || check.kind == CheckKind::IsNotThere) {
                continue;
            }
            const GameReading& reading = game_readings[*check.game_thing];
            if (square.reach && reading.away) {
                too_far |= *reading.away > *square.reach;
                away = std::max(away, *reading.away);
            }
            away += check.kind == CheckKind::IsThere && reading.same_look == false ? other_look : 0;
        }
        if (too_far) {
            continue;
        }
        if (!best || away < least - clear) {
            best = i;
            least = away;
            is_clear = true;
        } else if (away <= least + clear) {
            is_clear = false;
        }
    }
    return is_clear ? best : std::nullopt;
}

/// The finger's place is from 0 to 1.
void CellInput::GoTo(std::size_t cell, float x, float y) {
    const Cell& menu = honeycomb.cells[cell];
    const auto part = [](float place, int count) {
        return std::clamp(static_cast<int>(place * static_cast<float>(count)), 0, count - 1);
    };
    const auto target =
        static_cast<std::size_t>(part(y, menu.rows) * menu.columns + part(x, menu.columns));
    Walk& walk = memory[cell].walk;
    if (target >= menu.squares.size() || menu.squares[target].checks.empty()) {
        return; // It would never be clear that it's there.
    }
    const Walk before = walk;
    walk = {};
    walk.selected = before.selected;
    walk.target = target;
    walk.press_until = before.press_until; // What's pressed can only be let go of.
    walk.arrow = before.arrow;
    walk.next = before.press_until > time ? before.next
                                          : time + (before.selected ? 0 : SearchTime);
}

/// Presses the D-pad until menus are where they should go, one step after the other.
void CellInput::WalkMenus() {
    for (std::size_t i = 0; i < states.size(); ++i) {
        const Cell& menu = honeycomb.cells[i];
        if (menu.type != CellType::TouchMenu) {
            continue;
        }
        Walk& walk = memory[i].walk;
        if (!states[i].there) {
            walk = {};
            continue;
        }
        const std::optional<std::size_t> selected = FindSquare(i);
        if (selected && selected != walk.selected) {
            const bool was_known = walk.selected.has_value();
            walk.selected = selected;
            walk.tries = 0;
            walk.blocked = false;
            // Held for longer it could go on by itself.
            walk.press_until = std::min(walk.press_until, time);
            walk.next = was_known ? time + MacroGap : time;
        }
        if (!walk.target) {
            continue;
        }
        if (walk.selected == walk.target) {
            walk.target.reset();
            walk.press_until = std::min(walk.press_until, time);
            continue;
        }
        if (time < walk.next) {
            continue;
        }
        if (!walk.selected) {
            walk.target.reset(); // Nobody knows where it is.
            continue;
        }

        const auto columns = static_cast<std::size_t>(menu.columns);
        const std::size_t from_column = *walk.selected % columns;
        const std::size_t to_column = *walk.target % columns;
        const std::size_t from_row = *walk.selected / columns;
        const std::size_t to_row = *walk.target / columns;
        const bool across = from_column != to_column;
        const bool down = from_row != to_row;
        if (walk.tries >= MostTries) {
            if (walk.blocked || !across || !down) {
                walk.target.reset(); // It doesn't go there.
                continue;
            }
            walk.blocked = true;
            walk.tries = 0;
        }
        if (++walk.presses > 4 * menu.squares.size() + MostTries) {
            walk.target.reset(); // It goes in circles.
            continue;
        }
        if (across && !(walk.blocked && down)) {
            walk.arrow = to_column < from_column ? 2 : 3;
        } else {
            walk.arrow = to_row < from_row ? 0 : 1;
        }
        ++walk.tries;
        walk.press_until = time + PulseTime;
        walk.next = time + AnswerTime;
    }
}

// What's pressed and what's there -------------------------------------------------------------

void CellInput::FindPressed() {
    for (std::size_t i = 0; i < states.size(); ++i) {
        states[i].arrows.fill(false);
        Memory& mine = memory[i];
        mine.active.fill(false);
        if (honeycomb.cells[i].type == CellType::TouchMenu && time < mine.walk.press_until) {
            states[i].arrows[mine.walk.arrow] = true;
        }
        for (const Interaction& interaction : honeycomb.cells[i].interactions) {
            const auto kind = static_cast<std::size_t>(interaction.kind);
            mine.active[kind] =
                interaction.kind == InteractionKind::Toggle ? mine.on : mine.until[kind] > time;
        }
        // A trackpad's on-touch lasts until the ball stops.
        if (honeycomb.cells[i].type == CellType::TrackpadJoystick &&
            (mine.speed_x != 0 || mine.speed_y != 0) && Find(i, InteractionKind::Press)) {
            mine.active[static_cast<std::size_t>(InteractionKind::Press)] = true;
        }
    }
    for (const auto& [id, finger] : fingers) {
        if (finger.cell && finger.active) {
            memory[*finger.cell].active[static_cast<std::size_t>(*finger.active)] = true;
        }
        if (finger.held) {
            auto& active = memory[*finger.cell].active;
            active[static_cast<std::size_t>(InteractionKind::Drag)] = true;
            // A smart joystick, touch region or trackpad presses its buttons too while it's
            // touched.
            if (Find(*finger.cell, InteractionKind::Press)) {
                active[static_cast<std::size_t>(InteractionKind::Press)] = true;
            }
            continue;
        }
        // All that's below the finger, down to the first cell that really covers the place
        for (std::size_t i = states.size(); i-- > 0;) {
            const CellType type = honeycomb.cells[i].type;
            if (IsRegion(honeycomb.cells[i]) || !Hits(i, finger.x, finger.y, false) ||
                std::ranges::find(finger.ignored, i) != finger.ignored.end()) {
                continue;
            }
            if (type == CellType::DPad) {
                for (std::size_t arrow = 0; arrow < Arrows.size(); ++arrow) {
                    const Rect& rect = states[i].arrow_rects[arrow];
                    states[i].arrows[arrow] |=
                        rect.Grown(ArrowMargin(rect)).Contains(finger.x, finger.y);
                }
            } else if (finger.cell == i && finger.active) {
                // A double or triple tap takes the place of pressing it.
            } else if (Find(i, InteractionKind::Press) || type == CellType::TouchMenu) {
                memory[i].active[static_cast<std::size_t>(InteractionKind::Press)] = true;
                Remember(i, finger);
            }
            if (Hits(i, finger.x, finger.y, true)) {
                break;
            }
        }
    }
    for (std::size_t i = 0; i < states.size(); ++i) {
        states[i].pressed =
            memory[i].on || std::ranges::find(memory[i].active, true) != memory[i].active.end();
    }
}

void CellInput::FindWhatsThere() {
    enum class Answer : char { Unknown, No, Yes };
    std::array known{std::vector<Answer>(states.size()),
                     std::vector<Answer>(honeycomb.stacks.size())};
    const auto is_there = [&](Thing thing, const auto& self) -> bool {
        if (const Answer answer = known[thing.is_stack][thing.index]; answer != Answer::Unknown) {
            return answer == Answer::Yes;
        }
        const auto outer =
            thing.is_stack ? honeycomb.stacks[thing.index].parent : stack_of[thing.index];
        const ResolvedHook& hook = hooks[thing.is_stack][thing.index];
        const auto is_true = [&](const ResolvedCheck& check) {
            if (check.game_thing) {
                return IsSeen(check);
            }
            switch (check.kind) {
            case CheckKind::IsThere:
                return self(check.thing, self);
            case CheckKind::IsNotThere:
                return !self(check.thing, self);
            case CheckKind::IsPressed:
                return IsPressed(check.thing);
            case CheckKind::IsOn:
                return IsOn(check.thing.index);
            case CheckKind::IsOff:
                return !IsOn(check.thing.index);
            default:
                return false;
            }
        };
        bool there = IsLineTrue(hook.checks, is_true);
        there = there && (!outer || self(Thing{true, *outer}, self));
        if (!there && !thing.is_stack) {
            // A finger keeps its cell until it lifts, and one that slid there until it leaves.
            there =
                std::ranges::any_of(
                    fingers, [&](const auto& entry) { return entry.second.cell == thing.index; }) ||
                (states[thing.index].there &&
                 memory[thing.index].active[static_cast<std::size_t>(InteractionKind::Press)]);
        }
        known[thing.is_stack][thing.index] = there ? Answer::Yes : Answer::No;
        return there;
    };

    for (std::size_t i = 0; i < states.size(); ++i) {
        const bool there = is_there(Thing{false, i}, is_there);
        const bool appeared = there && !states[i].there;
        states[i].there = there;
        if (appeared) {
            // Nobody wanted to press what only just appeared below their finger.
            for (auto& [id, finger] : fingers) {
                if (finger.cell != i && Hits(i, finger.x, finger.y, false)) {
                    finger.ignored.push_back(i);
                }
            }
        }
        if (there) {
            continue;
        }
        Memory& mine = memory[i];
        mine.speed_x = mine.speed_y = 0;
        // A button that can't be reached anymore lets go. What only other cells look at stays.
        const Interaction* const toggle = Find(i, InteractionKind::Toggle);
        if (toggle && std::ranges::any_of(toggle->roots, [](const Root& root) {
                return root.kind == RootKind::Button || root.kind == RootKind::Touch ||
                       root.kind == RootKind::Shown;
            })) {
            mine.on = false;
        }
    }
    stacks_there.clear();
    for (std::size_t i = 0; i < honeycomb.stacks.size(); ++i) {
        stacks_there.push_back(is_there(Thing{true, i}, is_there));
    }
}

/// Returns whether that changed something.
bool CellInput::PullTriggers() {
    bool changed = false;
    for (ResolvedTrigger& trigger : triggers) {
        const bool is_true = IsTrue(trigger.hook);
        bool& on = memory[trigger.cell].on;
        if (is_true && !trigger.was_true && on != trigger.on) {
            on = trigger.on;
            changed = true;
        }
        trigger.was_true = is_true;
    }
    return changed;
}

// What that does ------------------------------------------------------------------------------

/// What only happens once, when an interaction or a step of a macro begins
void CellInput::StartRoots(const std::vector<Root>& roots) {
    for (const Root& root : roots) {
        if (root.kind == RootKind::TurnOn || root.kind == RootKind::TurnOff) {
            if (const auto thing = FindThing(honeycomb, root.cell); thing && !thing->is_stack) {
                memory[thing->index].on = root.kind == RootKind::TurnOn;
            }
        } else if (root.kind == RootKind::Macro &&
                   std::ranges::find(macros, &root.macro, &RunningMacro::steps) == macros.end()) {
            macros.push_back({&root.macro, 0, time});
            StartRoots(root.macro[0].roots);
        }
    }
}

void CellInput::RunMacros() {
    for (RunningMacro& macro : macros) {
        while (macro.step < macro.steps->size()) {
            const Step& step = (*macro.steps)[macro.step];
            const double end = macro.start + static_cast<double>(step.seconds) +
                               (step.roots.empty() ? 0 : MacroGap);
            if (time < end) {
                break;
            }
            macro.start = end;
            if (++macro.step < macro.steps->size()) {
                StartRoots((*macro.steps)[macro.step].roots);
            }
        }
    }
    std::erase_if(macros,
                  [](const RunningMacro& macro) { return macro.step >= macro.steps->size(); });
}

void CellInput::Send() {
    struct Touch {
        std::size_t owner;
        float x;
        float y;
    };
    // Several cells can have the same root, so this has to see all of them first.
    auto wanted = pressed;
    wanted.fill(false);
    std::vector<Touch> touches;
    const auto add = [&](const std::vector<Root>& roots, std::size_t owner, float x, float y,
                         const Rect& shown = {}) {
        for (const Root& root : roots) {
            if (root.kind == RootKind::Button) {
                wanted[static_cast<std::size_t>(root.button)] = true;
            } else if (root.kind == RootKind::Touch || root.kind == RootKind::Shown) {
                const Rect& section = root.kind == RootKind::Shown ? shown : root.touch;
                touches.push_back({owner, (section.x + x * section.width) / 320,
                                   (section.y + y * section.height) / 240});
            }
        }
    };

    std::array<float, 2> circle_pad{};
    std::array<float, 2> c_stick{};
    for (std::size_t i = 0; i < states.size(); ++i) {
        const State& state = states[i];
        const Memory& mine = memory[i];
        for (std::size_t arrow = 0; arrow < Arrows.size(); ++arrow) {
            wanted[static_cast<std::size_t>(Arrows[arrow])] |= state.arrows[arrow];
        }
        for (const Interaction& interaction : honeycomb.cells[i].interactions) {
            const auto kind = static_cast<std::size_t>(interaction.kind);
            if (mine.active[kind]) {
                add(interaction.roots, i * Kinds + kind, mine.finger_x, mine.finger_y,
                    honeycomb.cells[i].shows);
            }
            if (interaction.kind == InteractionKind::Drag && (state.x != 0 || state.y != 0)) {
                auto& stick =
                    interaction.roots[0].kind == RootKind::CirclePad ? circle_pad : c_stick;
                stick = {state.x, state.y};
            }
        }
    }
    for (const RunningMacro& macro : macros) {
        const Step& step = (*macro.steps)[macro.step];
        if (time < macro.start + static_cast<double>(step.seconds)) {
            add(step.roots, states.size() * Kinds, 0.5f, 0.5f);
        }
    }

    for (std::size_t i = 0; i < wanted.size(); ++i) {
        if (wanted[i] != pressed[i]) {
            SetButton(static_cast<Button>(i), wanted[i]);
        }
    }
    pressed = wanted;
    SetCirclePad(circle_pad[0], circle_pad[1]);
    SetCStick(c_stick[0], c_stick[1]);

    // The 3DS only knows one finger, so the first one counts. Before another one follows, the
    // screen is released, because it would look like sliding there otherwise.
    const auto owner = std::ranges::find_if(
        touches, [this](const Touch& touch) { return touch.owner == touch_owner; });
    if (owner != touches.end()) {
        TouchWithCell(owner->x, owner->y);
    } else if (touch_owner) {
        StopTouchWithCell();
        touch_owner.reset();
    } else if (!touches.empty()) {
        touch_owner = touches[0].owner;
        TouchWithCell(touches[0].x, touches[0].y);
    }
}

void CellInput::Update(double now) {
    time = std::max(time, now);
    DecideTaps();
    UpdateSticks(time - last_update.value_or(time));
    last_update = time;
    RunMacros();
    WalkMenus();

    // What begins can switch other cells on or off, and that can change what's there.
    for (int round = 0; round < 8; ++round) {
        std::vector<std::array<bool, Kinds>> old;
        for (const Memory& mine : memory) {
            old.push_back(mine.active);
        }
        FindPressed();
        bool changed = false;
        for (std::size_t i = 0; i < memory.size(); ++i) {
            for (const Interaction& interaction : honeycomb.cells[i].interactions) {
                const auto kind = static_cast<std::size_t>(interaction.kind);
                if (memory[i].active[kind] && !old[i][kind]) {
                    StartRoots(interaction.roots);
                    changed = true;
                }
            }
        }
        const auto before = states;
        FindWhatsThere();
        changed |= PullTriggers();
        if (!changed && before == states) {
            break;
        }
    }
    Send();
}

} // namespace Honeybee
