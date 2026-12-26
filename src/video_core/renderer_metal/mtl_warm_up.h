// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <memory>
#include "video_core/renderer_metal/mtl_common.h"

namespace Metal {

/**
 * Queen's warm-up for the GPU. The GPU slows down to the speed the last frames needed, and takes a
 * few frames to speed up again. A game that changes scenes draws next to nothing for a moment, and
 * then a scene whose shaders aren't made yet: the moment is used to have the GPU ready for it.
 *
 * The exercise is small pieces of made-up work, one after another, only until the game's next work
 * is handed over.
 */
class WarmUp {
public:
    WarmUp(Device& device, Scheduler& scheduler);
    ~WarmUp();

    /// After every frame, once its work is handed over.
    void OnFrame();

private:
    struct Shared;
    static void Next(const std::shared_ptr<Shared>& shared);

    std::shared_ptr<Shared> shared; ///< Also the pieces' under way; null if it's off
    u64 last_draws = 0;
    float usual_draws = 0.0f; ///< Per frame, lately
    u32 frames = 0;           ///< Warmed up in a row
};

} // namespace Metal
