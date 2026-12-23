// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <chrono>
#include <cstdlib>
#include <map>
#include <mutex>
#include <thread>
#include <unordered_map>
#include "common/alignment.h"
#include "common/assert.h"
#include "video_core/perf_counters.h"
#include "video_core/renderer_metal/mtl_common.h"

namespace Metal {

// Device -------------------------------------------------------------------------------------

Device::Device() {
    @autoreleasepool {
        device = MTLCreateSystemDefaultDevice();
        queue = [device newCommandQueueWithMaxCommandBufferCount:64];
        queue.label = @"Honeybee";
    }

    using VideoCore::PixelFormat;
    const auto set = [this](PixelFormat format, MTLPixelFormat native, bool conversion,
                            u32 bytes) {
        FormatTraits& traits = format_table[static_cast<std::size_t>(format)];
        traits.native = native;
        traits.needs_conversion = conversion;
        traits.bytes_per_pixel = bytes;
    };
    // The same choices MoltenVK made for the Vulkan backend on these GPUs, so the texture codec
    // works the same way: RGBA8 is flipped, RGB8 widened, the 16-bit formats kept as they are.
    set(PixelFormat::RGBA8, MTLPixelFormatRGBA8Unorm, true, 4);
    set(PixelFormat::RGB8, MTLPixelFormatRGBA8Unorm, true, 4);
    set(PixelFormat::RGB5A1, MTLPixelFormatA1BGR5Unorm, false, 2);
    set(PixelFormat::RGB565, MTLPixelFormatB5G6R5Unorm, false, 2);
    set(PixelFormat::RGBA4, MTLPixelFormatABGR4Unorm, false, 2);
    // The texture formats are decoded to RGBA8.
    for (u32 format = static_cast<u32>(PixelFormat::IA8);
         format <= static_cast<u32>(PixelFormat::ETC1A4); ++format) {
        set(static_cast<PixelFormat>(format), MTLPixelFormatRGBA8Unorm, false, 4);
    }
    set(PixelFormat::D16, MTLPixelFormatDepth16Unorm, false, 2);
    set(PixelFormat::D24, MTLPixelFormatDepth32Float, true, 4);
    set(PixelFormat::D24S8, MTLPixelFormatDepth32Float_Stencil8, true, 4);
    for (const PixelFormat format : {PixelFormat::D16, PixelFormat::D24, PixelFormat::D24S8}) {
        format_table[static_cast<std::size_t>(format)].is_depth = true;
    }
    format_table[static_cast<std::size_t>(PixelFormat::D24S8)].has_stencil = true;

    using VideoCore::CustomPixelFormat;
    const auto set_custom = [this](CustomPixelFormat format, MTLPixelFormat native) {
        FormatTraits& traits = custom_table[static_cast<std::size_t>(format)];
        traits.native = native;
        traits.bytes_per_pixel = 4;
    };
    set_custom(CustomPixelFormat::RGBA8, MTLPixelFormatRGBA8Unorm);
    set_custom(CustomPixelFormat::ASTC4, MTLPixelFormatASTC_4x4_LDR);
    set_custom(CustomPixelFormat::ASTC6, MTLPixelFormatASTC_6x6_LDR);
    set_custom(CustomPixelFormat::ASTC8, MTLPixelFormatASTC_8x8_LDR);
    if ([device supportsBCTextureCompression]) {
        set_custom(CustomPixelFormat::BC1, MTLPixelFormatBC1_RGBA);
        set_custom(CustomPixelFormat::BC3, MTLPixelFormatBC3_RGBA);
        set_custom(CustomPixelFormat::BC5, MTLPixelFormatBC5_RGUnorm);
        set_custom(CustomPixelFormat::BC7, MTLPixelFormatBC7_RGBAUnorm);
    }
}

Device::~Device() = default;

const FormatTraits& Device::GetTraits(VideoCore::PixelFormat format) const {
    const auto index = static_cast<std::size_t>(format);
    return index < format_table.size() ? format_table[index] : null_traits;
}

const FormatTraits& Device::GetTraits(VideoCore::CustomPixelFormat format) const {
    const auto index = static_cast<std::size_t>(format);
    return index < custom_table.size() ? custom_table[index] : null_traits;
}

// Scheduler ----------------------------------------------------------------------------------

struct Scheduler::PassTimer {
    static constexpr u32 SamplesPerBuffer = 4096; // 4 per pass
    static constexpr u64 LogEvery = 20000;        // passes

