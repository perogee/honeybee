// Copyright 2024-2026 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <boost/container/static_vector.hpp>
#include "common/common_types.h"

namespace VideoCore {
class GPU;

class RightEyeDisabler {
public:
    RightEyeDisabler(GPU& gpu) : gpu{gpu} {}

    bool ShouldAllowCmdQueueTrigger(PAddr addr, u32 size);
    bool ShouldAllowDisplayTransfer(PAddr src_address, size_t size, u32 output_size);

    void ReportEndFrame();

    void SetEnabled(bool enable) {
        enabled = enable;
    }

private:
    bool enabled = true;
    // Enabled by ReportEndFrame() once the user setting has been read.
    bool enable_for_frame = false;

    bool top_screen_drawn = false;
    bool top_screen_transfered = false;
    bool top_screen_blocked = false;
    bool cmd_trigger_blocked = false;
    PAddr top_screen_buf = 0;
    u32 top_screen_output = 0; ///< Output size of the first copy from the picture's buffer
    /// Color buffers drawn at the top screen's size: effects first, then the picture. The one
    /// that's then shown is the picture.
    boost::container::static_vector<PAddr, 8> top_screen_bufs;

    /**
     * Whether no lower-screen drawing went into the picture's buffer between its first and its next
     * copy, and the next copy had the first one's size, last frame: then what's drawn there is the
     * right eye. Metroid: Samus Returns draws part of its lower screen there instead, and Fire
     * Emblem Warriors all of it, at the top screen's viewport.
     */
    bool right_eye_follows = false;
    bool other_drawing = false; ///< Lower-screen drawing into the picture's buffer, this frame

    bool cmd_queue_trigger_happened = false;
    bool display_tranfer_happened = false;
    bool report_end_frame_pending = false;

    GPU& gpu;
};
} // namespace VideoCore