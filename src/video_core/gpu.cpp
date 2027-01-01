// Copyright 2023-2026 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <chrono>
#include <cstdlib>
#include <utility>
#include "common/archives.h"
#include "common/hash.h"
#include "common/hacks/hack_manager.h"
#include "common/microprofile.h"
#include "common/scope_exit.h"
#include "core/core.h"
#include "core/core_timing.h"
#include "core/hle/service/gsp/gsp_gpu.h"
#include "core/hle/service/plgldr/plgldr.h"
#include "core/loader/loader.h"
#include "video_core/debug_utils/debug_utils.h"
#include "video_core/gpu.h"
#include "video_core/gpu_debugger.h"
#include "video_core/gpu_impl.h"
#include "video_core/perf_counters.h"
#include "video_core/pica/pica_core.h"
#include "video_core/pica/regs_lcd.h"
#include "video_core/renderer_base.h"
#include "video_core/renderer_software/sw_blitter.h"
#include "video_core/right_eye_disabler.h"
#include "video_core/video_core.h"

namespace VideoCore {

constexpr VAddr VADDR_LCD = 0x1ED02000;
constexpr VAddr VADDR_GPU = 0x1EF00000;

class DelayGenerator {
private:
    DelayGenerator() = default;

    // Average transfer speed based on measurements taken from real
    // hardware. 4 different modes have been taken into consideration:
    // RAM -> RAM, RAM -> VRAM, VRAM -> RAM and VRAM -> VRAM.
    // Furthermore, measurements are split into DMA transfers and tex
    // copies. For simplicity, we will assume fills are as fast as
    // texture copies.

    static constexpr double mibps_to_ns_per_byte(double mib_per_sec) {
        return 1'000'000'000.0 / (mib_per_sec * 1024.0 * 1024.0);
    }

    static constexpr std::array<std::array<double, 4>, 2> speed_mibps = {
        {{
             190.0, // DMA RAMTORAM
             310.0, // DMA RAMTOVRAM
             380.0, // DMA VRAMTORAM
             380.0, // DMA VRAMTOVRAM
         },
         {
             450.0,  // TEX RAMTORAM
             3100.0, // TEX RAMTOVRAM
             5400.0, // TEX VRAMTORAM
             5400.0, // TEX VRAMTOVRAM
         }}};

public:
    enum class CopyMode {
        RAMTORAM,
        RAMTOVRAM,
        VRAMTORAM,
        VRAMTOVRAM,
    };

    static CopyMode GetCopyMode(bool input_vram, bool output_vram) {
        if (!input_vram && !output_vram) {
            return CopyMode::RAMTORAM;
        } else if (!input_vram && output_vram) {
            return CopyMode::RAMTOVRAM;
        } else if (input_vram && !output_vram) {
            return CopyMode::VRAMTORAM;
        } else {
            return CopyMode::VRAMTOVRAM;
        }
    }

    static u64 CalculateDelayNanoseconds(CopyMode mode, bool is_textre, size_t size) {
        double base_ns_per_byte =
            mibps_to_ns_per_byte(speed_mibps[is_textre][static_cast<u32>(mode)]);

        return static_cast<u64>(size * base_ns_per_byte);
    }
};

MICROPROFILE_DEFINE(GPU_DisplayTransfer, "GPU", "DisplayTransfer", MP_RGB(100, 100, 255));
MICROPROFILE_DEFINE(GPU_CmdlistProcessing, "GPU", "Cmdlist Processing", MP_RGB(100, 255, 100));

GPU::GPU(Core::System& system, Frontend::EmuWindow& emu_window,
         Frontend::EmuWindow* secondary_window)
    : right_eye_disabler{std::make_unique<RightEyeDisabler>(*this)},
      impl{std::make_unique<Impl>(system, emu_window, secondary_window)} {
    impl->vblank_event = impl->timing.RegisterEvent(
        "GPU::VBlankCallback",
        [this](uintptr_t user_data, s64 cycles_late) { VBlankCallback(user_data, cycles_late); });
    impl->timing.ScheduleEvent(FRAME_TICKS, impl->vblank_event);

