// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <memory>
#include "video_core/renderer_base.h"
#include "video_core/renderer_software/sw_rasterizer.h"

namespace Core {
class System;
}

namespace Pica {
class PicaCore;
}

namespace Metal {

/**
 * The native Metal renderer for iOS (HONEYBEE_RENDERER=metal while it's being built).
 *
 * First step: the game's pictures are still drawn by the software rasterizer; Metal shows the two
 * screens in the app's layout. Drawing moves to Metal in the next steps.
 */
class RendererMetal : public VideoCore::RendererBase {
public:
    explicit RendererMetal(Core::System& system, Pica::PicaCore& pica, Frontend::EmuWindow& window);
    ~RendererMetal() override;

    [[nodiscard]] VideoCore::RasterizerInterface* Rasterizer() override {
        return &rasterizer;
    }

    void SwapBuffers() override;
    void TryPresent(int timeout_ms, bool is_secondary) override {}

private:
    Memory::MemorySystem& memory;
    Pica::PicaCore& pica;
    SwRenderer::RasterizerSoftware rasterizer;

    struct State; ///< The Objective-C side
    std::unique_ptr<State> state;
};

} // namespace Metal
