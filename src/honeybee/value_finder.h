// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <array>
#include <atomic>
#include <cstddef>
#include <cstdint>
#include <future>
#include <map>
#include <memory>
#include <optional>
#include <span>
#include <utility>
#include <vector>
#include "common/common_types.h"
#include "honeybee/session.h"

// Finds out where a number that's on the screen is in the game's memory.
namespace Honeybee {

struct MemoryBlock {
    u32 address;
    std::span<const unsigned char> bytes;
};

/// What the game can write to, in the order of the addresses
class GameMemory {
public:
    GameMemory() = default;
    explicit GameMemory(std::vector<MemoryBlock> blocks);

    const std::vector<MemoryBlock>& GetBlocks() const {
        return blocks;
    }
    std::size_t GetSize() const {
        return size;
    }
    std::optional<u32> Read(u32 address, unsigned num_bytes = 4) const;

private:
    std::vector<MemoryBlock> blocks;
    std::size_t size = 0;
};

/// Looks for one number. Everything has to be called by the same thread.
class ValueFinder {
public:
    /**
     * @param places Where it was found before
     * @param never_shown Only Tell says what it is, so they're trusted until then.
     */
    explicit ValueFinder(std::vector<ValuePlace> places = {}, bool never_shown = false);
    ~ValueFinder();

    /// Looks at all of the memory at once. Otherwise Update does that bit by bit.
    void Search(const GameMemory& memory, const SeenNumber& seen);
    /// Needed for every frame. `seen` is empty if the number isn't on the screen.
    void Update(const GameMemory& memory, const SeenNumber& seen, double now);
    /**
     * For a number that's never on the screen: the player says what it is, while the game stands
     * still. It counts as if it had been on the screen for a while.
     */
    void Tell(const GameMemory& memory, int told);

    /// The number now, if it's known where it is. It doesn't have to be on the screen.
    std::optional<int> GetNumber() const {
        return number;
    }
    /// The best places that can also be found later. Empty until they're certain.
    const std::vector<ValuePlace>& GetPlaces() const {
        return best_places;
    }
    /// What digits that weren't known have to be
    const std::map<u64, int>& GetDigits() const {
        return digits;
    }

private:
    /// A place that had the number so far
    struct Candidate {
        ValuePlace place;
        u64 known = ~0ULL;         ///< Its digits for `looks`, 4 bits each. 15 = not known
        int right = 0;             ///< How many different numbers it had
        int proof = 0;             ///< How many digits were right that were known before
        int wrong = 0;             ///< How often it had another one
        int wrong_in_a_row = 0;    ///< The last ones of them
        double last_right = -1;    ///< When it last had the number that's shown
        bool was_found = false;    ///< Earlier, when the game ran before
        double same_since = 0;     ///< When it got the number it has now
        unsigned confirmed = 0;    ///< Digits in `known` that were right again, one bit each
        bool can_be_right = false; ///< It had a number that could be the one that's shown.
        bool counted = false;      ///< It had the number that's shown.
        bool has_trails = false;   ///< Someone looked for trails to it.
        bool has_moved = false;    ///< It was right at several addresses.
        u32 address = 0;           ///< Where it led to when it was last right
        std::optional<int> now{};
    };
    /// Where the number that was searched for was. Too many for Candidate
    struct Hit {
        std::vector<u32> addresses;
        bool too_many = false;
    };
    static constexpr std::size_t NumKinds = 6;
    using Hits = std::array<Hit, NumKinds>;
    using Pointers = std::vector<std::pair<u32, u32>>; ///< To, from

    void Step(const GameMemory& memory, const SeenNumber& now_seen, double now);
    void StartSearch(const SeenNumber& wanted);
    void SearchBytes(const GameMemory& memory, std::size_t num_bytes);
    void FinishSearch();
    void CheckHits(const GameMemory& memory);
    void StartNumber(const SeenNumber& next, double now);
    void EndNumber();
    void CountWrong(Candidate& candidate) const;
    void RemoveWrong();
    void RemoveSpare();
    void ReadCandidates(const GameMemory& memory, double now);
    void LookForTrails(const GameMemory& memory, double now);
    void AddTrails();
    void ChooseNumber();
    void ChoosePlaces();
    static int GetScore(const Candidate& candidate);
    static bool IsCertain(const Candidate& candidate);
    /// How many of the digits can only be right if the place is. The others aren't known yet.
    int CountProof(u64 known) const;
    bool HasSameDigits(const SeenNumber& other) const;
    /// Whether a number can be what's seen. Returns what's known about the digits then.
    std::optional<u64> Fits(int value, u64 known) const;

