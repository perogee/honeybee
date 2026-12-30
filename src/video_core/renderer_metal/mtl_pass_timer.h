// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <memory>
#include <source_location>
#include <string>
#include <vector>
#include "video_core/renderer_metal/mtl_common.h"

namespace Metal {

/**
 * HONEYBEE_METAL_PASS_TIMES=1, or a file that gets a line per pass (see Shared::Done): what the
 * GPU spends its time on, for tests. Every pass is timed as it
 * is, and the log says every few hundred frames how much time passes of each kind took. A kind is
 * who began the pass, the targets' size and format, and what they load and store.
 */
class PassTimer {
public:
    using Where = std::source_location;

    /// Null when it's off, or when the GPU can't time its passes.
    static std::unique_ptr<PassTimer> Make(id<MTLDevice> device);

    explicit PassTimer(id<MTLDevice> device, id<MTLCounterSet> set);
    ~PassTimer();

    /// Has a pass timed that is about to begin.
    void Time(MTLRenderPassDescriptor* pass, const Where& where);
    void Time(MTLBlitPassDescriptor* pass, const Where& where);
    void Time(MTLComputePassDescriptor* pass, const Where& where);

    /// Before a command buffer with timed passes is handed over.
    void Submit(id<MTLCommandBuffer> buffer);

private:
    struct Shared;

    /// Where the next pass's four times go, or ~0 if there's no room.
    u32 Take(std::string kind);

    std::shared_ptr<Shared> shared; ///< Also of the command buffers under way
    id<MTLCounterSampleBuffer> samples;
    std::vector<std::string> kinds; ///< Of the passes timed so far in this command buffer
};

} // namespace Metal
