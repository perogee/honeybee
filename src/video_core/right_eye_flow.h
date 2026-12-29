// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <array>
#include <deque>
#include <memory>
#include <optional>
#include <span>
#include <unordered_map>
#include <vector>
#include "common/common_types.h"

namespace VideoCore {

/**
 * Finds the draws that only make the right eye's picture, also when they share command lists with
 * others, so they can be left out while only the left one is shown.
 *
 * It follows what is in the memory the GPU writes: every picture, depth buffer and copy there, and
 * what each was made from. What the screens show (other than the right eye), the CPU or vertices
 * read is needed, and so is everything it was made from. The rest that went to the right eye was
 * made for nothing. As that is only known afterwards, contents are left out once the same ones
 * (same place, layout and order in the frame) turned out like that several times in a row. It goes
 * on being followed while it's left out: if something needs it after all, it is made again, and
 * the picture with the gap isn't shown. Emulation thread only.
 */
class RightEyeFlow {
public:
    struct Range {
        PAddr start = 0;
        PAddr end = 0;
        bool operator==(const Range&) const = default;
    };
    struct Target {
        PAddr start = 0;
        u32 width = 0;
        u32 height = 0;
        u32 bytes = 0; ///< Of a pixel
        /// The rows a draw reaches, from the start; which way up they are doesn't matter.
        u32 first_row = 0;
        u32 last_row = 0;
        bool writes = true;    ///< Not just read, like by a depth test alone
        bool replaces = false; ///< Nothing of what was there stays.
        bool to_edge = true;   ///< Then, also at higher resolutions
        bool operator==(const Target&) const = default;
    };
    using Targets = std::array<std::optional<Target>, 2>; ///< Color and depth

    /// Turned off, nothing is followed or left out.
    void SetEnabled(bool enabled);
    /// Whether the game makes pictures for both eyes. If not, there's nothing to follow.
    bool Following() const {
        return enabled && frame < following_until;
    }
    /// Forgets everything: the memory has other contents now.
    void Reset();

    enum class Fate : u8 {
        Draw,
        LeaveOut,
        FillEdges, ///< What it replaces was left out, and would show at the edges.
    };
    /// A draw to these targets that reads these textures
    Fate OnDraw(const Targets& targets, std::span<const Range> textures);
    /// Returns whether to leave it out. With gaps, the destination's earlier contents stay too.
    bool OnCopy(Range source, Range dest, bool gaps);
    void OnFill(Range range);
    /// The CPU, or vertices, read it.
    void OnRead(Range range);
    /// The CPU writes it.
    void OnWrite(Range range);
    /// A screen's next picture. Returns whether something is missing in it, so that it shouldn't
    /// be shown.
    bool OnTopScreen(Range left, Range right);
    bool OnLowerScreen(Range picture);

private:
    struct Content;
    using ContentPtr = std::shared_ptr<Content>;
    struct Content {
        PAddr start = 0;
        u32 width = 0; ///< Of a picture, 0 for a copy
        u32 bytes = 0;
        u64 frame = 0;
        u64 key = 0; ///< The same in every frame
        bool needed = false;
        bool right = false;   ///< Something the right eye gets is made from it.
        bool skip = false;    ///< Expected to be for the right eye only
        bool missing = false; ///< Left out, or made from something that was
        std::vector<ContentPtr> sources;
    };
    struct Place {
        Range range;
        ContentPtr content;
    };
    struct History {
        u32 agreed = 0;      ///< Times in a row it was only for the right eye
        u32 wrong = 0;       ///< Times it was needed after all
        u64 last = 0;        ///< The last frame it was in
        u64 needed_in = 0;   ///< The last frame something needed it
        u64 drawn_until = 0; ///< After a wrong guess
    };

    /// Frames after which it's known what a picture was for
    static constexpr u64 SettledFrames = 3;
    static constexpr u32 AgreeingTimes = 3;
    /// How long it's still known what a picture was made from, should it be needed late
    static constexpr u64 KnownFrames = 60;
    /// Without new proof for that long, everything is drawn.
    static constexpr u64 ProofFrames = 12;
    /// After a wrong guess: nothing is left out, and not that one, for twice as long each time
    static constexpr u64 PauseFrames = 30;
    static constexpr u64 WrongFrames = 60;
    static constexpr u32 MaxWrong = 5;
    /// Without a picture for the right eye for that long, the game stopped making them.
    static constexpr u64 FollowFrames = 30;

    ContentPtr ContentOf(const Target& target, const std::vector<ContentPtr>& read);
    bool AnyMissing(Range range) const;
    ContentPtr NewContent(PAddr start, u32 width, u32 bytes, u64 lineage);
    void Remove(Range range);
    void AddSource(const ContentPtr& content, const ContentPtr& source);
    void Need(const ContentPtr& content);
    void ForRight(const ContentPtr& content);
    /// Whether something there was left out by a wrong guess. All of it is needed.
    bool NeedRange(Range range);
    bool OnScreen(Range range) const;
    void EndFrame();

    bool enabled = false;
    u64 frame = 1;
    u64 paused_until = 0;
    u64 wrong_until = 0;
    u64 following_until = 0;
    std::vector<Place> places;
    std::deque<ContentPtr> recent;  ///< Not settled yet, oldest first
    std::deque<ContentPtr> settled; ///< Still known with what they were made from
    std::unordered_map<u64, History> history;
    std::unordered_map<PAddr, u32> begun; ///< Contents begun at an address this frame
    /// The last pictures given to the screens: what goes there directly is seen.
    std::array<Range, 4> shown{};
    std::size_t next_top = 0;
    std::size_t next_lower = 0;

    /// The last few draws, as most are just like one of them. Any change makes them invalid.
    struct Known {
        Targets targets;
        std::vector<Range> textures;
        Fate fate = Fate::Draw;
    };
    std::array<Known, 4> known;
    std::size_t num_known = 0;
    std::size_t next_known = 0;
    void Changed() {
        num_known = 0;
        next_known = 0;
    }
};

} // namespace VideoCore
