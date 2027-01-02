// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <bit>
#include <cstdlib>
#include <cstring>
#include <limits>
#include "common/alignment.h"
#include "common/assert.h"
#include "common/literals.h"
#include "common/logging/log.h"
#include "video_core/custom_textures/material.h"
#include "video_core/perf_counters.h"
#include "video_core/rasterizer_cache/utils.h"
#include "video_core/renderer_metal/mtl_helper_shaders.h"
#include "video_core/renderer_metal/mtl_texture_runtime.h"

namespace Metal {

namespace {

using VideoCore::PixelFormat;
using VideoCore::SurfaceType;
using VideoCore::TextureType;
using namespace Common::Literals;

constexpr u32 UploadBufferSize = 16_MiB;
constexpr u32 DownloadBufferSize = 4_MiB;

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

/// The GPU only compresses textures without the usages that views need (Surface::AllowViews).
MTLTextureUsage UsageFor(const FormatTraits& traits, PixelFormat format, bool views) {
    MTLTextureUsage usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
    if (views && traits.native == MTLPixelFormatRGBA8Unorm) {
        // Shadow maps read and write it as 32-bit integers.
        usage |= MTLTextureUsagePixelFormatView | MTLTextureUsageShaderWrite;
    }
    if (views && format == PixelFormat::D24S8) {
        usage |= MTLTextureUsagePixelFormatView; // For the stencil view
    }
    return usage;
}

/// How a pass that draws over a whole rectangle begins: what all of it replaces isn't loaded.
MTLLoadAction LoadUnder(const Common::Rectangle<u32>& rect, u32 width, u32 height) {
    const bool covered = std::min(rect.left, rect.right) == 0 &&
                         std::min(rect.top, rect.bottom) == 0 &&
                         std::max(rect.left, rect.right) >= width &&
                         std::max(rect.top, rect.bottom) >= height;
    return covered ? MTLLoadActionDontCare : MTLLoadActionLoad;
}

} // Anonymous namespace

// RenderManager ------------------------------------------------------------------------------

RenderManager::RenderManager(Scheduler& scheduler_) : scheduler{scheduler_} {
    scheduler.SetOnEndRender([this] { open = false; });
}

bool RenderManager::MergesDepthOnly(const Framebuffer* framebuffer) const {
    using VideoCore::SurfaceType;
    if (!open || !scheduler.RenderEncoder() || !current.color || current.shadow ||
        framebuffer->shadow_rendering || framebuffer->Attachment(SurfaceType::Color) != nil) {
        return false;
    }
    id<MTLTexture> depth = framebuffer->Attachment(SurfaceType::DepthStencil);
    const bool stencil = depth != nil && framebuffer->HasStencil();
    return depth != nil && (__bridge void*)depth == current.depth &&
           framebuffer->depth_level == current.depth_level && stencil == current.stencil &&
           framebuffer->Width() == width && framebuffer->Height() == height && open_color != nil &&
           (__bridge void*)open_color == current.color;
}

void RenderManager::Reaches(u32 right, u32 bottom) {
    if (drawn) {
        drawn->width = std::max(drawn->width, right);
        drawn->height = std::max(drawn->height, bottom);
    }
}

void RenderManager::SetArea(MTLRenderPassDescriptor* pass, const Framebuffer* framebuffer,
                            u32 right, u32 bottom) {
    using VideoCore::SurfaceType;
    width = framebuffer->Width(); // The smallest of the attachments, as a Vulkan framebuffer
    height = framebuffer->Height();
    drawn = framebuffer->Drawn();
    Reaches(right, bottom);
    area_width = width;
    area_height = height;
    if (!framebuffer->shadow_rendering) {
        // Clears as the pass begins have to fit in as well.
        const auto color = scheduler.ClearReach(pass.colorAttachments[0].texture);
        const auto depth = scheduler.ClearReach(pass.depthAttachment.texture);
        // In whole tiles, the GPU's largest
        area_width =
            std::min(width, Common::AlignUp(std::max({drawn->width, color[0], depth[0]}), 32u));
        area_height =
            std::min(height, Common::AlignUp(std::max({drawn->height, color[1], depth[1]}), 32u));
    }
    pass.renderTargetWidth = area_width;
    pass.renderTargetHeight = area_height;
}

void RenderManager::BeginRendering(const Framebuffer* framebuffer, u32 right, u32 bottom,
                                   bool merged) {
    if (!merged) {
        BeginRendering(framebuffer, right, bottom);
        return;
    }
    using VideoCore::SurfaceType;
    id<MTLTexture> depth = framebuffer->Attachment(SurfaceType::DepthStencil);
    if (open && scheduler.RenderEncoder() && (__bridge void*)depth == current.depth &&
        (__bridge void*)open_color == current.color && right <= area_width &&
        bottom <= area_height) {
        Reaches(right, bottom);
        return; // The open pass goes on, color writes off in the pipeline
    }
    // Something ended the pass after the pipeline was chosen, or it doesn't reach as far: the same
    // targets again, for what was drawn with the color target too.
    if (drawn) {
        right = std::max(right, drawn->width);
        bottom = std::max(bottom, drawn->height);
    }
    if (before_new_pass) {
        before_new_pass();
    }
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
        SetArea(pass, framebuffer, right, bottom);
        BeginPass(pass);
    }
    current.depth = (__bridge void*)depth;
    current.depth_level = framebuffer->depth_level;
    current.color = (__bridge void*)open_color;
    current.shadow = false;
    current.stencil = framebuffer->HasStencil();
    open = true;
    ++pass_number;
}