    std::vector<Candidate> candidates;
    std::vector<ValuePlace> best_places;
    std::optional<int> number;
    std::map<u64, int> digits;

    double shift = 0;      ///< Added to the time, for what Tell makes up
    double last_time = 0;  ///< With `shift`
    double last_given = 0; ///< Without it
    bool only_told = false;

    SeenNumber seen;                     ///< What's on the screen now
    SeenNumber last;                     ///< The last one that counted
    std::vector<std::size_t> seen_looks; ///< Of `seen`, as indexes of `looks`
    std::vector<u64> looks;
    unsigned known_digits = 0; ///< One bit for each that has a known look
    double seen_since = 0;
    double last_count = 0; ///< When the wrong ones were last counted
    int highest_seen = 0;
    bool counts = false; ///< `seen` was there long enough.

    std::optional<int> searched; ///< The number that's searched for, while it is
    std::size_t search_place = 0;
    Hits hits;
    bool has_hits = false;
    int tried = 0;            ///< How many numbers were on the screen since then
    std::size_t hit_kind = 0; ///< The next hit to compare with `seen`
    std::size_t hit_index = 0;
    int failures = 0;

    std::vector<u32> targets; ///< What trails are looked for
    Pointers pointers;
    std::size_t pointers_place = 0;
    double next_trails = 0;
    int trail_searches = 0;
    std::future<std::vector<std::pair<ValuePlace, u32>>> trails; ///< With their targets
    std::atomic_bool stop_trails{};
};

/**
 * Looks for what a bar shows: a value that's always the same part of a full one. Everything has to
 * be called by the same thread.
 */
class BarFinder {
public:
    /**
     * @param places Where it was found before
     * @param full What it was when the bar was full
     * @param precision How close what's drawn is to the value, from 0 to 1
     */
    BarFinder(std::vector<ValuePlace> places, float full, float precision);
    ~BarFinder();

    /// Needed for every frame. `level` is how full it's drawn, from 0 to 1, if it is.
    void Update(const GameMemory& memory, std::optional<float> level, double now);

    /// How full it is, if it's known where it is
    std::optional<float> GetLevel() const {
        return level;
    }
    /// Empty until they're certain
    const std::vector<ValuePlace>& GetPlaces() const {
        return best_places;
    }
    float GetFull() const {
        return best_full;
    }

private:
    struct Candidate {
        ValuePlace place;
        float lowest; ///< What a full bar can be
        float highest;
        int right = 0; ///< How many different levels it had
        int wrong = 0;
        int wrong_in_a_row = 0;
        bool was_found = false;
        bool has_trails = false;
        std::optional<double> now;
    };
    using Piece = std::unique_ptr<unsigned char[]>;

    void Judge(Candidate& candidate) const;
    void RemoveWrong();
    void FinishJudging(double now);
    void CopyMemory(const GameMemory& memory);
    void DropCopy();
    u32 LoadCopy(std::size_t place) const;
    void Compare(const GameMemory& memory);
    void LookForTrails(const GameMemory& memory);
    void Choose();
    bool IsCertain(const Candidate& candidate) const;

    std::vector<Candidate> candidates;
    std::vector<ValuePlace> best_places;
    float best_full = 0;
    std::optional<float> level;
    float precision;

    std::optional<float> seen; ///< What's drawn now
    double seen_since = 0;
    bool judged = false;  ///< Whether `seen` was compared with the candidates
    bool judging = false; ///< Still doing that
    std::size_t judge_next = 0;
    float judge_level = 0;
    bool judge_new = false;    ///< It's a level that's different from the last one.
    std::optional<float> last; ///< The last level that counted

    /**
     * Of the memory in pieces, from when it showed `copy_level`. They're kept apart and given back
     * a few at a time, because that takes a while.
     */
    std::vector<Piece> copy;
    std::vector<std::size_t> copy_sizes; ///< Of the memory's blocks, which have to stay the same
    bool has_copy = false;
    std::vector<Piece> spare;
    float copy_level = 0;
    double copy_time = 0;
    std::size_t copy_place = 0; ///< How much is copied, or compared
    bool copied = false;
    bool comparing = false;
    float compare_level = 0;
    int searches = 0;

    std::vector<u32> targets;
    std::vector<std::pair<u32, u32>> pointers;
    std::size_t pointers_place = 0;
    int trail_searches = 0;
    std::future<std::vector<std::pair<ValuePlace, u32>>> trails;
    std::atomic_bool stop_trails{};
};

} // namespace Honeybee
