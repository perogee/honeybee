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
#include <boost/container/static_vector.hpp>
#include "common/common_types.h"
#include "common/math_util.h"

namespace VideoCore {

/**
 * Finds the draws that only make the right eye's picture, also when they share command lists with
 * others, so they can be left out while only the left one is shown.
 *
 * It follows what is in the memory the GPU writes: every picture, depth buffer and copy there, and
 * what each was made from. What the screens show (other than the right eye), the CPU or vertices
 * read is needed, and so is everything it was made from. The rest that went to the right eye was
 * made for nothing. As that is only known afterwards, contents are left out once the same ones
 * (same place, layout and order in the frame) turned out like that several times in a row. That
 * can also be a part of them, some of their rows, like if both eyes share one picture. It goes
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
        /// The rows a draw reaches, in the order they have in memory
        u32 first_row = 0;
        u32 last_row = 0;
        bool writes = true;    ///< Not just read, like by a depth test alone
        bool replaces = false; ///< Nothing of what was there stays.
        bool to_edge = true;   ///< Then, also at higher resolutions
        bool keeps_alpha = false; ///< What the boxes replace is the color: the alpha stays.
        bool uses_alpha = false;  ///< The alpha that was there matters for the color.
        bool operator==(const Target&) const = default;
    };
    using Targets = std::array<std::optional<Target>, 2>; ///< Color and depth
    struct Texture {
        Range range;
        /// Bytes of a row. 0 if it isn't known which rows are read.
        u32 row = 0;
        /// The rows the draw reads
        double first_row = 0;
        double last_row = 0;
        /// If not 0, a row of the targets reads the one at row * scale + offset.
        double scale = 0;
        double offset = 0;
        bool smooth = false; ///< Pixels are mixed with the ones next to them.
        u32 unit = 0;
        bool operator==(const Texture&) const = default;
    };
    /// Smooth textures also read a bit of the next row. If that was left out, the last one before
    /// it stands in for it.
    struct Stretch {
        u32 unit = 0;
        u32 row = 0;
        u32 to = 0;
    };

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
        Narrow,    ///< Only some rows of it are for more than the right eye.
    };
    struct Plan {
        Fate fate = Fate::Draw;
        /// The rows to draw if it's narrowed, in memory order
        u32 first_row = 0;
        u32 last_row = 0;
        /// To do before it
        boost::container::static_vector<Stretch, 4> stretches;
    };
    using Box = Common::Rectangle<float>;
    /// A draw to these targets that reads these textures. The boxes are what it surely replaces of
    /// the color, from -1 to 1.
    Plan OnDraw(const Targets& targets, std::span<const Texture> textures,
                std::span<const Box> boxes = {});
    /// Whether this is a picture that's followed, or a copy of one
    bool Knows(Range range) const;
    /// Returns whether to leave it out. With gaps, the destination's earlier contents stay too.
    bool OnCopy(Range source, Range dest, bool gaps, bool alpha = true);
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
    static constexpr std::size_t MaxBoxes = 8;
    /// What a part of a content is made from
    struct Source {
        ContentPtr content;
        Range dest; ///< The part made from it
        Range read; ///< The part of the source that's read
        /// If not 0, what is at an address was read from address * scale + offset. Otherwise from
        /// anywhere.
        double scale = 0;
        double offset = 0;
        bool under = false; ///< It was there before, and was drawn over.
        bool alpha = true;  ///< Its alpha is read too. (What's under it: if this one's is needed)
    };
    /// Its parts are ranges of whole rows. Where it takes several, one that has them all is used.
    struct Content {
        PAddr start = 0;
        u32 width = 0; ///< Of a picture, 0 for a copy
        u32 bytes = 0;
        u64 frame = 0;
        u64 serial = 0;
        u64 key = 0; ///< The same in every frame
        Range needed;
        Range right;   ///< Something the right eye gets is made from it.
        Range skip;    ///< Expected to be for the right eye only
        Range missing;   ///< Left out, or made from something that was
        Range stretched; ///< The rows of it that others stand in for
        std::vector<Source> sources;
        std::vector<Source> alpha_from; ///< What it was drawn over, with only the alpha left of it
        bool uses_alpha = false;        ///< Its color depends on the alpha that was there.
        bool alpha_needed = false;
        Range own_missing; ///< Without what's only missing in something it was drawn over
        /// What was replaced so far of these rows, while something under it may still show
        boost::container::static_vector<Box, MaxBoxes> replaced;
        Range replaced_rows;
        bool replaced_color_only = false;
        bool was_read = false; ///< Something else was made from it already.
        bool was_copied = false;

        u32 Row() const {
            return width * bytes;
        }
        /// What is still expected to be for the right eye only
        Range Skip() const;
        /// Whole rows
        Range Rows(Range range) const;
        /// Whole blocks of 8 rows, as they are stored
        Range Blocks(Range range) const;
    };
    struct Place {
        Range range;
        ContentPtr content;
    };
    static constexpr u32 AgreeingTimes = 3;
    struct History {
        u32 agreed = 0; ///< Times in a row a part of it was only for the right eye
        std::array<Range, AgreeingTimes> parts{}; ///< Those parts
        std::size_t next_part = 0;
        Range ever_needed;
        u32 wrong = 0;       ///< Times it was needed after all
        u64 last = 0;        ///< The last frame it was in
        u64 needed_in = 0;   ///< The last frame something needed it
        u64 drawn_until = 0; ///< After a wrong guess
    };

    /// Frames after which it's known what a picture was for
    static constexpr u64 SettledFrames = 3;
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

    /// Of a content, more places it reads the same source from are taken together.
    static constexpr std::size_t MaxPlacesRead = 6;

    /// The part of a source that this part needs, and the part that something in the source is in
    static Range Through(const Source& source, Range dest);
    static Range Reach(const Content& content, const Source& source, Range part);

    /// `within`: gets the rows of the content the draw reaches
    /// `starts`: the draw may be the first of another picture in the same place.
    ContentPtr ContentOf(const Target& target, std::span<const Source> read, bool starts,
                         Range& within);
    /// Whether it was made from the other one, in this frame
    bool MadeFrom(const ContentPtr& content, const ContentPtr& other) const;
    bool AnyMissing(Range range) const;
    ContentPtr NewContent(PAddr start, u32 width, u32 bytes, u64 lineage);
    void Remove(Range range);
    void AddSource(const ContentPtr& content, Source source);
    void AddMissing(const ContentPtr& content, Range part, bool under = false);
    /// A draw replaces these parts of the rows. Once all of them are, what was under it is gone.
    void Replace(const ContentPtr& content, Range rows, std::span<const Box> boxes,
                 bool keeps_alpha);
    void AddStretches(Plan& plan, const Texture& texture, u32 first_row, u32 last_row);
    /// Returns whether an alpha it needs was left out, which nothing knew was missing.
    bool Need(const ContentPtr& content, Range part, bool alpha);
    void ForRight(const ContentPtr& content, Range part);
    /// Whether something there was left out by a wrong guess. All of it is needed.
    bool NeedRange(Range range, bool alpha);
    bool OnScreen(Range range) const;
    void EndFrame();

    bool enabled = false;
    u64 frame = 1;
    u64 serials = 0;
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
        std::vector<Texture> textures;
        Plan plan;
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