void RenderManager::BeginRendering(const Framebuffer* framebuffer, u32 right, u32 bottom,
                                   id<MTLTexture> marks) {
    using VideoCore::SurfaceType;
    Targets targets{
        .color = (__bridge void*)framebuffer->Attachment(SurfaceType::Color),
        .depth = (__bridge void*)framebuffer->Attachment(SurfaceType::DepthStencil),
        .color_level = framebuffer->color_level,
        .depth_level = framebuffer->depth_level,
        .shadow = framebuffer->shadow_rendering,
        .stencil =
            framebuffer->Attachment(SurfaceType::DepthStencil) != nil && framebuffer->HasStencil(),
    };
    if (marks) {
        targets.depth = (__bridge void*)marks;
        targets.stencil = true;
    }
    if (open && scheduler.RenderEncoder() && targets == current && right <= area_width &&
        bottom <= area_height) {
        Reaches(right, bottom);
        return;
    }
    if (before_new_pass) {
        before_new_pass(); // May end the open pass
    }
    @autoreleasepool {
        MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
        if (id<MTLTexture> color = framebuffer->Attachment(SurfaceType::Color)) {
            pass.colorAttachments[0].texture = color;
            pass.colorAttachments[0].level = framebuffer->color_level;
            pass.colorAttachments[0].loadAction = MTLLoadActionLoad;
            pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        }
        if (marks) {
            pass.depthAttachment.texture = marks;
            pass.depthAttachment.loadAction = MTLLoadActionClear;
            pass.depthAttachment.storeAction = MTLStoreActionDontCare;
            pass.stencilAttachment.texture = marks;
            pass.stencilAttachment.loadAction = MTLLoadActionClear;
            pass.stencilAttachment.storeAction = MTLStoreActionDontCare;
        } else if (id<MTLTexture> depth = framebuffer->Attachment(SurfaceType::DepthStencil)) {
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
        SetArea(pass, framebuffer, right, bottom);
        if (framebuffer->shadow_rendering) {
            pass.defaultRasterSampleCount = 1;
        }
        BeginPass(pass);
    }
    current = targets;
    open = true;
    ++pass_number;
    open_color = framebuffer->Attachment(SurfaceType::Color);
    open_color_format = framebuffer->Format(SurfaceType::Color);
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

void RenderManager::BeginPass(MTLRenderPassDescriptor* pass) {
    if (before_draw_pass) {
        before_draw_pass(pass);
    }
    begins_draws = true;
    scheduler.BeginRender(pass);
    begins_draws = false;
}

void RenderManager::EndRendering() {
    if (open && scheduler.RenderEncoder()) {
        scheduler.EndEncoding();
    }
    open = false;
}

// BlitHelper ---------------------------------------------------------------------------------

BlitHelper::BlitHelper(Device& device_, Scheduler& scheduler_, RenderManager& render_manager_)
    : device{device_}, scheduler{scheduler_}, render_manager{render_manager_} {
    render_manager.before_new_pass = [this] { FlushPending(); };
    scheduler.SetBeforeEncoder([this](MTLRenderPassDescriptor* pass) {
        if (!gaps.empty() && !filling && !(pass && render_manager.BeginsDraws())) {
            FillAllBut(pass ? pass.colorAttachments[0].texture : nil); // It may read them.
        }
    });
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
                pass_width =
                    std::min<u32>(pass_width, std::max<u32>(static_cast<u32>(color.width) >>
                                                                pass.colorAttachments[0].level,
                                                            1));
                pass_height =
                    std::min<u32>(pass_height, std::max<u32>(static_cast<u32>(color.height) >>
                                                                 pass.colorAttachments[0].level,
                                                             1));
            }
            if (depth) {
                pass_width = std::min<u32>(
                    pass_width,
                    std::max<u32>(static_cast<u32>(depth.width) >> pass.depthAttachment.level, 1));
                pass_height = std::min<u32>(
                    pass_height,
                    std::max<u32>(static_cast<u32>(depth.height) >> pass.depthAttachment.level, 1));
            }
        }
        DrawClear(encoder, color ? color.pixelFormat : MTLPixelFormatInvalid,
                  depth ? depth.pixelFormat : MTLPixelFormatInvalid,
                  pass.stencilAttachment.texture != nil, pass_width, pass_height,
                  static_cast<u32>(clear.texture.width), static_cast<u32>(clear.texture.height),
                  clear);
    });
    @autoreleasepool {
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
        MTLDepthStencilDescriptor* marks = [MTLDepthStencilDescriptor new];
        for (u32 bits = 1; bits <= MostHalvings; ++bits) {
            stencil.writeMask = MarkBits(bits);
            marks.frontFaceStencil = stencil;
            marks.backFaceStencil = stencil;
            write_marks[bits - 1] = [device.Get() newDepthStencilStateWithDescriptor:marks];
        }
        no_depth =
            [device.Get() newDepthStencilStateWithDescriptor:[MTLDepthStencilDescriptor new]];
    }
}

BlitPipelines& BlitPipelines::Get() {
    static BlitPipelines pipelines;
    return pipelines;
}

BlitPipelines::BlitPipelines() {
    library = MakeLibrary(device.Get(), "helpers", HelperShaderSource);
    if (!library) {
        LOG_CRITICAL(Render, "Metal: helper shaders didn't compile");
        return;
    }
    // Made while the game loads: made at a draw or an upload, Metal's compiler may first finish
    // the ubershader pipelines it's making in the background, hundreds of milliseconds.
    using VideoCore::PixelFormat;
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
    ConvertPipeline(device.GetTraits(PixelFormat::RGBA8).native);
    for (const MTLPixelFormat color : colors) {
        ColorBlitPipeline(color);
        ClearPipeline(color, false);
        InPassClearPipeline(color, MTLPixelFormatInvalid, false, false);
        for (const FillStep step : {FillStep::Checkerboard, FillStep::Gather, FillStep::Wide}) {
            FillPipeline(color, step);
        }
        for (const MTLPixelFormat depth : depths) {
            if (has_stencil(depth)) {
                MarkPipeline(color, depth);
            }
            InPassClearPipeline(color, depth, has_stencil(depth), false);
            InPassClearPipeline(color, depth, has_stencil(depth), true);
        }
    }
    for (const MTLPixelFormat depth : depths) {
        DepthBlitPipeline(depth);
        ClearPipeline(depth, true);
        InPassClearPipeline(MTLPixelFormatInvalid, depth, has_stencil(depth), true);
    }
}

BlitHelper::~BlitHelper() {
    scheduler.SetClearDrawer(nullptr);
    scheduler.SetBeforeEncoder(nullptr);
}

