// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <chrono>
#include <cstdlib>
#include <cstring>
#include <string_view>
#include "common/alignment.h"
#include "common/assert.h"
#include "common/hash.h"
#include "common/literals.h"
#include "video_core/custom_textures/material.h"
#include "video_core/perf_counters.h"
#include "video_core/rasterizer_cache/utils.h"
#include "video_core/renderer_metal/mtl_texture_runtime.h"

namespace Metal {

namespace {

using VideoCore::PixelFormat;
using VideoCore::SurfaceType;
using VideoCore::TextureType;
using namespace Common::Literals;

constexpr u32 UploadBufferSize = 64_MiB;
constexpr u32 DownloadBufferSize = 16_MiB;

constexpr const char* HelperSource = R"(
#include <metal_stdlib>
using namespace metal;

struct BlitOut {
    float4 position [[position]];
    float2 uv;
};

// rects[0]: where to draw, in clip space (left, top, right, bottom); rects[1]: what to read (u, v).
vertex BlitOut blit_vertex(uint id [[vertex_id]], constant float4* rects [[buffer(0)]]) {
    const float2 corner = float2(float(id & 1), float(id >> 1));
    BlitOut out;
    out.position = float4(mix(rects[0].xy, rects[0].zw, corner), 0.0, 1.0);
    out.uv = mix(rects[1].xy, rects[1].zw, corner);
    return out;
}

fragment float4 blit_color(BlitOut in [[stage_in]], texture2d<float> source [[texture(0)]],
                           sampler sample [[sampler(0)]]) {
    return source.sample(sample, in.uv);
}

struct DepthStencilOut {
    float depth [[depth(any)]];
    uint stencil [[stencil]];
};

fragment DepthStencilOut blit_depth_stencil(BlitOut in [[stage_in]],
                                            texture2d<float> depth [[texture(0)]],
                                            texture2d<uint> stencil [[texture(1)]]) {
    const uint2 at = uint2(in.uv * float2(depth.get_width(), depth.get_height()));
    DepthStencilOut out;
    out.depth = depth.read(at).x;
    out.stencil = stencil.read(at).x;
    return out;
}

struct DepthOut {
    float depth [[depth(any)]];
};

fragment DepthOut blit_depth(BlitOut in [[stage_in]], texture2d<float> depth [[texture(0)]]) {
    const uint2 at = uint2(in.uv * float2(depth.get_width(), depth.get_height()));
    DepthOut out;
    out.depth = depth.read(at).x;
    return out;
}

fragment float4 clear_color(BlitOut in [[stage_in]], constant float4& value [[buffer(0)]]) {
    return value;
}

fragment DepthOut clear_depth(BlitOut in [[stage_in]], constant float4& value [[buffer(0)]]) {
    DepthOut out;
    out.depth = value.x;
    return out;
}

// See Vulkan's vulkan_d24s8_to_rgba8.comp. info[0]: source and destination offsets, info[1]: size.
kernel void d24s8_to_rgba8(uint2 id [[thread_position_in_grid]],
                           texture2d<float> depth [[texture(0)]],
                           texture2d<uint> stencil [[texture(1)]],
                           texture2d<float, access::write> color [[texture(2)]],
                           constant int4* info [[buffer(0)]]) {
    if (any(int2(id) >= info[1].xy)) {
        return;
    }
    const int2 src = info[0].xy + int2(id);
    const int2 dst = info[0].zw + int2(id);
    const uint depth_value = uint(depth.read(uint2(src)).x * 4294967295.0);
    const uint stencil_value = stencil.read(uint2(src)).x;
    const uint4 components =
        uint4(stencil_value, (uint3(depth_value) >> uint3(24u, 16u, 8u)) & 0xFFu);
    color.write(float4(components) / 255.0, uint2(dst));
}
)";

/// A 2D view of one level and slice of a texture.
id<MTLTexture> LevelView(id<MTLTexture> texture, u32 level, u32 slice, MTLPixelFormat format) {
    if (texture.mipmapLevelCount == 1 && texture.textureType == MTLTextureType2D &&
        format == texture.pixelFormat) {
        return texture;
    }
    return [texture newTextureViewWithPixelFormat:format
                                      textureType:MTLTextureType2D
                                           levels:NSMakeRange(level, 1)
                                           slices:NSMakeRange(slice, 1)];
}

/// The clip-space rectangle of a texture rectangle (rows counted from the top of the texture).
std::array<float, 4> ClipRect(const Common::Rectangle<u32>& rect, u32 width, u32 height) {
    const float w = static_cast<float>(width);
    const float h = static_cast<float>(height);
    return {static_cast<float>(rect.left) / w * 2.0f - 1.0f,
            1.0f - static_cast<float>(rect.bottom) / h * 2.0f,
            static_cast<float>(rect.right) / w * 2.0f - 1.0f,
            1.0f - static_cast<float>(rect.top) / h * 2.0f};
}

MTLTextureUsage UsageFor(const FormatTraits& traits, PixelFormat format) {
    MTLTextureUsage usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
    if (traits.native == MTLPixelFormatRGBA8Unorm) {
        // Shadow maps read and write it as 32-bit integers; D24S8 is converted into it.
        usage |= MTLTextureUsagePixelFormatView | MTLTextureUsageShaderWrite;
    }
    if (format == PixelFormat::D24S8) {
        usage |= MTLTextureUsagePixelFormatView; // For the stencil view
    }
    return usage;
}

} // Anonymous namespace

// RenderManager ------------------------------------------------------------------------------

RenderManager::RenderManager(Scheduler& scheduler_) : scheduler{scheduler_} {
    scheduler.SetOnEndRender([this] { open = false; });
    if (const char* value = std::getenv("HONEYBEE_METAL_SWARM_MERGE"); !(value && *value == '0')) {
        merge_depth = true;
        LOG_INFO(Render, "Metal: Swarm keeps depth-only draws in the open pass");
    }
}

bool RenderManager::MergesDepthOnly(const Framebuffer* framebuffer) const {
    using VideoCore::SurfaceType;
    if (!merge_depth || !open || !scheduler.RenderEncoder() || !current.color ||
        current.shadow || framebuffer->shadow_rendering ||
        framebuffer->Attachment(SurfaceType::Color) != nil) {
        return false;
    }
    id<MTLTexture> depth = framebuffer->Attachment(SurfaceType::DepthStencil);
    const bool stencil = depth != nil && framebuffer->HasStencil();
    return depth != nil && (__bridge void*)depth == current.depth &&
           framebuffer->depth_level == current.depth_level && stencil == current.stencil &&
           framebuffer->Width() == width && framebuffer->Height() == height &&
           open_color != nil && (__bridge void*)open_color == current.color;
}

void RenderManager::BeginRendering(const Framebuffer* framebuffer, bool merged,
                                   Scheduler::Where where) {
    if (!merged) {
        BeginRendering(framebuffer, where);
        return;
    }
    using VideoCore::SurfaceType;
    id<MTLTexture> depth = framebuffer->Attachment(SurfaceType::DepthStencil);
    if (open && scheduler.RenderEncoder() && (__bridge void*)depth == current.depth &&
        (__bridge void*)open_color == current.color) {
        return; // The open pass goes on, color writes off in the pipeline
    }
    // Something ended the pass after the pipeline was chosen: the same targets again.
    if (before_new_pass) {
        before_new_pass();
    }
    ++begins;
    @autoreleasepool {
        MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = open_color;
        pass.colorAttachments[0].level = current.color_level;
        pass.colorAttachments[0].loadAction = MTLLoadActionLoad;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        pass.depthAttachment.texture = depth;
        pass.depthAttachment.level = framebuffer->depth_level;
        pass.depthAttachment.loadAction = MTLLoadActionLoad;
        pass.depthAttachment.storeAction = MTLStoreActionStore;
        if (framebuffer->HasStencil()) {
            pass.stencilAttachment.texture = depth;
            pass.stencilAttachment.level = framebuffer->depth_level;
            pass.stencilAttachment.loadAction = MTLLoadActionLoad;
            pass.stencilAttachment.storeAction = MTLStoreActionStore;
        }
        pass.renderTargetWidth = framebuffer->Width();
        pass.renderTargetHeight = framebuffer->Height();
        scheduler.BeginRender(pass, where);
    }
    current.depth = (__bridge void*)depth;
    current.depth_level = framebuffer->depth_level;
    current.color = (__bridge void*)open_color;
    current.shadow = false;
    current.stencil = framebuffer->HasStencil();
    width = framebuffer->Width();
    height = framebuffer->Height();
    open = true;
    ++pass_number;
}

