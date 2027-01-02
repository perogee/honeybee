// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <array>
#include <chrono>
#include <cstdlib>
#include <functional>
#include <optional>
#include <span>
#include <string>
#include <vector>
#include <fmt/format.h>
#include <fmt/ranges.h>
#include "common/logging/log.h"
#include "video_core/renderer_metal/mtl_blocks.h"
#include "video_core/renderer_metal/mtl_pipeline_cache.h"
#include "video_core/shader/generator/msl_shader_gen.h"

// What this device's GPU needs for Pollen's shaders and the ubershaders: Queen plans with it.

namespace Metal {

namespace {

namespace MSL = Pica::Shader::Generator::MSL;
namespace Pollen = MSL::Pollen;
namespace Binding = MSL::Binding;
using Pica::Shader::Generator::FSUniformData;
using Pica::Shader::Generator::GLSL::UberFSConfigData;
using Costs = Pollen::Costs;

NSString* const CostsKey = @"shader costs";
NSString* const CostsForKey = @"shader costs are for";

/// Other shaders, another GPU or another version of iOS need new ones.
NSString* CostsFor(id<MTLDevice> device) {
    return [NSString stringWithFormat:@"%@ %@ %@", FinishedKey(), device.architecture.name,
                                      NSProcessInfo.processInfo.operatingSystemVersionString];
}

/// Draws something unseen and says how long the GPU took.
class PixelTimer {
public:
    struct Draw {
        id<MTLRenderPipelineState> state;
        UberFSConfigData config{};
        MSL::UberDraw numbers{};
        std::vector<Pollen::WideSlot> slots;
        id<MTLVisibleFunctionTable> table = nil;
        Pollen::BlockCalls calls{}; ///< If it has a table
    };

    PixelTimer(id<MTLDevice> device, id<MTLCommandQueue> queue_)
        : queue{queue_}, settings{Pollen::CostSettings()} {
        // Like tables of slowly changing values: with zeros, some lights would end early.
        constexpr std::size_t Entries = 8192;
        tables = [device newBufferWithLength:Entries * 2 * sizeof(float)
                                     options:MTLResourceStorageModeShared];
        auto* const entries = static_cast<float*>(tables.contents);
        for (std::size_t i = 0; i < Entries; ++i) {
            entries[i * 2] = 0.3f + 0.5f * static_cast<float>(i % 256) / 256.0f;
            entries[i * 2 + 1] = 0.5f / 256.0f;
        }
        for (std::size_t i = 0; i < 3; ++i) {
            float* const vertex = vertices.data() + i * Floats;
            const float x = i == 1 ? 3.0f : -1.0f;
            const float y = i == 2 ? 3.0f : -1.0f;
            // Position, color, three texture coordinates, the first one's w, normal, view
            const std::array<float, Floats> all{x,    y,    -0.5f, 1.0f, 1.0f, 0.8f, 0.6f, 0.5f,
                                                x,    y,    y,     x,    x,    y,    1.0f, 0.0f,
                                                0.0f, 0.0f, 1.0f,  0.2f, 0.1f, 1.0f};
            std::ranges::copy(all, vertex);
        }
        MTLTextureDescriptor* const small =
            [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                               width:64
                                                              height:64
                                                           mipmapped:NO];
        small.usage = MTLTextureUsageShaderRead;
        small.storageMode = MTLStorageModeShared;
        texture = [device newTextureWithDescriptor:small];
        const std::vector<u32> pixels(64 * 64, 0xFFC08040);
        [texture replaceRegion:MTLRegionMake2D(0, 0, 64, 64)
                   mipmapLevel:0
                     withBytes:pixels.data()
                   bytesPerRow:64 * 4];
        sampler = [device newSamplerStateWithDescriptor:[MTLSamplerDescriptor new]];
        MTLTextureDescriptor* const big =
            [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                               width:Width
                                                              height:Height
                                                           mipmapped:NO];
        big.usage = MTLTextureUsageRenderTarget;
        big.storageMode = MTLStorageModePrivate;
        target = [device newTextureWithDescriptor:big];
    }

