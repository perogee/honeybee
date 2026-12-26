// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <array>
#include <bitset>
#include <deque>
#include <memory>
#include <unordered_set>
#include <vector>
#include <boost/icl/interval_set.hpp>
#include "common/common_types.h"

namespace VideoCore {

/**
 * Swarm's part for pictures that never reach the screen. Some games draw a picture, then draw and
 * hand over another one before the screen was refreshed: the first is never seen. Its draws can
 * only be left out once that is certain, so a picture that may end like this waits, with
 * everything sent after it, until a later one is shown.
 *
 * This class follows what every picture writes and what reads it, tells which ones should wait,
 * and at a refresh, which of those are dead. The guess about who should wait only decides whether
 * a dead picture is drawn for nothing: a picture is only left out when a newer one is on the
 * screen and nothing used what it drew. Emulation thread only.
 */
class SwarmHold {
public:
    /// Shared with the picture's jobs, which read it when they run.
    struct Fate {
        bool drop = false;
    };
    using FatePtr = std::shared_ptr<Fate>;
    /// Those of all pictures a copy has something of
    using Fates = std::vector<FatePtr>;
    /// Whether all of them were left out. Nothing (or null) never is.
    static bool AllDropped(const Fates& fates);

    enum class ListKind {
        Other,      ///< Not a top-screen picture's (lower screen, textures)
        Picture,    ///< Goes on with the picture
        NewPicture, ///< Begins one
    };

    struct Range {
        PAddr start = 0;
        PAddr end = 0;
        bool operator==(const Range&) const = default;
    };

    /// A list is about to be read. Returns its picture's fate if the picture waits.
    FatePtr OnList(ListKind kind, bool allowed, bool may_hold);
    /// A list that is left out for other reasons would have drawn there.
    void OnListLeftOut(Range target);
    /// The list has been read, with that many draws.
    void OnListEnd(std::size_t draws);
    /// What its draws use
    void OnTarget(PAddr addr, u32 size);
    void OnTexture(PAddr addr, u32 size);

    void OnFill(Range filled);
    /// Where a copy goes: lines with gaps between them, or all of the range.
    struct Lines {
        Range range;
        u32 width = 0;
        u32 gap = 0; ///< 0: all of it
        bool operator==(const Lines&) const = default;
    };
    /// Returns the fates of the pictures that are copied.
    Fates OnCopy(Range source, const Lines& dest);
    /// A copy that is left out with the lists that drew its source
    void OnCopyLeftOut(Range source, const Lines& dest);
    void OnCpuRead(PAddr addr, u32 size);
    void OnCpuWrite(PAddr addr, u32 size);

    /// Whether work is held back now
    bool Holding() const {
        return holding;
    }

    struct Refresh {
        bool release = false; ///< The held work runs now, by the fates set.
        /// A picture that was left out is on the top screen: for the left and the right eye.
        std::array<bool, 2> late_shown{};
    };
    /// The screen is refreshed with these pictures (the top screen's two, then the lower one's).
    Refresh OnRefresh(const std::array<Range, 4>& shown);

    /// The held work has to run now, all of it.
    void Release();

private:
    using Interval = boost::icl::right_open_interval<PAddr>;
    using Regions = boost::icl::interval_set<PAddr, std::less, Interval>;

    struct Picture {
        u64 id = 0;
        u32 key = 0;     ///< What came before it (see waits)
        u64 refresh = 0; ///< When it began, then when it was decided
        std::size_t draws = 0;
        Regions written;          ///< What it drew that wasn't cleared or overwritten since
        std::vector<Lines> lines; ///< The same, of copies with gaps
        std::vector<u64> readers; ///< Later pictures that read it
        std::vector<u64> together; ///< Those a copy had something of too: parts of one picture
        FatePtr fate;             ///< While it waits
        bool used = false;        ///< Read by anything else, or drawn over
        bool shown = false;
        bool decided = false;
        bool dead = false; ///< Decided: nothing needed it
        bool dropped = false;
        bool left_out = false; ///< Never drawn anyway, for other reasons
        bool proven = false; ///< Dead, and nothing touched what it drew for a while
    };