void RenderManager::BeginRendering(const Framebuffer* framebuffer, Scheduler::Where where) {
    using VideoCore::SurfaceType;
    const Targets targets{
        .color = (__bridge void*)framebuffer->Attachment(SurfaceType::Color),
        .depth = (__bridge void*)framebuffer->Attachment(SurfaceType::DepthStencil),
        .color_level = framebuffer->color_level,
        .depth_level = framebuffer->depth_level,
        .shadow = framebuffer->shadow_rendering,
        .stencil = framebuffer->Attachment(SurfaceType::DepthStencil) != nil && framebuffer->HasStencil(),
    };
    if (open && scheduler.RenderEncoder() && targets == current) {
        return;
    }
    if (before_new_pass) {
        before_new_pass(); // May end the open pass
    }
    ++begins;
    @autoreleasepool {
        MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
        if (id<MTLTexture> color = framebuffer->Attachment(SurfaceType::Color)) {
            pass.colorAttachments[0].texture = color;
            pass.colorAttachments[0].level = framebuffer->color_level;
            pass.colorAttachments[0].loadAction = MTLLoadActionLoad;
            pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        }
        if (id<MTLTexture> depth = framebuffer->Attachment(SurfaceType::DepthStencil)) {
            pass.depthAttachment.texture = depth;
            pass.depthAttachment.level = framebuffer->depth_level;
            pass.depthAttachment.loadAction = MTLLoadActionLoad;
            pass.depthAttachment.storeAction = MTLStoreActionStore;
            if (framebuffer->HasStencil()) {
                pass.stencilAttachment.texture = depth;
                pass.stencilAttachment.level = framebuffer->depth_level;
                pass.stencilAttachment.loadAction = MTLLoadActionLoad;
                pass.stencilAttachment.storeAction = MTLStoreActionStore;
            }
        }
        // The smallest of the attachments, as a Vulkan framebuffer.
        pass.renderTargetWidth = framebuffer->Width();
        pass.renderTargetHeight = framebuffer->Height();
        if (framebuffer->shadow_rendering) {
            pass.defaultRasterSampleCount = 1;
        }
        scheduler.BeginRender(pass, where);
        if (SlowScope::Enabled()) {
            for (id<MTLTexture> texture : {pass.colorAttachments[0].texture,
                                           pass.depthAttachment.texture}) {
                if (texture) {
                    draw_ticks[(__bridge const void*)texture] = scheduler.CurrentTick();
                }
            }
        }
    }
    current = targets;
    width = framebuffer->Width();
    height = framebuffer->Height();
    open = true;
    ++pass_number;
    if (merge_depth) {
        open_color = framebuffer->Attachment(SurfaceType::Color);
        open_color_format = framebuffer->Format(SurfaceType::Color);
    }
}

bool RenderManager::Attached(id<MTLTexture> texture, u32 level, bool is_depth) const {
    if (!open || !scheduler.RenderEncoder() || current.shadow) {
        return false;
    }
    const void* key = (__bridge void*)texture;
    return is_depth ? key == current.depth && level == current.depth_level
                    : key == current.color && level == current.color_level;
}

MTLPixelFormat RenderManager::ColorFormat() const {
    return current.color ? ((__bridge id<MTLTexture>)current.color).pixelFormat
                         : MTLPixelFormatInvalid;
}

MTLPixelFormat RenderManager::DepthFormat() const {
    return current.depth ? ((__bridge id<MTLTexture>)current.depth).pixelFormat
                         : MTLPixelFormatInvalid;
}

void RenderManager::EndRendering(Scheduler::Where where) {
    if (open && scheduler.RenderEncoder()) {
        scheduler.EndEncoding(where);
    }
    open = false;
}

// BlitHelper ---------------------------------------------------------------------------------

BlitHelper::BlitHelper(Device& device_, Scheduler& scheduler_, RenderManager& render_manager_)
    : device{device_}, scheduler{scheduler_}, render_manager{render_manager_} {
    const auto swarm_switch = [](const char* name) {
        const char* value = std::getenv(name);
        return value && *value ? std::atoi(value) : 1;
    };
    swarm_skip = swarm_switch("HONEYBEE_METAL_SWARM_SKIP");
    swarm_defer = swarm_switch("HONEYBEE_METAL_SWARM_DEFER");
    swarm_tile = swarm_switch("HONEYBEE_METAL_SWARM_TILE");
    swarm_snapshot = swarm_switch("HONEYBEE_METAL_SWARM_SNAPSHOT");
    swarm_early = swarm_switch("HONEYBEE_METAL_SWARM_EARLY");
    if (swarm_skip || swarm_defer || swarm_tile) {
        LOG_INFO(Render, "Metal: Swarm on (skip {}, wait {}, in the pass {}, snapshots {})",
                 swarm_skip, swarm_defer, swarm_tile, swarm_snapshot);
    }
    if (swarm_early) {
        LOG_INFO(Render, "Metal: Swarm sends the work early before readbacks");
    }
    if (swarm_defer || swarm_snapshot) {
        render_manager.before_new_pass = [this] {
            if (!pending.empty()) {
                FlushPending();
            }
        };
    }
    scheduler.SetClearDrawer([this](id<MTLRenderCommandEncoder> encoder,
                                    MTLRenderPassDescriptor* pass, const Scheduler::Clear& clear) {
        id<MTLTexture> color = pass.colorAttachments[0].texture;
        id<MTLTexture> depth = pass.depthAttachment.texture;
        // A pass is the size of its smallest attachment, unless it says.
        u32 pass_width = static_cast<u32>(pass.renderTargetWidth);
        u32 pass_height = static_cast<u32>(pass.renderTargetHeight);
        if (pass_width == 0 || pass_height == 0) {
            pass_width = pass_height = ~0u;
            if (color) {
                pass_width = std::min<u32>(pass_width, std::max<u32>(
                    static_cast<u32>(color.width) >> pass.colorAttachments[0].level, 1));
                pass_height = std::min<u32>(pass_height, std::max<u32>(
                    static_cast<u32>(color.height) >> pass.colorAttachments[0].level, 1));
            }
            if (depth) {
                pass_width = std::min<u32>(pass_width, std::max<u32>(
                    static_cast<u32>(depth.width) >> pass.depthAttachment.level, 1));
                pass_height = std::min<u32>(pass_height, std::max<u32>(
                    static_cast<u32>(depth.height) >> pass.depthAttachment.level, 1));
            }
        }
        DrawClear(encoder, color ? color.pixelFormat : MTLPixelFormatInvalid,
                  depth ? depth.pixelFormat : MTLPixelFormatInvalid,
                  pass.stencilAttachment.texture != nil, pass_width, pass_height,
                  static_cast<u32>(clear.texture.width), static_cast<u32>(clear.texture.height),
                  clear);
    });
    @autoreleasepool {
        NSError* error = nil;
        library = [device.Get() newLibraryWithSource:@(HelperSource) options:nil error:&error];
        if (!library) {
            LOG_CRITICAL(Render, "Metal: helper shaders didn't compile: {}",
                         error.localizedDescription.UTF8String);
            return;
        }
        MTLSamplerDescriptor* sampler = [MTLSamplerDescriptor new];
        sampler.sAddressMode = MTLSamplerAddressModeClampToEdge;
        sampler.tAddressMode = MTLSamplerAddressModeClampToEdge;
        sampler.minFilter = MTLSamplerMinMagFilterLinear;
        sampler.magFilter = MTLSamplerMinMagFilterLinear;
        linear_sampler = [device.Get() newSamplerStateWithDescriptor:sampler];
        sampler.minFilter = MTLSamplerMinMagFilterNearest;
        sampler.magFilter = MTLSamplerMinMagFilterNearest;
        nearest_sampler = [device.Get() newSamplerStateWithDescriptor:sampler];

        MTLDepthStencilDescriptor* depth = [MTLDepthStencilDescriptor new];
        depth.depthCompareFunction = MTLCompareFunctionAlways;
        depth.depthWriteEnabled = YES;
        MTLStencilDescriptor* stencil = [MTLStencilDescriptor new];
        stencil.stencilCompareFunction = MTLCompareFunctionAlways;
        stencil.depthStencilPassOperation = MTLStencilOperationReplace;
        stencil.readMask = 0xFF;
        stencil.writeMask = 0xFF;
        depth.frontFaceStencil = stencil;
        depth.backFaceStencil = stencil;
        write_depth_stencil = [device.Get() newDepthStencilStateWithDescriptor:depth];
        depth.frontFaceStencil = nil;
        depth.backFaceStencil = nil;
        write_depth = [device.Get() newDepthStencilStateWithDescriptor:depth];
        no_depth = [device.Get() newDepthStencilStateWithDescriptor:[MTLDepthStencilDescriptor new]];

        id<MTLFunction> kernel = [library newFunctionWithName:@"d24s8_to_rgba8"];
        d24s8_to_rgba8 = [device.Get() newComputePipelineStateWithFunction:kernel error:&error];
    }
    PrebuildPipelines();
}

void BlitHelper::PrebuildPipelines() {
    // Made while the game loads: made at a draw or an upload, Metal's compiler may first finish
    // the ubershader pipelines it's making in the background, hundreds of milliseconds.
    using VideoCore::PixelFormat;
    const auto start = std::chrono::steady_clock::now();
    std::vector<MTLPixelFormat> colors, depths;
    const auto add = [](std::vector<MTLPixelFormat>& list, MTLPixelFormat format) {
        if (format != MTLPixelFormatInvalid && std::ranges::find(list, format) == list.end()) {
            list.push_back(format);
        }
    };
    for (const auto format : {PixelFormat::RGBA8, PixelFormat::RGB8, PixelFormat::RGB5A1,
                              PixelFormat::RGB565, PixelFormat::RGBA4}) {
        add(colors, device.GetTraits(format).native);
    }
    for (const auto format : {PixelFormat::D16, PixelFormat::D24, PixelFormat::D24S8}) {
        add(depths, device.GetTraits(format).native);
    }
    const auto has_stencil = [](MTLPixelFormat format) {
        return format == MTLPixelFormatDepth32Float_Stencil8;
    };
    for (const MTLPixelFormat color : colors) {
        ColorBlitPipeline(color);
        ClearPipeline(color, false);
        InPassClearPipeline(color, MTLPixelFormatInvalid, false, false);
        for (const MTLPixelFormat depth : depths) {
            InPassClearPipeline(color, depth, has_stencil(depth), false);
            InPassClearPipeline(color, depth, has_stencil(depth), true);
        }
    }
    for (const MTLPixelFormat depth : depths) {
        DepthBlitPipeline(depth);
        ClearPipeline(depth, true);
        InPassClearPipeline(MTLPixelFormatInvalid, depth, has_stencil(depth), true);
    }
    LOG_INFO(Render, "Metal: {} helper pipelines made in {:.0f} ms", pipelines.size(),
             std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start)
                 .count());
}

BlitHelper::~BlitHelper() {
    scheduler.SetClearDrawer(nullptr);
}

