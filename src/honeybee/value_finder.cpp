// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <bit>
#include <bitset>
#include <cmath>
#include <cstring>
#include <limits>
#include <numeric>
#include <set>
#include <unordered_set>
#include "honeybee/honeycomb.h"
#include "honeybee/value_finder.h"

namespace Honeybee {
namespace {

// Seconds. The screen can be a bit behind the memory, and sometimes it counts up slowly.
constexpr double ShortTime = 0.3;  ///< Numbers that are there for less don't count.
constexpr double LongTime = 3;     ///< How often a number that stays is compared again
constexpr double LateTime = 1.5;   ///< That long it can be wrong then.
constexpr double SteadyTime = 0.5; ///< Digits are only learned from numbers that stay for that.
constexpr double TrailsTime = 0.6; ///< After that trails to it are worth it.
constexpr double TrailsPause = 10;

// How much is done in one frame
constexpr std::size_t SearchBytesPerFrame = 768 * 1024;
constexpr std::size_t PointerBytesPerFrame = 512 * 1024;
constexpr std::size_t HitsPerFrame = 40000;

constexpr std::size_t MaxHits = 1500000;
constexpr std::size_t MaxCandidates = 5000;
constexpr std::size_t MaxLeaders = 64; ///< Of one kind
constexpr std::size_t MaxTargets = 16;
constexpr int MaxFailures = 4;
constexpr int MaxTrailSearches = 6;

// When a place is certain: so many numbers and digits have to be right.
constexpr int CertainNumbers = 3;
constexpr int CertainScore = 4;
constexpr int CertainScoreForDigits = 7; ///< If digits are only known from there
constexpr int MaxProof = 40;
constexpr int EnoughNumbers = 6; ///< After that the rest isn't needed anymore.

// Trails
constexpr u32 MaxFirstStep = 0x2000;
constexpr u32 MaxStep = 0x1000;
constexpr std::size_t MaxTrailLength = 4;
constexpr std::size_t MaxOpenEnds = 60000;
constexpr std::size_t EnoughTrails = 200;
constexpr std::size_t MaxTrails = 1500;

constexpr unsigned PageBits = 20;
constexpr std::size_t NumPages = 0x40000000 >> PageBits;

/// The game's own data. It's at the same place whenever the game runs.
constexpr bool IsFixed(u32 address) {
    return address >= 0x00100000 && address < 0x04000000;
}

bool CanBeFoundLater(const ValuePlace& place) {
    return !place.steps.empty() || IsFixed(place.address);
}

constexpr bool IsFraction(ValueKind kind) {
    return kind >= ValueKind::RoundedDown;
}

constexpr unsigned GetNumBytes(ValueKind kind) {
    return kind == ValueKind::Byte ? 1 : kind == ValueKind::Half ? 2 : 4;
}

/// The ones that are least likely to be right by chance come first.
constexpr std::array KindOrder{ValueKind::Word,    ValueKind::Half,      ValueKind::RoundedDown,
                               ValueKind::Rounded, ValueKind::RoundedUp, ValueKind::Byte};

std::optional<int> ToNumber(u32 bits, ValueKind kind) {
    if (!IsFraction(kind)) {
        return bits <= static_cast<u32>(MaxNumber) ? std::optional<int>{bits} : std::nullopt;
    }
    const double value = std::bit_cast<float>(bits);
    if (!(value >= 0 && value <= MaxNumber)) {
        return std::nullopt;
    }
    return static_cast<int>(kind == ValueKind::RoundedDown ? std::floor(value)
                            : kind == ValueKind::RoundedUp ? std::ceil(value)
                                                           : std::floor(value + 0.5));
}

u32 Load(const unsigned char* bytes, unsigned num_bytes) {
    u32 value = 0;
    std::memcpy(&value, bytes, num_bytes);
    return value;
}

std::optional<u32> Follow(const GameMemory& memory, const ValuePlace& place) {
    u32 address = place.address;
    for (const u32 step : place.steps) {
        const auto next = memory.Read(address);
        if (!next) {
            return std::nullopt;
        }
        address = *next + step;
    }
    return address;
}

std::optional<int> ReadNumber(const GameMemory& memory, u32 address, ValueKind kind) {
    const auto bits = memory.Read(address, GetNumBytes(kind));
    return bits ? ToNumber(*bits, kind) : std::nullopt;
}

/// The number, if all of its digits are known
std::optional<int> GetValue(const SeenNumber& seen) {
    if (seen.empty() || seen.size() > 9) {
        return std::nullopt;
    }
    int value = 0;
    for (const SeenDigit& digit : seen) {
        if (digit.value < 0) {
            return std::nullopt;
        }
        value = value * 10 + digit.value;
    }
    return value;
}

/**
 * Goes back from an address to the game's own data.
 * @param pointers Sorted
 */
std::vector<ValuePlace> FindTrails(const std::vector<std::pair<u32, u32>>& pointers, u32 target,
                                   const std::atomic_bool& stop) {
    struct End {
        u32 address;
        std::vector<u32> steps;
    };
    std::vector<ValuePlace> found;
    std::vector<End> ends{{target, {}}};
    std::unordered_set<u32> known{target};
    for (std::size_t length = 1; length <= MaxTrailLength && found.size() < EnoughTrails;
         ++length) {
        std::vector<End> next;
        for (const End& end : ends) {
            if (stop) {
                return {};
            }
            const u32 most = length == 1 ? MaxFirstStep : MaxStep;
            const u32 lowest = end.address > most ? end.address - most : 0;
            for (auto it = std::ranges::lower_bound(
                     pointers, lowest, {}, [](const auto& pointer) { return pointer.first; });
                 it != pointers.end() && it->first <= end.address; ++it) {
                std::vector<u32> steps{end.address - it->first};
                steps.insert(steps.end(), end.steps.begin(), end.steps.end());
                if (IsFixed(it->second)) {
                    found.push_back({it->second, std::move(steps), ValueKind::Word});
                } else if (next.size() < MaxOpenEnds && known.insert(it->second).second) {
                    next.push_back({it->second, std::move(steps)});
                }
            }
        }
        ends = std::move(next);
    }
    std::ranges::stable_sort(found, {}, [](const ValuePlace& place) {
        return std::pair{place.steps.size(),
                         std::accumulate(place.steps.begin(), place.steps.end(), 0ULL)};
    });
    return found;
}

/// What a bar can show: any number, or a fraction
std::optional<double> ReadBarValue(const GameMemory& memory, u32 address, ValueKind kind) {
    const auto bits = memory.Read(address, GetNumBytes(kind));
    if (!bits) {
        return std::nullopt;
    }
    if (kind != ValueKind::Float) {
        return *bits;
    }
    const double value = std::bit_cast<float>(*bits);
    return value >= 0 && value <= MaxNumber ? std::optional{value} : std::nullopt;
}

} // Anonymous namespace

// ---------------------------------------------------------------------------------------------

GameMemory::GameMemory(std::vector<MemoryBlock> blocks_) : blocks{std::move(blocks_)} {
    for (const MemoryBlock& block : blocks) {
        size += block.bytes.size();
    }
}

std::optional<u32> GameMemory::Read(u32 address, unsigned num_bytes) const {
    auto it = std::ranges::upper_bound(blocks, address, {}, &MemoryBlock::address);
    if (it == blocks.begin()) {
        return std::nullopt;
    }
    --it;
    const std::size_t place = address - it->address;
    if (place + num_bytes > it->bytes.size()) {
        return std::nullopt;
    }
    return Load(it->bytes.data() + place, num_bytes);
}

ValueFinder::ValueFinder(std::vector<ValuePlace> places, bool never_shown)
    : best_places{std::move(places)}, only_told{never_shown} {
    for (const ValuePlace& place : best_places) {
        candidates.push_back({.place = place, .was_found = true});
    }
}

ValueFinder::~ValueFinder() {
    stop_trails = true; // The future waits for it.
}

void ValueFinder::Search(const GameMemory& memory, const SeenNumber& wanted) {
    if (GetValue(wanted).value_or(0) == 0) {
        return; // Zeros are everywhere.
    }
    candidates.clear();
    best_places.clear();
    failures = 0;
    last = wanted;
    StartSearch(wanted);
    SearchBytes(memory, memory.GetSize());
}

void ValueFinder::StartSearch(const SeenNumber& wanted) {
    searched = GetValue(wanted);
    search_place = 0;
    hits = {};
    has_hits = false;
    tried = 1;
}

void ValueFinder::SearchBytes(const GameMemory& memory, std::size_t num_bytes) {
    const auto number_bits = static_cast<u32>(*searched);
    const u32 low = std::bit_cast<u32>(static_cast<float>(*searched - 1));
    const u32 high = std::bit_cast<u32>(static_cast<float>(*searched + 1));
    const bool can_be_half = number_bits <= 0xFFFF;
    const bool can_be_byte = number_bits <= 0xFF;

    const auto add = [&](ValueKind kind, u32 address) {
        Hit& hit = hits[static_cast<std::size_t>(kind)];
        if (hit.addresses.size() < MaxHits) {
            hit.addresses.push_back(address);
        } else {
            hit.too_many = true;
        }
    };
    const auto check_word = [&](u32 address, u32 word) {
        if (word == number_bits) {
            add(ValueKind::Word, address);
        }
        if (word - low <= high - low) {
            for (const ValueKind kind :
                 {ValueKind::RoundedDown, ValueKind::Rounded, ValueKind::RoundedUp}) {
                if (ToNumber(word, kind) == *searched) {
                    add(kind, address);
                }
            }
        }
        for (u32 i = 0; can_be_half && i < 4; i += 2) {
            if ((word >> (8 * i) & 0xFFFF) == number_bits) {
                add(ValueKind::Half, address + i);
            }
        }
        for (u32 i = 0; can_be_byte && i < 4; ++i) {
            if ((word >> (8 * i) & 0xFF) == number_bits) {
                add(ValueKind::Byte, address + i);
            }
        }
    };

    std::size_t begin = 0;
    std::size_t from = search_place;
    const std::size_t to = std::min(memory.GetSize(), search_place + num_bytes);
    for (const MemoryBlock& block : memory.GetBlocks()) {
        const std::size_t end = begin + block.bytes.size();
        if (from < end && from < to) {
            const unsigned char* const bytes = block.bytes.data();
            std::size_t i = from - begin;
            const std::size_t last_byte = std::min(end, to) - begin;
            // Most of the memory has nothing, so it's looked at in bigger pieces first.
            constexpr std::size_t piece = 16;
            for (; i + piece * 4 <= last_byte; i += piece * 4) {
                std::array<u32, piece> words;
                std::memcpy(words.data(), bytes + i, sizeof(words));
                u32 found = 0;
                for (const u32 word : words) {
                    found |= static_cast<u32>(word - low <= high - low) |
                             static_cast<u32>(word == number_bits) |
                             static_cast<u32>((word & 0xFFFF) == number_bits) |
                             static_cast<u32>(word >> 16 == number_bits);
                }
                if (can_be_byte) {
                    u8 found_byte = 0;
                    for (std::size_t k = 0; k < piece * 4; ++k) {
                        found_byte |= static_cast<u8>(bytes[i + k] == static_cast<u8>(number_bits));
                    }
                    found |= found_byte;
                }
                for (std::size_t k = 0; found != 0 && k < piece; ++k) {
                    check_word(block.address + static_cast<u32>(i + k * 4), words[k]);
                }
            }
            for (; i + 4 <= last_byte; i += 4) {
                check_word(block.address + static_cast<u32>(i), Load(bytes + i, 4));
            }
            from = std::min(end, to);
        }
        begin = end;
    }
    search_place = to;
    if (search_place >= memory.GetSize()) {
        FinishSearch();
    }
}

void ValueFinder::FinishSearch() {
    searched.reset();
    for (Hit& hit : hits) {
        if (hit.too_many) {
            hit = {};
        }
    }
    has_hits = true;
}

// ---------------------------------------------------------------------------------------------

bool ValueFinder::HasSameDigits(const SeenNumber& other) const {
    return std::ranges::equal(seen, other, {}, &SeenDigit::look, &SeenDigit::look);
}

std::optional<u64> ValueFinder::Fits(int value, u64 known) const {
    for (std::size_t i = seen.size(); i-- > 0;) {
        const auto digit = static_cast<u64>(value % 10);
        value /= 10;
        const std::size_t shift = 4 * seen_looks[i];
        const u64 expected = known >> shift & 15;
        if (seen[i].value >= 0 ? digit != static_cast<u64>(seen[i].value)
                               : expected != 15 && expected != digit) {
            return std::nullopt;
        }
        if (seen[i].value < 0 && expected == 15) {
            // No other letter can be the same digit, and numbers don't start with a 0.
            for (std::size_t k = 0; k < looks.size(); ++k) {
                if ((known >> (4 * k) & 15) == digit) {
                    return std::nullopt;
                }
            }
            if ((known_digits >> digit & 1) != 0 || (i == 0 && seen.size() > 1 && digit == 0)) {
                return std::nullopt;
            }
            known = (known & ~(15ULL << shift)) | digit << shift;
        }
    }
    return value == 0 && !seen.empty() ? std::optional{known} : std::nullopt;
}

int ValueFinder::GetScore(const Candidate& candidate) {
    // Only what leads to the number can still be right after it has moved.
    return std::min(candidate.proof, MaxProof) + (candidate.has_moved ? 3 : 0) -
           2 * candidate.wrong;
}

int ValueFinder::CountProof(u64 known) const {
    int count = 0;
    for (std::size_t i = 0; i < seen.size(); ++i) {
        const bool is_again =
            std::find(seen_looks.begin(), seen_looks.begin() + static_cast<std::ptrdiff_t>(i),
                      seen_looks[i]) != seen_looks.begin() + static_cast<std::ptrdiff_t>(i);
        const bool is_known =
            is_again || seen[i].value >= 0 || (known >> (4 * seen_looks[i]) & 15) != 15;
        count += is_known ? 1 : 0;
    }
    return count;
}

bool ValueFinder::IsCertain(const Candidate& candidate) {
    if (candidate.wrong_in_a_row > 1) {
        return false;
    }
    if (candidate.known != ~0ULL) {
        return candidate.right >= CertainNumbers && GetScore(candidate) >= CertainScoreForDigits;
    }
    return candidate.was_found
               ? candidate.right > candidate.wrong
               : candidate.right >= CertainNumbers && GetScore(candidate) >= CertainScore;
}

void ValueFinder::CountWrong(Candidate& candidate) const {
    ++candidate.wrong;
    ++candidate.wrong_in_a_row;
}

void ValueFinder::RemoveWrong() {
    std::erase_if(candidates, [](const Candidate& candidate) {
        return candidate.wrong_in_a_row > 2 || candidate.wrong > 1 + candidate.right / 4;
    });
}

void ValueFinder::RemoveSpare() {
    // Many trails lead to the same place. A few that were right often are enough.
    std::vector<Candidate> best;
    std::ranges::copy_if(candidates, std::back_inserter(best), [](const Candidate& candidate) {
        return CanBeFoundLater(candidate.place) && candidate.right >= EnoughNumbers &&
               candidate.wrong_in_a_row == 0;
    });
    if (best.size() > MaxValuePlaces) {
        const auto is_chosen = [this](const Candidate& candidate) {
            return std::ranges::find(best_places, candidate.place) != best_places.end();
        };
        std::ranges::stable_partition(best, is_chosen);
        best.resize(MaxValuePlaces);
        candidates = std::move(best);
    }
}

void ValueFinder::StartNumber(const SeenNumber& next, double now) {
    seen = next;
    seen_looks.clear();
    for (const SeenDigit& digit : seen) {
        const auto it = std::ranges::find(looks, digit.look);
        if (it == looks.end() && looks.size() == 16) {
            seen.clear();
            seen_looks.clear();
            break;
        }
        seen_looks.push_back(static_cast<std::size_t>(it - looks.begin()));
        if (it == looks.end()) {
            looks.push_back(digit.look);
        }
        known_digits |= digit.value >= 0 ? 1U << digit.value : 0;
    }
    seen_since = now;
    last_count = now;
    counts = false;
    hit_kind = 0;
    hit_index = 0;
    for (Candidate& candidate : candidates) {
        candidate.counted = false;
        candidate.can_be_right = false;
        candidate.last_right = -1;
    }
}

void ValueFinder::EndNumber() {
    if (!counts) {
        return;
    }
    for (Candidate& candidate : candidates) {
        if (!candidate.counted && !candidate.can_be_right) {
            CountWrong(candidate);
        }
    }
    RemoveWrong();
    RemoveSpare();
    last = seen;
}

void ValueFinder::CheckHits(const GameMemory& memory) {
    // The ones that had two different numbers are candidates.
    const int proof = CountProof(~0ULL);
    const bool has_unknown = proof < static_cast<int>(seen.size());
    if (proof == 0) {
        return;
    }
    std::set<std::pair<u32, ValueKind>> known;
    if (hit_kind < KindOrder.size()) {
        for (const Candidate& candidate : candidates) {
            if (candidate.place.steps.empty()) {
                known.emplace(candidate.place.address, candidate.place.kind);
            }
        }
    }
    for (std::size_t checked = 0; hit_kind < KindOrder.size() && checked < HitsPerFrame;
         ++checked) {
        const ValueKind kind = KindOrder[hit_kind];
        const auto& addresses = hits[static_cast<std::size_t>(kind)].addresses;
        // With digits that nobody knows, too many bytes are right by chance.
        if (hit_index >= addresses.size() || (has_unknown && kind == ValueKind::Byte)) {
            ++hit_kind;
            hit_index = 0;
            continue;
        }
        const u32 address = addresses[hit_index++];
        const auto value = ReadNumber(memory, address, kind);
        const auto fits = value ? Fits(*value, ~0ULL) : std::nullopt;
        if (fits && candidates.size() < MaxCandidates && !known.contains({address, kind})) {
            candidates.push_back({.place = {address, {}, kind},
                                  .known = *fits,
                                  .right = 2,
                                  .proof = static_cast<int>(last.size()) + proof,
                                  .last_right = seen_since,
                                  .counted = true,
                                  .address = address,
                                  .now = value});
        }
    }
}

void ValueFinder::ReadCandidates(const GameMemory& memory, double now) {
    for (Candidate& candidate : candidates) {
        if (seen.empty() && !CanBeFoundLater(candidate.place) && !only_told) {
            continue;
        }
        const auto address = Follow(memory, candidate.place);
        const auto before = candidate.now;
        candidate.now = address ? ReadNumber(memory, *address, candidate.place.kind) : std::nullopt;
        auto fits = candidate.now ? Fits(*candidate.now, candidate.known) : std::nullopt;
        for (const ValueKind smaller : {ValueKind::Half, ValueKind::Byte}) {
            // It may be smaller than it seemed, with something else next to it.
            if (counts && address && !fits && smaller < candidate.place.kind &&
                !IsFraction(candidate.place.kind)) {
                const auto value = ReadNumber(memory, *address, smaller);
                fits = value && *value > 0 ? Fits(*value, candidate.known) : std::nullopt;
                if (fits) {
                    candidate.place.kind = smaller;
                    candidate.now = value;
                }
            }
        }
        if (candidate.now != before) {
            candidate.same_since = now;
        }
        if (fits) {
            // The memory can already have the next number, so new digits have to wait.
            candidate.can_be_right = true;
            if (*fits == candidate.known ||
                now - std::max(candidate.same_since, seen_since) >= SteadyTime) {
                candidate.last_right = now;
            } else {
                continue;
            }
        }
        if (counts && !candidate.counted && candidate.last_right >= 0) {
            candidate.counted = true;
            candidate.wrong_in_a_row = 0;
            const bool is_new = !HasSameDigits(last) || candidate.right == 0;
            candidate.right += is_new ? 1 : 0;
            candidate.proof += is_new ? CountProof(candidate.known) : 0;
            for (const std::size_t look : seen_looks) {
                if (is_new && (candidate.known >> (4 * look) & 15) != 15) {
                    candidate.confirmed |= 1U << look;
                }
            }
            if (fits) {
                candidate.known = *fits;
                candidate.has_moved |= candidate.address != 0 && candidate.address != *address;
                candidate.address = *address;
            }
        }
    }
}

// ---------------------------------------------------------------------------------------------

void ValueFinder::LookForTrails(const GameMemory& memory, double now) {
    if (trails.valid()) {
        if (trails.wait_for(std::chrono::seconds{0}) == std::future_status::ready) {
            AddTrails();
        }
        return;
    }
    if (targets.empty()) {
        if (!counts || now - seen_since < TrailsTime || now < next_trails ||
            trail_searches >= MaxTrailSearches) {
            return;
        }
        int most = 2;
        for (const Candidate& candidate : candidates) {
            most = std::max(most, candidate.right);
        }
        std::vector<Candidate*> leaders;
        for (Candidate& candidate : candidates) {
            if (candidate.right == most && candidate.counted && candidate.last_right == now) {
                if (CanBeFoundLater(candidate.place)) {
                    return; // It isn't needed.
                }
                leaders.push_back(&candidate);
            }
        }
        if (leaders.empty()) {
            return;
        }
        for (const ValueKind kind : KindOrder) {
            if (std::ranges::count_if(leaders, [&](const Candidate* leader) {
                    return leader->place.kind == kind;
                }) > static_cast<std::ptrdiff_t>(MaxLeaders)) {
                continue;
            }
            for (Candidate* const leader : leaders) {
                if (leader->place.kind == kind && !leader->has_trails &&
                    targets.size() < MaxTargets) {
                    leader->has_trails = true;
                    if (std::ranges::find(targets, leader->place.address) == targets.end()) {
                        targets.push_back(leader->place.address);
                    }
                }
            }
        }
        next_trails = now + TrailsPause;
        pointers.clear();
        pointers_place = 0;
        trail_searches += targets.empty() ? 0 : 1;
        return;
    }

    // Everything that could be an address, a bit of the memory in each frame
    std::bitset<NumPages> pages;
    for (const MemoryBlock& block : memory.GetBlocks()) {
        for (std::size_t page = block.address >> PageBits;
             page < NumPages && page << PageBits < block.address + block.bytes.size(); ++page) {
            pages.set(page);
        }
    }
    std::size_t begin = 0;
    const std::size_t to = std::min(memory.GetSize(), pointers_place + PointerBytesPerFrame);
    for (const MemoryBlock& block : memory.GetBlocks()) {
        const std::size_t end = begin + block.bytes.size();
        for (std::size_t i = std::max(begin, pointers_place); i + 4 <= std::min(end, to); i += 4) {
            const u32 word = Load(block.bytes.data() + (i - begin), 4);
            if (word % 4 == 0 && word >> PageBits < NumPages && pages[word >> PageBits]) {
                pointers.emplace_back(word, block.address + static_cast<u32>(i - begin));
            }
        }
        begin = end;
    }
    pointers_place = to;
    if (pointers_place < memory.GetSize()) {
        return;
    }
    trails = std::async(std::launch::async, [this, from = std::move(pointers), targets = targets] {
        Pointers sorted = from;
        std::ranges::sort(sorted);
        std::vector<std::pair<ValuePlace, u32>> all;
        for (const u32 target : targets) {
            auto found = FindTrails(sorted, target, stop_trails);
            found.resize(std::min(found.size(), MaxTrails / targets.size()));
            for (ValuePlace& place : found) {
                all.emplace_back(std::move(place), target);
            }
        }
        return all;
    });
    pointers = {};
}

void ValueFinder::AddTrails() {
    const std::size_t num_old = candidates.size();
    for (auto& [place, target] : trails.get()) {
        const Candidate* best = nullptr;
        for (std::size_t i = 0; i < num_old; ++i) {
            const Candidate& candidate = candidates[i];
            if (candidate.place.steps.empty() && candidate.place.address == target &&
                (!best || std::ranges::find(KindOrder, candidate.place.kind) <
                              std::ranges::find(KindOrder, best->place.kind))) {
                best = &candidate;
            }
        }
        bool is_known = false;
        for (std::size_t i = 0; i < num_old && !is_known; ++i) {
            is_known = candidates[i].place.address == place.address &&
                       candidates[i].place.steps == place.steps;
        }
        if (best && !is_known) {
            // It has to show for itself that it's right.
            Candidate trail = *best;
            place.kind = best->place.kind;
            trail.place = std::move(place);
            trail.right = 2;
            trail.wrong = 0;
            candidates.push_back(std::move(trail));
        }
    }
    targets.clear();
}

// ---------------------------------------------------------------------------------------------

void ValueFinder::ChooseNumber() {
    // Only the best ones count. What isn't always right can be an old copy of the number.
    std::pair highest{false, std::numeric_limits<int>::min()};
    const auto rate = [](const Candidate& candidate) {
        return std::pair{CanBeFoundLater(candidate.place), GetScore(candidate)};
    };
    // What the player said last is all there is to go by then.
    const auto is_certain = [this](const Candidate& candidate) {
        return (IsCertain(candidate) && (!only_told || candidate.wrong_in_a_row == 0)) ||
               (only_told && candidate.was_found && candidate.wrong == 0);
    };
    for (const Candidate& candidate : candidates) {
        highest = is_certain(candidate) ? std::max(highest, rate(candidate)) : highest;
    }
    number.reset();
    int voters = 0;
    int votes = 0;
    for (const Candidate& candidate : candidates) {
        if (!is_certain(candidate) || rate(candidate) != highest) {
            continue;
        }
        ++voters;
        // Nobody sees whether it's right while it isn't on the screen. If it never is, the place
        // can only be trusted for now.
        const bool is_doubtful =
            seen.empty() &&
            (candidate.right < 10 * candidate.wrong ||
             (!only_told && (!highest.first || candidate.now.value_or(0) / 100 > highest_seen)));
        if (!candidate.now || is_doubtful) {
            continue;
        }
        if (votes > 0 && candidate.now != number) {
            number.reset(); // Then it's better to know nothing.
            return;
        }
        ++votes;
        number = candidate.now;
    }
    if (votes * 3 < voters * 2 || (number && !seen.empty() && !Fits(*number, ~0ULL))) {
        number.reset();
    }
    if (!number || !counts) {
        return;
    }
    for (const Candidate& candidate : candidates) {
        if (IsCertain(candidate) && candidate.counted && candidate.now == number &&
            candidate.wrong == 0 && Fits(*number, candidate.known)) {
            for (std::size_t i = 0; i < looks.size(); ++i) {
                if ((candidate.confirmed >> i & 1) != 0) {
                    digits[looks[i]] = static_cast<int>(candidate.known >> (4 * i) & 15);
                }
            }
            break;
        }
    }
}

void ValueFinder::ChoosePlaces() {
    std::vector<const Candidate*> certain;
    for (const Candidate& candidate : candidates) {
        if (IsCertain(candidate) && CanBeFoundLater(candidate.place)) {
            certain.push_back(&candidate);
        }
    }
    const auto still_there = std::ranges::count_if(best_places, [&](const ValuePlace& place) {
        return std::ranges::any_of(
            certain, [&](const Candidate* candidate) { return candidate->place == place; });
    });
    if (certain.empty() || (still_there > 0 && still_there * 2 >= std::ssize(best_places))) {
        return;
    }
    std::ranges::stable_sort(certain, {}, [](const Candidate* candidate) {
        const auto& steps = candidate->place.steps;
        return std::tuple{-GetScore(*candidate), steps.size(),
                          std::accumulate(steps.begin(), steps.end(), 0ULL)};
    });
    best_places.clear();
    // Ones that start somewhere else are better than more of the same.
    for (const bool only_new : {true, false}) {
        for (const Candidate* const candidate : certain) {
            const bool is_known =
                only_new ? std::ranges::find(best_places, candidate->place.address,
                                             &ValuePlace::address) != best_places.end()
                         : std::ranges::find(best_places, candidate->place) != best_places.end();
            if (!is_known && best_places.size() < MaxValuePlaces) {
                best_places.push_back(candidate->place);
            }
        }
    }
}

void ValueFinder::Update(const GameMemory& memory, const SeenNumber& now_seen, double now) {
    last_given = now;
    Step(memory, now_seen, now + shift);
}

void ValueFinder::Tell(const GameMemory& memory, int told) {
    // The digits look the same each time.
    constexpr u64 FirstLook = 0x7E11;
    SeenNumber number;
    for (const char letter : std::to_string(std::max(told, 0))) {
        number.push_back({FirstLook + static_cast<u64>(letter - '0'), letter - '0'});
    }
    only_told = true;
    if (candidates.empty() && !has_hits && !searched) {
        Search(memory, number);
    }
    const double start = last_time + LongTime;
    for (const double after : {0.0, ShortTime, SteadyTime, TrailsTime, LateTime, LongTime}) {
        Step(memory, number, start + after);
        while (searched) {
            SearchBytes(memory, memory.GetSize());
        }
        while (has_hits && hit_kind < KindOrder.size() && after >= SteadyTime &&
               !HasSameDigits(last)) {
            CheckHits(memory);
        }
    }
    // If none of them can be it, the number has moved somewhere else.
    if (!candidates.empty() && std::ranges::none_of(candidates, &Candidate::can_be_right)) {
        Search(memory, number);
    }
    // Real time goes on from here.
    shift = std::max(shift, last_time + LongTime - last_given);
}

void ValueFinder::Step(const GameMemory& memory, const SeenNumber& now_seen, double now) {
    last_time = std::max(last_time, now);
    if (now_seen != seen) {
        EndNumber();
        StartNumber(now_seen, now);
    }
    const bool is_number = !seen.empty();
    if (is_number && !counts && now - seen_since >= ShortTime) {
        counts = true;
        tried += HasSameDigits(last) ? 0 : 1;
        highest_seen = std::max(highest_seen, GetValue(seen).value_or(0));
    }

    if (searched) {
        if (GetValue(seen) == searched) {
            SearchBytes(memory, SearchBytesPerFrame);
        } else {
            searched.reset();
        }
    } else if (has_hits && now - seen_since >= SteadyTime && !HasSameDigits(last)) {
        CheckHits(memory);
    }

    ReadCandidates(memory, now);
    if (counts && now - last_count >= LongTime) {
        last_count = now;
        for (Candidate& candidate : candidates) {
            if (candidate.last_right < now - LateTime && candidate.right < 4) {
                CountWrong(candidate);
            }
        }
        RemoveWrong();
    }
    LookForTrails(memory, now);
    ChooseNumber();
    ChoosePlaces();

    const int most =
        candidates.empty() ? 0 : std::ranges::max(candidates, {}, &Candidate::right).right;
    if (has_hits && tried > 3 && (most >= 3 || most < tried - 2)) {
        // Either they aren't needed anymore, or it wasn't among them.
        if (most < tried - 2 && most < 3) {
            candidates.clear();
            ++failures;
        }
        hits = {};
        has_hits = false;
    }
    if (candidates.empty() && !has_hits && !searched && counts && failures < MaxFailures &&
        GetValue(seen).value_or(0) > 0) {
        last = seen;
        StartSearch(seen);
    }
}

// Bars ----------------------------------------------------------------------------------------

namespace {

constexpr std::size_t MaxBarCandidates = 40000;
constexpr std::size_t CopyBytesPerFrame = 1536 * 1024;
constexpr std::size_t CompareBytesPerFrame = 384 * 1024;
constexpr int MaxBarSearches = 20;
constexpr float SmallestFull = 2; ///< Of a whole number
constexpr float SmallestFullFraction = 0.01f;
constexpr float CoarseFull = 20;
constexpr float CoarsePrecision = 0.02f;

/// Only one bar at a time keeps a copy of the whole memory. Only the game's thread changes it.
int g_bar_copies = 0;
constexpr double CopyLife = 60; ///< Then another bar can have a turn.
constexpr std::size_t JudgedPerFrame = 2000;
constexpr std::size_t CopyPiece = 1024 * 1024;
constexpr auto CompareTime = std::chrono::microseconds{750}; ///< In one frame
constexpr std::size_t CheckTimeEvery = 16 * 1024;            ///< Bytes

/// What a full bar has to be, if `value` is drawn as `level`. Empty if it can't be.
std::optional<std::pair<float, float>> FullFor(double value, float level, float precision) {
    if (level <= 2 * precision || value <= 0) {
        return std::nullopt;
    }
    return std::pair{static_cast<float>(value / (level + precision)),
                     static_cast<float>(value / std::max(level - precision, precision))};
}

} // Anonymous namespace

BarFinder::BarFinder(std::vector<ValuePlace> places, float full, float precision_)
    : precision{std::clamp(precision_, 0.002f, 0.05f)} {
    if (full > 0) {
        best_places = std::move(places);
        best_full = full;
        for (const ValuePlace& place : best_places) {
            candidates.push_back({.place = place,
                                  .lowest = full * 0.98f,
                                  .highest = full * 1.02f,
                                  .was_found = true,
                                  .now = {}});
        }
    }
}

BarFinder::~BarFinder() {
    stop_trails = true;
    DropCopy();
}

void BarFinder::DropCopy() {
    if (has_copy) {
        --g_bar_copies;
    }
    has_copy = comparing = copied = false;
    for (Piece& piece : copy) {
        if (piece) {
            spare.push_back(std::move(piece));
        }
    }
    copy.clear();
    copy_sizes.clear();
}

u32 BarFinder::LoadCopy(std::size_t place) const {
    const unsigned char* const piece = copy[place / CopyPiece].get();
    if (place % CopyPiece + 4 <= CopyPiece) {
        return Load(piece + place % CopyPiece, 4);
    }
    u32 word = 0;
    for (std::size_t i = 0; i < 4; ++i) {
        word |= u32{copy[(place + i) / CopyPiece][(place + i) % CopyPiece]} << (8 * i);
    }
    return word;
}

bool BarFinder::IsCertain(const Candidate& candidate) const {
    if (candidate.wrong_in_a_row > 0) {
        return false;
    }
    // Small numbers are often right by chance.
    // Small numbers and short bars are often right by chance.
    const int needed = 4 + (precision > CoarsePrecision ? 1 : 0) +
                       (candidate.place.kind != ValueKind::Float && candidate.highest < CoarseFull);
    return candidate.was_found ? candidate.right > candidate.wrong
                               : candidate.right >= needed + 4 * candidate.wrong;
}

void BarFinder::Update(const GameMemory& memory, std::optional<float> now_seen, double now) {
    const bool changed = now_seen.has_value() != seen.has_value() ||
                         (now_seen && std::abs(*now_seen - *seen) > precision / 2);
    if (changed) {
        seen = now_seen;
        seen_since = now;
        judged = false;
    }
    if (changed && judging) {
        // What's left can't be judged with what the memory has now.
        judging = false;
        RemoveWrong();
    }
    // Bars often move for a moment before they show the value.
    const bool steady = seen && now - seen_since >= SteadyTime;
    if (steady && !judged && !comparing && !judging) {
        judged = judging = true;
        judge_next = 0;
        judge_level = *seen;
        judge_new = !last || std::abs(*seen - *last) > 2 * precision;
    }
    const auto read = [&memory](Candidate& candidate) {
        const auto address = Follow(memory, candidate.place);
        candidate.now =
            address ? ReadBarValue(memory, *address, candidate.place.kind) : std::nullopt;
    };
    for (Candidate& candidate : candidates) {
        if (IsCertain(candidate)) {
            read(candidate);
        }
    }
    if (judging) {
        // There can be many, so it takes a few frames.
        const std::size_t end = std::min(candidates.size(), judge_next + JudgedPerFrame);
        for (; judge_next < end; ++judge_next) {
            read(candidates[judge_next]);
            Judge(candidates[judge_next]);
        }
        if (judge_next >= candidates.size()) {
            judging = false;
            FinishJudging(now);
        }
    }
    if (copied && !comparing && now - copy_time > CopyLife) {
        DropCopy();
    }
    for (int i = 0; i < 2 && !spare.empty(); ++i) {
        spare.pop_back();
    }
    if (has_copy && !copied) {
        CopyMemory(memory);
    } else if (comparing) {
        Compare(memory);
    }
    LookForTrails(memory);
    Choose();
}

void BarFinder::Judge(Candidate& candidate) const {
    const float shown = judge_level;
    const auto range = candidate.now ? FullFor(*candidate.now, shown, precision) : std::nullopt;
    const bool empty = shown <= 2 * precision;
    const bool fits =
        empty ? candidate.now && *candidate.now <= candidate.highest * (shown + precision)
              : range && range->first <= candidate.highest && range->second >= candidate.lowest;
    if (fits) {
        if (range) {
            candidate.lowest = std::max(candidate.lowest, range->first);
            candidate.highest = std::min(candidate.highest, range->second);
        }
        candidate.right += judge_new ? 1 : 0;
        candidate.wrong_in_a_row = 0;
    } else {
        ++candidate.wrong;
        ++candidate.wrong_in_a_row;
    }
}

void BarFinder::RemoveWrong() {
    std::erase_if(candidates, [](const Candidate& candidate) {
        return candidate.wrong_in_a_row > 1 || candidate.wrong > 1 + candidate.right / 4;
    });
}

void BarFinder::FinishJudging(double now) {
    const float shown = judge_level;
    RemoveWrong();
    if (judge_new) {
        last = shown;
    }

    // Finding them needs two levels that are different enough.
    if (shown <= 4 * precision) {
        return;
    }
    if (candidates.empty() && !has_copy && searches < MaxBarSearches && g_bar_copies == 0) {
        ++g_bar_copies;
        copy_level = shown;
        copy_time = now;
        copy_place = 0;
        copied = false;
        has_copy = true;
    } else if (copied && !comparing && std::abs(shown - copy_level) > 4 * precision) {
        comparing = true;
        compare_level = shown;
        copy_place = 0;
        candidates.reserve(MaxBarCandidates); // Growing it later would take a while.
    }
}

void BarFinder::CopyMemory(const GameMemory& memory) {
    std::vector<std::size_t> sizes;
    for (const MemoryBlock& block : memory.GetBlocks()) {
        sizes.push_back(block.bytes.size());
    }
    if (copy_sizes.empty()) {
        copy_sizes = sizes;
        copy.resize((memory.GetSize() + CopyPiece - 1) / CopyPiece);
    } else if (sizes != copy_sizes) {
        DropCopy(); // The game has changed what it uses.
        return;
    }
    std::size_t begin = 0;
    const std::size_t to = std::min(memory.GetSize(), copy_place + CopyBytesPerFrame);
    for (const MemoryBlock& block : memory.GetBlocks()) {
        const std::size_t end = begin + block.bytes.size();
        for (std::size_t place = std::max(copy_place, begin); place < std::min(end, to);) {
            Piece& piece = copy[place / CopyPiece];
            if (!piece) {
                piece = std::make_unique_for_overwrite<unsigned char[]>(CopyPiece);
            }
            const std::size_t length =
                std::min(std::min(end, to) - place, CopyPiece - place % CopyPiece);
            std::memcpy(piece.get() + place % CopyPiece, block.bytes.data() + (place - begin),
                        length);
            place += length;
        }
        begin = end;
    }
    copy_place = to;
    copied = copy_place >= memory.GetSize();
}

void BarFinder::Compare(const GameMemory& memory) {
    const auto started = std::chrono::steady_clock::now();
    std::size_t begin = 0;
    std::size_t to = std::min(memory.GetSize(), copy_place + CompareBytesPerFrame);
    const float before = copy_level;
    const float after = compare_level;
    const auto add = [&](u32 address, ValueKind kind, double old_value, double value) {
        if (old_value == value || candidates.size() >= MaxBarCandidates) {
            return;
        }
        // Most can't be it. This is quicker to see than what's below.
        if (std::abs(old_value * after - value * before) > 1.5 * precision * (old_value + value)) {
            return;
        }
        const auto first = FullFor(old_value, before, precision);
        const auto second = FullFor(value, after, precision);
        if (!first || !second) {
            return;
        }
        const float lowest = std::max(first->first, second->first);
        const float highest = std::min(first->second, second->second);
        const float smallest = kind == ValueKind::Float ? SmallestFullFraction : SmallestFull;
        if (lowest <= highest && highest >= smallest) {
            candidates.push_back({.place = {address, {}, kind},
                                  .lowest = std::max(lowest, smallest),
                                  .highest = highest,
                                  .right = 2,
                                  .now = value});
        }
    };
    std::vector<std::size_t> sizes;
    for (const MemoryBlock& block : memory.GetBlocks()) {
        sizes.push_back(block.bytes.size());
    }
    if (sizes != copy_sizes) {
        DropCopy();
        return;
    }
    for (const MemoryBlock& block : memory.GetBlocks()) {
        const std::size_t end = begin + block.bytes.size();
        if (copy_place < end && begin < to) {
            const unsigned char* const now_bytes = block.bytes.data();
            std::size_t i = (std::max(copy_place, begin) - begin) / 4 * 4;
            const std::size_t last_byte = std::min(end, to) - begin;
            for (; i + 4 <= last_byte; i += 4) {
                // Where much has changed, it takes longer. The rest waits for the next frame.
                if (i % CheckTimeEvery == 0 && begin + i > copy_place &&
                    std::chrono::steady_clock::now() - started > CompareTime) {
                    to = begin + i;
                    break;
                }
                const u32 old_word = LoadCopy(begin + i);
                const u32 word = Load(now_bytes + i, 4);
                if (old_word == word) {
                    continue; // Most of it
                }
                const auto address = block.address + static_cast<u32>(i);
                add(address, ValueKind::Word, old_word, word);
                const float old_float = std::bit_cast<float>(old_word);
                const float new_float = std::bit_cast<float>(word);
                if (std::isfinite(old_float) && std::isfinite(new_float) && old_float > 1e-6f &&
                    new_float > 1e-6f) {
                    add(address, ValueKind::Float, old_float, new_float);
                }
                for (u32 k = 0; k < 4; k += 2) {
                    add(address + k, ValueKind::Half, old_word >> (8 * k) & 0xFFFF,
                        word >> (8 * k) & 0xFFFF);
                }
                for (u32 k = 0; k < 4; ++k) {
                    add(address + k, ValueKind::Byte, old_word >> (8 * k) & 0xFF,
                        word >> (8 * k) & 0xFF);
                }
            }
        }
        begin = end;
        if (begin >= to) {
            break;
        }
    }
    copy_place = to;
    if (candidates.size() >= MaxBarCandidates) {
        // Too much changes like that. A later pair of levels may do better.
        candidates.clear();
        DropCopy();
        ++searches;
        return;
    }
    if (copy_place >= memory.GetSize()) {
        DropCopy();
        ++searches;
        last = compare_level;
    }
}

void BarFinder::LookForTrails(const GameMemory& memory) {
    if (trails.valid()) {
        if (trails.wait_for(std::chrono::seconds{0}) != std::future_status::ready) {
            return;
        }
        const std::size_t num_old = candidates.size();
        for (auto& [place, target] : trails.get()) {
            for (std::size_t i = 0; i < num_old; ++i) {
                if (candidates[i].place.steps.empty() && candidates[i].place.address == target) {
                    Candidate trail = candidates[i];
                    place.kind = trail.place.kind;
                    trail.place = std::move(place);
                    // It leads there now. A trail that only does by chance won't later.
                    trail.has_trails = true;
                    candidates.push_back(std::move(trail));
                    break;
                }
            }
        }
        targets.clear();
        return;
    }
    if (targets.empty()) {
        if (trail_searches >= MaxTrailSearches) {
            return;
        }
        for (Candidate& candidate : candidates) {
            if (IsCertain(candidate) && !candidate.has_trails && targets.size() < MaxTargets) {
                if (CanBeFoundLater(candidate.place)) {
                    targets.clear();
                    return; // They aren't needed.
                }
                candidate.has_trails = true;
                targets.push_back(candidate.place.address);
            }
        }
        pointers.clear();
        pointers_place = 0;
        trail_searches += targets.empty() ? 0 : 1;
        return;
    }
    std::bitset<NumPages> pages;
    for (const MemoryBlock& block : memory.GetBlocks()) {
        for (std::size_t page = block.address >> PageBits;
             page < NumPages && page << PageBits < block.address + block.bytes.size(); ++page) {
            pages.set(page);
        }
    }
    std::size_t begin = 0;
    const std::size_t to = std::min(memory.GetSize(), pointers_place + PointerBytesPerFrame);
    for (const MemoryBlock& block : memory.GetBlocks()) {
        const std::size_t end = begin + block.bytes.size();
        for (std::size_t i = std::max(begin, pointers_place); i + 4 <= std::min(end, to); i += 4) {
            const u32 word = Load(block.bytes.data() + (i - begin), 4);
            if (word % 4 == 0 && word >> PageBits < NumPages && pages[word >> PageBits]) {
                pointers.emplace_back(word, block.address + static_cast<u32>(i - begin));
            }
        }
        begin = end;
    }
    pointers_place = to;
    if (pointers_place < memory.GetSize()) {
        return;
    }
    trails = std::async(std::launch::async, [this, from = std::move(pointers), targets = targets] {
        auto sorted = from;
        std::ranges::sort(sorted);
        std::vector<std::pair<ValuePlace, u32>> all;
        for (const u32 target : targets) {
            auto found = FindTrails(sorted, target, stop_trails);
            found.resize(std::min(found.size(), MaxTrails / targets.size()));
            for (ValuePlace& place : found) {
                all.emplace_back(std::move(place), target);
            }
        }
        return all;
    });
    pointers = {};
}

void BarFinder::Choose() {
    level.reset();
    int most = 0;
    for (const Candidate& candidate : candidates) {
        most = IsCertain(candidate)
                   ? std::max(most, candidate.right + (candidate.was_found ? 3 : 0))
                   : most;
    }
    int voters = 0;
    int votes = 0;
    std::optional<float> found;
    for (const Candidate& candidate : candidates) {
        if (!IsCertain(candidate) || candidate.right + (candidate.was_found ? 3 : 0) != most) {
            continue;
        }
        ++voters;
        if (!candidate.now) {
            continue;
        }
        const auto full = (candidate.lowest + candidate.highest) / 2;
        const float now = std::clamp(static_cast<float>(*candidate.now / full), 0.0f, 1.0f);
        if (found && std::abs(*found - now) > precision) {
            return; // Then it's better to know nothing.
        }
        found = found.value_or(now);
        ++votes;
    }
    if (votes * 3 >= voters * 2) {
        level = found;
    }

    // What can be found later
    std::vector<ValuePlace> places;
    float full = 0;
    for (const Candidate& candidate : candidates) {
        if (IsCertain(candidate) && CanBeFoundLater(candidate.place) &&
            places.size() < MaxValuePlaces &&
            std::ranges::find(places, candidate.place) == places.end()) {
            places.push_back(candidate.place);
            full = full > 0 ? full : (candidate.lowest + candidate.highest) / 2;
        }
    }
    if (!places.empty()) {
        best_places = std::move(places);
        best_full = full;
    }
}

} // namespace Honeybee