    id<MTLDevice> device;
    id<MTLCounterSet> set;
    std::mutex mutex;
    std::vector<id<MTLCounterSampleBuffer>> free;
    struct Total {
        u64 passes = 0;
        double vertex = 0.0; ///< GPU ticks
        double fragment = 0.0;
    };
    std::map<u32, Total> totals;
    u64 passes = 0;
    MTLTimestamp cpu_start = 0, gpu_start = 0;
    std::chrono::steady_clock::time_point clock_start;

    id<MTLCounterSampleBuffer> Take() {
        {
            std::scoped_lock lock{mutex};
            if (!free.empty()) {
                id<MTLCounterSampleBuffer> buffer = free.back();
                free.pop_back();
                return buffer;
            }
        }
        MTLCounterSampleBufferDescriptor* desc = [MTLCounterSampleBufferDescriptor new];
        desc.counterSet = set;
        desc.storageMode = MTLStorageModeShared;
        desc.sampleCount = SamplesPerBuffer;
        NSError* error = nil;
        id<MTLCounterSampleBuffer> buffer = [device newCounterSampleBufferWithDescriptor:desc
                                                                                   error:&error];
        if (!buffer) {
            LOG_ERROR(Render, "Metal: no pass timer: {}",
                      error ? error.localizedDescription.UTF8String : "");
        }
        return buffer;
    }

    /// A lighting setup's tag (PipelineCache::DrawTag) as "bloom 5L 3T dist spot".
    static std::string SetupName(u32 tag) {
        static constexpr std::array<const char*, 3> kinds{"own", "bloom", "uber"};
        tag -= 10000;
        const u32 atten = tag % 10;
        return fmt::format("{} {}L {}T{}{}", kinds[std::min<u32>(tag / 1000, 2)], tag / 100 % 10,
                           tag / 10 % 10, atten & 1 ? " dist" : "", atten & 2 ? " spot" : "");
    }

    static std::string TagName(u32 tag) {
        return tag >= 10000 ? SetupName(tag)
               : tag == 100 ? std::string{"own"}
               : tag == 101 ? std::string{"bloom"}
               : tag == 110 ? std::string{"own lit"}
               : tag == 111 ? std::string{"bloom lit"}
               : tag == 990 ? std::string{"blit"}
               : tag == 991 ? std::string{"compute"}
               : tag == 999 ? std::string{"other"}
                            : "uber " + std::to_string(tag);
    }

    double NsPerTick() {
        MTLTimestamp cpu_now = 0, gpu_now = 0;
        [device sampleTimestamps:&cpu_now gpuTimestamp:&gpu_now];
        const double ns = std::chrono::duration<double, std::nano>(
                              std::chrono::steady_clock::now() - clock_start)
                              .count();
        return gpu_now > gpu_start ? ns / (gpu_now - gpu_start) : 1.0;
    }

    double hitch_ms = 0.0; ///< HONEYBEE_METAL_DRAW_TIMING=3: command buffers this long are listed

