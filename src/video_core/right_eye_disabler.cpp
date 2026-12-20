// Copyright 2024 Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include "common/settings.h"
#include "right_eye_disabler.h"
#include "video_core/gpu.h"
#include "video_core/gpu_impl.h"

namespace VideoCore {
bool RightEyeDisabler::ShouldAllowCmdQueueTrigger(PAddr addr, u32 size) {
    if (!enabled || !enable_for_frame)
        return true;

    constexpr u32 top_screen_size = 0x00469000;
    constexpr u32 bottom_screen_size = 0x00464000;

    if (report_end_frame_pending) {
        ReportEndFrame();
        report_end_frame_pending = false;
    }
    cmd_queue_trigger_happened = true;

    auto guess = gpu.impl->pica.GuessCmdRenderProperties(addr, size);
    if (guess.vp_height == top_screen_size && !top_screen_blocked) {
        if (!top_screen_transfered &&
            std::find(top_screen_bufs.begin(), top_screen_bufs.end(), guess.paddr) ==
                top_screen_bufs.end() &&
            top_screen_bufs.size() < top_screen_bufs.capacity()) {
            top_screen_bufs.push_back(guess.paddr);
        }
        top_screen_drawn = true;
        // Once last frame showed that it's the right eye, and only into the picture's buffers.
        if (top_screen_transfered && right_eye_follows &&
            std::find(top_screen_bufs.begin(), top_screen_bufs.end(), guess.paddr) !=
                top_screen_bufs.end()) {
            cmd_trigger_blocked = true;
            return false;
        }
    } else if (guess.vp_height == bottom_screen_size && top_screen_transfered &&
               !top_screen_blocked && guess.paddr == top_screen_buf) {
        other_drawing = true;
    }

    cmd_trigger_blocked = false;
    return true;
}
bool RightEyeDisabler::ShouldAllowDisplayTransfer(PAddr src_address, size_t size,
                                                  u32 output_size) {
    if (!enabled || !enable_for_frame)
        return true;

    if (size >= 400 && !top_screen_blocked) {
        if (top_screen_transfered && src_address == top_screen_buf) {
            // The picture's buffer again: the right eye, or something else that's drawn there.
            // The right eye is copied like the left one; a copy of another size (FE Warriors
            // draws the lower screen in the same buffer, at the same viewport) isn't it.
            const bool was_blocking = right_eye_follows;
            right_eye_follows = !other_drawing && output_size == top_screen_output;
            top_screen_blocked = true; // Whatever comes next stays.
            if (was_blocking && right_eye_follows) {
                return false;
            }
        } else if (top_screen_drawn && !top_screen_transfered &&
                   std::find(top_screen_bufs.begin(), top_screen_bufs.end(), src_address) !=
                       top_screen_bufs.end()) {
            top_screen_buf = src_address;
            top_screen_output = output_size;
            top_screen_transfered = true;
        }
    }

    if (cmd_queue_trigger_happened)
        display_tranfer_happened = true;
    return true;
}
void RightEyeDisabler::ReportEndFrame() {
    if (!enabled)
        return;

    enable_for_frame = Settings::values.disable_right_eye_render.GetValue();

    if (display_tranfer_happened) {
        top_screen_drawn = false;
        top_screen_transfered = false;
        top_screen_blocked = false;
        cmd_queue_trigger_happened = false;
        cmd_trigger_blocked = false;
        display_tranfer_happened = false;
        top_screen_buf = 0;
        top_screen_bufs.clear();
        other_drawing = false;
    } else {
        report_end_frame_pending = true;
    }
}
} // namespace VideoCore
