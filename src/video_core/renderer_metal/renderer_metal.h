// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <memory>
#include "video_core/renderer_base.h"

namespace Core {
class System;
}

namespace Pica {
class PicaCore;
}

namespace Metal {

/**
 * The native Metal renderer for iOS: draws the PICA's work with Metal and shows the two screens in
 * the app's layout.
 */
class RendererMetal : public VideoCore::RendererBase {
public:
    explicit RendererMetal(Core::System& system, Pica::PicaCore& pica, Frontend::EmuWindow& window);
    ~RendererMetal() override;

    [[nodiscard]] VideoCore::RasterizerInterface* Rasterizer() override;

    void SwapBuffers() override;
    void TryPresent(int timeout_ms, bool is_secondary) override {}

    struct State; ///< The Objective-C side

private:
    Memory::MemorySystem& memory;
    Pica::PicaCore& pica;

    std::unique_ptr<State> state;
};

/// Makes what every game's screens are shown with.
void PrepareScreens();

} // namespace Metal