    void Done(id<MTLCounterSampleBuffer> buffer, const std::vector<TimedPass>& tags,
              double buffer_ms) {
        NSData* data = [buffer resolveCounterRange:NSMakeRange(0, tags.size() * 4)];
        const auto* results = static_cast<const MTLCounterResultTimestamp*>(data.bytes);
        std::scoped_lock lock{mutex};
        free.push_back(buffer);
        struct Timed {
            std::size_t index;
            double vertex, fragment; ///< GPU ticks; blits and compute count as fragment
        };
        std::vector<Timed> timed;
        for (std::size_t i = 0; results && i < tags.size(); ++i) {
            const bool render = tags[i].tag < 990 || tags[i].tag >= 10000 || tags[i].tag == 999;
            const u64 vs = results[i * 4].timestamp, ve = results[i * 4 + 1].timestamp;
            const u64 fs = render ? results[i * 4 + 2].timestamp : vs;
            const u64 fe = render ? results[i * 4 + 3].timestamp : ve;
            if (vs == MTLCounterErrorValue || ve == MTLCounterErrorValue ||
                fs == MTLCounterErrorValue || fe == MTLCounterErrorValue || ve < vs || fe < fs) {
                continue;
            }
            const double vertex = render ? static_cast<double>(ve - vs) : 0.0;
            const double fragment = static_cast<double>(fe - fs);
            Total& total = totals[tags[i].tag];
            ++total.passes;
            total.vertex += vertex;
            total.fragment += fragment;
            timed.push_back({i, vertex, fragment});
        }
        passes += tags.size();
        if (hitch_ms > 0.0 && buffer_ms >= hitch_ms) {
            const double ns_per_tick = NsPerTick();
            double sum = 0.0;
            for (const Timed& t : timed) {
                sum += t.vertex + t.fragment;
            }
            std::sort(timed.begin(), timed.end(), [](const Timed& a, const Timed& b) {
                return a.vertex + a.fragment > b.vertex + b.fragment;
            });
            std::string list;
            for (std::size_t i = 0; i < std::min<std::size_t>(timed.size(), 12); ++i) {
                const TimedPass& pass = tags[timed[i].index];
                list += fmt::format("\n  {:>22} {:6.2f} ms (vertex {:5.2f})", TagName(pass.tag),
                                    (timed[i].vertex + timed[i].fragment) * ns_per_tick / 1e6,
                                    timed[i].vertex * ns_per_tick / 1e6);
                if (pass.width) {
                    list += fmt::format(" {}x{}", pass.width, pass.height);
                }
                if (pass.where.line()) {
                    list += fmt::format(" {}:{}", pass.where.function_name(), pass.where.line());
                }
            }
            LOG_WARNING(Render,
                        "Metal hitch: command buffer {:.1f} ms on the GPU, {} timed passes and "
                        "encoders {:.1f} ms; longest:{}",
                        buffer_ms, timed.size(), sum * ns_per_tick / 1e6, list);
        }
        if (passes < LogEvery) {
            return;
        }
        // GPU ticks to time, against the CPU's clock since the start.
        const double ns_per_tick = NsPerTick();
        for (const auto& [tag, total] : totals) {
            const std::string name = TagName(tag);
            LOG_INFO(Render,
                     "Metal pass time: {:>8}: {:6} passes, fragment {:8.1f} ms ({:6.1f} us each), "
                     "vertex {:7.1f} ms",
                     name, total.passes, total.fragment * ns_per_tick / 1e6,
                     total.fragment * ns_per_tick / 1e3 / total.passes,
                     total.vertex * ns_per_tick / 1e6);
        }
        totals.clear();
        passes = 0;
    }
};

struct Scheduler::PassLog {
    static constexpr u32 Frames = 600;
    std::unordered_map<std::string, u64> ends; ///< "why: function:line" -> render passes
    u64 passes = 0;
    u64 clear_passes = 0; ///< Passes of their own for a clear (not in passes)
    u64 resumes = 0;      ///< Passes back on the targets of the pass before last (A, B, A)
    u64 repeats = 0;      ///< Passes on the same targets as the last (A, A)
    std::unordered_map<std::string, u64> kinds; ///< Targets' sizes, loads and stores -> passes
    std::unordered_map<std::string, u64> blits; ///< What a blit copies, from where -> blits
    u32 frames = 0;
    std::array<std::array<const void*, 3>, 2> targets{}; ///< Color, its level, depth: last two

