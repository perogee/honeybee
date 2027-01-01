// Copyright 2023 Citra Emulator Project
// Copyright 2024 Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <array>
#include <unordered_map>
#include <unordered_set>
#include <boost/icl/interval_set.hpp>
#include "common/archives.h"
#include "common/microprofile.h"
#include "common/settings.h"
#include "core/core.h"
#include "core/core_timing.h"
#include "core/hle/service/gsp/gsp_gpu.h"
#include "core/hle/service/plgldr/plgldr.h"
#include "video_core/debug_utils/debug_utils.h"
#include "video_core/gpu.h"
#include "video_core/gpu_debugger.h"
#include "video_core/gpu_impl.h"
#include "video_core/pica/pica_core.h"
#include "video_core/pica/regs_lcd.h"
#include "video_core/pica_thread.h"
#include "video_core/renderer_base.h"
#include "video_core/renderer_software/sw_blitter.h"
#include "video_core/right_eye_disabler.h"
#include "video_core/swarm_hold.h"
#include "video_core/video_core.h"

namespace VideoCore {
struct GPU::Impl {
    Core::Timing& timing;
    Core::System& system;
    Memory::MemorySystem& memory;
    std::shared_ptr<Pica::DebugContext> debug_context;
    // pica does the GPU's work: draws, fills, copies, swaps. front only follows the registers:
    // it reads every command list without drawing, so what the game sees (registers, the time
    // the GPU takes, interrupts) comes from it alone, and the work can run on the PICA thread.
    Pica::PicaCore pica;
    Pica::PicaCore front;
    Service::GSP::InterruptHandler no_interrupt = [](Service::GSP::InterruptId, u64) {};
    GraphicsDebugger gpu_debugger;
    std::unique_ptr<RendererBase> renderer;
    RasterizerInterface* rasterizer;
    std::unique_ptr<SwRenderer::SwBlitter> sw_blitter;
    Core::TimingEventType* vblank_event;
    Service::GSP::InterruptHandler signal_interrupt;

    // Emulation thread only: pages that work not yet run holds (a bit per Pica::RegionUse), the
    // ranges already held, and pages the GPU wrote that the game hasn't read back.
    struct HeldRange {
        PAddr addr;
        u32 size;
        Pica::RegionUse use;
        bool operator==(const HeldRange&) const = default;
    };
    struct HeldRangeHash {
        std::size_t operator()(const HeldRange& range) const {
            return std::hash<u64>{}((static_cast<u64>(range.size) << 32 | range.addr) ^
                                    static_cast<u64>(range.use) << 29);
        }
    };
    std::unordered_map<u32, u8> held_kinds;
    /// For each of them, the last work that uses it and the last that writes it, and which parts (a
    /// bit per 64 bytes): games put other things on the same page as the end of a texture.
    struct HeldPage {
        u64 used = 0;
        u64 written = 0;
        u64 parts = 0;
    };
    std::unordered_map<u32, HeldPage> held_pages;
    bool hold_bytes = true; ///< Writes next to what's held don't wait.
    std::unordered_set<HeldRange, HeldRangeHash> held_ranges;
    /// What the GPU wrote or will write (render targets, fill and copy outputs), to the byte. A
    /// page leaves when the CPU touches it while neither pending work nor the cache holds it.
    using Interval = boost::icl::right_open_interval<PAddr>;
    boost::icl::interval_set<PAddr, std::less, Interval> gpu_written;

    /// Leaves out pictures that never reach the screen (null without a PICA thread, like the next).
    std::unique_ptr<SwarmHold> swarm_hold;
    u32 small_writes = 0; ///< To memory the texture cache has something of
    bool small_writes_start = true;
    /// Shares the copies of vertices and indices that stay the same.
    std::unique_ptr<Pica::DrawDataKeeper> data_keeper;
    /// What the draw being read uses, while the pictures' contents are followed
    std::vector<RightEyeFlow::Texture> draw_textures;
    /// The top screen's pictures at the last refresh: the left and the right eye's
    std::array<SwarmHold::Range, 2> shown_top{};

    // Last, so it stops before anything its work uses goes away. An OpenGL context belongs to one
    // thread, so that renderer draws on the emulation thread.
    std::unique_ptr<PicaThread> pica_thread = std::make_unique<PicaThread>(
        Settings::values.graphics_api.GetValue() != Settings::GraphicsAPI::OpenGL);

    explicit Impl(Core::System& system, Frontend::EmuWindow& emu_window,
                  Frontend::EmuWindow* secondary_window)
        : timing{system.CoreTiming()}, system{system}, memory{system.Memory()},
          debug_context{Pica::g_debug_context}, pica{memory, debug_context},
          front{memory, nullptr, true},
          renderer{VideoCore::CreateRenderer(emu_window, secondary_window, pica, system)},
          rasterizer{renderer->Rasterizer()},
          sw_blitter{std::make_unique<SwRenderer::SwBlitter>(memory, rasterizer)} {}
    ~Impl() = default;
};
} // namespace VideoCore