// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <array>
#include <deque>
#include <map>
#include <optional>
#include <string>
#include <utility>
#include <vector>
#include "honeybee/honeycomb.h"

namespace Honeybee {

/**
 * Turns fingers on cells into the game's input. Fingers can slide from button to button; one that
 * started in a region, like a stick's, stays there.
 *
 * All times are in seconds, from any clock. Besides the fingers' calls it needs Tick about as
 * often as the phone draws, because some things go on without a finger.
 */
class CellInput {
public:
    /// What's needed to draw a cell.
    struct State {
        bool there{};
        Rect rect;
        bool pressed{};               ///< Or switched on
        std::array<bool, 4> arrows{}; ///< D-pads: up, down, left, right
        std::array<Rect, 4> arrow_rects{};
        float x{}; ///< Sticks, -1 to 1, y up
        float y{};
        std::optional<Rect> joystick; ///< A smart joystick that's being used
        bool operator==(const State&) const = default;
    };

    /// Forgets everything.
    void SetHoneycomb(const Honeycomb& honeycomb, const Sheet& sheet);
    const Honeycomb& GetHoneycomb() const {
        return honeycomb;
    }

    /// `finger` is any number that stays the same until the finger lifts.
    void Down(std::uintptr_t finger, float x, float y, double now);
    void Move(std::uintptr_t finger, float x, float y, double now);
    /// @param cancelled The phone took the finger away, so this isn't a tap.
    void Up(std::uintptr_t finger, double now, bool cancelled = false);
    void Tick(double now);

    // These two don't tell the game, for when something else has released its buttons.

    /// Forgets fingers and whatever is going on, but not what's switched on.
    void LetGo();
    /// Forgets that as well.
    void Reset();

    /// The names of cells that are switched on, and a way to bring that back after SetHoneycomb
    std::vector<std::string> GetSwitchedOn() const;
    void SwitchOn(const std::vector<std::string>& names);

    /// What a GameThingReader found out. What's there changes right away, also without Tick.
    void SetGameReadings(const std::vector<GameReading>& readings);

    /// Whether a touch there is for a cell.
    bool IsOnCell(float x, float y) const;

    const std::vector<State>& GetStates() const {
        return states;
    }
    const std::vector<bool>& GetStacksThere() const {
        return stacks_there;
    }

private:
    static constexpr std::size_t Kinds = static_cast<std::size_t>(InteractionKind::Count);

    struct Sample {
        double time;
        float x;
        float y;
    };
    struct Finger {
        float x;
        float y;
        float start_x;
        float start_y;
        double start;
        std::optional<std::size_t> cell; ///< The one it started on, until it leaves that
        bool held;                       ///< That cell is a region, so it can't leave.
        bool moved;                      ///< Too far for taps
        bool swiped;
        std::optional<InteractionKind> active; ///< Goes on until the finger lifts
        std::vector<std::size_t> ignored;      ///< Cells that appeared below it
        std::deque<Sample> samples;
    };
    struct ResolvedCheck {
        Thing thing;
        std::optional<std::size_t> game_thing; ///< Instead of a thing
        CheckKind kind;
        int number;
        bool or_before;
    };
    struct ResolvedHook {
        std::vector<ResolvedCheck> checks;
    };
    struct ResolvedTrigger {
        std::size_t cell;
        bool on;
        ResolvedHook hook;
        bool was_true; ///< It only does something at the moment that changes.
    };
    /// Of a touch menu, on the way to a square
    struct Walk {
        std::optional<std::size_t> selected; ///< Where the game's menu was seen last
        std::optional<std::size_t> target;
        std::size_t arrow = 0;   ///< Up, down, left, right
        double press_until = 0;  ///< For that arrow
        double next = 0;         ///< When it goes on if nothing changes
        int tries = 0;           ///< In that direction, without going anywhere
        bool blocked = false;    ///< The direction that would come first doesn't work here.
        std::size_t presses = 0; ///< Since the square was touched
    };
    struct Memory {
        bool on{};
        Walk walk{};
        int taps{};
        double decide_at{}; ///< When it's clear how many taps it is. 0 = nothing to decide
        std::array<double, Kinds> until{}; ///< For interactions that are over right away
        std::array<bool, Kinds> active{};
        float finger_x{}; ///< The last finger's place in the cell, 0 to 1
        float finger_y{};
        float speed_x{}; ///< Of the trackball. 1 is a full push.
        float speed_y{};
        float base_x{}; ///< Middle of the joystick
        float base_y{};
    };
    /// When a touch menu's game menu is at a square
    struct ResolvedSquare {
        ResolvedHook hook;
        /// How far from its place what the hook is about can be. Without a number it can be
        /// anywhere, because nothing in the other squares looks the same.
        std::optional<float> reach;
    };
    struct RunningMacro {
        const std::vector<Step>* steps;
        std::size_t step;
        double start;
    };

    bool IsIdle(std::size_t cell) const;
    const Interaction* Find(std::size_t cell, InteractionKind kind) const;
    /// A touch region whose double tap switches something
    bool TapToggles(std::size_t cell) const;
    bool Hits(std::size_t cell, float x, float y, bool exactly) const;
    bool IsOn(std::size_t cell) const;
    bool IsPressed(Thing thing) const;
    /// For game things. Until something is known, everything is wrong.
    bool IsSeen(const ResolvedCheck& check) const;
    bool IsTrue(const ResolvedHook& hook) const;
    void Remember(std::size_t cell, const Finger& finger);
    void Pulse(std::size_t cell, InteractionKind kind);

    void Update(double now);
    void DecideTaps();
    void UpdateSticks(double passed);
    void RollBall(const Cell& cell, Memory& ball, const Finger* finger, double passed) const;
    void ResolveSquares();
    std::optional<std::size_t> FindSquare(std::size_t cell) const;
    void GoTo(std::size_t cell, float x, float y);
    void WalkMenus();
    void FindPressed();
    void FindWhatsThere();
    bool PullTriggers();
    void StartRoots(const std::vector<Root>& roots);
    void RunMacros();
    void Send();

    Honeycomb honeycomb;
    float scale = 1;
    std::vector<State> states;
    std::vector<Memory> memory;
    std::array<std::vector<ResolvedHook>, 2> hooks; ///< Of cells and of stacks
    std::vector<ResolvedTrigger> triggers;
    std::vector<std::vector<ResolvedSquare>> squares; ///< Of each cell
    std::vector<bool> stacks_there;
    std::vector<GameReading> game_readings;
    std::vector<std::optional<std::size_t>> stack_of;
    std::map<std::uintptr_t, Finger> fingers;
    std::vector<RunningMacro> macros;
    double time{};
    std::optional<double> last_update;

    // What the game was told
    std::array<bool, static_cast<std::size_t>(Button::Count)> pressed{};
    std::optional<std::size_t> touch_owner;
};

} // namespace Honeybee