    void Begin(MTLRenderPassDescriptor* pass) {
        ++passes;
        const std::array<const void*, 3> now{
            (__bridge const void*)pass.colorAttachments[0].texture,
            reinterpret_cast<const void*>(pass.colorAttachments[0].level),
            (__bridge const void*)pass.depthAttachment.texture};
        static constexpr std::array<const char*, 4> loads{"keep", "load", "clear", "?"};
        static constexpr std::array<const char*, 6> stores{"drop", "store", "resolve", "s+r",
                                                           "unknown", "?"};
        const auto describe = [&](MTLRenderPassAttachmentDescriptor* a) -> std::string {
            if (!a.texture) {
                return "-";
            }
            return fmt::format("{}x{} f{} {}/{}", a.texture.width >> a.level,
                               a.texture.height >> a.level, static_cast<u32>(a.texture.pixelFormat),
                               loads[std::min<u32>(static_cast<u32>(a.loadAction), 3)],
                               stores[std::min<u32>(static_cast<u32>(a.storeAction), 5)]);
        };
        ++kinds[fmt::format("color {} | depth {}", describe(pass.colorAttachments[0]),
                            describe(pass.depthAttachment))];
        if (now == targets[0]) {
            ++repeats;
        } else if (now == targets[1]) {
            ++resumes;
        }
        targets[1] = targets[0];
        targets[0] = now;
    }

    static std::string Name(const char* why, const Where& where) {
        // "void Metal::TextureRuntime::ClearTexture(Surface &, ...)" -> "TextureRuntime::ClearTexture"
        std::string_view name = where.function_name();
        name = name.substr(0, name.find('('));
        if (const auto space = name.rfind(' '); space != std::string_view::npos) {
            name.remove_prefix(space + 1);
        }
        if (name.starts_with("Metal::")) {
            name.remove_prefix(7);
        }
        return fmt::format("{}: {}:{}", why, name, where.line());
    }