id<MTLRenderPipelineState> BlitHelper::ColorBlitPipeline(MTLPixelFormat format) {
    const u64 key = (u64{1} << 40) | format;
    if (auto it = pipelines.find(key); it != pipelines.end()) {
        return it->second;
    }
    @autoreleasepool {
        MTLRenderPipelineDescriptor* desc = [MTLRenderPipelineDescriptor new];
        desc.vertexFunction = [library newFunctionWithName:@"blit_vertex"];
        desc.fragmentFunction = [library newFunctionWithName:@"blit_color"];
        desc.colorAttachments[0].pixelFormat = format;
        NSError* error = nil;
        id<MTLRenderPipelineState> state =
            [device.Get() newRenderPipelineStateWithDescriptor:desc error:&error];
        if (!state) {
            LOG_ERROR(Render, "Metal: blit pipeline failed: {}",
                      error.localizedDescription.UTF8String);
        }
        return pipelines[key] = state;
    }
}

id<MTLRenderPipelineState> BlitHelper::DepthBlitPipeline(MTLPixelFormat format) {
    const u64 key = (u64{2} << 40) | format;
    if (auto it = pipelines.find(key); it != pipelines.end()) {
        return it->second;
    }
    @autoreleasepool {
        const bool stencil = format == MTLPixelFormatDepth32Float_Stencil8;
        MTLRenderPipelineDescriptor* desc = [MTLRenderPipelineDescriptor new];
        desc.vertexFunction = [library newFunctionWithName:@"blit_vertex"];
        desc.fragmentFunction =
            [library newFunctionWithName:stencil ? @"blit_depth_stencil" : @"blit_depth"];
        desc.depthAttachmentPixelFormat = format;
        if (stencil) {
            desc.stencilAttachmentPixelFormat = format;
        }
        NSError* error = nil;
        id<MTLRenderPipelineState> state =
            [device.Get() newRenderPipelineStateWithDescriptor:desc error:&error];
        if (!state) {
            LOG_ERROR(Render, "Metal: depth blit pipeline failed: {}",
                      error.localizedDescription.UTF8String);
        }
        return pipelines[key] = state;
    }
}

id<MTLRenderPipelineState> BlitHelper::ClearPipeline(MTLPixelFormat format, bool is_depth) {
    const u64 key = (u64{is_depth ? 4u : 3u} << 40) | format;
    if (auto it = pipelines.find(key); it != pipelines.end()) {
        return it->second;
    }
    @autoreleasepool {
        MTLRenderPipelineDescriptor* desc = [MTLRenderPipelineDescriptor new];
        desc.vertexFunction = [library newFunctionWithName:@"blit_vertex"];
        desc.fragmentFunction =
            [library newFunctionWithName:is_depth ? @"clear_depth" : @"clear_color"];
        if (is_depth) {
            desc.depthAttachmentPixelFormat = format;
            if (format == MTLPixelFormatDepth32Float_Stencil8) {
                desc.stencilAttachmentPixelFormat = format;
            }
        } else {
            desc.colorAttachments[0].pixelFormat = format;
        }
        NSError* error = nil;
        id<MTLRenderPipelineState> state =
            [device.Get() newRenderPipelineStateWithDescriptor:desc error:&error];
        if (!state) {
            LOG_ERROR(Render, "Metal: clear pipeline failed: {}",
                      error.localizedDescription.UTF8String);
        }
        return pipelines[key] = state;
    }
}

id<MTLRenderPipelineState> BlitHelper::InPassClearPipeline(MTLPixelFormat color,
                                                           MTLPixelFormat depth, bool stencil,
                                                           bool is_depth) {
    const u64 key = (u64{is_depth ? 6u : 5u} << 40) | (u64{stencil} << 39) |
                    (static_cast<u64>(color) << 20) | static_cast<u64>(depth);
    if (auto it = pipelines.find(key); it != pipelines.end()) {
        return it->second;
    }
    @autoreleasepool {
        MTLRenderPipelineDescriptor* desc = [MTLRenderPipelineDescriptor new];
        desc.vertexFunction = [library newFunctionWithName:@"blit_vertex"];
        desc.fragmentFunction =
            [library newFunctionWithName:is_depth ? @"clear_depth" : @"clear_color"];
        if (color != MTLPixelFormatInvalid) {
            desc.colorAttachments[0].pixelFormat = color;
            desc.colorAttachments[0].writeMask =
                is_depth ? MTLColorWriteMaskNone : MTLColorWriteMaskAll;
        }
        desc.depthAttachmentPixelFormat = depth;
        if (stencil) {
            desc.stencilAttachmentPixelFormat = depth;
        }
        NSError* error = nil;
        id<MTLRenderPipelineState> state =
            [device.Get() newRenderPipelineStateWithDescriptor:desc error:&error];
        if (!state) {
            LOG_ERROR(Render, "Metal: in-pass clear pipeline failed: {}",
                      error.localizedDescription.UTF8String);
        }
        return pipelines[key] = state;
    }
}

void BlitHelper::DrawClear(id<MTLRenderCommandEncoder> encoder, MTLPixelFormat color_format,
                           MTLPixelFormat depth_format, bool pass_stencil, u32 pass_width,
                           u32 pass_height, u32 width, u32 height, const Scheduler::Clear& clear) {
    SlowScope slow{"BlitHelper::DrawClear"};
    const Common::Rectangle<u32> rect =
        clear.whole ? Common::Rectangle<u32>{0, 0, width, height}
                    : Common::Rectangle<u32>{clear.rect[0], clear.rect[1], clear.rect[2],
                                             clear.rect[3]};
    const auto place = ClipRect(rect, width, height);
    const std::array<float, 8> rects = {place[0], place[1], place[2], place[3],
                                        0.0f,     0.0f,     1.0f,     1.0f};
    const std::array<float, 4> value =
        clear.depth ? std::array<float, 4>{static_cast<float>(clear.depth_value), 0, 0, 0}
                    : std::array<float, 4>{static_cast<float>(clear.color.red),
                                           static_cast<float>(clear.color.green),
                                           static_cast<float>(clear.color.blue),
                                           static_cast<float>(clear.color.alpha)};
    [encoder setRenderPipelineState:InPassClearPipeline(color_format, depth_format, pass_stencil,
                                                        clear.depth)];
    [encoder setDepthStencilState:!clear.depth                    ? no_depth
                                  : clear.stencil && pass_stencil ? write_depth_stencil
                                                                  : write_depth];
    if (clear.depth && clear.stencil) {
        [encoder setStencilReferenceValue:clear.stencil_value];
    }
    [encoder setViewport:MTLViewport{0.0, 0.0, static_cast<double>(width),
                                     static_cast<double>(height), 0.0, 1.0}];
    const u32 left = std::min({rect.left, width, pass_width});
    const u32 right = std::min({rect.right, width, pass_width});
    const u32 top = std::min({rect.bottom, rect.top, height, pass_height});
    const u32 bottom = std::min({std::max(rect.bottom, rect.top), height, pass_height});
    if (right > left && bottom > top) {
        [encoder setScissorRect:MTLScissorRect{left, top, right - left, bottom - top}];
        [encoder setCullMode:MTLCullModeNone];
        [encoder setVertexBytes:rects.data() length:sizeof(rects) atIndex:0];
        [encoder setFragmentBytes:value.data() length:sizeof(value) atIndex:0];
        [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    }
    // As a new encoder has them, for whatever draws next (the rasterizer sets its own).
    [encoder setViewport:MTLViewport{0.0, 0.0, static_cast<double>(pass_width),
                                     static_cast<double>(pass_height), 0.0, 1.0}];
    [encoder setScissorRect:MTLScissorRect{0, 0, pass_width, pass_height}];
}

void BlitHelper::Blit(id<MTLTexture> source, u32 src_level, u32 src_slice,
                      const Common::Rectangle<u32>& src_rect, id<MTLTexture> dest, u32 dst_level,
                      u32 dst_slice, const Common::Rectangle<u32>& dst_rect, bool linear,
                      Scheduler::Where where) {
    SlowScope slow{"BlitHelper::Blit"};
    if (scheduler.PassLogOn()) {
        scheduler.NoteBlit(source, dest, src_rect.GetWidth(), src_rect.GetHeight(),
                           dst_rect.GetWidth(), dst_rect.GetHeight(), where);
    }
    const PendingBlit blit{source, src_level, src_slice, src_rect, dest,
                           dst_level, dst_slice, dst_rect, linear};
    // A copy inside the pass goes ahead of the waiting ones: only if they don't share textures.
    if (swarm_tile && !Touches(source) && !Touches(dest) && TileCopy(blit)) {
        VideoCore::Bump(VideoCore::g_perf_counters.swarm_tiled);
        return;
    }
    if (swarm_snapshot && !Touches(source) && !Touches(dest) && Snapshot(blit)) {
        VideoCore::Bump(VideoCore::g_perf_counters.swarm_snapshots);
        return;
    }
    if (swarm_defer) {
        pending.push_back(blit);
        VideoCore::Bump(VideoCore::g_perf_counters.swarm_deferred);
        return;
    }
    Execute(blit);
}

bool BlitHelper::Touches(id<MTLTexture> texture) const {
    if (!texture || pending.empty()) {
        return false;
    }
    while (texture.parentTexture) {
        texture = texture.parentTexture;
    }
    for (const PendingBlit& blit : pending) {
        if (blit.source == texture || blit.dest == texture) {
            return true;
        }
    }
    return false;
}

void BlitHelper::FlushIfTouches(id<MTLTexture> a, id<MTLTexture> b) {
    if (!pending.empty() && (Touches(a) || Touches(b))) {
        FlushPending();
    }
}

void BlitHelper::FlushPending() {
    if (pending.empty()) {
        return;
    }
    VideoCore::Bump(VideoCore::g_perf_counters.swarm_flushes);
    std::vector<PendingBlit> now;
    now.swap(pending);
    for (const PendingBlit& blit : now) {
        Execute(blit);
    }
}

bool BlitHelper::TileWritten(id<MTLTexture> texture) const {
    if (tile_dests.empty() || tile_pass != render_manager.Begins() || !texture) {
        return false;
    }
    while (texture.parentTexture) {
        texture = texture.parentTexture;
    }
    return std::find(tile_dests.begin(), tile_dests.end(), texture) != tile_dests.end();
}

bool BlitHelper::TileCopy(const PendingBlit& blit) {
    if (tile_failed || !render_manager.Open()) {
        return false;
    }
    id<MTLTexture> target = render_manager.ColorTarget();
    const auto& s = blit.src_rect;
    const auto& d = blit.dst_rect;
    if (blit.source != target || blit.src_level != render_manager.ColorLevel() ||
        blit.src_slice != 0 || blit.dest == blit.source ||
        target.pixelFormat != MTLPixelFormatRGBA8Unorm ||
        blit.dest.pixelFormat != MTLPixelFormatRGBA8Unorm ||
        !(blit.dest.usage & MTLTextureUsageShaderWrite) || blit.dest.parentTexture ||
        s.bottom >= s.top || d.bottom >= d.top || s.GetWidth() != d.GetWidth() ||
        s.GetHeight() != d.GetHeight() || s.right > render_manager.Width() ||
        s.top > render_manager.Height() ||
        d.right > std::max<u32>(static_cast<u32>(blit.dest.width) >> blit.dst_level, 1) ||
        d.top > std::max<u32>(static_cast<u32>(blit.dest.height) >> blit.dst_level, 1)) {
        return false;
    }
    @autoreleasepool {
        if (!tile_copy) {
            static constexpr const char* source = R"(
#include <metal_stdlib>
using namespace metal;
struct TileColor { float4 color [[color(0)]]; };
// info[0]: the source rectangle (left, top row, right, bottom row + 1), info[1]: where it goes.
kernel void tile_copy(imageblock<TileColor, imageblock_layout_implicit> block,
                      ushort2 local [[thread_position_in_threadgroup]],
                      uint2 tile [[threadgroup_position_in_grid]],
                      ushort2 size [[threads_per_threadgroup]],
                      texture2d<float, access::write> dest [[texture(0)]],
                      constant int4* info [[buffer(0)]]) {
    const int2 p = int2(tile * uint2(size) + uint2(local));
    if (any(p < info[0].xy) || any(p >= info[0].zw)) {
        return;
    }
    dest.write(block.read(local).color, uint2(p - info[0].xy + info[1].xy));
}
)";
            NSError* error = nil;
            id<MTLLibrary> lib = [device.Get() newLibraryWithSource:@(source)
                                                           options:nil
                                                             error:&error];
            MTLTileRenderPipelineDescriptor* desc = [MTLTileRenderPipelineDescriptor new];
            desc.tileFunction = lib ? [lib newFunctionWithName:@"tile_copy"] : nil;
            desc.rasterSampleCount = 1;
            desc.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
            desc.threadgroupSizeMatchesTileSize = YES;
            if (desc.tileFunction) {
                tile_copy = [device.Get() newRenderPipelineStateWithTileDescriptor:desc
                                                                           options:MTLPipelineOptionNone
                                                                        reflection:nil
                                                                             error:&error];
            }
            if (!tile_copy) {
                LOG_ERROR(Render, "Metal: Swarm's copy inside the pass is off: {}",
                          error ? error.localizedDescription.UTF8String : "");
                tile_failed = true;
                return false;
            }
        }
        id<MTLRenderCommandEncoder> encoder = render_manager.Encoder();
        const std::array<s32, 8> info = {
            static_cast<s32>(s.left), static_cast<s32>(s.bottom), static_cast<s32>(s.right),
            static_cast<s32>(s.top),  static_cast<s32>(d.left),   static_cast<s32>(d.bottom),
            0,                        0,
        };
        [encoder setRenderPipelineState:tile_copy];
        [encoder setTileTexture:LevelView(blit.dest, blit.dst_level, blit.dst_slice,
                                          MTLPixelFormatRGBA8Unorm)
                        atIndex:0];
        [encoder setTileBytes:info.data() length:sizeof(info) atIndex:0];
        [encoder dispatchThreadsPerTile:MTLSizeMake(encoder.tileWidth, encoder.tileHeight, 1)];
    }
    render_manager.Touched(); // The next draw binds its pipeline again
    // The source too: the pass goes on drawing to it, which counts nowhere else.
    scheduler.MarkWritten(blit.dest);
    scheduler.MarkWritten(blit.source);
    if (tile_pass != render_manager.Begins()) {
        tile_dests.clear();
        tile_pass = render_manager.Begins();
    }
    tile_dests.push_back(blit.dest);
    return true;
}