    const FSUniformData& Settings() const {
        return settings;
    }

    /// Milliseconds per million pixels, nothing if the GPU didn't do it: the app isn't in front.
    std::optional<double> Time(const Draw& draw) {
        @autoreleasepool {
            id<MTLCommandBuffer> commands = [queue commandBuffer];
            MTLRenderPassDescriptor* const pass = [MTLRenderPassDescriptor renderPassDescriptor];
            pass.colorAttachments[0].texture = target;
            pass.colorAttachments[0].loadAction = MTLLoadActionClear;
            pass.colorAttachments[0].storeAction = MTLStoreActionStore;
            id<MTLRenderCommandEncoder> encoder =
                [commands renderCommandEncoderWithDescriptor:pass];
            [encoder setRenderPipelineState:draw.state];
            [encoder setVertexBytes:vertices.data()
                             length:sizeof(vertices)
                            atIndex:Binding::VertexBuffers];
            [encoder setVertexBytes:&vertex_settings
                             length:sizeof(vertex_settings)
                            atIndex:Binding::VSUniforms];
            [encoder setFragmentBytes:&settings
                               length:sizeof(settings)
                              atIndex:Binding::FSUniforms];
            for (const u32 table : {Binding::LutLF, Binding::LutRG, Binding::LutRGBA}) {
                [encoder setFragmentBuffer:tables offset:0 atIndex:table];
            }
            [encoder setFragmentBytes:&draw.config
                               length:sizeof(draw.config)
                              atIndex:Binding::UberConfig];
            [encoder setFragmentBytes:&draw.numbers
                               length:sizeof(draw.numbers)
                              atIndex:Binding::UberDraw];
            // More than setFragmentBytes takes at the most
            if (!draw.slots.empty()) {
                const std::size_t size = draw.slots.size() * sizeof(draw.slots[0]);
                id<MTLBuffer> slots =
                    [queue.device newBufferWithBytes:draw.slots.data()
                                              length:size
                                             options:MTLResourceStorageModeShared];
                [encoder setFragmentBuffer:slots offset:0 atIndex:Binding::WideSlots];
            }
            if (draw.table) {
                [encoder setFragmentBytes:&draw.calls
                                   length:sizeof(draw.calls)
                                  atIndex:Binding::BlockCalls];
                [encoder setFragmentVisibleFunctionTable:draw.table atBufferIndex:Binding::Blocks];
            }
            for (NSUInteger unit = 0; unit < 3; ++unit) {
                [encoder setFragmentTexture:texture atIndex:unit];
                [encoder setFragmentSamplerState:sampler atIndex:unit];
            }
            // (They all blend: otherwise the GPU would leave out all but the last.)
            for (int layer = 0; layer < Layers; ++layer) {
                [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
            }
            [encoder endEncoding];
            [commands commit];
            [commands waitUntilCompleted];
            if (commands.status != MTLCommandBufferStatusCompleted) {
                return std::nullopt;
            }
            return (commands.GPUEndTime - commands.GPUStartTime) * 1000.0 /
                   (static_cast<double>(Width * Height) * Layers / 1e6);
        }
    }

    /// Milliseconds to begin and end a pass that goes on with a picture of a million pixels
    std::optional<double> TimePass(id<MTLRenderPipelineState> state) {
        constexpr int Passes = 16;
        @autoreleasepool {
            id<MTLCommandBuffer> commands = [queue commandBuffer];
            for (int i = 0; i < Passes; ++i) {
                MTLRenderPassDescriptor* const pass =
                    [MTLRenderPassDescriptor renderPassDescriptor];
                pass.colorAttachments[0].texture = target;
                pass.colorAttachments[0].loadAction = MTLLoadActionLoad;
                pass.colorAttachments[0].storeAction = MTLStoreActionStore;
                id<MTLRenderCommandEncoder> encoder =
                    [commands renderCommandEncoderWithDescriptor:pass];
                [encoder setRenderPipelineState:state];
                [encoder endEncoding];
            }
            [commands commit];
            [commands waitUntilCompleted];
            if (commands.status != MTLCommandBufferStatusCompleted) {
                return std::nullopt;
            }
            return (commands.GPUEndTime - commands.GPUStartTime) * 1000.0 / Passes /
                   (static_cast<double>(Width * Height) / 1e6);
        }
    }

private:
    static constexpr NSUInteger Width = 2048;
    static constexpr NSUInteger Height = 1024;
    static constexpr int Layers = 4;
    /// RasterizerAccelerated::HardwareVertex, for one triangle over all of it
    static constexpr std::size_t Floats = 22;

    id<MTLCommandQueue> queue;
    FSUniformData settings;
    id<MTLBuffer> tables;
    id<MTLTexture> texture;
    id<MTLSamplerState> sampler;
    id<MTLTexture> target;
    std::array<float, Floats * 3> vertices{};
    /// Clip plane, viewport, depth's scale and offset; the plane
    struct {
        u32 enable_clip = 0;
        u32 flip = 0;
        float depth_scale = -1.0f;
        float depth_offset = 0.0f;
        std::array<float, 4> clip{};
    } vertex_settings;
};

/// The quickest of a few rounds for each. They take turns, so that the GPU's speed, which changes
/// with how busy and how warm it is, is the same for all of them. Empty if it was stopped.
std::vector<double> TimeAll(PixelTimer& timer, const std::vector<PixelTimer::Draw>& draws,
                            int rounds, const std::function<bool()>& stop) {
    constexpr int WarmUp = 2; // The GPU only speeds up once it has work.
    std::vector<double> quickest(draws.size(), 0.0);
    for (int round = -WarmUp; round < rounds; ++round) {
        for (std::size_t i = 0; i < draws.size(); ++i) {
            const auto time = stop() ? std::nullopt : timer.Time(draws[i]);
            if (!time) {
                return {};
            }
            if (round >= 0) {
                quickest[i] = round == 0 ? *time : std::min(quickest[i], *time);
            }
        }
    }
    return quickest;
}

} // Anonymous namespace

void PipelineCache::LoadCosts() {
    // For tests: HONEYBEE_MEASURED=0 goes without them.
    if (const char* value = std::getenv("HONEYBEE_MEASURED"); value && *value == '0') {
        costs_known = true;
        return;
    }
    @autoreleasepool {
        NSUserDefaults* const defaults = NSUserDefaults.standardUserDefaults;
        NSArray<NSNumber*>* const numbers = [defaults arrayForKey:CostsKey];
        if (numbers.count != Costs::NumValues + 2 ||
            ![[defaults stringForKey:CostsForKey] isEqualToString:CostsFor(device.Get())]) {
            return;
        }
        std::array<double, Costs::NumValues> values{};
        for (std::size_t i = 0; i < values.size(); ++i) {
            values[i] = numbers[i + 2].doubleValue;
        }
        uber_time = numbers[0].doubleValue;
        pass_time = numbers[1].doubleValue;
        costs = Costs::FromValues(values);
        costs_known = true;
    }
}

id<MTLRenderPipelineState> PipelineCache::MakeMeasured(u64 fs_hash, id<MTLFunction> function) {
    PipelineKey key = MeasuredKey();
    key.fs_hash = fs_hash;
    u64 base_hash = 0;
    bool has_color = false;
    MTL4RenderPipelineDescriptor* const desc = DescribePetal(function, key, base_hash, has_color);
    if (!desc) {
        return nil;
    }
    NSError* error = nil;
    const auto base = petal_bases.find(base_hash);
    id<MTLRenderPipelineState> open = base != petal_bases.end() ? base->second.state : nil;
    if (!open) {
        open = [petal_compiler newRenderPipelineStateWithDescriptor:desc
                                                compilerTaskOptions:nil
                                                              error:&error];
    }
    MTL4RenderPipelineDescriptor* const output = [desc copy];
    SetPetalOutput(output, key);
    return open ? [petal_compiler newRenderPipelineStateBySpecializationWithDescriptor:output
                                                                              pipeline:open
                                                                                 error:&error]
                : nil;
}

PipelineKey PipelineCache::MeasuredKey() {
    using Pica::FramebufferRegs;
    PipelineKey key{};
    key.color = VideoCore::PixelFormat::RGBA8;
    key.write_mask = 0xF;
    key.blend_enable = 1;
    key.color_eq = key.alpha_eq = FramebufferRegs::BlendEquation::Add;
    key.src_color = key.src_alpha = FramebufferRegs::BlendFactor::SourceAlpha;
    key.dst_color = key.dst_alpha = FramebufferRegs::BlendFactor::OneMinusSourceAlpha;
    return key;
}

void PipelineCache::MeasureCosts(const std::function<bool()>& stop, bool only_ubershader) {
    using Pica::Shader::Generator::GLSL::UberVariant;
    constexpr u32 Ubershader = static_cast<u32>(UberVariant::OpaqueUnlit) * 2;
    // For tests: HONEYBEE_GPU_TEST=0
    if (const char* value = std::getenv("HONEYBEE_GPU_TEST"); value && *value == '0') {
        return;
    }
    if (!petal_compiler || !ubershaders[Ubershader]) {
        return;
    }
    @autoreleasepool {
        const auto start = std::chrono::steady_clock::now();
        PixelTimer timer{device.Get(), device.Queue()};
        std::vector<PixelTimer::Draw> draws;

        // Two stages: a texture times the vertex color, then times a constant
        PixelTimer::Draw uber;
        uber.config.fb = {1, 0, 0, 3};
        uber.config.fb2[3] = 2;
        uber.config.tex2[3] = 1;
        constexpr u32 Multiply = 1 | 1 << 16;
        constexpr u32 PassOn = 15 | 15 << 16;
        uber.config.tev.fill({PassOn, 0, 0, 0});
        uber.config.tev[0] = {3 << 4 | 3 << 20, 0, Multiply, 0};
        uber.config.tev[1] = {15 | 14 << 4 | 15 << 16 | 14 << 20, 0, Multiply, 0};
        uber.numbers = MSL::PrepareUberDraw(uber.config, timer.Settings());
        uber.state = MakeMeasured(UberHashBase + Ubershader, ubershaders[Ubershader]);
        if (!uber.state) {
            return;
        }
        draws.push_back(uber);

        const auto wanted = !only_ubershader && use_pollen && ready_found
                                ? Pollen::CostDraws(profile)
                                : std::nullopt;
        const bool all = wanted && BlockStore::Get().IsLoaded();
        for (std::size_t i = 0; all && i < wanted->size(); ++i) {
            if (stop()) {
                return;
            }
            const Pollen::CostDraw& cost = (*wanted)[i];
            const auto shader = pollen_shaders.find(ready_pollen[cost.ready]);
            if (shader == pollen_shaders.end()) {
                return;
            }
            // The first with the ready one, the second with blocks
            for (const bool calls : {false, true}) {
                const Pollen::Mini& mini = calls ? cost.mini : shader->second.mini;
                const auto numbers = Pollen::Numbers(mini, cost.config, timer.Settings());
                if (!numbers) {
                    return;
                }
                PixelTimer::Draw draw;
                draw.config = cost.config;
                draw.numbers = MSL::PrepareUberDraw(draw.config, timer.Settings());
                draw.numbers.stages = numbers->stages;
                draw.slots = numbers->slots;
                if (calls) {
                    const auto plan = PlanCalled(mini, cost.frame, MeasuredKey());
                    if (!plan) {
                        return;
                    }
                    const Called made = MakeCalled(*plan, petal_compiler, mini.Name());
                    draw.state = made.state;
                    draw.table = made.table;
                    draw.calls = made.calls;
                } else {
                    draw.state = MakeMeasured(shader->first, shader->second.whole);
                }
                if (!draw.state) {
                    return;
                }
                draws.push_back(std::move(draw));
            }
        }

        // One with all of its pixels, then with a quarter of them in blocks of each width
        constexpr u32 Halvings = 2;
        constexpr u32 Widths = std::tuple_size_v<decltype(Costs::left_out)>;
        std::size_t left_out = 0;
        const auto partly = all ? Pollen::LeftOutDraw(profile) : std::nullopt;
        if (const auto shader =
                partly ? pollen_shaders.find(ready_pollen[partly->ready]) : pollen_shaders.end();
            shader != pollen_shaders.end()) {
            PixelTimer::Draw draw;
            draw.config = partly->config;
            draw.numbers = MSL::PrepareUberDraw(draw.config, timer.Settings());
            const auto numbers =
                Pollen::Numbers(shader->second.mini, partly->config, timer.Settings());
            draw.state = numbers ? MakeMeasured(shader->first, shader->second.whole) : nil;
            if (draw.state) {
                draw.numbers.stages = numbers->stages;
                draw.slots = numbers->slots;
                left_out = draws.size();
                draws.push_back(draw);
                draw.config.proctex_lod[2] = static_cast<f32>(Halvings);
                for (u32 width = 0; width < Widths; ++width) {
                    draw.config.proctex_lod[3] = static_cast<f32>(width + 1);
                    draws.push_back(draw);
                }
            }
        }

        constexpr int Rounds = 8;
        const std::vector<double> times = TimeAll(timer, draws, Rounds, stop);
        if (times.empty()) {
            return;
        }
        uber_time = times[0];
        for (int round = 0; round < Rounds; ++round) {
            const auto time = stop() ? std::nullopt : timer.TimePass(uber.state);
            if (!time) {
                return;
            }
            pass_time = round == 0 ? *time : std::min(pass_time, *time);
        }
        LOG_INFO(
            Render,
            "Metal: a million pixels with an ubershader take {:.3f} ms, a pass with them {:.3f}",
            uber_time, pass_time);
        if (!all) {
            return;
        }
        std::vector<Pollen::CostTimes> each;
        for (std::size_t i = 0; i < wanted->size(); ++i) {
            each.push_back({times[1 + i * 2], times[2 + i * 2]});
            LOG_INFO(Render, "Metal: with {} {:.3f} ms, with {} calls for {} {} {:.3f}",
                     pollen_shaders.at(ready_pollen[(*wanted)[i].ready]).mini.Name(),
                     each.back().ready, (*wanted)[i].calls.count, (*wanted)[i].finish.Name(),
                     (*wanted)[i].mini.Name(), each.back().called);
        }
        auto found = Pollen::CostsFrom(*wanted, uber_time, each);
        if (!found) {
            LOG_ERROR(Render, "Metal: no costs come from those");
            return;
        }
        if (left_out != 0) {
            constexpr double Drawn = 1.0 / (1u << Halvings);
            const auto quarters = std::span(times).subspan(left_out + 1, Widths);
            for (u32 width = 0; width < Widths; ++width) {
                const double part = quarters[width] / times[left_out];
                found->left_out[width] = std::clamp((part - Drawn) / (1.0 - Drawn), 0.0, 1.0);
            }
            LOG_INFO(Render, "Metal: {} {} takes {:.3f} ms, with a quarter of its pixels {:.3f}",
                     partly->finish.Name(), partly->mini.Name(), times[left_out],
                     fmt::join(quarters, ", "));
        }
        UseCosts(*found);
        const auto values = found->Values();
        NSMutableArray<NSNumber*>* const numbers =
            [NSMutableArray arrayWithObjects:@(uber_time), @(pass_time), nil];
        for (const double value : values) {
            [numbers addObject:@(value)];
        }
        [NSUserDefaults.standardUserDefaults setObject:numbers forKey:CostsKey];
        [NSUserDefaults.standardUserDefaults setObject:CostsFor(device.Get()) forKey:CostsForKey];
        LOG_INFO(Render, "Metal: this device's shader costs are {:.3f}, measured in {:.0f} ms",
                 fmt::join(values, " "),
                 std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start)
                     .count());
    }
}

void PipelineCache::UseCosts(const Costs& new_costs) {
    costs = new_costs;
    costs_known = true;
    for (auto& [hash, shader] : pollen_shaders) {
        shader.share = Pollen::PixelShare(shader.mini, shader.finish, costs);
    }
    called.clear(); // (No game runs, so nothing draws with them.)
    expected_shares.clear();
}

} // namespace Metal