    void Log() {
        std::vector<std::pair<std::string, u64>> sorted(ends.begin(), ends.end());
        std::sort(sorted.begin(), sorted.end(),
                  [](const auto& a, const auto& b) { return a.second > b.second; });
        LOG_INFO(Render,
                 "Metal passes: {:.1f} per frame, and {:.1f} for clears alone; {:.1f} back on the "
                 "targets of the pass before last, {:.1f} on the same as the last; ended by:",
                 double(passes) / frames, double(clear_passes) / frames,
                 double(resumes) / frames, double(repeats) / frames);
        for (std::size_t i = 0; i < std::min<std::size_t>(sorted.size(), 15); ++i) {
            LOG_INFO(Render, "Metal passes: {:6.2f} per frame  {}", double(sorted[i].second) / frames,
                     sorted[i].first);
        }
        std::vector<std::pair<std::string, u64>> by_kind(kinds.begin(), kinds.end());
        std::sort(by_kind.begin(), by_kind.end(),
                  [](const auto& a, const auto& b) { return a.second > b.second; });
        for (std::size_t i = 0; i < std::min<std::size_t>(by_kind.size(), 12); ++i) {
            LOG_INFO(Render, "Metal pass targets: {:6.2f} per frame  {}",
                     double(by_kind[i].second) / frames, by_kind[i].first);
        }
        std::vector<std::pair<std::string, u64>> by_blit(blits.begin(), blits.end());
        std::sort(by_blit.begin(), by_blit.end(),
                  [](const auto& a, const auto& b) { return a.second > b.second; });
        for (std::size_t i = 0; i < std::min<std::size_t>(by_blit.size(), 12); ++i) {
            LOG_INFO(Render, "Metal blits: {:6.2f} per frame  {}", double(by_blit[i].second) / frames,
                     by_blit[i].first);
        }
        kinds.clear();
        blits.clear();
        ends.clear();
        passes = clear_passes = resumes = repeats = 0;
        frames = 0;
    }
};

Scheduler::Scheduler(Device& device_) : device{device_} {
    if (const char* log = std::getenv("HONEYBEE_METAL_PASS_LOG"); log && *log == '1') {
        pass_log = std::make_unique<PassLog>();
        LOG_INFO(Render, "Metal: logging what ends render passes");
    }
    const char* timing = std::getenv("HONEYBEE_METAL_DRAW_TIMING");
    id<MTLDevice> dev = device.Get();
    if (!timing || (*timing != '1' && *timing != '2' && *timing != '3') ||
        ![dev supportsCounterSampling:MTLCounterSamplingPointAtStageBoundary]) {
        return;
    }
    for (id<MTLCounterSet> set in dev.counterSets) {
        if ([set.name isEqualToString:MTLCommonCounterSetTimestamp]) {
            timer = std::make_shared<PassTimer>();
            timer->device = dev;
            timer->set = set;
            [dev sampleTimestamps:&timer->cpu_start gpuTimestamp:&timer->gpu_start];
            timer->clock_start = std::chrono::steady_clock::now();
            if (*timing == '3') {
                const char* ms = std::getenv("HONEYBEE_METAL_HITCH_MS");
                timer->hitch_ms = ms && *ms ? std::atof(ms) : 20.0;
                timing_hitches = true;
            }
            LOG_INFO(Render, "Metal: timing every render pass");
        }
    }
}

Scheduler::~Scheduler() {
    Finish();
}

id<MTLCommandBuffer> Scheduler::CommandBuffer() {
    SlowScope slow{"Scheduler::CommandBuffer"};
    if (!command_buffer) {
        @autoreleasepool {
            command_buffer = [device.Queue() commandBuffer];
            const u64 tick = current_tick;
            std::atomic<u64>* const done = &gpu_tick;
            [command_buffer addCompletedHandler:^(id<MTLCommandBuffer> buffer) {
              // Command buffers on one queue finish in order.
              u64 known = done->load(std::memory_order_relaxed);
              while (known < tick &&
                     !done->compare_exchange_weak(known, tick, std::memory_order_release)) {
              }
              // Command buffers can overlap on the GPU: only time not counted yet (as Vulkan).
              // Handlers of one queue run in order, on one thread at a time.
              static double last_end = 0.0;
              const double start = std::max(buffer.GPUStartTime, last_end);
              if (buffer.GPUEndTime > start) {
                  VideoCore::Bump(VideoCore::g_perf_counters.gpu_us,
                                  static_cast<u64>((buffer.GPUEndTime - start) * 1e6));
                  last_end = buffer.GPUEndTime;
              }
              if (buffer.status == MTLCommandBufferStatusError) {
                  LOG_ERROR(Render, "Metal: GPU work failed: {}",
                            buffer.error.localizedDescription.UTF8String);
              }
            }];
        }
    }
    return command_buffer;
}

void Scheduler::FrameDone() {
    if (pass_log && ++pass_log->frames >= PassLog::Frames) {
        pass_log->Log();
    }
}

void Scheduler::EndEncoding(Where where) {
    End("ended", where);
}

void Scheduler::End(const char* why, const Where& where) {
    if (render_encoder) {
        if (pass_log) {
            ++pass_log->ends[PassLog::Name(why, where)];
        }
        if (on_end_render) {
            on_end_render();
        }
        [render_encoder endEncoding];
        render_encoder = nil;
    }
    if (blit_encoder) {
        [blit_encoder endEncoding];
        blit_encoder = nil;
    }
    if (compute_encoder) {
        [compute_encoder endEncoding];
        compute_encoder = nil;
    }
}

void Scheduler::ClearLater(const Clear& clear) {
    MarkWritten(clear.texture);
    if (clear.whole) {
        // What was to be cleared before is cleared again.
        std::erase_if(pending_clears,
                      [&](const Clear& other) { return other.texture == clear.texture; });
    }
    pending_clears.push_back(clear);
}

std::vector<Scheduler::Clear> Scheduler::EncodePendingClears(MTLRenderPassDescriptor* except) {
    std::vector<Clear> in_pass;
    if (pending_clears.empty()) {
        return in_pass;
    }
    const auto attached = [except](const Clear& clear) {
        if (!except) {
            return false;
        }
        MTLRenderPassAttachmentDescriptor* attachment =
            clear.depth ? static_cast<MTLRenderPassAttachmentDescriptor*>(except.depthAttachment)
                        : except.colorAttachments[0];
        return attachment.texture == clear.texture && attachment.level == 0 &&
               attachment.slice == 0;
    };
    std::vector<Clear> clears;
    clears.swap(pending_clears);
    for (const Clear& clear : clears) {
        if (attached(clear) && !clear.whole) {
            in_pass.push_back(clear); // Drawn as the pass begins
            continue;
        }
        if (attached(clear)) {
            // The pass clears it as it starts, unless it overwrites it all anyway.
            if (clear.depth) {
                if (except.depthAttachment.loadAction == MTLLoadActionLoad) {
                    except.depthAttachment.loadAction = MTLLoadActionClear;
                    except.depthAttachment.clearDepth = clear.depth_value;
                }
                if (clear.stencil && except.stencilAttachment.texture == clear.texture &&
                    except.stencilAttachment.loadAction == MTLLoadActionLoad) {
                    except.stencilAttachment.loadAction = MTLLoadActionClear;
                    except.stencilAttachment.clearStencil = clear.stencil_value;
                }
            } else if (except.colorAttachments[0].loadAction == MTLLoadActionLoad) {
                except.colorAttachments[0].loadAction = MTLLoadActionClear;
                except.colorAttachments[0].clearColor = clear.color;
            }
            continue;
        }
        @autoreleasepool {
            // A pass of its own: all of it cleared as the load action, part of it drawn.
            const MTLLoadAction load = clear.whole ? MTLLoadActionClear : MTLLoadActionLoad;
            MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
            if (clear.depth) {
                pass.depthAttachment.texture = clear.texture;
                pass.depthAttachment.loadAction = load;
                pass.depthAttachment.storeAction = MTLStoreActionStore;
                pass.depthAttachment.clearDepth = clear.depth_value;
                if (clear.stencil) {
                    pass.stencilAttachment.texture = clear.texture;
                    pass.stencilAttachment.loadAction = load;
                    pass.stencilAttachment.storeAction = MTLStoreActionStore;
                    pass.stencilAttachment.clearStencil = clear.stencil_value;
                }
            } else {
                pass.colorAttachments[0].texture = clear.texture;
                pass.colorAttachments[0].loadAction = load;
                pass.colorAttachments[0].storeAction = MTLStoreActionStore;
                pass.colorAttachments[0].clearColor = clear.color;
            }
            MarkWritten(clear.texture);
            id<MTLRenderCommandEncoder> encoder =
                [CommandBuffer() renderCommandEncoderWithDescriptor:pass];
            if (!clear.whole && clear_drawer) {
                clear_drawer(encoder, pass, clear);
            }
            [encoder endEncoding];
            if (pass_log) {
                ++pass_log->clear_passes;
            }
        }
    }
    return in_pass;
}

id<MTLBlitCommandEncoder> Scheduler::BlitEncoder(Where where) {
    if (!blit_encoder) {
        End("blit", where);
        EncodePendingClears();
        @autoreleasepool {
            const u32 first = timer ? TakeSamples({990, 0, 0, where}) : ~0u;
            if (first != ~0u) {
                MTLBlitPassDescriptor* desc = [MTLBlitPassDescriptor blitPassDescriptor];
                desc.sampleBufferAttachments[0].sampleBuffer = samples;
                desc.sampleBufferAttachments[0].startOfEncoderSampleIndex = first;
                desc.sampleBufferAttachments[0].endOfEncoderSampleIndex = first + 1;
                blit_encoder = [CommandBuffer() blitCommandEncoderWithDescriptor:desc];
            } else {
                blit_encoder = [CommandBuffer() blitCommandEncoder];
            }
        }
    }
    return blit_encoder;
}

id<MTLComputeCommandEncoder> Scheduler::ComputeEncoder(Where where) {
    if (!compute_encoder) {
        End("compute", where);
        EncodePendingClears();
        @autoreleasepool {
            const u32 first = timer ? TakeSamples({991, 0, 0, where}) : ~0u;
            if (first != ~0u) {
                MTLComputePassDescriptor* desc = [MTLComputePassDescriptor computePassDescriptor];
                desc.sampleBufferAttachments[0].sampleBuffer = samples;
                desc.sampleBufferAttachments[0].startOfEncoderSampleIndex = first;
                desc.sampleBufferAttachments[0].endOfEncoderSampleIndex = first + 1;
                compute_encoder = [CommandBuffer() computeCommandEncoderWithDescriptor:desc];
            } else {
                compute_encoder = [CommandBuffer() computeCommandEncoder];
            }
        }
    }
    return compute_encoder;
}

void Scheduler::NoteBlit(id<MTLTexture> source, id<MTLTexture> dest, u32 src_w, u32 src_h,
                         u32 dst_w, u32 dst_h, Where where) {
    if (!pass_log) {
        return;
    }
    ++pass_log->blits[fmt::format("{}: {}x{} f{} ({}x{}) -> {}x{} f{} ({}x{})",
                                  PassLog::Name("from", where), source.width, source.height,
                                  static_cast<u32>(source.pixelFormat), src_w, src_h, dest.width,
                                  dest.height, static_cast<u32>(dest.pixelFormat), dst_w, dst_h)];
}

id<MTLRenderCommandEncoder> Scheduler::BeginRender(MTLRenderPassDescriptor* pass, Where where) {
    SlowScope slow{"Scheduler::BeginRender"};
    VideoCore::Bump(VideoCore::g_perf_counters.render_passes);
    End("new targets", where);
    if (pass_log) {
        pass_log->Begin(pass);
    }
    for (u32 i = 0; i < 4; ++i) {
        MarkWritten(pass.colorAttachments[i].texture, where);
    }
    MarkWritten(pass.depthAttachment.texture, where);
    MarkWritten(pass.stencilAttachment.texture, where);
    const std::vector<Clear> in_pass = EncodePendingClears(pass);
    if (timer) {
        id<MTLTexture> target =
            pass.colorAttachments[0].texture ? pass.colorAttachments[0].texture
                                             : pass.depthAttachment.texture;
        const u32 first =
            TakeSamples({pass_tag, target ? static_cast<u32>(target.width) : 0,
                         target ? static_cast<u32>(target.height) : 0, Where{}});
        if (first != ~0u) {
            MTLRenderPassSampleBufferAttachmentDescriptor* attachment =
                pass.sampleBufferAttachments[0];
            attachment.sampleBuffer = samples;
            attachment.startOfVertexSampleIndex = first;
            attachment.endOfVertexSampleIndex = first + 1;
            attachment.startOfFragmentSampleIndex = first + 2;
            attachment.endOfFragmentSampleIndex = first + 3;
        }
        pass_tag = 999;
    }
    @autoreleasepool {
        render_encoder = [CommandBuffer() renderCommandEncoderWithDescriptor:pass];
    }
    for (const Clear& clear : in_pass) {
        if (clear_drawer) {
            clear_drawer(render_encoder, pass, clear);
        }
    }
    return render_encoder;
}

u32 Scheduler::TakeSamples(const TimedPass& timed) {
    if (!samples) {
        samples = timer->Take();
    }
    if (!samples || (sample_tags.size() + 1) * 4 > PassTimer::SamplesPerBuffer) {
        return ~0u;
    }
    sample_tags.push_back(timed);
    return static_cast<u32>(sample_tags.size() - 1) * 4;
}

void Scheduler::Flush(Where where) {
    End("submit", where);
    EncodePendingClears();
    if (!command_buffer) {
        // Nothing recorded: the tick is done as soon as everything before it is.
        CommandBuffer();
    }
    @autoreleasepool {
        for (const auto& callback : on_submit) {
            callback(command_buffer);
        }
        if (samples) {
            std::shared_ptr<PassTimer> pass_timer = timer;
            id<MTLCounterSampleBuffer> buffer = samples;
            const std::vector<TimedPass> tags = std::move(sample_tags);
            [command_buffer addCompletedHandler:^(id<MTLCommandBuffer> done) {
              pass_timer->Done(buffer, tags, (done.GPUEndTime - done.GPUStartTime) * 1e3);
            }];
            samples = nil;
            sample_tags.clear();
        }
        [command_buffer commit];
    }
    last_committed = command_buffer;
    command_buffer = nil;
    ++current_tick;
}

void Scheduler::Finish(Where where) {
    Flush(where);
    VideoCore::ScopedPerfTimer perf_timer{VideoCore::g_perf_counters.vk_wait_us};
    @autoreleasepool {
        [last_committed waitUntilCompleted];
    }
}

void Scheduler::Wait(u64 tick, Where where) {
    if (IsFree(tick)) {
        return;
    }
    if (tick >= current_tick) {
        Flush(where);
    }
    VideoCore::ScopedPerfTimer perf_timer{VideoCore::g_perf_counters.vk_wait_us};
    // Ends with the last buffer handed over, which is at least this one.
    while (!IsFree(tick)) {
        @autoreleasepool {
            [last_committed waitUntilCompleted];
        }
        if (!IsFree(tick)) {
            std::this_thread::yield();
        }
    }
}

void Scheduler::WaitWhile(u64 tick, const std::function<void()>& meanwhile, Where where) {
    if (IsFree(tick)) {
        return;
    }
    if (tick >= current_tick) {
        Flush(where);
    }
    VideoCore::ScopedPerfTimer perf_timer{VideoCore::g_perf_counters.vk_wait_us};
    while (!IsFree(tick)) {
        meanwhile();
        std::this_thread::sleep_for(std::chrono::microseconds{500});
    }
}

// StreamBuffer -------------------------------------------------------------------------------

StreamBuffer::StreamBuffer(Device& device, Scheduler& scheduler_, u32 size, std::string_view label)
    : scheduler{scheduler_}, total_size{size}, region_size{size / NumRegions} {
    @autoreleasepool {
        buffer = [device.Get() newBufferWithLength:size options:MTLResourceStorageModeShared];
        buffer.label = [NSString stringWithUTF8String:std::string{label}.c_str()];
        data = static_cast<u8*>(buffer.contents);
    }
}

StreamBuffer::~StreamBuffer() = default;

StreamBuffer::Mapping StreamBuffer::Map(u32 size, u32 alignment) {
    SlowScope slow{"StreamBuffer::Map"};
    ASSERT_MSG(size <= total_size, "Stream buffer request too big");
    u32 offset = alignment > 1 ? Common::AlignUp(cursor, alignment) : cursor;
    bool invalidate = false;
    if (offset + size > total_size) {
        offset = 0;
        invalidate = true;
        ++lap;
    }
    // Waits for the GPU to be done with what it read from these regions in the last lap.
    const u32 first = offset / region_size;
    const u32 last = std::min((offset + std::max(size, 1U) - 1) / region_size, NumRegions - 1);
    for (u32 region = first; region <= last; ++region) {
        if (region_laps[region] != lap) {
            if (region_ticks[region] != 0 && !scheduler.IsFree(region_ticks[region])) {
                const auto start = std::chrono::steady_clock::now();
                const bool current = region_ticks[region] >= scheduler.CurrentTick();
                scheduler.Wait(region_ticks[region]);
                const double ms = std::chrono::duration<double, std::milli>(
                                      std::chrono::steady_clock::now() - start)
                                      .count();
                if (ms > 5.0 && ++slow_waits_logged <= 20) {
                    LOG_WARNING(Render, "Metal: {} waited {:.1f} ms for the GPU{}",
                                buffer.label.UTF8String, ms,
                                current ? " (this frame's own work)" : "");
                }
            }
            region_laps[region] = lap;
        }
    }
    cursor = offset;
    mapped_offset = offset;
    return {data + offset, offset, invalidate};
}

void StreamBuffer::Commit(u32 size) {
    if (size == 0) {
        return;
    }
    const u32 first = mapped_offset / region_size;
    const u32 last = std::min((mapped_offset + size - 1) / region_size, NumRegions - 1);
    const u64 tick = scheduler.CurrentTick();
    for (u32 region = first; region <= last; ++region) {
        region_ticks[region] = tick;
    }
    cursor = mapped_offset + size;
}

} // namespace Metal