void BlitHelper::MarkReadBack(id<MTLTexture> texture) {
    if (swarm_early && texture) {
        while (texture.parentTexture) {
            texture = texture.parentTexture;
        }
        if (read_back.size() > 1024) {
            read_back.clear();
        }
        read_back.insert((__bridge const void*)texture);
    }
}

void BlitHelper::AfterCopyInto(id<MTLTexture> texture) {
    if (!swarm_early || read_back.empty() || !texture) {
        return;
    }
    while (texture.parentTexture) {
        texture = texture.parentTexture;
    }
    if (read_back.contains((__bridge const void*)texture)) {
        render_manager.EndRendering();
        scheduler.Flush(); // The GPU starts on it while the CPU goes on
        VideoCore::Bump(VideoCore::g_perf_counters.swarm_early_submits);
    }
}

bool BlitHelper::Snapshot(const PendingBlit& blit) {
    if (tile_failed || !render_manager.Open()) {
        return false;
    }
    id<MTLTexture> source = blit.source;
    const auto& s = blit.src_rect;
    if (source != render_manager.ColorTarget() || blit.src_level != render_manager.ColorLevel() ||
        blit.src_slice != 0 || source.pixelFormat != MTLPixelFormatRGBA8Unorm ||
        source.parentTexture || s.bottom >= s.top || s.right > render_manager.Width() ||
        s.top > render_manager.Height()) {
        return false;
    }
    // The scratch texture is the size of the source level and holds the pixels where they were,
    // so the copy from it samples exactly as from the source; one pixel around the rectangle
    // too, for filtering at its edges.
    const u32 width = std::max<u32>(static_cast<u32>(source.width) >> blit.src_level, 1);
    const u32 height = std::max<u32>(static_cast<u32>(source.height) >> blit.src_level, 1);
    if (render_manager.Width() != width || render_manager.Height() != height) {
        return false; // Pixels outside the pass could be sampled, and only the pass is in tiles
    }
    id<MTLTexture> scratch = nil;
    for (std::size_t i = 0; i < scratch_free.size(); ++i) {
        if (scratch_free[i].width == width && scratch_free[i].height == height) {
            scratch = scratch_free[i];
            scratch_free.erase(scratch_free.begin() + static_cast<std::ptrdiff_t>(i));
            break;
        }
    }
    if (!scratch) {
        @autoreleasepool {
            MTLTextureDescriptor* desc =
                [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                                   width:width
                                                                  height:height
                                                               mipmapped:NO];
            desc.storageMode = MTLStorageModePrivate;
            desc.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
            scratch = [device.Get() newTextureWithDescriptor:desc];
            scratch.label = @"Swarm snapshot";
        }
        if (!scratch) {
            return false;
        }
        scratch_all.insert((__bridge const void*)scratch);
    }
    Common::Rectangle<u32> region = s;
    region.left = region.left > 0 ? region.left - 1 : 0;
    region.bottom = region.bottom > 0 ? region.bottom - 1 : 0;
    region.right = std::min(region.right + 1, render_manager.Width());
    region.top = std::min(region.top + 1, render_manager.Height());
    const PendingBlit grab{source, blit.src_level, 0, region, scratch, 0, 0, region, false};
    if (!TileCopy(grab)) {
        scratch_free.push_back(scratch);
        return false;
    }
    pending.push_back({scratch, 0, 0, s, blit.dest, blit.dst_level, blit.dst_slice, blit.dst_rect,
                       blit.linear});
    return true;
}