id<MTLRenderPipelineState> BlitPipelines::ColorBlitPipeline(MTLPixelFormat format) {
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

id<MTLRenderPipelineState> BlitPipelines::DepthBlitPipeline(MTLPixelFormat format) {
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

id<MTLRenderPipelineState> BlitPipelines::ConvertPipeline(MTLPixelFormat format) {
    const u64 key = (u64{7} << 40) | format;
    if (auto it = pipelines.find(key); it != pipelines.end()) {
        return it->second;
    }
    @autoreleasepool {
        MTLRenderPipelineDescriptor* desc = [MTLRenderPipelineDescriptor new];
        desc.vertexFunction = [library newFunctionWithName:@"blit_vertex"];
        desc.fragmentFunction = [library newFunctionWithName:@"d24s8_to_rgba8"];
        desc.colorAttachments[0].pixelFormat = format;
        NSError* error = nil;
        id<MTLRenderPipelineState> state =
            [device.Get() newRenderPipelineStateWithDescriptor:desc error:&error];
        if (!state) {
            LOG_ERROR(Render, "Metal: conversion pipeline failed: {}",
                      error.localizedDescription.UTF8String);
        }
        return pipelines[key] = state;
    }
}

id<MTLRenderPipelineState> BlitPipelines::ClearPipeline(MTLPixelFormat format, bool is_depth) {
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

id<MTLRenderPipelineState> BlitPipelines::InPassClearPipeline(MTLPixelFormat color,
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

id<MTLRenderPipelineState> BlitPipelines::MarkPipeline(MTLPixelFormat color, MTLPixelFormat depth) {
    const u64 key = (u64{8} << 40) | (static_cast<u64>(color) << 20) | static_cast<u64>(depth);
    if (auto it = pipelines.find(key); it != pipelines.end()) {
        return it->second;
    }
    @autoreleasepool {
        MTLRenderPipelineDescriptor* desc = [MTLRenderPipelineDescriptor new];
        desc.vertexFunction = [library newFunctionWithName:@"blit_vertex"];
        desc.fragmentFunction = [library newFunctionWithName:@"mark_blocks"];
        desc.colorAttachments[0].pixelFormat = color;
        desc.colorAttachments[0].writeMask = MTLColorWriteMaskNone;
        desc.depthAttachmentPixelFormat = depth;
        desc.stencilAttachmentPixelFormat = depth;
        NSError* error = nil;
        id<MTLRenderPipelineState> state =
            [device.Get() newRenderPipelineStateWithDescriptor:desc error:&error];
        if (!state) {
            LOG_ERROR(Render, "Metal: checkerboard pipeline failed: {}",
                      error.localizedDescription.UTF8String);
        }
        return pipelines[key] = state;
    }
}

id<MTLRenderPipelineState> BlitPipelines::FillPipeline(MTLPixelFormat format, FillStep step) {
    const u64 key = (u64{9} << 40) | (static_cast<u64>(step) << 32) | format;
    if (auto it = pipelines.find(key); it != pipelines.end()) {
        return it->second;
    }
    @autoreleasepool {
        MTLRenderPipelineDescriptor* desc = [MTLRenderPipelineDescriptor new];
        desc.vertexFunction = [library newFunctionWithName:@"blit_vertex"];
        desc.fragmentFunction =
            [library newFunctionWithName:step == FillStep::Gather ? @"gather_blocks"
                                         : step == FillStep::Wide ? @"fill_wide"
                                                                  : @"fill_gaps"];
        desc.colorAttachments[0].pixelFormat = format;
        NSError* error = nil;
        id<MTLRenderPipelineState> state =
            [device.Get() newRenderPipelineStateWithDescriptor:desc error:&error];
        if (!state) {
            LOG_ERROR(Render, "Metal: fill pipeline failed: {}",
                      error.localizedDescription.UTF8String);
        }
        return pipelines[key] = state;
    }
}

void BlitHelper::MarkBlocks(id<MTLTexture> depth, u8 bits) {
    if ((MarkedBits(depth) & bits) == bits && render_manager.Width() <= marked_width &&
        render_manager.Height() <= marked_height) {
        return;
    }
    DrawMarks(true, bits);
    marked_bits = bits;
    marked_depth = depth;
    if (depth != pass_marks) {
        const void* const key = (__bridge const void*)depth;
        kept_marks = {key, bits, key == cleared_depth ? cleared_stencil : u8{0}};
    }
    marked_width = render_manager.Width();
    marked_height = render_manager.Height();
}

id<MTLTexture> BlitHelper::MarksFor(id<MTLTexture> color) {
    if (!pass_marks || pass_marks.width != color.width || pass_marks.height != color.height) {
        @autoreleasepool {
            MTLTextureDescriptor* desc = [MTLTextureDescriptor
                texture2DDescriptorWithPixelFormat:MTLPixelFormatDepth32Float_Stencil8
                                             width:color.width
                                            height:color.height
                                         mipmapped:NO];
            desc.storageMode = MTLStorageModeMemoryless;
            desc.usage = MTLTextureUsageRenderTarget;
            pass_marks = [device.Get() newTextureWithDescriptor:desc];
            pass_marks.label = @"marks";
        }
    }
    return pass_marks;
}

void BlitHelper::UnmarkBlocks(id<MTLTexture> depth) {
    if (depth && marked_depth == depth) {
        DrawMarks(false, marked_bits);
        OverwroteMarks();
    }
}

void BlitHelper::MovedDepth(id<MTLTexture> from, id<MTLTexture> to) {
    for (__strong id<MTLTexture>* const depth : {&marked_depth, &gap_depth}) {
        if (*depth && *depth == from) {
            *depth = to;
        }
    }
    for (const void** const depth : {&kept_marks.depth, &cleared_depth}) {
        if (*depth && *depth == (__bridge const void*)from) {
            *depth = (__bridge const void*)to;
        }
    }
}

bool BlitHelper::UseBlocks(u32 width) {
    if (width != block_width && gaps.empty() && !gap_depth) {
        block_width = width;
        marked_depth = nil;
    }
    return width == block_width;
}

void BlitHelper::DrawMarks(bool marks, u8 bits) {
    constexpr std::array<float, 8> rects = {-1.0f, 1.0f, 1.0f, -1.0f, 0.0f, 0.0f, 1.0f, 1.0f};
    const std::array<u32, 2> settings = {marks ? bits : 0u, block_width};
    const u32 width = render_manager.Width();
    const u32 height = render_manager.Height();
    id<MTLRenderCommandEncoder> encoder = render_manager.Encoder();
    [encoder setRenderPipelineState:made.MarkPipeline(render_manager.ColorFormat(),
                                                      render_manager.DepthFormat())];
    [encoder setDepthStencilState:write_marks[std::popcount(bits) - 1]];
    [encoder setViewport:MTLViewport{0.0, 0.0, static_cast<double>(width),
                                     static_cast<double>(height), 0.0, 1.0}];
    [encoder setScissorRect:MTLScissorRect{0, 0, width, height}];
    [encoder setCullMode:MTLCullModeNone];
    [encoder setVertexBytes:rects.data() length:sizeof(rects) atIndex:0];
    [encoder setFragmentBytes:settings.data() length:sizeof(settings) atIndex:0];
    [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    render_manager.Touched();
}

void BlitHelper::LeftGaps(id<MTLTexture> color, u32 right, u32 bottom, u32 halvings) {
    auto gap = std::ranges::find(gaps, color, &Gaps::color);
    if (gap == gaps.end()) {
        gap = gaps.insert(gaps.end(), Gaps{.color = color, .block_width = block_width});
    }
    gap->halvings = std::max(gap->halvings, halvings);
    gap->right = std::max(gap->right, right);
    gap->bottom = std::max(gap->bottom, bottom);
}

void BlitHelper::FillIfRead(id<MTLTexture> texture) {
    if (!texture || gaps.empty()) {
        return;
    }
    while (texture.parentTexture) {
        texture = texture.parentTexture;
    }
    if (const auto gap = std::ranges::find(gaps, texture, &Gaps::color); gap != gaps.end()) {
        const Gaps now = *gap;
        gaps.erase(gap); // Filling it in begins encoders, too.
        Fill(now);
    }
}

void BlitHelper::FillAllBut(id<MTLTexture> color) {
    std::vector<Gaps> now;
    now.swap(gaps);
    for (const Gaps& gap : now) {
        if (gap.color == color) {
            gaps.push_back(gap);
        }
    }
    for (const Gaps& gap : now) {
        if (gap.color != color) {
            Fill(gap);
        }
    }
}

void BlitHelper::MakeGapSource(__strong id<MTLTexture>& texture, MTLPixelFormat format, u32 width,
                               u32 height, MTLTextureUsage usage) {
    if (texture && texture.pixelFormat == format && texture.width >= width &&
        texture.height >= height) {
        return;
    }
    MTLTextureDescriptor* desc =
        [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format
                                                           width:width
                                                          height:height
                                                       mipmapped:NO];
    desc.storageMode = MTLStorageModePrivate;
    desc.usage = usage;
    texture = [device.Get() newTextureWithDescriptor:desc];
    texture.label = @"checkerboard";
}

void BlitHelper::Fill(const Gaps& gap) {
    using FillStep = BlitPipelines::FillStep;
    id<MTLTexture> color = gap.color;
    const MTLPixelFormat format = color.pixelFormat;
    const u32 width = std::min(gap.right, static_cast<u32>(color.width));
    const u32 height = std::min(gap.bottom, static_cast<u32>(color.height));
    frames_without_gaps = 0;
    VideoCore::Bump(VideoCore::g_perf_counters.gap_fills);
    render_manager.EndRendering();
    filling = true; // Its own encoders only read this one.
    // Where few blocks were drawn, or large ones, those are smoothed too, or they'd stand out as
    // dots. But only once: a game that reads its picture many times would get a blurred one.
    const void* const key = (__bridge const void*)color;
    const bool again = std::ranges::find(filled, key) != filled.end();
    if (!again) {
        filled.push_back(key);
    }
    const bool keeps = again || (gap.halvings < 4 && gap.block_width == SmallBlocks);
    const auto draw = [&](id<MTLTexture> source, id<MTLTexture> dest, u32 dest_width,
                          u32 dest_height, FillStep step, MTLLoadAction load) {
        MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = dest;
        pass.colorAttachments[0].loadAction = load;
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        pass.renderTargetWidth = dest_width;
        pass.renderTargetHeight = dest_height;
        id<MTLRenderCommandEncoder> encoder = scheduler.BeginRender(pass);
        constexpr std::array<float, 8> rects = {-1.0f, 1.0f, 1.0f, -1.0f, 0.0f, 0.0f, 1.0f, 1.0f};
        const std::array<u32, 6> settings = {width,           height, gap.halvings,
                                             gap.block_width, keeps,  0};
        [encoder setRenderPipelineState:made.FillPipeline(format, step)];
        [encoder setDepthStencilState:no_depth];
        [encoder setViewport:MTLViewport{0.0, 0.0, static_cast<double>(dest_width),
                                         static_cast<double>(dest_height), 0.0, 1.0}];
        [encoder setVertexBytes:rects.data() length:sizeof(rects) atIndex:0];
        [encoder setFragmentBytes:settings.data() length:sizeof(settings) atIndex:0];
        [encoder setFragmentTexture:source atIndex:0];
        [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
        scheduler.EndEncoding();
    };
    @autoreleasepool {
        if (gap.halvings > 1) {
            const u32 apart = gap.block_width << (gap.halvings / 2); // The blocks, in pixels
            const u32 blocks_width = (width + apart - 1) / apart;
            const u32 blocks_height = (height + apart - 1) / apart;
            MakeGapSource(gap_blocks, format, blocks_width, blocks_height,
                          MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget);
            draw(color, gap_blocks, blocks_width, blocks_height, FillStep::Gather,
                 MTLLoadActionDontCare);
            // Then every pixel is replaced. The pass only leaves whole tiles alone.
            constexpr u32 Tile = 32;
            const bool whole = !keeps && (width % Tile == 0 || width == color.width) &&
                               (height % Tile == 0 || height == color.height);
            draw(gap_blocks, color, width, height, FillStep::Wide,
                 whole ? MTLLoadActionDontCare : MTLLoadActionLoad);
        } else {
            MakeGapSource(gap_source, format, width, height, MTLTextureUsageShaderRead);
            [scheduler.BlitEncoder() copyFromTexture:color
                                         sourceSlice:0
                                         sourceLevel:0
                                        sourceOrigin:MTLOriginMake(0, 0, 0)
                                          sourceSize:MTLSizeMake(width, height, 1)
                                           toTexture:gap_source
                                    destinationSlice:0
                                    destinationLevel:0
                                   destinationOrigin:MTLOriginMake(0, 0, 0)];
            draw(gap_source, color, width, height, FillStep::Checkerboard, MTLLoadActionLoad);
        }
    }
    filling = false;
}

void BlitHelper::Overwritten(id<MTLTexture> texture) {
    FillIfRead(texture); // What's written now has none.
    if (texture && texture == marked_depth) {
        marked_depth = nil;
    }
}

void BlitHelper::TickFrame() {
    filled.clear();
    // A picture's depth is only used for that one, even if the game doesn't clear it.
    constexpr u32 LongestPicture = 4;
    if (++gap_depth_frames >= LongestPicture) {
        gap_depth = nil;
    }
    constexpr u32 Kept = 60;
    if (++frames_without_gaps == Kept) {
        gap_source = gap_blocks = marked_depth = gap_depth = pass_marks = nil;
    }
}

void BlitHelper::DrawClear(id<MTLRenderCommandEncoder> encoder, MTLPixelFormat color_format,
                           MTLPixelFormat depth_format, bool pass_stencil, u32 pass_width,
                           u32 pass_height, u32 width, u32 height, const Scheduler::Clear& clear) {
    const Common::Rectangle<u32> rect =
        clear.whole
            ? Common::Rectangle<u32>{0, 0, width, height}
            : Common::Rectangle<u32>{clear.rect[0], clear.rect[1], clear.rect[2], clear.rect[3]};
    const auto place = ClipRect(rect, width, height);
    const std::array<float, 8> rects = {place[0], place[1], place[2], place[3],
                                        0.0f,     0.0f,     1.0f,     1.0f};
    const std::array<float, 4> value =
        clear.depth ? std::array<float, 4>{static_cast<float>(clear.depth_value), 0, 0, 0}
                    : std::array<float, 4>{static_cast<float>(clear.color.red),
                                           static_cast<float>(clear.color.green),
                                           static_cast<float>(clear.color.blue),
                                           static_cast<float>(clear.color.alpha)};
    [encoder setRenderPipelineState:made.InPassClearPipeline(color_format, depth_format,
                                                             pass_stencil, clear.depth)];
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
                      u32 dst_slice, const Common::Rectangle<u32>& dst_rect, bool linear) {
    pending.push_back(
        {source, src_level, src_slice, src_rect, dest, dst_level, dst_slice, dst_rect, linear});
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
    std::vector<PendingBlit> now;
    now.swap(pending);
    for (const PendingBlit& blit : now) {
        Execute(blit);
    }
}

void BlitHelper::MarkReadBack(id<MTLTexture> texture) {
    if (texture) {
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
    if (read_back.empty() || !texture) {
        return;
    }
    while (texture.parentTexture) {
        texture = texture.parentTexture;
    }
    if (read_back.contains((__bridge const void*)texture)) {
        render_manager.EndRendering();
        scheduler.Flush(); // The GPU starts on it while the CPU goes on
    }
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
    Overwritten(dest);
    render_manager.EndRendering();
    scheduler.MarkUsed(source); // It can have been queued in an earlier command buffer.
    scheduler.MarkUsed(dest);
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
        const MTLLoadAction load = LoadUnder(dst_rect, dst_width, dst_height);

        MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
        if (is_depth) {
            pass.depthAttachment.texture = dest;
            pass.depthAttachment.level = dst_level;
            pass.depthAttachment.slice = dst_slice;
            pass.depthAttachment.loadAction = load;
            pass.depthAttachment.storeAction = MTLStoreActionStore;
            if (has_stencil) {
                pass.stencilAttachment.texture = dest;
                pass.stencilAttachment.level = dst_level;
                pass.stencilAttachment.slice = dst_slice;
                pass.stencilAttachment.loadAction = load;
                pass.stencilAttachment.storeAction = MTLStoreActionStore;
            }
        } else {
            pass.colorAttachments[0].texture = dest;
            pass.colorAttachments[0].level = dst_level;
            pass.colorAttachments[0].slice = dst_slice;
            pass.colorAttachments[0].loadAction = load;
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
            [encoder setRenderPipelineState:made.DepthBlitPipeline(format)];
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
            [encoder setRenderPipelineState:made.ColorBlitPipeline(format)];
            [encoder setDepthStencilState:no_depth];
            [encoder setFragmentTexture:LevelView(source, src_level, src_slice, source.pixelFormat)
                                atIndex:0];
            [encoder setFragmentSamplerState:linear ? linear_sampler : nearest_sampler atIndex:0];
        }
        [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
        scheduler.EndEncoding();
    }
    AfterCopyInto(dest);
}

void BlitHelper::Clear(id<MTLTexture> texture, u32 level, u32 slice,
                       const Common::Rectangle<u32>& rect, const VideoCore::ClearValue& value,
                       bool is_depth, bool has_stencil) {
    @autoreleasepool {
        const u32 width = std::max<u32>(static_cast<u32>(texture.width) >> level, 1);
        const u32 height = std::max<u32>(static_cast<u32>(texture.height) >> level, 1);
        const bool whole = rect.left == 0 && std::min(rect.bottom, rect.top) == 0 &&
                           rect.GetWidth() == width && rect.GetHeight() == height;
        const auto covers = [&rect](u32 right, u32 bottom) {
            return std::min(rect.left, rect.right) == 0 && std::min(rect.bottom, rect.top) == 0 &&
                   std::max(rect.left, rect.right) >= right &&
                   std::max(rect.bottom, rect.top) >= bottom;
        };
        if (!is_depth && whole) {
            std::erase(filled, (__bridge const void*)texture);
        }
        std::erase_if(gaps, [&](const Gaps& gap) {
            return gap.color == texture && covers(gap.right, gap.bottom);
        });
        if (texture == gap_depth && covers(gap_depth_right, gap_depth_bottom)) {
            gap_depth = nil;
        }
        if (texture == marked_depth) {
            marked_depth = nil;
        }
        if (is_depth && has_stencil && whole) {
            cleared_depth = (__bridge const void*)texture;
            cleared_stencil = value.stencil;
            if (kept_marks.depth == cleared_depth) {
                kept_marks = {};
            }
        }
        const Scheduler::Clear clear{
            .texture = texture,
            .depth = is_depth,
            .stencil = is_depth && has_stencil,
            .color =
                MTLClearColorMake(value.color[0], value.color[1], value.color[2], value.color[3]),
            .depth_value = value.depth,
            .stencil_value = value.stencil,
            .whole = whole,
            .rect = {rect.left, rect.top, rect.right, rect.bottom},
        };
        if (slice == 0 && render_manager.Attached(texture, level, is_depth)) {
            const u32 right = std::min(std::max(rect.left, rect.right), width);
            const u32 bottom = std::min(std::max(rect.top, rect.bottom), height);
            if (right <= render_manager.Width() && bottom <= render_manager.Height()) {
                // The open pass draws to it: cleared there, after what it drew so far.
                DrawClear(render_manager.Encoder(), render_manager.ColorFormat(),
                          render_manager.DepthFormat(), render_manager.HasStencil(),
                          render_manager.Width(), render_manager.Height(), width, height, clear);
                render_manager.Touched();
                return;
            }
            // More than the pass covers: after it, and its framebuffer's next ones cover it.
            render_manager.Reaches(right, bottom);
            render_manager.EndRendering();
        }
        if (level == 0 && slice == 0) {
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
            pass.colorAttachments[0].clearColor =
                MTLClearColorMake(value.color[0], value.color[1], value.color[2], value.color[3]);
        }
        id<MTLRenderCommandEncoder> encoder = scheduler.BeginRender(pass);
        if (!whole) {
            const auto place = ClipRect(rect, width, height);
            const std::array<float, 8> rects = {place[0], place[1], place[2], place[3],
                                                0.0f,     0.0f,     1.0f,     1.0f};
            const std::array<float, 4> clear =
                is_depth ? std::array<float, 4>{value.depth, 0, 0, 0}
                         : std::array<float, 4>{value.color[0], value.color[1], value.color[2],
                                                value.color[3]};
            [encoder setRenderPipelineState:made.ClearPipeline(texture.pixelFormat, is_depth)];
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
        const u32 width = std::max<u32>(static_cast<u32>(color.width) >> copy.dst_level, 1);
        const u32 height = std::max<u32>(static_cast<u32>(color.height) >> copy.dst_level, 1);
        const Common::Rectangle<u32> rect{copy.dst_offset.x, copy.dst_offset.y,
                                          copy.dst_offset.x + copy.extent.width,
                                          copy.dst_offset.y + copy.extent.height};
        MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
        pass.colorAttachments[0].texture = color;
        pass.colorAttachments[0].level = copy.dst_level;
        pass.colorAttachments[0].loadAction = LoadUnder(rect, width, height);
        pass.colorAttachments[0].storeAction = MTLStoreActionStore;
        id<MTLRenderCommandEncoder> encoder = scheduler.BeginRender(pass);
        const auto place = ClipRect(rect, width, height);
        const std::array<float, 8> rects = {place[0], place[1], place[2], place[3],
                                            0.0f,     0.0f,     1.0f,     1.0f};
        struct {
            std::array<s32, 2> offset;
            std::array<u32, 2> gaps;
            u32 halvings;
            u32 block;
            u32 marks;
            u32 under;
        } const settings{
            .offset = {static_cast<s32>(copy.src_offset.x) - static_cast<s32>(copy.dst_offset.x),
                       static_cast<s32>(copy.src_offset.y) - static_cast<s32>(copy.dst_offset.y)},
            .gaps = {gap_depth_right, gap_depth_bottom},
            .halvings = copy.src_level == 0 ? DepthGaps(depth_stencil) : 0,
            .block = block_width,
            .marks = copy.src_level == 0 ? KeptMarks(depth_stencil) : u32{0},
            .under = kept_marks.under,
        };
        [encoder setRenderPipelineState:made.ConvertPipeline(color.pixelFormat)];
        [encoder setDepthStencilState:no_depth];
        [encoder setVertexBytes:rects.data() length:sizeof(rects) atIndex:0];
        [encoder setFragmentBytes:&settings length:sizeof(settings) atIndex:0];
        [encoder setFragmentTexture:LevelView(depth_stencil, copy.src_level, 0,
                                              MTLPixelFormatDepth32Float_Stencil8)
                            atIndex:0];
        [encoder setFragmentTexture:LevelView(stencil_view, copy.src_level, 0,
                                              MTLPixelFormatX32_Stencil8)
                            atIndex:1];
        [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
        scheduler.EndEncoding();
    }
}

// TextureRuntime -----------------------------------------------------------------------------

TextureRuntime::TextureRuntime(Device& device_, Scheduler& scheduler_,
                               RenderManager& render_manager_)
    : device{device_}, scheduler{scheduler_}, render_manager{render_manager_},
      blit_helper{device_, scheduler_, render_manager_},
      upload_buffer{device_, scheduler_, UploadBufferSize, "Uploads", true},
      download_buffer{device_, scheduler_, DownloadBufferSize, "Downloads", true} {
    // For tests: HONEYBEE_EARLY_UPLOADS=0 sends every upload where it comes.
    const char* const value = std::getenv("HONEYBEE_EARLY_UPLOADS");
    uploads_ahead = !value || *value != '0';
}

TextureRuntime::~TextureRuntime() = default;

u64 TextureRuntime::GetResourceTick() {
    return scheduler.CurrentTick();
}

u64 TextureRuntime::GetResourceFreeTick() {
    return scheduler.GpuTick();
}

void TextureRuntime::Finish() {
    render_manager.EndRendering();
    scheduler.Finish();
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
    blit_helper.FlushIfTouches(source.Texture(), dest.Texture());
    blit_helper.Overwritten(dest.Texture());
    scheduler.MarkWritten(dest.Texture());
    const PixelFormat src_format = source.pixel_format;
    const PixelFormat dst_format = dest.pixel_format;
    ASSERT_MSG(src_format != dst_format, "Reinterpretation with the same format is invalid");

    if (src_format == PixelFormat::D24S8 && dst_format == PixelFormat::RGBA8) {
        id<MTLTexture> stencil = source.StencilView(); // May make the source's texture anew
        blit_helper.ConvertD24S8ToRGBA8(source.Texture(), stencil, dest.Texture(), copy);
        return true;
    }
    const FormatTraits& src_traits = source.Traits();
    const FormatTraits& dst_traits = dest.Traits();
    if (!src_traits.needs_conversion && !dst_traits.needs_conversion && source.type == dest.type &&
        src_traits.bytes_per_pixel == dst_traits.bytes_per_pixel) {
        // The same bits in another format: through a buffer, as Metal copies keep the format.
        render_manager.EndRendering();
        @autoreleasepool {
            const u32 bpp = src_traits.bytes_per_pixel;
            const u32 row = copy.extent.width * bpp;
            const u32 size = row * copy.extent.height;
            auto mapping = download_buffer.Map(size, 16);
            scheduler.FinishClears(source.Texture(), dest.Texture());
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
    const bool is_depth =
        surface.type == SurfaceType::Depth || surface.type == SurfaceType::DepthStencil;
    blit_helper.Clear(surface.Texture(), clear.texture_level, clear.texture_layer,
                      clear.texture_rect, clear.value, is_depth, surface.Traits().has_stencil);
    return true;
}

bool TextureRuntime::CopyTextures(Surface& source, Surface& dest,
                                  std::span<const VideoCore::TextureCopy> copies) {
    blit_helper.FlushIfTouches(source.Texture(), dest.Texture());
    blit_helper.Overwritten(dest.Texture());
    scheduler.MarkWritten(dest.Texture());
    render_manager.EndRendering();
    scheduler.FinishClears(source.Texture(), dest.Texture());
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
    const bool is_depth = source.Traits().is_depth;
    if (source.Traits().has_stencil) {
        source.AllowViews(source.current);
    }
    blit_helper.Blit(source.Texture(), blit.src_level, blit.src_layer, blit.src_rect,
                     dest.Texture(), blit.dst_level, blit.dst_layer, blit.dst_rect, !is_depth);
    return true;
}

void TextureRuntime::GenerateMipmaps(Surface& surface) {
    if (VideoCore::IsCustomFormatCompressed(surface.custom_format)) {
        LOG_ERROR(Render, "Generating mipmaps for compressed formats unsupported!");
        return;
    }
    render_manager.EndRendering();
    @autoreleasepool {
        scheduler.MarkWritten(surface.Texture());
        blit_helper.FlushIfTouches(surface.Texture());
        scheduler.FinishClears(surface.Texture());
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
                                    const char* name, bool views) const {
    @autoreleasepool {
        MTLTextureDescriptor* desc = [MTLTextureDescriptor new];
        desc.textureType =
            texture_type == TextureType::CubeMap ? MTLTextureTypeCube : MTLTextureType2D;
        desc.pixelFormat = format;
        desc.width = tex_width;
        desc.height = tex_height;
        desc.mipmapLevelCount = std::max<u32>(levels, 1);
        desc.storageMode = MTLStorageModePrivate;
        desc.usage = UsageFor(traits, pixel_format, views);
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
    if (pixel_format == PixelFormat::Invalid || traits.native == MTLPixelFormatInvalid) {
        return;
    }
    // The unscaled one of a scaled surface is only copied from and to, its stencil read each time.
    TextureOf(TextureKind::Base) =
        MakeTexture(width, height, traits.native, DebugName(false).c_str(),
                    traits.has_stencil && res_scale != 1);
    if (res_scale != 1) {
        TextureOf(TextureKind::Scaled) = MakeTexture(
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
    TextureOf(TextureKind::Base) =
        MakeTexture(mat->width, mat->height, traits.native, name.c_str());
    if (res_scale != 1) {
        TextureOf(TextureKind::Scaled) =
            MakeTexture(mat->width, mat->height, MTLPixelFormatRGBA8Unorm, name.c_str());
    }
    if (mat->Map(VideoCore::MapType::Normal)) {
        TextureOf(TextureKind::Custom) =
            MakeTexture(mat->width, mat->height, traits.native, name.c_str());
    }
    current = res_scale != 1 ? TextureKind::Scaled : TextureKind::Base;
    custom_format = mat->format;
    material = mat;
}

Surface::~Surface() = default;

void Surface::AllowViews(TextureKind kind) {
    id<MTLTexture> old = Texture(kind);
    const MTLTextureUsage usage = UsageFor(traits, pixel_format, true);
    if (!old || (old.usage & usage) == usage) {
        return;
    }
    // Everything on its way to the old one goes there first.
    runtime->blit_helper.FlushIfTouches(old);
    runtime->render_manager.EndRendering();
    runtime->scheduler.FinishClears(old);
    @autoreleasepool {
        id<MTLTexture> made =
            MakeTexture(static_cast<u32>(old.width), static_cast<u32>(old.height), old.pixelFormat,
                        old.label.UTF8String, true);
        [runtime->scheduler.BlitEncoder() copyFromTexture:old toTexture:made];
        TextureOf(kind) = made;
        runtime->blit_helper.MovedDepth(old, made);
    }
    storage_view = nil;
    stencil_view = nil;
}

id<MTLTexture> Surface::StorageView() {
    if (!storage_view) {
        AllowViews(current);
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
        AllowViews(current);
        @autoreleasepool {
            stencil_view = [Texture() newTextureViewWithPixelFormat:MTLPixelFormatX32_Stencil8];
        }
    }
    return stencil_view;
}

id<MTLTexture> Surface::CopyTexture() {
    auto& copy = TextureOf(TextureKind::Copy);
    id<MTLTexture> texture = Texture();
    if (!copy) {
        copy = MakeTexture(static_cast<u32>(texture.width), static_cast<u32>(texture.height),
                           traits.native, "feedback copy");
    }
    runtime->render_manager.EndRendering();
    @autoreleasepool {
        runtime->blit_helper.FlushIfTouches(texture, copy);
        runtime->scheduler.MarkWritten(copy);
        runtime->scheduler.FinishClears(texture);
        [runtime->scheduler.BlitEncoder() copyFromTexture:texture toTexture:copy];
    }
    return copy;
}

bool Surface::MayGoAhead() const {
    id<MTLTexture> base = (*textures)[static_cast<u32>(TextureKind::Base)];
    return runtime->uploads_ahead && runtime->scheduler.RenderEncoder() &&
           res_scale == 1 && !traits.is_depth && textures.use_count() == 1 &&
           used_tick != runtime->scheduler.CurrentTick() && !runtime->scheduler.IsUsed(base) &&
           !runtime->scheduler.ClearPending(base) &&
           !runtime->blit_helper.Touches(base) && !runtime->blit_helper.HasGaps(base);
}

void Surface::Upload(const VideoCore::BufferTextureCopy& upload,
                     const VideoCore::StagingData& staging) {
    if (MayGoAhead()) {
        id<MTLTexture> base = (*textures)[static_cast<u32>(TextureKind::Base)];
        runtime->scheduler.MarkWritten(base);
        const auto& rect = upload.texture_rect;
        const u32 row = rect.GetWidth() * traits.bytes_per_pixel;
        @autoreleasepool {
            [runtime->scheduler.EarlyEncoder()
                     copyFromBuffer:runtime->upload_buffer.Handle()
                       sourceOffset:upload.buffer_offset
                  sourceBytesPerRow:row
                sourceBytesPerImage:row * rect.GetHeight()
                         sourceSize:MTLSizeMake(rect.GetWidth(), rect.GetHeight(), 1)
                          toTexture:base
                   destinationSlice:0
                   destinationLevel:upload.texture_level
                  destinationOrigin:MTLOriginMake(rect.left, std::min(rect.bottom, rect.top), 0)];
        }
        runtime->upload_buffer.Commit(staging.size);
        return;
    }
    runtime->blit_helper.FlushIfTouches(Texture(TextureKind::Base), Texture());
    runtime->blit_helper.Overwritten(Texture(TextureKind::Base));
    runtime->scheduler.MarkWritten(Texture(TextureKind::Base));
    runtime->render_manager.EndRendering();
    runtime->scheduler.FinishClears(Texture(TextureKind::Base));
    const auto rect = upload.texture_rect;
    const u32 rect_width = rect.GetWidth();
    const u32 rect_height = rect.GetHeight();
    id<MTLBuffer> buffer = runtime->upload_buffer.Handle();
    @autoreleasepool {
        id<MTLBlitCommandEncoder> blit = runtime->scheduler.UploadEncoder();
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
            .dst_rect = ScaleRect(upload.texture_rect),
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
        runtime->render_manager.EndRendering();
        runtime->blit_helper.FlushIfTouches(Texture(kind));
        const u32 size = static_cast<u32>(texture->data.size());
        auto mapping = runtime->upload_buffer.Map(size, 16);
        std::memcpy(mapping.data, texture->data.data(), size);
        runtime->upload_buffer.Commit(size);
        @autoreleasepool {
            const bool compressed = VideoCore::IsCustomFormatCompressed(custom_format);
            // Compressed rows count blocks of 4 pixels.
            const u32 row =
                compressed ? size / std::max<u32>((mat_height + 3) / 4, 1) : mat_width * 4;
            runtime->scheduler.MarkWritten(Texture(kind));
            [runtime->scheduler.UploadEncoder() copyFromBuffer:runtime->upload_buffer.Handle()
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
    VideoCore::Bump(VideoCore::g_perf_counters.surface_downloads);
    Scheduler& scheduler = runtime->scheduler;
    if (traits.has_stencil && res_scale != 1) {
        AllowViews(TextureKind::Scaled); // Before its writes are counted
    }
    // Copies waiting to write this surface go first: they count as writes for the cache.
    runtime->blit_helper.FlushIfTouches(Texture(TextureKind::Base), Texture());
    runtime->blit_helper.MarkReadBack(Texture(TextureKind::Base));
    runtime->blit_helper.MarkReadBack(Texture());
    const std::array<u32, 6> key = {download.texture_level,       download.texture_rect.left,
                                    download.texture_rect.bottom, download.texture_rect.right,
                                    download.texture_rect.top,    static_cast<u32>(staging.size)};
    const u64 count =
        std::max(scheduler.WriteCount(Texture(TextureKind::Base)), scheduler.WriteCount(Texture()));
    const bool cacheable =
        !scheduler.ClearPending(Texture(TextureKind::Base)) && !scheduler.ClearPending(Texture());
    if (cacheable && download_cached && download_key == key && download_count == count &&
        download_cache.size() == staging.size) {
        // Nothing wrote to it since its last download: the same bytes, without waiting.
        std::memcpy(staging.mapped.data(), download_cache.data(), download_cache.size());
        runtime->download_buffer.Commit(staging.size);
        return;
    }
    runtime->render_manager.EndRendering();
    if (res_scale != 1) {
        const VideoCore::TextureBlit blit = {
            .src_level = download.texture_level,
            .dst_level = download.texture_level,
            .src_rect = ScaleRect(download.texture_rect),
            .dst_rect = download.texture_rect,
        };
        // The copies that wait first: only this one has nothing new (the scaled copy's contents),
        // so only its write isn't counted.
        runtime->blit_helper.FlushPending();
        scheduler.quiet_marks = true;
        BlitScale(blit, false);
        runtime->blit_helper.FlushPending();
        scheduler.quiet_marks = false;
    }
    scheduler.FinishClears(Texture(TextureKind::Base));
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
    runtime->scheduler.Finish();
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
        download_cache.assign(staging.mapped.begin(), staging.mapped.end());
        download_key = key;
        download_count = count;
        download_cached = true;
    }
    runtime->download_buffer.Commit(staging.size);
}

void Surface::ScaleUp(u32 new_scale) {
    if (res_scale == new_scale || new_scale == 1) {
        return;
    }
    res_scale = new_scale;
    TextureOf(TextureKind::Scaled) =
        MakeTexture(GetScaledWidth(), GetScaledHeight(), traits.native, DebugName(true).c_str());
    current = TextureKind::Scaled;
    TextureOf(TextureKind::Copy) = nil;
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
    if (traits.has_stencil) {
        AllowViews(up_scale ? TextureKind::Base : TextureKind::Scaled);
    }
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
        attachments[index] = {surface->textures, surface->current};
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