    // Bind the rasterizer to the PICA GPU
    impl->pica.BindRasterizer(impl->rasterizer);
    // The front copy tells the right-eye skip about draws and textures, when they're sent.
    impl->front.eye_watch = right_eye_disabler.get();
    // For tests: HONEYBEE_SMALL_WRITES=0 leaves them until the next list.
    if (const char* value = std::getenv("HONEYBEE_SMALL_WRITES"); value && *value == '0') {
        impl->small_writes_start = false;
    }
    // For tests: with HONEYBEE_HOLD_BYTES=0 they wait for whatever uses the same page.
    if (const char* value = std::getenv("HONEYBEE_HOLD_BYTES"); value && *value == '0') {
        impl->hold_bytes = false;
    }
    if (impl->pica_thread->IsOn()) {
        impl->memory.SetGpuThread(impl->pica_thread->Id());
        impl->renderer->SetFrameEndElsewhere(true);
        impl->pica.waiting_lists = [this](Pica::WaitingLists& lists) {
            return impl->pica_thread->GetWaitingLists(lists);
        };
        impl->front.sent_draw = [this](bool arrays) {
            if (impl->rasterizer->SeeSent(impl->front.regs.internal, arrays)) {
                PushWork([this] { impl->rasterizer->PrepareSent(); }, JobKind::First);
            }
        };
        impl->swarm_hold = std::make_unique<SwarmHold>();
        impl->data_keeper = std::make_unique<Pica::DrawDataKeeper>();
    }
}

GPU::~GPU() {
    // Work still queued runs first: it uses the renderer and the rest of the GPU.
    impl->pica_thread->Unpark();
    impl->pica_thread->WaitIdle();
    impl->pica_thread.reset();
    impl->memory.SetGpuThread({});
}

void GPU::PushWork(std::function<void()> work, JobKind kind,
                   std::shared_ptr<const Pica::WaitingList> list) {
    impl->pica_thread->Push(std::move(work), kind, std::move(list));
}

namespace {
constexpr u8 UseBit(Pica::RegionUse use) {
    return static_cast<u8>(1u << static_cast<u32>(use));
}
/// What the GPU writes
constexpr u8 HELD_OUTPUTS = UseBit(Pica::RegionUse::RenderTarget) | UseBit(Pica::RegionUse::Output);
constexpr u32 PAGE_BITS = 12;

/// The parts of a page that a range touches, a bit per 64 bytes. It has to touch the page.
constexpr u64 PartsOf(u32 page, PAddr addr, u32 size) {
    const PAddr start = page << PAGE_BITS;
    const PAddr last_byte = std::min(addr + size - 1, start + (1u << PAGE_BITS) - 1);
    const u32 from = (std::max(addr, start) - start) / 64;
    const u32 to = (last_byte - start) / 64;
    return (~u64{0} << from) & (~u64{0} >> (63 - to));
}
static_assert(PartsOf(1, 0x1000, 0x1000) == ~u64{0} && PartsOf(1, 0x1040, 1) == 2 &&
              PartsOf(1, 0x0f00, 0x181) == 7 && PartsOf(1, 0x1fc0, 0x900) == u64{1} << 63);
} // namespace

void GPU::Hold(PAddr addr, u32 size, Pica::RegionUse use) {
    if (addr == 0 || size == 0) {
        return;
    }
    const u64 number = impl->pica_thread->NextNumber();
    for (u32 page = addr >> PAGE_BITS; page <= (addr + size - 1) >> PAGE_BITS; ++page) {
        auto& held = impl->held_pages[page];
        held.used = number;
        if (UseBit(use) & HELD_OUTPUTS) {
            held.written = number;
        }
        held.parts |= PartsOf(page, addr, size);
    }
    if (!impl->held_ranges.insert({addr, size, use}).second) {
        return;
    }
    impl->memory.HoldForGpu(addr, size);
    for (u32 page = addr >> PAGE_BITS; page <= (addr + size - 1) >> PAGE_BITS; ++page) {
        impl->held_kinds[page] |= UseBit(use);
    }
    if (UseBit(use) & HELD_OUTPUTS) {
        impl->gpu_written.add(GPU::Impl::Interval{addr, addr + size});
    }
}

void GPU::ReleaseHeldWork() {
    // Another thread leaves it to the emulation thread.
    if (impl->pica_thread->ParkedHere()) {
        impl->swarm_hold->Release();
        impl->pica_thread->Unpark();
    }
}

void GPU::WaitForPicaThread() {
    ReleaseHeldWork();
    impl->pica_thread->WaitIdle();
    if (impl->pica_thread->InThread()) {
        return;
    }
    // The PICA thread is idle: its page marks can go in, and nothing pending holds pages.
    impl->memory.ApplyDeferredMarks();
    impl->memory.ReleaseGpuHolds();
    impl->held_kinds.clear();
    impl->held_pages.clear();
    impl->held_ranges.clear();
}

void GPU::CpuAccess(PAddr addr, u32 size, Memory::FlushMode mode, bool hold_only) {
    if (auto& flow = right_eye_disabler->Flow(); flow.Following()) {
        if (mode != Memory::FlushMode::Invalidate) {
            flow.OnRead({addr, addr + size});
        }
        if (mode != Memory::FlushMode::Flush) {
            flow.OnWrite({addr, addr + size});
        }
    }
    if (impl->swarm_hold) {
        if (mode != Memory::FlushMode::Invalidate) {
            impl->swarm_hold->OnCpuRead(addr, size);
        }
        if (mode != Memory::FlushMode::Flush) {
            impl->swarm_hold->OnCpuWrite(addr, size);
        }
    }
    const u32 first = addr >> PAGE_BITS;
    const u32 last = (addr + std::max(size, 1u) - 1) >> PAGE_BITS;
    u8 kinds = 0;
    u64 needed = 0; // The last work that has to be done first
    for (u32 page = first; page <= last; ++page) {
        const auto held = impl->held_pages.find(page);
        if (held != impl->held_pages.end() &&
            (!impl->hold_bytes ||
             (held->second.parts & PartsOf(page, addr, std::max(size, 1u))) != 0)) {
            needed = std::max(needed, mode == Memory::FlushMode::Flush ? held->second.written
                                                                       : held->second.used);
            kinds |= impl->held_kinds[page];
        }
        // What the GPU wrote stays its own while the cache (or pending work) holds the page.
        const GPU::Impl::Interval page_range{page << PAGE_BITS, (page + 1) << PAGE_BITS};
        if (boost::icl::intersects(impl->gpu_written, page_range) &&
            !impl->memory.IsGpuHeld(page << PAGE_BITS) &&
            !impl->memory.IsCachedForRasterizer(page << PAGE_BITS)) {
            impl->gpu_written.subtract(page_range);
        }
    }
    const bool dirty = boost::icl::intersects(impl->gpu_written,
                                              GPU::Impl::Interval{addr, addr + std::max(size, 1u)});
    auto* const rasterizer = impl->rasterizer;
    switch (mode) {
    case Memory::FlushMode::Flush:
        if (!dirty) {
            // Nothing the GPU wrote is there, so memory is up to date: no need to wait for the
            // PICA thread or flush anything.
            if (!hold_only) {
                right_eye_disabler->OnRead(addr, size);
            }
            return;
        }
        break;
    case Memory::FlushMode::Invalidate:
        if (!dirty && !kinds) {
            // Nothing pending uses these pages: the cache can forget them in order, later.
            if (!hold_only) {
                PushWork([rasterizer, addr, size] { rasterizer->InvalidateRegion(addr, size); },
                         JobKind::Small);
                // The cache lets go of what small writes touch, so that the pages are ordinary
                // ones again. A loop that writes a lot gets there soon, not with the next list.
                constexpr u32 Row = 32;
                if (size <= 8 && impl->small_writes_start && ++impl->small_writes % Row == 0) {
                    impl->pica_thread->StartSmall();
                    impl->memory.ApplyDeferredMarks();
                }
            }
            return;
        }
        break;
    default:
        break;
    }
    const auto micros = [](auto from) {
        return static_cast<u64>(std::chrono::duration_cast<std::chrono::microseconds>(
                                    std::chrono::steady_clock::now() - from)
                                    .count());
    };
    auto& counters = VideoCore::g_perf_counters;
    const auto wait_start = std::chrono::steady_clock::now();
    if (!impl->pica_thread->InThread()) {
        ReleaseHeldWork();
        VideoCore::Bump(counters.access_later_us, impl->pica_thread->WaitIdleAfter(needed));
    }
    WaitForPicaThread();
    VideoCore::Bump(counters.access_waits);
    VideoCore::Bump(counters.access_wait_us, micros(wait_start));
    const auto flush_start = std::chrono::steady_clock::now();
    SCOPE_EXIT({ VideoCore::Bump(counters.access_flush_us, micros(flush_start)); });
    if (mode != Memory::FlushMode::Flush) {
        // The CPU writes it now: the memory is its own again, as the cache will see it.
        impl->gpu_written.subtract(GPU::Impl::Interval{addr, addr + std::max(size, 1u)});
    }
    if (hold_only && !impl->memory.IsCachedForRasterizer(addr)) {
        return;
    }
    switch (mode) {
    case Memory::FlushMode::Flush:
        rasterizer->FlushRegion(addr, size);
        right_eye_disabler->OnRead(addr, size);
        break;
    case Memory::FlushMode::Invalidate:
        rasterizer->InvalidateRegion(addr, size);
        break;
    case Memory::FlushMode::FlushAndInvalidate:
        rasterizer->FlushAndInvalidateRegion(addr, size);
        right_eye_disabler->OnRead(addr, size);
        break;
    }
}

PAddr GPU::VirtualToPhysicalAddress(VAddr addr) {
    if (addr == 0) {
        return 0;
    }

    if (addr >= Memory::VRAM_VADDR && addr <= Memory::VRAM_VADDR_END) {
        return addr - Memory::VRAM_VADDR + Memory::VRAM_PADDR;
    }
    if (addr >= Memory::LINEAR_HEAP_VADDR && addr <= Memory::LINEAR_HEAP_VADDR_END) {
        return addr - Memory::LINEAR_HEAP_VADDR + Memory::FCRAM_PADDR;
    }
    if (addr >= Memory::NEW_LINEAR_HEAP_VADDR && addr <= Memory::NEW_LINEAR_HEAP_VADDR_END) {
        return addr - Memory::NEW_LINEAR_HEAP_VADDR + Memory::FCRAM_PADDR;
    }
    PAddr plg_fb_addr;
    if (addr >= Memory::PLUGIN_3GX_FB_VADDR && addr <= Memory::PLUGIN_3GX_FB_VADDR_END &&
        (plg_fb_addr = impl->system.Memory().Plugin3GXFramebufferAddress())) {
        return addr - Memory::PLUGIN_3GX_FB_VADDR + plg_fb_addr;
    }

    LOG_ERROR(HW_Memory, "Unknown virtual address @ 0x{:08X}", addr);
    return addr;
}

void GPU::SetInterruptHandler(Service::GSP::InterruptHandler handler) {
    impl->signal_interrupt = handler;
    impl->front.SetInterruptHandler(handler);
    impl->pica.SetInterruptHandler(impl->no_interrupt);
}

void GPU::FlushRegion(PAddr addr, u32 size) {
    WaitForPicaThread();
    impl->rasterizer->FlushRegion(addr, size);
}

void GPU::InvalidateRegion(PAddr addr, u32 size) {
    WaitForPicaThread();
    impl->rasterizer->InvalidateRegion(addr, size);
}

void GPU::ClearAll(bool flush) {
    WaitForPicaThread();
    impl->rasterizer->ClearAll(flush);
    impl->gpu_written.clear();
}

void GPU::Execute(const Service::GSP::Command& command) {
    using Service::GSP::CommandId;
    auto& regs = impl->front.regs;

    switch (command.id) {
    case CommandId::RequestDma: {
        impl->system.Memory().RasterizerFlushVirtualRegion(
            command.dma_request.source_address, command.dma_request.size, Memory::FlushMode::Flush);
        impl->system.Memory().RasterizerFlushVirtualRegion(command.dma_request.dest_address,
                                                           command.dma_request.size,
                                                           Memory::FlushMode::Invalidate);

        // TODO(Subv): These memory accesses should not go through the application's memory mapping.
        // They should go through the GSP module's memory mapping.
        const auto process = impl->system.Kernel().GetCurrentProcess();
        impl->memory.CopyBlock(*process, command.dma_request.dest_address,
                               command.dma_request.source_address, command.dma_request.size);

        auto is_vram = [&](u32 addr) {
            return addr >= Memory::VRAM_VADDR && addr <= Memory::VRAM_VADDR_END;
        };

        u64 delay = DelayGenerator::CalculateDelayNanoseconds(
            DelayGenerator::GetCopyMode(is_vram(command.dma_request.source_address),
                                        is_vram(command.dma_request.dest_address)),
            false, command.dma_request.size);

        impl->signal_interrupt(Service::GSP::InterruptId::DMA, delay);
        break;
    }
    case CommandId::SubmitCmdList: {
        auto& params = command.submit_gpu_cmdlist;
        auto& cmdbuffer = regs.internal.pipeline.command_buffer;

        // Write to the command buffer GPU registers
        cmdbuffer.addr[0].Assign(VirtualToPhysicalAddress(params.address) >> 3);
        cmdbuffer.size[0].Assign(params.size >> 3);
        cmdbuffer.trigger[0] = 1;
        PushWork(
            [this, cmdbuffer] { impl->pica.regs.internal.pipeline.command_buffer = cmdbuffer; },
            JobKind::Small);

        // Trigger processing of the command list
        SubmitCmdList(0);
        break;
    }
    case CommandId::MemoryFill: {
        auto& params = command.memory_fill;
        auto& memfill = regs.memory_fill_config;

        // Write to the memory fill GPU registers.
        // If both buffers are set GSP dispatches PSC0 only.
        const bool has_both_bufs = params.start1 != 0 && params.start2 != 0;
        if (params.start1 != 0) {
            memfill[0].address_start = VirtualToPhysicalAddress(params.start1) >> 3;
            memfill[0].address_end = VirtualToPhysicalAddress(params.end1) >> 3;
            memfill[0].value_32bit = params.value1;
            memfill[0].control = params.control1;
            PushWork([this, fill = memfill[0]] { impl->pica.regs.memory_fill_config[0] = fill; },
                     JobKind::Small);
            MemoryFill(0, has_both_bufs ? std::numeric_limits<u32>::max() : 0);
        }
        if (params.start2 != 0) {
            memfill[1].address_start = VirtualToPhysicalAddress(params.start2) >> 3;
            memfill[1].address_end = VirtualToPhysicalAddress(params.end2) >> 3;
            memfill[1].value_32bit = params.value2;
            memfill[1].control = params.control2;
            PushWork([this, fill = memfill[1]] { impl->pica.regs.memory_fill_config[1] = fill; },
                     JobKind::Small);
            MemoryFill(1, has_both_bufs ? 0 : 1);
        }
        break;
    }
    case CommandId::DisplayTransfer: {
        auto& params = command.display_transfer;
        auto& display_transfer = regs.display_transfer_config;

        // Write to the transfer engine GPU registers.
        display_transfer.input_address = VirtualToPhysicalAddress(params.in_buffer_address) >> 3;
        display_transfer.output_address = VirtualToPhysicalAddress(params.out_buffer_address) >> 3;
        display_transfer.input_size = params.in_buffer_size;
        display_transfer.output_size = params.out_buffer_size;
        display_transfer.flags = params.flags;
        display_transfer.trigger.Assign(1);
        PushWork(
            [this, config = display_transfer] { impl->pica.regs.display_transfer_config = config; },
            JobKind::Small);

        // Trigger the display transfer.
        MemoryTransfer();
        break;
    }
    case CommandId::TextureCopy: {
        auto& params = command.texture_copy;
        auto& texture_copy = regs.display_transfer_config;

        // Write to the transfer engine GPU registers.
        texture_copy.input_address = VirtualToPhysicalAddress(params.in_buffer_address) >> 3;
        texture_copy.output_address = VirtualToPhysicalAddress(params.out_buffer_address) >> 3;
        texture_copy.texture_copy.size = params.size;
        texture_copy.texture_copy.input_size = params.in_width_gap;
        texture_copy.texture_copy.output_size = params.out_width_gap;
        texture_copy.flags = params.flags;
        texture_copy.trigger.Assign(1);
        PushWork(
            [this, config = texture_copy] { impl->pica.regs.display_transfer_config = config; },
            JobKind::Small);

        // Trigger the texture copy.
        MemoryTransfer();
        break;
    }
    case CommandId::CacheFlush: {
        // Rasterizer flushing handled elsewhere in CPU read/write and other GPU handlers
        // Use command.cache_flush.regions to implement this handler
        break;
    }
    default:
        LOG_ERROR(HW_GPU, "Unknown command {:#08X}", command.id.Value());
    }

    // Notify debugger that a GSP command was processed.
    if (impl->debug_context) {
        impl->debug_context->OnEvent(Pica::DebugContext::Event::GSPCommandProcessed, &command);
    }
}

void GPU::SetBufferSwap(u32 screen_id, const Service::GSP::FrameBufferInfo& info) {
    const PAddr phys_address_left = VirtualToPhysicalAddress(info.address_left);
    const PAddr phys_address_right = VirtualToPhysicalAddress(info.address_right);
    right_eye_disabler->OnSwap(screen_id, phys_address_left, phys_address_right, info.stride,
                               info.format);

    // Update framebuffer properties.
    auto& framebuffer = impl->front.regs.framebuffer_config[screen_id];
    if (info.active_fb == 0) {
        framebuffer.address_left1 = phys_address_left;
        framebuffer.address_right1 = phys_address_right;
    } else {
        framebuffer.address_left2 = phys_address_left;
        framebuffer.address_right2 = phys_address_right;
    }

    framebuffer.stride = info.stride;
    framebuffer.format = info.format;
    framebuffer.active_fb = info.shown_fb;
    PushWork([this, screen_id,
              config = framebuffer] { impl->pica.regs.framebuffer_config[screen_id] = config; },
             JobKind::Ahead);

    // Notify debugger about the buffer swap.
    if (impl->debug_context) {
        impl->debug_context->OnEvent(Pica::DebugContext::Event::BufferSwapped, nullptr);
    }

    if (screen_id == 0) {
        MicroProfileFlip();
        impl->system.perf_stats->EndGameFrame();
        right_eye_disabler->ReportEndFrame();
    }
}

void GPU::SetColorFill(const Pica::ColorFill& fill) {
    impl->front.regs_lcd.color_fill_top = fill;
    impl->front.regs_lcd.color_fill_bottom = fill;
    PushWork(
        [this, fill] {
            impl->pica.regs_lcd.color_fill_top = fill;
            impl->pica.regs_lcd.color_fill_bottom = fill;
        },
        JobKind::Ahead);
}

u32 GPU::ReadReg(VAddr addr) {
    switch (addr & 0xFFFFF000) {
    case VADDR_LCD: {
        const u32 offset = addr - VADDR_LCD;
        const u32 index = offset / sizeof(u32);
        ASSERT(addr % sizeof(u32) == 0);
        ASSERT(index < Pica::RegsLcd::NumIds());
        return impl->front.regs_lcd[index];
    }
    case VADDR_GPU:
    case VADDR_GPU + 0x1000: {
        const u32 offset = addr - VADDR_GPU;
        const u32 index = offset / sizeof(u32);
        ASSERT(addr % sizeof(u32) == 0);
        ASSERT(index < Pica::PicaCore::Regs::NUM_REGS);
        return impl->front.regs.reg_array[index];
    }
    default:
        UNREACHABLE_MSG("Read from unknown GPU address {:#08X}", addr);
    }
}

void GPU::WriteReg(VAddr addr, u32 data) {
    ReleaseHeldWork(); // It may be about the screens.
    switch (addr & 0xFFFFF000) {
    case VADDR_LCD: {
        const u32 offset = addr - VADDR_LCD;
        const u32 index = offset / sizeof(u32);
        ASSERT(addr % sizeof(u32) == 0);
        ASSERT(index < Pica::RegsLcd::NumIds());
        impl->front.regs_lcd[index] = data;
        PushWork([this, index, data] { impl->pica.regs_lcd[index] = data; }, JobKind::Small);
        break;
    }
    case VADDR_GPU:
    case VADDR_GPU + 0x1000: {
        const u32 offset = addr - VADDR_GPU;
        const u32 index = offset / sizeof(u32);

        ASSERT(addr % sizeof(u32) == 0);
        ASSERT(index < Pica::PicaCore::Regs::NUM_REGS);
        impl->front.regs.reg_array[index] = data;
        PushWork(
            [this, index, data] {
                impl->pica.regs.reg_array[index] = data;
                constexpr u32 first = GPU_REG_INDEX(internal);
                if (index >= first && index < first + Pica::RegsInternal::NUM_REGS) {
                    impl->pica.dirty_regs.Set(index - first);
                }
            },
            JobKind::Small);

        // Handle registers that trigger GPU actions
        switch (index) {
        case GPU_REG_INDEX(memory_fill_config[0].trigger):
            MemoryFill(0, 0);
            break;
        case GPU_REG_INDEX(memory_fill_config[1].trigger):
            MemoryFill(1, 1);
            break;
        case GPU_REG_INDEX(display_transfer_config.trigger):
            MemoryTransfer();
            break;
        case GPU_REG_INDEX(internal.pipeline.command_buffer.trigger[0]):
            SubmitCmdList(0);
            break;
        case GPU_REG_INDEX(internal.pipeline.command_buffer.trigger[1]):
            SubmitCmdList(1);
            break;
        default:
            break;
        }
        break;
    }
    default:
        UNREACHABLE_MSG("Write to unknown GPU address {:#08X}", addr);
    }
}

VideoCore::RendererBase& GPU::Renderer() {
    WaitForPicaThread();
    return *impl->renderer;
}

Pica::PicaCore& GPU::PicaCore() {
    return impl->pica;
}

const Pica::PicaCore& GPU::PicaCore() const {
    return impl->pica;
}

GraphicsDebugger& GPU::Debugger() {
    return impl->gpu_debugger;
}

void GPU::ApplyPerProgramSettings(u64 program_ID) {
    auto hack = Common::Hacks::hack_manager.GetHack(
        Common::Hacks::HackType::ACCURATE_MULTIPLICATION, program_ID);
    bool use_accurate_mul = Settings::values.shaders_accurate_mul.GetValue();
    if (hack) {
        switch (hack->mode) {
        case Common::Hacks::HackAllowMode::DISALLOW:
            use_accurate_mul = false;
            break;
        case Common::Hacks::HackAllowMode::FORCE:
            use_accurate_mul = true;
            break;
        case Common::Hacks::HackAllowMode::ALLOW:
        default:
            break;
        }
    }
    WaitForPicaThread();
    impl->rasterizer->SetAccurateMul(use_accurate_mul);
}

namespace {
bool UsesDestAlpha(Pica::FramebufferRegs::BlendFactor factor) {
    using Factor = Pica::FramebufferRegs::BlendFactor;
    return factor == Factor::DestAlpha || factor == Factor::OneMinusDestAlpha ||
           factor == Factor::SourceAlphaSaturate;
}

/// Where a draw goes, for following what the pictures are made from
RightEyeFlow::Targets DrawTargets(const Pica::RegsInternal& regs, Pica::ColorCover cover,
                                  bool keeps_alpha) {
    using Pica::FramebufferRegs;
    const auto& framebuffer = regs.framebuffer;
    const auto& fb = framebuffer.framebuffer;
    const auto& merger = framebuffer.output_merger;
    const auto viewport = regs.rasterizer.GetViewportRect();
    const auto height = static_cast<s32>(fb.GetHeight());
    const s32 bottom = std::clamp(viewport.bottom, 0, height);
    const s32 top = std::clamp(viewport.top, bottom, height);
    // The highest row comes first in memory, if it isn't flipped.
    const RightEyeFlow::Target base{
        .width = fb.GetWidth(),
        .height = fb.GetHeight(),
        .first_row = static_cast<u32>(fb.IsFlipped() ? bottom : height - top),
        .last_row = static_cast<u32>(fb.IsFlipped() ? top : height - bottom)};
    RightEyeFlow::Targets targets;
    if (framebuffer.IsShadowRendering() ||
        (fb.allow_color_write != 0 && (merger.depth_color_mask & 0xF00) != 0)) {
        auto& color = targets[0].emplace(base);
        color.start = fb.GetColorBufferPhysicalAddress();
        color.bytes = static_cast<u32>(fb.color_format.Value()) <= 4
                          ? FramebufferRegs::BytesPerColorPixel(fb.color_format)
                          : 4;
        color.replaces = cover != Pica::ColorCover::None;
        color.to_edge = cover == Pica::ColorCover::Whole;
        color.keeps_alpha = keeps_alpha;
        color.uses_alpha = merger.alphablend_enable != 0 &&
                           (UsesDestAlpha(merger.alpha_blending.factor_source_rgb) ||
                            UsesDestAlpha(merger.alpha_blending.factor_dest_rgb));
    }
    if (framebuffer.UsesDepthStencil()) {
        auto& depth = targets[1].emplace(base);
        depth.start = fb.GetDepthBufferPhysicalAddress();
        depth.bytes = static_cast<u32>(fb.depth_format.Value()) == 1
                          ? 4
                          : FramebufferRegs::BytesPerDepthPixel(fb.depth_format);
        depth.writes = (fb.allow_depth_write != 0 && merger.depth_write_enable != 0) ||
                       (fb.allow_stencil_write != 0 && merger.stencil_test.enable != 0);
    }
    return targets;
}

/// Adds which rows the draw reads of its textures, where that's known.
void FindTextureRows(std::vector<RightEyeFlow::Texture>& textures,
                     const std::array<Pica::TextureRows, 3>& units) {
    for (const auto& unit : units) {
        for (auto& texture : textures) {
            // One of them for each unit, also if units have the same texture
            if (unit.row != 0 && texture.row == 0 && texture.range.start == unit.address) {
                texture.row = unit.row;
                texture.first_row = unit.first;
                texture.last_row = unit.last;
                texture.scale = unit.scale;
                texture.offset = unit.offset;
                texture.smooth = unit.smooth;
                texture.unit = static_cast<u32>(&unit - units.data());
                break;
            }
        }
    }
}
} // Anonymous namespace

void GPU::SubmitCmdList(u32 index) {
    // Check if a command list was triggered.
    auto& config = impl->front.regs.internal.pipeline.command_buffer;
    if (!config.trigger[index]) {
        return;
    }

    VideoCore::ScopedPerfTimer perf_timer{VideoCore::g_perf_counters.cmdlist_us};

    // The front copy reads the list (and any lists it jumps to) without drawing, keeping a copy
    // of the words and of each draw's vertex and index data, and holding the pages the draws
    // use. The PICA copy then runs those words: draws if the list is to be drawn, otherwise only
    // its registers, so both copies stay the same.
    const PAddr addr = config.GetPhysicalAddress(index);
    const u32 size = config.GetSize(index);
    const bool allowed = right_eye_disabler->ShouldAllowCmdQueueTrigger(addr, size);
    right_eye_disabler->OnList();
    auto* const hold = impl->swarm_hold.get();
    SwarmHold::FatePtr fate;
    if (hold) {
        fate = hold->OnList(right_eye_disabler->LastList(), allowed,
                            !impl->pica.element_finder.IsActive());
        if (hold->Holding()) {
            impl->pica_thread->Park();
        }
    }
    struct ListWork {
        Pica::PicaCore::ListCopies lists;
        std::vector<Pica::PicaCore::DrawCopies> draws;
        std::vector<Pica::DrawPlan> draw_plans;
        std::deque<std::vector<u8>> copy_storage;
        std::vector<Pica::DrawDataKeeper::Bytes> kept_storage;
    };
    auto work = std::make_shared<ListWork>();
    auto& front = impl->front;
    front.list_capture = &work->lists;
    if (allowed) {
        auto& flow = right_eye_disabler->Flow();
        const bool follow = flow.Following();
        front.region_sink = [this, follow](PAddr region, u32 region_size, Pica::RegionUse use) {
            Hold(region, region_size, use);
            if (follow) {
                if (use == Pica::RegionUse::RenderTarget) {
                    impl->draw_textures.clear(); // The targets come first.
                } else if (use == Pica::RegionUse::Texture) {
                    impl->draw_textures.push_back({.range = {region, region + region_size}});
                }
            }
            if (auto* const hold = impl->swarm_hold.get()) {
                const auto& framebuffer = impl->front.regs.internal.framebuffer;
                if (use == Pica::RegionUse::RenderTarget &&
                    region == framebuffer.framebuffer.GetDepthBufferPhysicalAddress() &&
                    !framebuffer.UsesDepthStencil()) {
                    return; // Only named
                }
                if (use == Pica::RegionUse::RenderTarget) {
                    hold->OnTarget(region, region_size);
                } else if (use == Pica::RegionUse::Texture) {
                    hold->OnTexture(region, region_size);
                }
            }
        };
        if (follow) {
            front.draw_plans = &work->draw_plans;
            front.plan_draw = [this, &flow](Pica::ColorCover cover, bool arrays, bool is_indexed) {
                auto& textures = impl->draw_textures;
                const auto& regs = impl->front.regs.internal;
                // Most textures are the game's own.
                std::erase_if(textures,
                              [&](const auto& texture) { return !flow.Knows(texture.range); });
                if (arrays && !textures.empty()) {
                    FindTextureRows(textures, impl->front.GetTextureRows(is_indexed));
                }
                using Fate = RightEyeFlow::Fate;
                const auto plan =
                    flow.OnDraw(DrawTargets(regs, cover, impl->front.cover_keeps_alpha), textures,
                                impl->front.cover_boxes);
                Pica::DrawPlan draw;
                if (plan.fate == Fate::LeaveOut) {
                    draw.fate = Pica::DrawFate::LeaveOut;
                } else if (plan.fate == Fate::FillEdges) {
                    draw.fate = Pica::DrawFate::FillEdges;
                } else if (plan.fate == Fate::Narrow) {
                    const auto& fb = regs.framebuffer.framebuffer;
                    const u32 height = fb.GetHeight();
                    draw.first_row = fb.IsFlipped() ? plan.first_row : height - plan.last_row;
                    draw.last_row = fb.IsFlipped() ? plan.last_row : height - plan.first_row;
                }
                for (const auto& stretch : plan.stretches) {
                    draw.stretches.push_back({stretch.unit, stretch.row, stretch.to});
                }
                return draw;
            };
        }
        front.draw_copies = &work->draws;
        front.copy_storage = &work->copy_storage;
        front.data_keeper = impl->data_keeper.get();
        front.kept_storage = &work->kept_storage;
        front.before_copy = [this](PAddr region, u32 region_size) {
            // Vertices the GPU drew earlier (render to vertex buffer): like the draw's own flush.
            if (boost::icl::intersects(impl->gpu_written,
                                       Impl::Interval{region, region + region_size})) {
                right_eye_disabler->Flow().OnRead({region, region + region_size});
                // Only the work already pushed has to finish. The holds stay: this list's own
                // draws, predicted so far, haven't been pushed yet.
                ReleaseHeldWork();
                impl->pica_thread->WaitIdle();
                impl->memory.ApplyDeferredMarks();
                impl->rasterizer->FlushRegion(region, region_size);
            }
        };
        front.reports_textures = true;
    }
    front.ProcessCmdList(addr, size, true);
    front.list_capture = nullptr;
    front.region_sink = nullptr;
    front.plan_draw = nullptr;
    front.draw_plans = nullptr;
    front.draw_copies = nullptr;
    front.copy_storage = nullptr;
    front.data_keeper = nullptr;
    front.kept_storage = nullptr;
    front.before_copy = nullptr;
    front.reports_textures = false;
    {
        const auto& fb = front.regs.internal.framebuffer.framebuffer;
        const PAddr color = fb.GetColorBufferPhysicalAddress();
        const PAddr color_end = color + fb.GetWidth() * fb.GetHeight() * 4;
        right_eye_disabler->OnListRan(color, color_end);
        if (hold && !allowed) {
            hold->OnListLeftOut({color, color_end});
        }
    }
    if (hold) {
        hold->OnListEnd(work->draws.size());
    }
    auto waiting = std::make_shared<const Pica::WaitingList>(Pica::WaitingList{
        .owner = work,
        .copies = &work->lists,
        .plans = &work->draw_plans,
        .addr = addr,
        .size = size,
        .allowed = allowed,
        .dropped = fate ? std::shared_ptr<const bool>{fate, &fate->drop} : nullptr,
    });
    auto run = [this, work, addr, size, allowed, index, fate] {
        MICROPROFILE_SCOPE(GPU_CmdlistProcessing);
        const bool draw = allowed && !(fate && fate->drop);
        if (allowed && !draw && VideoCore::PerfLogEnabled() && !work->lists.empty()) {
            // Counted as if it was drawn, so replays can still be compared.
            const auto& bytes = work->lists.front().second;
            VideoCore::Bump(VideoCore::g_perf_counters.cmdlist_hash,
                            Common::ComputeHash64(bytes.data(), bytes.size()));
        }
        auto& pica = impl->pica;
        pica.list_source = &work->lists;
        pica.draw_copies_in = &work->draws;
        pica.draw_copy_next = 0;
        pica.draw_plans_in = &work->draw_plans;
        pica.draw_plan_next = 0;
        pica.ProcessCmdList(addr, size, !draw);
        pica.list_source = nullptr;
        pica.draw_copies_in = nullptr;
        pica.draw_plans_in = nullptr;
        pica.regs.internal.pipeline.command_buffer.trigger[index] = 0;
    };
    PushWork(std::move(run), JobKind::Normal, std::move(waiting));
    config.trigger[index] = 0;
}

void GPU::MemoryFill(u32 index, u32 intr_index) {
    // Check if a memory fill was triggered.
    auto& config = impl->front.regs.memory_fill_config[index];
    if (!config.trigger) {
        return;
    }

    right_eye_disabler->OnFill(config.GetStartAddress(), config.GetEndAddress());
    right_eye_disabler->Flow().OnFill({config.GetStartAddress(), config.GetEndAddress()});
    if (impl->swarm_hold) {
        impl->swarm_hold->OnFill({config.GetStartAddress(), config.GetEndAddress()});
    }

    // Perform memory fill.
    Hold(config.GetStartAddress(), config.GetEndAddress() - config.GetStartAddress(),
         Pica::RegionUse::Output);
    PushWork([this, fill = config, index] {
        VideoCore::ScopedPerfTimer perf_timer{VideoCore::g_perf_counters.transfer_us};
        if (impl->pica.element_finder.IsActive()) {
            impl->pica.element_finder.OnFill(fill);
        }
        if (!impl->rasterizer->AccelerateFill(fill)) {
            impl->sw_blitter->MemoryFill(fill);
        }
        auto& done = impl->pica.regs.memory_fill_config[index];
        done.trigger.Assign(0);
        done.finished.Assign(1);
    });

    // Treat fill as texture transfer from VRAM
    u64 delay = DelayGenerator::CalculateDelayNanoseconds(
        DelayGenerator::GetCopyMode(true, config.IsVRAM()), true,
        config.GetEndAddress() - config.GetStartAddress());

    // It seems that it won't signal interrupt if "address_start" is zero.
    // TODO: hwtest this
    if (config.GetStartAddress() != 0) {
        if (intr_index == 0) {
            impl->signal_interrupt(Service::GSP::InterruptId::PSC0, delay);
        } else if (intr_index == 1) {
            impl->signal_interrupt(Service::GSP::InterruptId::PSC1, delay);
        }
    }

    // Reset "trigger" flag and set the "finish" flag
    // This was confirmed to happen on hardware even if "address_start" is zero.
    config.trigger.Assign(0);
    config.finished.Assign(1);
}

void GPU::MemoryTransfer() {
    // Check if a transfer was triggered.
    auto& config = impl->front.regs.display_transfer_config;
    if (!config.trigger.Value()) {
        return;
    }

    // Notify debugger about the display transfer.
    if (impl->debug_context) {
        impl->debug_context->OnEvent(Pica::DebugContext::Event::IncomingDisplayTransfer, nullptr);
    }

    u64 delay{};
    bool run = false;
    SwarmHold::Fates fates; // Of the pictures it copies
    auto& flow = right_eye_disabler->Flow();
    // Perform memory transfer
    if (config.is_texture_copy) {
        // Rows of `width` bytes, `gap` bytes apart
        const auto span = [&](u32 width, u32 gap) {
            const u32 size = config.texture_copy.size & ~0xFu;
            const u32 row = width * 16;
            return row == 0 ? size : (size + row - 1) / row * (row + gap * 16);
        };
        const PAddr src = config.GetPhysicalInputAddress();
        const PAddr dst = config.GetPhysicalOutputAddress();
        const u32 src_size = span(config.texture_copy.input_width, config.texture_copy.input_gap);
        const u32 dst_size = span(config.texture_copy.output_width, config.texture_copy.output_gap);
        const SwarmHold::Lines lines{{dst, dst + dst_size},
                                     config.texture_copy.output_width,
                                     config.texture_copy.output_gap};
        if (!right_eye_disabler->SkipCopy(src, src + src_size, dst, dst + dst_size)) {
            const bool gaps = lines.width != 0 && lines.gap != 0;
            run = !flow.OnCopy({src, src + src_size}, {dst, dst + dst_size}, gaps);
            Hold(src, src_size, Pica::RegionUse::CopySource);
            Hold(dst, dst_size, Pica::RegionUse::Output);
            if (impl->swarm_hold) {
                fates = impl->swarm_hold->OnCopy({src, src + src_size}, lines);
            }
        } else {
            flow.OnFill({dst, dst + dst_size});
            if (impl->swarm_hold) {
                impl->swarm_hold->OnCopyLeftOut({src, src + src_size}, lines);
            }
        }
        right_eye_disabler->OnCopy(src, src + src_size, dst, dst + dst_size);
        delay = DelayGenerator::CalculateDelayNanoseconds(
            DelayGenerator::GetCopyMode(config.IsInputVRAM(), config.IsOutputVRAM()), true,
            config.texture_copy.size);
    } else {
        if (right_eye_disabler->ShouldAllowDisplayTransfer(
                config.GetPhysicalInputAddress(), config.input_height,
                static_cast<u64>(config.output_width | (config.output_height << 16)) |
                    static_cast<u64>(config.flags) << 32)) {
            const PAddr src = config.GetPhysicalInputAddress();
            const PAddr dst = config.GetPhysicalOutputAddress();
            const u32 src_size =
                config.input_width * config.input_height * BytesPerPixel(config.input_format);
            const u32 dst_size =
                config.output_width * config.output_height * BytesPerPixel(config.output_format);
            // Where it really goes, as RasterizerCache::AccelerateDisplayTransfer does it
            const u32 pixel = BytesPerPixel(config.output_format);
            const u32 width = config.output_width >> (config.scaling != config.NoScale);
            const u32 height = config.output_height >> (config.scaling == config.ScaleXY);
            PAddr start = dst;
            if (config.flip_vertically && config.crop_input_lines) {
                start += (config.input_width - config.output_width) * (config.output_height - 1) *
                         pixel;
            }
            const SwarmHold::Lines lines{{start, start + width * height * pixel}};
            if (!right_eye_disabler->SkipCopy(src, src + src_size, dst, dst + dst_size)) {
                // It reads as many lines as it writes.
                const u32 read_size = config.input_width * config.output_height *
                                      BytesPerPixel(config.input_format);
                const auto to = config.output_format.Value();
                const bool alpha = to != Pica::PixelFormat::RGB8 && to != Pica::PixelFormat::RGB565;
                run = !flow.OnCopy({src, src + read_size},
                                   {lines.range.start, lines.range.end}, false, alpha);
                Hold(src, src_size, Pica::RegionUse::CopySource);
                Hold(dst, dst_size, Pica::RegionUse::Output);
                if (impl->swarm_hold) {
                    fates = impl->swarm_hold->OnCopy({src, src + src_size}, lines);
                }
            } else {
                flow.OnFill({lines.range.start, lines.range.end});
                if (impl->swarm_hold) {
                    impl->swarm_hold->OnCopyLeftOut({src, src + src_size}, lines);
                }
            }
            right_eye_disabler->OnCopy(src, src + src_size, dst, dst + dst_size);
        }
        delay = DelayGenerator::CalculateDelayNanoseconds(
            DelayGenerator::GetCopyMode(config.IsInputVRAM(), config.IsOutputVRAM()), true,
            config.input_width * config.input_height * BytesPerPixel(config.input_format));
    }

    PushWork([this, transfer = config, run, fates = std::move(fates)] {
        MICROPROFILE_SCOPE(GPU_DisplayTransfer);
        VideoCore::ScopedPerfTimer perf_timer{VideoCore::g_perf_counters.transfer_us};
        if (impl->pica.element_finder.IsActive()) {
            impl->pica.element_finder.OnTransfer(transfer);
        }
        if (run && !SwarmHold::AllDropped(fates)) {
            if (transfer.is_texture_copy) {
                if (!impl->rasterizer->AccelerateTextureCopy(transfer)) {
                    impl->sw_blitter->TextureCopy(transfer);
                }
            } else if (!impl->rasterizer->AccelerateDisplayTransfer(transfer)) {
                impl->sw_blitter->DisplayTransfer(transfer);
            }
        }
        impl->pica.regs.display_transfer_config.trigger.Assign(0);
    });

    // Complete transfer.
    config.trigger.Assign(0);
    impl->signal_interrupt(Service::GSP::InterruptId::PPF, delay);
}

void GPU::VBlankCallback(std::uintptr_t user_data, s64 cycles_late) {
    // Signal to GSP that GPU interrupt has occurred
    impl->signal_interrupt(Service::GSP::InterruptId::PDC0, 0);
    impl->signal_interrupt(Service::GSP::InterruptId::PDC1, 0);

    if (impl->pica.element_finder.IsActive()) {
        // Honeycomb element detection reads what the draws found: let them finish, so
        // triggers fire on the same frames as without the PICA thread.
        WaitForPicaThread();
        impl->pica.element_finder.OnVBlank();
    }

    if (impl->data_keeper) {
        impl->data_keeper->OnRefresh();
    }
    if (auto* const hold = impl->swarm_hold.get()) {
        std::array<SwarmHold::Range, 4> shown{};
        for (u32 screen = 0; screen < 2; ++screen) {
            const auto& framebuffer = impl->front.regs.framebuffer_config[screen];
            const u32 size = framebuffer.stride * (screen == 0 ? 400 : 320);
            const bool second = framebuffer.active_fb != 0;
            const PAddr left = second ? framebuffer.address_left2 : framebuffer.address_left1;
            const PAddr right = second ? framebuffer.address_right2 : framebuffer.address_right1;
            shown[screen * 2] = {left, left != 0 ? left + size : 0};
            shown[screen * 2 + 1] = {right, right != 0 ? right + size : 0};
        }
        const SwarmHold::Refresh refresh = hold->OnRefresh(shown);
        if (refresh.release) {
            impl->pica_thread->Unpark();
        }
        for (std::size_t eye = 0; eye < impl->shown_top.size(); ++eye) {
            const auto last = std::exchange(impl->shown_top[eye], shown[eye]);
            const auto& now = shown[eye];
            if (refresh.late_shown[eye] && last.start != 0 &&
                last.end - last.start == now.end - now.start &&
                (last.end <= now.start || now.end <= last.start)) {
                // A picture that was left out is shown after all: the last one stays instead.
                right_eye_disabler->HoldPicture(last.start, now.start, now.end - now.start);
            }
        }
    }

    // Present renderered frame. The shown buffers are read when the work runs.
    for (u32 screen = 0; screen < 2; ++screen) {
        const auto& framebuffer = impl->front.regs.framebuffer_config[screen];
        const u32 size = framebuffer.stride * (screen == 0 ? 400 : 320);
        const bool second = framebuffer.active_fb != 0;
        Hold(second ? framebuffer.address_left2 : framebuffer.address_left1, size,
             Pica::RegionUse::CopySource);
        Hold(second ? framebuffer.address_right2 : framebuffer.address_right1, size,
             Pica::RegionUse::CopySource);
    }
    PushWork([this] { impl->renderer->SwapBuffers(); }, JobKind::FrameEnd);
    if (impl->pica_thread->IsOn()) {
        // Speed limit, stats and window events stay on this thread, at the frame's own time.
        impl->renderer->FinishFrame();
    }
    // At most one frame waits on the PICA thread.
    impl->pica_thread->WaitFrames(1);
    if (impl->pica_thread->IsIdle()) {
        WaitForPicaThread(); // nothing to wait for: lets the held pages go
    }

    // Reschedule recurrent event
    impl->timing.ScheduleEvent(FRAME_TICKS - cycles_late, impl->vblank_event);
}

void GPU::RecreateRenderer(Frontend::EmuWindow& emu_window, Frontend::EmuWindow* secondary_window) {
    WaitForPicaThread();
    // Reset the renderer (this will destroy OpenGL resources)
    impl->renderer.reset();

    // Create a new renderer
    impl->renderer =
        VideoCore::CreateRenderer(emu_window, secondary_window, impl->pica, impl->system);
    impl->rasterizer = impl->renderer->Rasterizer();

    // Rebind the rasterizer to the PICA GPU
    impl->pica.BindRasterizer(impl->rasterizer);
    impl->renderer->SetFrameEndElsewhere(impl->pica_thread->IsOn());

    // Update the sw_blitter with the new rasterizer
    impl->sw_blitter = std::make_unique<SwRenderer::SwBlitter>(impl->memory, impl->rasterizer);

    // Re-apply per-game configuration and reload disk shader cache
    u64 program_id{};
    impl->system.GetAppLoader().ReadProgramId(program_id);
    ApplyPerProgramSettings(program_id);
    if (Settings::values.use_disk_shader_cache) {
        impl->renderer->Rasterizer()->LoadDefaultDiskResources(false, nullptr);
    }

    // Mark ALL GPU registers as dirty so current state gets uploaded to new renderer
    impl->pica.dirty_regs.SetAllDirty();

    // Also mark shader setups as dirty so uniforms get re-uploaded and
    // stale pointers to the old rasterizer's JIT cache are cleared.
    impl->pica.vs_setup.MarkUniformsWritten();
    impl->pica.vs_setup.cached_shader = nullptr;
    impl->pica.gs_setup.uniforms_dirty = true;
    impl->pica.gs_setup.cached_shader = nullptr;

    // Mark all cached LUT/table state in pica as dirty
    impl->pica.lighting.lut_dirty = impl->pica.lighting.LutAllDirty;
    impl->pica.fog.lut_dirty = true;
    impl->pica.proctex.table_dirty = impl->pica.proctex.TableAllDirty;
}

void GPU::ReleaseRenderer() {
    WaitForPicaThread();
    // Just reset the renderer to release OpenGL resources
    // Don't null out rasterizer pointer as it will become dangling
    impl->renderer.reset();
    impl->sw_blitter.reset();
    LOG_INFO(HW_GPU, "Renderer released for context destroy");
}

template <class Archive>
void GPU::serialize(Archive& ar, const u32 file_version) {
    WaitForPicaThread();
    ar & impl->pica;
    if (Archive::is_loading::value) {
        impl->front.LoadState(impl->pica.SaveState());
        impl->gpu_written.clear();
        right_eye_disabler->Flow().Reset();
    }
}

void GPU::SetRequiresShaderFixup(bool requires_fixup) {
    WaitForPicaThread();
    for (auto* pica : {&impl->front, &impl->pica}) {
        pica->vs_setup.SetRequiresShaderFixup(requires_fixup);
        pica->gs_setup.SetRequiresShaderFixup(requires_fixup);
    }
}

SERIALIZE_IMPL(GPU)

} // namespace VideoCore