void BlitHelper::Execute(const PendingBlit& blit) {
    id<MTLTexture> source = blit.source;
    id<MTLTexture> dest = blit.dest;
    const u32 src_level = blit.src_level;
    const u32 src_slice = blit.src_slice;
    const u32 dst_level = blit.dst_level;
    const u32 dst_slice = blit.dst_slice;
    const Common::Rectangle<u32>& src_rect = blit.src_rect;
    const Common::Rectangle<u32>& dst_rect = blit.dst_rect;
    const bool linear = blit.linear;
    u64 key = 0;
    if (swarm_skip) {
        struct {
            const void* source;
            const void* dest;
            u32 levels[4];
            u32 rects[8];
            u32 linear;
            u32 pad;
        } blit_id{};
        blit_id.source = (__bridge const void*)source;
        blit_id.dest = (__bridge const void*)dest;
        blit_id.levels[0] = src_level;
        blit_id.levels[1] = src_slice;
        blit_id.levels[2] = dst_level;
        blit_id.levels[3] = dst_slice;
        blit_id.rects[0] = src_rect.left;
        blit_id.rects[1] = src_rect.bottom;
        blit_id.rects[2] = src_rect.right;
        blit_id.rects[3] = src_rect.top;
        blit_id.rects[4] = dst_rect.left;
        blit_id.rects[5] = dst_rect.bottom;
        blit_id.rects[6] = dst_rect.right;
        blit_id.rects[7] = dst_rect.top;
        blit_id.linear = linear;
        key = Common::ComputeHash64(&blit_id, sizeof(blit_id));
        const u64 source_count = scheduler.WriteCount(source);
        const u64 dest_count = scheduler.WriteCount(dest);
        const auto it = blits_done.find(key);
        if (it != blits_done.end() && source_count != 0 && dest_count != 0 &&
            it->second.source_count == source_count && it->second.dest_count == dest_count &&
            !scratch_all.contains((__bridge const void*)source) &&
            !scheduler.ClearPending(source) && !scheduler.ClearPending(dest)) {
            VideoCore::Bump(VideoCore::g_perf_counters.swarm_skipped);
            return;
        }
    }
    render_manager.EndRendering();
    @autoreleasepool {
        const MTLPixelFormat format = dest.pixelFormat;
        const bool is_depth = format == MTLPixelFormatDepth32Float ||
                              format == MTLPixelFormatDepth16Unorm ||
                              format == MTLPixelFormatDepth32Float_Stencil8;
        const bool has_stencil = format == MTLPixelFormatDepth32Float_Stencil8;
        const u32 dst_width = std::max<u32>(static_cast<u32>(dest.width) >> dst_level, 1);
        const u32 dst_height = std::max<u32>(static_cast<u32>(dest.height) >> dst_level, 1);
        const u32 src_width = std::max<u32>(static_cast<u32>(source.width) >> src_level, 1);
        const u32 src_height = std::max<u32>(static_cast<u32>(source.height) >> src_level, 1);

        MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
        if (is_depth) {
            pass.depthAttachment.texture = dest;
            pass.depthAttachment.level = dst_level;
            pass.depthAttachment.slice = dst_slice;
            pass.depthAttachment.loadAction = MTLLoadActionLoad;
            pass.depthAttachment.storeAction = MTLStoreActionStore;
            if (has_stencil) {
                pass.stencilAttachment.texture = dest;
                pass.stencilAttachment.level = dst_level;
                pass.stencilAttachment.slice = dst_slice;
                pass.stencilAttachment.loadAction = MTLLoadActionLoad;
                pass.stencilAttachment.storeAction = MTLStoreActionStore;
            }
        } else {
            pass.colorAttachments[0].texture = dest;
            pass.colorAttachments[0].level = dst_level;
            pass.colorAttachments[0].slice = dst_slice;
            pass.colorAttachments[0].loadAction = MTLLoadActionLoad;
            pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        }
        id<MTLRenderCommandEncoder> encoder = scheduler.BeginRender(pass);
        const auto place = ClipRect(dst_rect, dst_width, dst_height);
        const std::array<float, 8> rects = {
            place[0],
            place[1],
            place[2],
            place[3],
            static_cast<float>(src_rect.left) / static_cast<float>(src_width),
            static_cast<float>(src_rect.bottom) / static_cast<float>(src_height),
            static_cast<float>(src_rect.right) / static_cast<float>(src_width),
            static_cast<float>(src_rect.top) / static_cast<float>(src_height),
        };
        [encoder setVertexBytes:rects.data() length:sizeof(rects) atIndex:0];
        if (is_depth) {
            [encoder setRenderPipelineState:DepthBlitPipeline(format)];
            [encoder setDepthStencilState:write_depth_stencil];
            [encoder setFragmentTexture:LevelView(source, src_level, src_slice,
                                                  has_stencil ? MTLPixelFormatDepth32Float_Stencil8
                                                              : source.pixelFormat)
                                atIndex:0];
            if (has_stencil) {
                [encoder setFragmentTexture:LevelView(source, src_level, src_slice,
                                                      MTLPixelFormatX32_Stencil8)
                                    atIndex:1];
            }
        } else {
            [encoder setRenderPipelineState:ColorBlitPipeline(format)];
            [encoder setDepthStencilState:no_depth];
            [encoder setFragmentTexture:LevelView(source, src_level, src_slice, source.pixelFormat)
                                atIndex:0];
            [encoder setFragmentSamplerState:linear ? linear_sampler : nearest_sampler atIndex:0];
        }
        [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
        scheduler.EndEncoding();
    }
    if (!scratch_all.empty() && scratch_all.contains((__bridge const void*)source)) {
        scratch_free.push_back(source); // Free again once the copy from it is encoded
    }
    AfterCopyInto(dest);
    if (swarm_skip) {
        if (blits_done.size() > 4096) {
            blits_done.clear();
        }
        blits_done[key] = {scheduler.WriteCount(source), scheduler.WriteCount(dest)};
    }
}

void BlitHelper::Clear(id<MTLTexture> texture, u32 level, u32 slice,
                       const Common::Rectangle<u32>& rect, const VideoCore::ClearValue& value,
                       bool is_depth, bool has_stencil) {
    SlowScope slow{"BlitHelper::Clear"};
    @autoreleasepool {
        const u32 width = std::max<u32>(static_cast<u32>(texture.width) >> level, 1);
        const u32 height = std::max<u32>(static_cast<u32>(texture.height) >> level, 1);
        const bool whole = rect.left == 0 && std::min(rect.bottom, rect.top) == 0 &&
                           rect.GetWidth() == width && rect.GetHeight() == height;
        static const bool clear_now = std::getenv("HONEYBEE_METAL_CLEAR_NOW") != nullptr;
        const Scheduler::Clear clear{
            .texture = texture,
            .depth = is_depth,
            .stencil = is_depth && has_stencil,
            .color = MTLClearColorMake(value.color[0], value.color[1], value.color[2],
                                       value.color[3]),
            .depth_value = value.depth,
            .stencil_value = value.stencil,
            .whole = whole,
            .rect = {rect.left, rect.top, rect.right, rect.bottom},
        };
        if (slice == 0 && !clear_now && render_manager.Attached(texture, level, is_depth)) {
            // The open pass draws to it: cleared there, after what it drew so far.
            DrawClear(render_manager.Encoder(), render_manager.ColorFormat(),
                      render_manager.DepthFormat(), render_manager.HasStencil(),
                      render_manager.Width(), render_manager.Height(), width, height, clear);
            render_manager.Touched();
            return;
        }
        if (level == 0 && slice == 0 && !clear_now) {
            // Done by the next pass that draws to it, and the open pass goes on: the rasterizer
            // ends it first if a draw reads the texture.
            scheduler.ClearLater(clear);
            return;
        }
        render_manager.EndRendering();
        MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
        const MTLLoadAction load = whole ? MTLLoadActionClear : MTLLoadActionLoad;
        if (is_depth) {
            pass.depthAttachment.texture = texture;
            pass.depthAttachment.level = level;
            pass.depthAttachment.slice = slice;
            pass.depthAttachment.loadAction = load;
            pass.depthAttachment.storeAction = MTLStoreActionStore;
            pass.depthAttachment.clearDepth = value.depth;
            if (has_stencil) {
                pass.stencilAttachment.texture = texture;
                pass.stencilAttachment.level = level;
                pass.stencilAttachment.slice = slice;
                pass.stencilAttachment.loadAction = load;
                pass.stencilAttachment.storeAction = MTLStoreActionStore;
                pass.stencilAttachment.clearStencil = value.stencil;
            }
        } else {
            pass.colorAttachments[0].texture = texture;
            pass.colorAttachments[0].level = level;
            pass.colorAttachments[0].slice = slice;
            pass.colorAttachments[0].loadAction = load;
            pass.colorAttachments[0].storeAction = MTLStoreActionStore;
            pass.colorAttachments[0].clearColor = MTLClearColorMake(
                value.color[0], value.color[1], value.color[2], value.color[3]);
        }
        id<MTLRenderCommandEncoder> encoder = scheduler.BeginRender(pass);
        if (!whole) {
            const auto place = ClipRect(rect, width, height);
            const std::array<float, 8> rects = {place[0], place[1], place[2], place[3],
                                                0.0f,     0.0f,     1.0f,     1.0f};
            const std::array<float, 4> clear = is_depth
                                                   ? std::array<float, 4>{value.depth, 0, 0, 0}
                                                   : std::array<float, 4>{
                                                         value.color[0], value.color[1],
                                                         value.color[2], value.color[3]};
            [encoder setRenderPipelineState:ClearPipeline(texture.pixelFormat, is_depth)];
            [encoder setDepthStencilState:is_depth ? write_depth_stencil : no_depth];
            if (is_depth && has_stencil) {
                [encoder setStencilReferenceValue:value.stencil];
            }
            [encoder setVertexBytes:rects.data() length:sizeof(rects) atIndex:0];
            [encoder setFragmentBytes:clear.data() length:sizeof(clear) atIndex:0];
            [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
        }
        scheduler.EndEncoding();
    }
}

void BlitHelper::ConvertD24S8ToRGBA8(id<MTLTexture> depth_stencil, id<MTLTexture> stencil_view,
                                     id<MTLTexture> color, const VideoCore::TextureCopy& copy) {
    render_manager.EndRendering();
    @autoreleasepool {
        scheduler.MarkWritten(color);
        id<MTLComputeCommandEncoder> encoder = scheduler.ComputeEncoder();
        const std::array<s32, 8> info = {
            static_cast<s32>(copy.src_offset.x), static_cast<s32>(copy.src_offset.y),
            static_cast<s32>(copy.dst_offset.x), static_cast<s32>(copy.dst_offset.y),
            static_cast<s32>(copy.extent.width), static_cast<s32>(copy.extent.height),
            0,                                   0,
        };
        [encoder setComputePipelineState:d24s8_to_rgba8];
        [encoder setTexture:LevelView(depth_stencil, copy.src_level, 0,
                                      MTLPixelFormatDepth32Float_Stencil8)
                    atIndex:0];
        [encoder setTexture:LevelView(stencil_view, copy.src_level, 0, MTLPixelFormatX32_Stencil8)
                    atIndex:1];
        [encoder setTexture:LevelView(color, copy.dst_level, 0, MTLPixelFormatRGBA8Unorm)
                    atIndex:2];
        [encoder setBytes:info.data() length:sizeof(info) atIndex:0];
        [encoder dispatchThreadgroups:MTLSizeMake((copy.extent.width + 7) / 8,
                                                  (copy.extent.height + 7) / 8, 1)
                threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
        scheduler.EndEncoding();
    }
}

// TextureRuntime -----------------------------------------------------------------------------

TextureRuntime::TextureRuntime(Device& device_, Scheduler& scheduler_,
                               RenderManager& render_manager_)
    : device{device_}, scheduler{scheduler_}, render_manager{render_manager_},
      blit_helper{device_, scheduler_, render_manager_},
      upload_buffer{device_, scheduler_, UploadBufferSize, "Uploads"},
      download_buffer{device_, scheduler_, DownloadBufferSize, "Downloads"} {}

TextureRuntime::~TextureRuntime() = default;

u64 TextureRuntime::GetResourceTick() {
    return scheduler.CurrentTick();
}

u64 TextureRuntime::GetResourceFreeTick() {
    return scheduler.GpuTick();
}

void TextureRuntime::Finish() {
    render_manager.EndRendering();
    const auto start = std::chrono::steady_clock::now();
    scheduler.Finish();
    const double ms =
        std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start).count();
    static u32 logged = 0;
    if (ms > 5.0 && ++logged <= 20) {
        LOG_WARNING(Render, "Metal: the texture cache waited {:.1f} ms for the GPU", ms);
    }
}

VideoCore::StagingData TextureRuntime::FindStaging(u32 size, bool upload) {
    StreamBuffer& buffer = upload ? upload_buffer : download_buffer;
    const auto mapping = buffer.Map(size, 16);
    return VideoCore::StagingData{
        .size = size,
        .offset = mapping.offset,
        .mapped = std::span{mapping.data, size},
    };
}

bool TextureRuntime::Reinterpret(Surface& source, Surface& dest,
                                 const VideoCore::TextureCopy& copy) {
    SlowScope slow{"Reinterpret"};
    blit_helper.FlushIfTouches(source.Texture(), dest.Texture());
    scheduler.MarkWritten(dest.Texture());
    const PixelFormat src_format = source.pixel_format;
    const PixelFormat dst_format = dest.pixel_format;
    ASSERT_MSG(src_format != dst_format, "Reinterpretation with the same format is invalid");

    if (src_format == PixelFormat::D24S8 && dst_format == PixelFormat::RGBA8) {
        blit_helper.ConvertD24S8ToRGBA8(source.Texture(), source.StencilView(), dest.Texture(),
                                        copy);
        return true;
    }
    const FormatTraits& src_traits = source.Traits();
    const FormatTraits& dst_traits = dest.Traits();
    if (!src_traits.needs_conversion && !dst_traits.needs_conversion &&
        source.type == dest.type && src_traits.bytes_per_pixel == dst_traits.bytes_per_pixel) {
        // The same bits in another format: through a buffer, as Metal copies keep the format.
        render_manager.EndRendering();
        @autoreleasepool {
            const u32 bpp = src_traits.bytes_per_pixel;
            const u32 row = copy.extent.width * bpp;
            const u32 size = row * copy.extent.height;
            auto mapping = download_buffer.Map(size, 16);
            id<MTLBlitCommandEncoder> blit = scheduler.BlitEncoder();
            [blit copyFromTexture:source.Texture()
                             sourceSlice:copy.src_layer
                             sourceLevel:copy.src_level
                            sourceOrigin:MTLOriginMake(copy.src_offset.x, copy.src_offset.y, 0)
                              sourceSize:MTLSizeMake(copy.extent.width, copy.extent.height, 1)
                                toBuffer:download_buffer.Handle()
                       destinationOffset:mapping.offset
                  destinationBytesPerRow:row
                destinationBytesPerImage:size];
            [blit copyFromBuffer:download_buffer.Handle()
                       sourceOffset:mapping.offset
                  sourceBytesPerRow:row
                sourceBytesPerImage:size
                         sourceSize:MTLSizeMake(copy.extent.width, copy.extent.height, 1)
                          toTexture:dest.Texture()
                   destinationSlice:copy.dst_layer
                   destinationLevel:copy.dst_level
                  destinationOrigin:MTLOriginMake(copy.dst_offset.x, copy.dst_offset.y, 0)];
            download_buffer.Commit(size);
        }
        return true;
    }
    LOG_WARNING(Render, "Metal: unimplemented reinterpretation {} -> {}",
                VideoCore::PixelFormatAsString(src_format),
                VideoCore::PixelFormatAsString(dst_format));
    return false;
}

bool TextureRuntime::ClearTexture(Surface& surface, const VideoCore::TextureClear& clear) {
    blit_helper.FlushIfTouches(surface.Texture(), surface.Texture(TextureKind::Base));
    SlowScope slow{"ClearTexture"};
    const bool is_depth = surface.type == SurfaceType::Depth ||
                          surface.type == SurfaceType::DepthStencil;
    blit_helper.Clear(surface.Texture(), clear.texture_level, clear.texture_layer,
                      clear.texture_rect, clear.value, is_depth, surface.Traits().has_stencil);
    return true;
}

bool TextureRuntime::CopyTextures(Surface& source, Surface& dest,
                                  std::span<const VideoCore::TextureCopy> copies) {
    SlowScope slow{"CopyTextures"};
    blit_helper.FlushIfTouches(source.Texture(), dest.Texture());
    scheduler.MarkWritten(dest.Texture());
    render_manager.EndRendering();
    @autoreleasepool {
        id<MTLBlitCommandEncoder> blit = scheduler.BlitEncoder();
        for (const auto& copy : copies) {
            [blit copyFromTexture:source.Texture()
                      sourceSlice:copy.src_layer
                      sourceLevel:copy.src_level
                     sourceOrigin:MTLOriginMake(copy.src_offset.x, copy.src_offset.y, 0)
                       sourceSize:MTLSizeMake(copy.extent.width, copy.extent.height, 1)
                        toTexture:dest.Texture()
                 destinationSlice:copy.dst_layer
                 destinationLevel:copy.dst_level
                destinationOrigin:MTLOriginMake(copy.dst_offset.x, copy.dst_offset.y, 0)];
        }
    }
    blit_helper.AfterCopyInto(dest.Texture());
    return true;
}

bool TextureRuntime::BlitTextures(Surface& source, Surface& dest,
                                  const VideoCore::TextureBlit& blit) {
    SlowScope slow{"BlitTextures"};
    const bool is_depth = source.Traits().is_depth;
    blit_helper.Blit(source.Texture(), blit.src_level, blit.src_layer, blit.src_rect,
                     dest.Texture(), blit.dst_level, blit.dst_layer, blit.dst_rect, !is_depth);
    return true;
}

void TextureRuntime::GenerateMipmaps(Surface& surface) {
    SlowScope slow{"GenerateMipmaps"};
    if (VideoCore::IsCustomFormatCompressed(surface.custom_format)) {
        LOG_ERROR(Render, "Generating mipmaps for compressed formats unsupported!");
        return;
    }
    render_manager.EndRendering();
    @autoreleasepool {
        scheduler.MarkWritten(surface.Texture());
        blit_helper.FlushIfTouches(surface.Texture());
        [scheduler.BlitEncoder() generateMipmapsForTexture:surface.Texture()];
    }
}

bool TextureRuntime::NeedsConversion(const Surface& surface) const {
    const FormatTraits& traits = surface.Traits();
    // Depth-stencil is (de)interleaved by the surface itself.
    return traits.needs_conversion && !traits.has_stencil;
}

// Surface ------------------------------------------------------------------------------------

id<MTLTexture> Surface::MakeTexture(u32 tex_width, u32 tex_height, MTLPixelFormat format,
                                    const char* name) const {
    @autoreleasepool {
        MTLTextureDescriptor* desc = [MTLTextureDescriptor new];
        desc.textureType =
            texture_type == TextureType::CubeMap ? MTLTextureTypeCube : MTLTextureType2D;
        desc.pixelFormat = format;
        desc.width = tex_width;
        desc.height = tex_height;
        desc.mipmapLevelCount = std::max<u32>(levels, 1);
        desc.storageMode = MTLStorageModePrivate;
        desc.usage = UsageFor(traits, pixel_format);
        id<MTLTexture> texture = [runtime->GetDevice().Get() newTextureWithDescriptor:desc];
        texture.label = [NSString stringWithUTF8String:name];
        // A new count: one left by a texture freed at the same address isn't this one's.
        runtime->scheduler.MarkWritten(texture);
        return texture;
    }
}

Surface::Surface(TextureRuntime& runtime_, const VideoCore::SurfaceParams& params,
                 const VideoCore::SurfaceFlagBits& initial_flag_bits)
    : SurfaceBase{params, initial_flag_bits}, runtime{&runtime_},
      traits{runtime_.GetDevice().GetTraits(pixel_format)} {
    SlowScope slow{"Surface (new)"};
    if (pixel_format == PixelFormat::Invalid || traits.native == MTLPixelFormatInvalid) {
        return;
    }
    textures[static_cast<u32>(TextureKind::Base)] =
        MakeTexture(width, height, traits.native, DebugName(false).c_str());
    if (res_scale != 1) {
        textures[static_cast<u32>(TextureKind::Scaled)] = MakeTexture(
            GetScaledWidth(), GetScaledHeight(), traits.native, DebugName(true).c_str());
    }
    current = res_scale != 1 ? TextureKind::Scaled : TextureKind::Base;
}

Surface::Surface(TextureRuntime& runtime_, const VideoCore::SurfaceBase& surface,
                 const VideoCore::Material* mat)
    : SurfaceBase{surface}, runtime{&runtime_},
      traits{runtime_.GetDevice().GetTraits(mat->format)} {
    if (traits.native == MTLPixelFormatInvalid) {
        return;
    }
    const std::string name = DebugName(false, true);
    textures[static_cast<u32>(TextureKind::Base)] =
        MakeTexture(mat->width, mat->height, traits.native, name.c_str());
    if (res_scale != 1) {
        textures[static_cast<u32>(TextureKind::Scaled)] =
            MakeTexture(mat->width, mat->height, MTLPixelFormatRGBA8Unorm, name.c_str());
    }
    if (mat->Map(VideoCore::MapType::Normal)) {
        textures[static_cast<u32>(TextureKind::Custom)] =
            MakeTexture(mat->width, mat->height, traits.native, name.c_str());
    }
    current = res_scale != 1 ? TextureKind::Scaled : TextureKind::Base;
    custom_format = mat->format;
    material = mat;
}

Surface::~Surface() = default;

id<MTLTexture> Surface::StorageView() {
    if (!storage_view) {
        @autoreleasepool {
            storage_view = [Texture() newTextureViewWithPixelFormat:MTLPixelFormatR32Uint
                                                        textureType:MTLTextureType2D
                                                             levels:NSMakeRange(0, 1)
                                                             slices:NSMakeRange(0, 1)];
        }
    }
    return storage_view;
}

id<MTLTexture> Surface::StencilView() {
    if (!stencil_view) {
        @autoreleasepool {
            stencil_view = [Texture() newTextureViewWithPixelFormat:MTLPixelFormatX32_Stencil8];
        }
    }
    return stencil_view;
}

id<MTLTexture> Surface::CopyTexture() {
    auto& copy = textures[static_cast<u32>(TextureKind::Copy)];
    id<MTLTexture> texture = Texture();
    if (!copy) {
        copy = MakeTexture(static_cast<u32>(texture.width), static_cast<u32>(texture.height),
                           traits.native, "feedback copy");
    }
    runtime->render_manager.EndRendering();
    @autoreleasepool {
        runtime->blit_helper.FlushIfTouches(texture, copy);
        runtime->scheduler.MarkWritten(copy);
        [runtime->scheduler.BlitEncoder() copyFromTexture:texture toTexture:copy];
    }
    return copy;
}

void Surface::Upload(const VideoCore::BufferTextureCopy& upload,
                     const VideoCore::StagingData& staging) {
    SlowScope slow{"Surface::Upload"};
    runtime->blit_helper.FlushIfTouches(Texture(TextureKind::Base), Texture());
    runtime->scheduler.MarkWritten(Texture(TextureKind::Base));
    runtime->render_manager.EndRendering();
    const auto rect = upload.texture_rect;
    const u32 rect_width = rect.GetWidth();
    const u32 rect_height = rect.GetHeight();
    id<MTLBuffer> buffer = runtime->upload_buffer.Handle();
    @autoreleasepool {
        id<MTLBlitCommandEncoder> blit = runtime->scheduler.BlitEncoder();
        const MTLOrigin origin = MTLOriginMake(rect.left, std::min(rect.bottom, rect.top), 0);
        const MTLSize size = MTLSizeMake(rect_width, rect_height, 1);
        id<MTLTexture> base = Texture(TextureKind::Base);
        if (traits.has_stencil) {
            // Interleaved D24S8 to float depth, then the stencil bytes after it.
            const u32 pixels = rect_width * rect_height;
            u8* const data = staging.mapped.data();
            const u32 stencil_offset = pixels * 4;
            for (u32 i = 0; i < pixels; ++i) {
                u32 d24s8;
                std::memcpy(&d24s8, data + i * 4, 4);
                const float depth = static_cast<float>(d24s8 >> 8) / 16777215.f;
                std::memcpy(data + i * 4, &depth, 4);
                data[stencil_offset + i] = static_cast<u8>(d24s8 & 0xFF);
            }
            [blit copyFromBuffer:buffer
                       sourceOffset:upload.buffer_offset
                  sourceBytesPerRow:rect_width * 4
                sourceBytesPerImage:pixels * 4
                         sourceSize:size
                          toTexture:base
                   destinationSlice:0
                   destinationLevel:upload.texture_level
                  destinationOrigin:origin
                            options:MTLBlitOptionDepthFromDepthStencil];
            [blit copyFromBuffer:buffer
                       sourceOffset:upload.buffer_offset + stencil_offset
                  sourceBytesPerRow:rect_width
                sourceBytesPerImage:pixels
                         sourceSize:size
                          toTexture:base
                   destinationSlice:0
                   destinationLevel:upload.texture_level
                  destinationOrigin:origin
                            options:MTLBlitOptionStencilFromDepthStencil];
        } else {
            const u32 row = rect_width * traits.bytes_per_pixel;
            [blit copyFromBuffer:buffer
                       sourceOffset:upload.buffer_offset
                  sourceBytesPerRow:row
                sourceBytesPerImage:row * rect_height
                         sourceSize:size
                          toTexture:base
                   destinationSlice:0
                   destinationLevel:upload.texture_level
                  destinationOrigin:origin];
        }
    }
    runtime->upload_buffer.Commit(staging.size);

    if (res_scale != 1) {
        const VideoCore::TextureBlit blit = {
            .src_level = upload.texture_level,
            .dst_level = upload.texture_level,
            .src_rect = upload.texture_rect,
            .dst_rect = upload.texture_rect * res_scale,
        };
        BlitScale(blit, true);
    }
}

void Surface::UploadCustom(const VideoCore::Material* mat, u32 level) {
    const u32 mat_width = mat->width;
    const u32 mat_height = mat->height;
    const auto upload = [&](TextureKind kind, VideoCore::CustomTexture* texture) {
        if (!texture || !Texture(kind)) {
            return;
        }
        const u32 size = static_cast<u32>(texture->data.size());
        auto mapping = runtime->upload_buffer.Map(size, 16);
        std::memcpy(mapping.data, texture->data.data(), size);
        runtime->upload_buffer.Commit(size);
        runtime->render_manager.EndRendering();
        @autoreleasepool {
            const bool compressed = VideoCore::IsCustomFormatCompressed(custom_format);
            // Compressed rows count blocks of 4 pixels.
            const u32 row = compressed ? size / std::max<u32>((mat_height + 3) / 4, 1)
                                       : mat_width * 4;
            runtime->blit_helper.FlushIfTouches(Texture(kind));
            runtime->scheduler.MarkWritten(Texture(kind));
            [runtime->scheduler.BlitEncoder() copyFromBuffer:runtime->upload_buffer.Handle()
                                                 sourceOffset:mapping.offset
                                            sourceBytesPerRow:row
                                          sourceBytesPerImage:size
                                                   sourceSize:MTLSizeMake(mat_width, mat_height, 1)
                                                    toTexture:Texture(kind)
                                             destinationSlice:0
                                             destinationLevel:level
                                            destinationOrigin:MTLOriginMake(0, 0, 0)];
        }
    };
    upload(TextureKind::Base, mat->textures[0]);
    upload(TextureKind::Custom, mat->textures[static_cast<u32>(VideoCore::MapType::Normal)]);
}

void Surface::Download(const VideoCore::BufferTextureCopy& download,
                       const VideoCore::StagingData& staging) {
    SlowScope slow{"Surface::Download"};
    VideoCore::Bump(VideoCore::g_perf_counters.surface_downloads);
    // HONEYBEE_METAL_DOWNLOAD_CACHE=1: a surface nothing wrote to since its last download gives
    // the same bytes again without waiting for the GPU; =2 downloads anyway and compares (logs
    // any difference: a write the counts missed).
    static const int cache_mode = [] {
        const char* value = std::getenv("HONEYBEE_METAL_DOWNLOAD_CACHE");
        return value && *value ? std::atoi(value) : 1;
    }();
    Scheduler& scheduler = runtime->scheduler;
    // Copies waiting to write this surface go first: they count as writes for the cache.
    runtime->blit_helper.FlushIfTouches(Texture(TextureKind::Base), Texture());
    runtime->blit_helper.MarkReadBack(Texture(TextureKind::Base));
    runtime->blit_helper.MarkReadBack(Texture());
    const std::array<u32, 6> key = {download.texture_level, download.texture_rect.left,
                                    download.texture_rect.bottom, download.texture_rect.right,
                                    download.texture_rect.top, static_cast<u32>(staging.size)};
    const u64 count = std::max(scheduler.WriteCount(Texture(TextureKind::Base)),
                               scheduler.WriteCount(Texture()));
    const bool cacheable = cache_mode != 0 && !scheduler.ClearPending(Texture(TextureKind::Base)) &&
                           !scheduler.ClearPending(Texture());
    const bool hit = cacheable && download_cached && download_key == key &&
                     download_count == count && download_cache.size() == staging.size;
    if (cache_mode != 0 && !hit && SlowScope::Enabled()) {
        id<MTLTexture> base = Texture(TextureKind::Base);
        id<MTLTexture> now = Texture();
        id<MTLTexture> last =
            scheduler.WriteCount(now) > scheduler.WriteCount(base) ? now : base;
        const Scheduler::Where where = scheduler.LastWriter(last);
        std::string_view function = where.function_name();
        function = function.substr(0, function.find('('));
        if (const auto space = function.rfind(' '); space != std::string_view::npos) {
            function.remove_prefix(space + 1);
        }
        LOG_INFO(Render,
                 "Metal: download cache miss {}x{}: {}; writes base {} scaled {}, last by {}:{}",
                 download.texture_rect.GetWidth(), download.texture_rect.GetHeight(),
                 !cacheable          ? "a clear is waiting"
                 : !download_cached  ? "first download"
                 : download_key != key ? "another rectangle"
                 : download_count != count ? "written since"
                                           : "size",
                 scheduler.Writes(base), now != base ? scheduler.Writes(now) : 0, function,
                 where.line());
    }
    if (hit && cache_mode == 1) {
        std::memcpy(staging.mapped.data(), download_cache.data(), download_cache.size());
        runtime->download_buffer.Commit(staging.size);
        if (SlowScope::Enabled()) {
            LOG_INFO(Render, "Metal: download {}x{} from the cache", download.texture_rect.GetWidth(),
                     download.texture_rect.GetHeight());
        }
        return;
    }
    runtime->render_manager.EndRendering();
    if (res_scale != 1) {
        const VideoCore::TextureBlit blit = {
            .src_level = download.texture_level,
            .dst_level = download.texture_level,
            .src_rect = download.texture_rect * res_scale,
            .dst_rect = download.texture_rect,
        };
        scheduler.quiet_marks = true; // The scaled copy's contents, nothing new
        BlitScale(blit, false);
        runtime->blit_helper.FlushIfTouches(Texture(TextureKind::Base), Texture());
        scheduler.quiet_marks = false;
    }
    runtime->blit_helper.FlushIfTouches(Texture(TextureKind::Base), Texture());
    const auto rect = download.texture_rect;
    const u32 rect_width = rect.GetWidth();
    const u32 rect_height = rect.GetHeight();
    const u32 pixels = rect_width * rect_height;
    id<MTLBuffer> buffer = runtime->download_buffer.Handle();
    @autoreleasepool {
        id<MTLBlitCommandEncoder> blit = runtime->scheduler.BlitEncoder();
        const MTLOrigin origin = MTLOriginMake(rect.left, std::min(rect.bottom, rect.top), 0);
        const MTLSize size = MTLSizeMake(rect_width, rect_height, 1);
        id<MTLTexture> base = Texture(TextureKind::Base);
        if (traits.has_stencil) {
            [blit copyFromTexture:base
                             sourceSlice:0
                             sourceLevel:download.texture_level
                            sourceOrigin:origin
                              sourceSize:size
                                toBuffer:buffer
                       destinationOffset:download.buffer_offset
                  destinationBytesPerRow:rect_width * 4
                destinationBytesPerImage:pixels * 4
                                 options:MTLBlitOptionDepthFromDepthStencil];
            [blit copyFromTexture:base
                             sourceSlice:0
                             sourceLevel:download.texture_level
                            sourceOrigin:origin
                              sourceSize:size
                                toBuffer:buffer
                       destinationOffset:download.buffer_offset + pixels * 4
                  destinationBytesPerRow:rect_width
                destinationBytesPerImage:pixels
                                 options:MTLBlitOptionStencilFromDepthStencil];
        } else {
            const u32 row = rect_width * traits.bytes_per_pixel;
            [blit copyFromTexture:base
                             sourceSlice:0
                             sourceLevel:download.texture_level
                            sourceOrigin:origin
                              sourceSize:size
                                toBuffer:buffer
                       destinationOffset:download.buffer_offset
                  destinationBytesPerRow:row
                destinationBytesPerImage:row * rect_height];
        }
    }
    if (SlowScope::Enabled()) {
        // Why a download waits: drawn to in the command buffer being recorded, or before.
        const u64 drawn = runtime->render_manager.LastDrawTick(Texture(TextureKind::Base));
        const u64 drawn_scaled = runtime->render_manager.LastDrawTick(Texture());
        const u64 now = runtime->scheduler.CurrentTick();
        const u64 gpu = runtime->scheduler.GpuTick();
        const auto start = std::chrono::steady_clock::now();
        runtime->scheduler.Finish();
        LOG_INFO(Render,
                 "Metal: download {}x{} level {} waited {:.1f} ms; drawn in tick {} (scaled {}), "
                 "now {}, GPU done {}",
                 rect_width, rect_height, download.texture_level,
                 std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start)
                     .count(),
                 drawn, drawn_scaled, now, gpu);
    } else {
        runtime->scheduler.Finish();
    }
    if (traits.has_stencil) {
        // Back to interleaved D24S8, as Vulkan's depth_to_buffer shader writes it.
        u8* const data = staging.mapped.data();
        for (u32 i = 0; i < pixels; ++i) {
            float depth;
            std::memcpy(&depth, data + i * 4, 4);
            const u32 d24 = static_cast<u32>(depth * 16777215.0f);
            const u32 value = data[pixels * 4 + i] | (d24 << 8);
            std::memcpy(data + i * 4, &value, 4);
        }
    }
    if (cacheable) {
        if (hit && std::memcmp(download_cache.data(), staging.mapped.data(), staging.size) != 0) {
            LOG_ERROR(Render, "Metal: download cache was stale for {}x{} (a missed write)",
                      rect_width, rect_height);
        }
        download_cache.assign(staging.mapped.begin(), staging.mapped.end());
        download_key = key;
        download_count = count;
        download_cached = true;
    }
    runtime->download_buffer.Commit(staging.size);
}

void Surface::ScaleUp(u32 new_scale) {
    SlowScope slow{"Surface::ScaleUp"};
    if (res_scale == new_scale || new_scale == 1) {
        return;
    }
    res_scale = new_scale;
    textures[static_cast<u32>(TextureKind::Scaled)] =
        MakeTexture(GetScaledWidth(), GetScaledHeight(), traits.native, DebugName(true).c_str());
    current = TextureKind::Scaled;
    textures[static_cast<u32>(TextureKind::Copy)] = nil;
    storage_view = nil;
    stencil_view = nil;
    for (u32 level = 0; level < levels; level++) {
        const VideoCore::TextureBlit blit = {
            .src_level = level,
            .dst_level = level,
            .src_rect = GetRect(level),
            .dst_rect = GetScaledRect(level),
        };
        BlitScale(blit, true);
    }
}

u32 Surface::GetInternalBytesPerPixel() const {
    // 5 for depth-stencil: the stencil bytes go after the depth when (de)interleaving.
    return traits.has_stencil ? 5 : traits.bytes_per_pixel;
}

void Surface::BlitScale(const VideoCore::TextureBlit& blit, bool up_scale) {
    SlowScope slow{"Surface::BlitScale"};
    id<MTLTexture> source = Texture(up_scale ? TextureKind::Base : TextureKind::Scaled);
    id<MTLTexture> dest = Texture(up_scale ? TextureKind::Scaled : TextureKind::Base);
    if (!source || !dest) {
        return;
    }
    runtime->blit_helper.Blit(source, blit.src_level, blit.src_layer, blit.src_rect, dest,
                              blit.dst_level, blit.dst_layer, blit.dst_rect, !traits.is_depth);
}

// Framebuffer --------------------------------------------------------------------------------

Framebuffer::Framebuffer(TextureRuntime& runtime, const VideoCore::FramebufferParams& params,
                         Surface* color, Surface* depth)
    : VideoCore::FramebufferParams{params},
      res_scale{color ? color->GetResScale() : (depth ? depth->GetResScale() : 1u)} {
    if (shadow_rendering) {
        if (color) {
            shadow_texture = color->StorageView();
            const auto extent = color->RealExtent();
            width = extent.width;
            height = extent.height;
        }
        return;
    }
    width = height = std::numeric_limits<u32>::max();
    const auto prepare = [&](u32 index, Surface* surface, u32 level) {
        const auto extent = surface->RealExtent();
        width = std::min(width, std::max(extent.width >> level, 1u));
        height = std::min(height, std::max(extent.height >> level, 1u));
        formats[index] = surface->pixel_format;
        attachments[index] = surface->Texture();
    };
    if (color) {
        prepare(0, color, color_level);
    }
    if (depth) {
        prepare(1, depth, depth_level);
        has_stencil = depth->Traits().has_stencil;
    }
    if (!color && !depth) {
        width = height = 0;
    }
}

Framebuffer::~Framebuffer() = default;

// Sampler ------------------------------------------------------------------------------------

Sampler::Sampler(TextureRuntime& runtime, const VideoCore::SamplerParams& params) {
    using TextureConfig = VideoCore::SamplerParams::TextureConfig;
    const auto filter = [](TextureConfig::TextureFilter mode) {
        return mode == TextureConfig::TextureFilter::Linear ? MTLSamplerMinMagFilterLinear
                                                            : MTLSamplerMinMagFilterNearest;
    };
    const auto wrap = [](TextureConfig::WrapMode mode) {
        switch (mode) {
        case TextureConfig::WrapMode::ClampToEdge:
        case TextureConfig::WrapMode::ClampToEdge2:
            return MTLSamplerAddressModeClampToEdge;
        case TextureConfig::WrapMode::ClampToBorder:
        case TextureConfig::WrapMode::ClampToBorder2:
            return MTLSamplerAddressModeClampToBorderColor;
        case TextureConfig::WrapMode::Repeat:
        case TextureConfig::WrapMode::Repeat2:
        case TextureConfig::WrapMode::Repeat3:
            return MTLSamplerAddressModeRepeat;
        case TextureConfig::WrapMode::MirroredRepeat:
            return MTLSamplerAddressModeMirrorRepeat;
        default:
            return MTLSamplerAddressModeClampToEdge;
        }
    };
    @autoreleasepool {
        MTLSamplerDescriptor* desc = [MTLSamplerDescriptor new];
        desc.magFilter = filter(params.mag_filter);
        desc.minFilter = filter(params.min_filter);
        desc.mipFilter = params.mip_filter == TextureConfig::TextureFilter::Linear
                             ? MTLSamplerMipFilterLinear
                             : MTLSamplerMipFilterNearest;
        desc.sAddressMode = wrap(params.wrap_s);
        desc.tAddressMode = wrap(params.wrap_t);
        desc.rAddressMode = desc.sAddressMode;
        desc.borderColor = MTLSamplerBorderColorOpaqueBlack;
        desc.lodMinClamp = static_cast<float>(params.lod_min);
        desc.lodMaxClamp = static_cast<float>(params.lod_max);
        const bool anisotropy = desc.magFilter == MTLSamplerMinMagFilterLinear &&
                                desc.minFilter == MTLSamplerMinMagFilterLinear;
        desc.maxAnisotropy = anisotropy ? runtime.GetDevice().MaxAnisotropy() : 1;
        sampler = [runtime.GetDevice().Get() newSamplerStateWithDescriptor:desc];
    }
}

Sampler::~Sampler() = default;

} // namespace Metal