    /// Notes what a picture wrote, also by page: most of what the CPU uses is none of it.
    void AddWritten(Picture& picture, PAddr start, PAddr end);
    void MarkPages(PAddr start, PAddr end);
    bool MayBeWritten(PAddr start, PAddr end) const;

    static bool Touches(const Regions& regions, PAddr start, PAddr end);
    static bool Touches(const Picture& picture, PAddr start, PAddr end);
    Picture* Current();
    /// Something other than its own draws needs what pictures drew there.
    void Use(PAddr start, PAddr end, bool by_current);
    void Overwrite(PAddr start, PAddr end);
    /// Forgets what a copy replaces, and notes what it puts there instead.
    void Replace(const Lines& dest);
    void AddCopied(Picture& picture, const Lines& dest);
    /// Whether all that is left of what it drew is in the screens' buffers: anything else, later
    /// pictures may still use.
    bool OnlyScreensLeft(const Picture& picture) const;
    void LateUse(const Picture& picture);
    /// Leaves out the waiting pictures that are dead. Parts of one picture only all at once: the
    /// copies of those that are drawn need the others' to have been there.
    void DropDead();

    /// Refreshes a dead picture is watched for before it counts as proof
    static constexpr u64 ProofRefreshes = 3;
    /// Proof needed before any is left out
    static constexpr u32 MinProof = 2;
    /// The longest a picture waits
    static constexpr u32 MaxHeldRefreshes = 2;
    /// Once a screen shows a new buffer, those it had before count as its own for as many changes,
    /// unless they are shown again.
    static constexpr u64 ScreenChanges = 8;
    /// Refreshes without waiting, after it went wrong
    static constexpr u32 Cooldown = 120;
    /// Pictures with fewer draws than this aren't worth the wait.
    static constexpr std::size_t MinDraws = 64;
    /// Refreshes pictures wait for once a scene begins
    static constexpr u64 SceneRefreshes = 3;

    std::deque<Picture> pictures; ///< The last few, oldest first
    static constexpr u32 PageBits = 16;
    std::bitset<(1u << (30 - PageBits))> written_pages; ///< At least those of all pictures
    u64 next_id = 1;
    u64 current_id = 0; ///< The picture being drawn, 0 for none
    bool in_picture_list = false;

    /// A buffer a screen showed
    struct Screen {
        Range range;
        std::size_t place = 0; ///< Which of the four in OnRefresh showed it last
        u64 change = 0;        ///< And when, in changes of what is shown there
    };
    std::array<Screen, 8> screens{}; ///< The buffers shown last
    std::size_t next_screen = 0;
    std::array<Range, 4> last_shown{};
    std::array<u64, 4> shown_changes{};
    std::array<u64, 4> new_screens{}; ///< The change that last showed a new buffer
    /// Forgets the screens' buffers there: they are used for something else now.
    void ForgetScreens(PAddr start, PAddr end);

    std::unordered_set<u64> seen; ///< What this list's draws used already
    u64 refreshes = 0;

    /// Whether a picture may be dead, by the ends of the eight pictures before it (one bit each)
    /// and how many before it are undecided: what happened last time.
    std::array<bool, 2048> waits{};
    u32 history = 0;

    /// A scene begins with many draws after next to none, or far more than usual. Its first
    /// pictures often come faster than the screen is refreshed, which `waits` can't know yet.
    std::size_t refresh_draws = 0; ///< The pictures' since the last refresh
    std::size_t last_draws = 0;    ///< Those of the refresh before
    float usual_draws = 0.0f;      ///< Per refresh, lately
    u64 scene_until = 0;           ///< The last refresh of a scene's beginning

    bool holding = false;
    u32 held_refreshes = 0;
    Regions held_writes; ///< What the held work writes
    u32 proof = 0;
    u32 cooldown = 0;
    u32 releases_in_a_row = 0;
};

} // namespace VideoCore
