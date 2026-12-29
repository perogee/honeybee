// Copyright 2024-2026 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <array>
#include <deque>
#include <utility>
#include <vector>
#include <boost/container/static_vector.hpp>
#include "common/common_types.h"
#include "video_core/right_eye_flow.h"
#include "video_core/swarm_hold.h"

namespace VideoCore {
class GPU;

class RightEyeDisabler {
public:
    RightEyeDisabler(GPU& gpu) : gpu{gpu} {
        frame_renders.emplace_back(0, std::vector<Render>{});
    }

    bool ShouldAllowCmdQueueTrigger(PAddr addr, u32 size);
    bool ShouldAllowDisplayTransfer(PAddr src_address, size_t size, u64 output);

    void ReportEndFrame();

    void SetEnabled(bool enable) {
        enabled = enable;
    }

    // Pictures copied out but never shown, the right eye of games that draw it on their own:
    // what the GPU, the CPU and the screens do with them.

    /// Whether pictures are being watched, so that reads have to be reported.
    bool Watching() const {
        return !outputs.empty();
    }
    /// A draw reading these textures (physical addresses, 0 for an unused unit)
    void OnDraw(const std::array<PAddr, 3>& textures);
    /// A draw, made or left out
    void CountDraw() {
        if (in_render) {
            ++frame_renders.back().second.back().draws;
        }
    }
    /// The CPU reading memory the GPU wrote
    void OnRead(PAddr addr, u32 size);
    void OnFill(PAddr start, PAddr end);
    /// A display transfer or texture copy that ran
    void OnCopy(PAddr src_start, PAddr src_end, PAddr dst_start, PAddr dst_end);
    /// Screen 0 ends a frame
    void OnSwap(u32 screen, PAddr left, PAddr right, u32 stride, u32 format);

    /// A list about to run, after ShouldAllowCmdQueueTrigger
    void OnList();
    /// The list has run (or been left out), drawing into that color buffer
    void OnListRan(PAddr color_start, PAddr color_end);
    /// Whether a copy only carries what a skipped render made: then it needn't run
    bool SkipCopy(PAddr src_start, PAddr src_end, PAddr dst_start, PAddr dst_end);

    /// Follows single draws, for games that draw both eyes in the same lists.
    RightEyeFlow& Flow() {
        return flow;
    }

    /// What the last list (see ShouldAllowCmdQueueTrigger) belongs to
    SwarmHold::ListKind LastList() const {
        return last_list;
    }
    /// Shows one picture in another's place.
    void HoldPicture(PAddr from, PAddr to, u32 size);

private:
    bool enabled = true;
    // Enabled by ReportEndFrame() once the user setting has been read.
    bool enable_for_frame = false;

    bool top_screen_drawn = false;
    bool top_screen_transfered = false;
    bool top_screen_blocked = false;
    bool cmd_trigger_blocked = false;
    PAddr top_screen_buf = 0;
    /// Size, formats and flags of the first copy from the picture's buffer
    u64 top_screen_output = 0;
    /// Color buffers drawn at the top screen's size: effects first, then the picture. The one
    /// that's then shown is the picture.
    boost::container::static_vector<PAddr, 8> top_screen_bufs;

    /**
     * Whether no lower-screen drawing went into the picture's buffer between its first and its next
     * copy, and the next copy had the first one's size, last frame: then what's drawn there is the
     * right eye. Some games draw part or all of their lower screen there instead, at the top
     * screen's viewport.
     */
    bool right_eye_follows = false;
    bool other_drawing = false; ///< Lower-screen drawing into the picture's buffer, this frame

    struct Render {
        u32 first_size = 0; ///< Of the list that began it, to recognise it in later frames
        bool has_output = false;
        bool shown = false;
        bool used = false; ///< Read by the CPU, or outside a render, or drawn over
        bool skipped = false;
        u32 draws = 0; ///< Made or left out
        /// Renders that read its pictures: it's unseen only if they all are
        std::vector<std::pair<u64, u32>> users;
    };
    struct Output {
        PAddr start;
        PAddr end;
        u64 frame;
        u32 render;
    };
    /// A top-screen render begins with a top-screen list into a cleared color buffer.
    bool UnseenRenderList(u32 size, bool top_screen, PAddr color);
    enum class Mark { Shown, Read, CpuRead };
    /// Returns whether a skipped picture is shown.
    bool MarkOutputs(PAddr start, PAddr end, Mark mark);
    /// Pictures shown late (some games show the one from the frame before) are given this many
    /// frames to be shown before a render counts as unseen.
    static constexpr u64 SettledFrames = 3;
    /// Frames in a row a render has to be unseen in, to be skipped
    static constexpr std::size_t AgreeingFrames = 3;
    /// Fewer draws than this (menus) aren't worth the risk of a held picture.
    static constexpr u32 MinDraws = 16;
    bool Unseen(u64 frame, u32 index, int depth);
    void EndUnseenFrame();
    Render* FindRender(u64 frame, u32 index);

    u64 frame_number = 0;
    std::deque<std::pair<u64, std::vector<Render>>> frame_renders; ///< Last few frames
    std::deque<Output> outputs;
    bool in_render = false;
    PAddr render_color = 0;
    bool color_cleared = true;
    bool skipping = false;
    /// Renders of this frame to skip, by their place in the frame: the size of the list that
    /// begins them (games swap between two sets of lists), 0 for none
    std::vector<u32> skip_plan;
    u32 cooldown = 0;     ///< Frames without skipping after a skipped picture was shown
    RightEyeFlow flow;
    PAddr shown_left = 0; ///< The top screen's last picture
    u32 shown_stride = 0;
    u32 shown_format = 0;
    PAddr shown_lower = 0; ///< The lower screen's
    u32 shown_lower_size = 0;
    /// What the skipped render made: its color buffer and the copies of it
    std::vector<std::pair<PAddr, PAddr>> skipped_made;
    bool list_skipped = false;
    SwarmHold::ListKind last_list = SwarmHold::ListKind::Other;

    bool cmd_queue_trigger_happened = false;
    bool display_tranfer_happened = false;
    bool report_end_frame_pending = false;

    GPU& gpu;
};
} // namespace VideoCore