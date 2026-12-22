// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>

#include <algorithm>
#include <array>
#include <cstring>
#include <vector>
#include "common/color.h"
#include "common/logging/log.h"
#include "common/settings.h"
#include "core/core.h"
#include "core/frontend/emu_window.h"
#include "core/memory.h"
#include "video_core/pica/pica_core.h"
#include "video_core/renderer_metal/renderer_metal.h"

namespace Metal {

namespace {

constexpr std::size_t FramesInFlight = 3;

/// The screens as the 3DS shows them: top 400x240, bottom 320x240.
constexpr std::array<u32, 2> ScreenWidths{400, 320};
constexpr u32 ScreenHeight = 240;

constexpr const char* ShaderSource = R"(
#include <metal_stdlib>
using namespace metal;

struct Quad {
    float4 place; // left, top, right, bottom in clip space
    float4 part;  // the same in texture coordinates
};

struct Out {
    float4 position [[position]];
    float2 uv;
};

vertex Out screen_vertex(uint id [[vertex_id]], constant Quad& quad [[buffer(0)]]) {
    const float2 corner = float2(float(id & 1), float(id >> 1));
    Out out;
    out.position = float4(mix(quad.place.xy, quad.place.zw, corner), 0.0, 1.0);
    out.uv = mix(quad.part.xy, quad.part.zw, corner);
    return out;
}

fragment float4 screen_fragment(Out in [[stage_in]], texture2d<float> picture [[texture(0)]],
                                sampler sample [[sampler(0)]]) {
    return float4(picture.sample(sample, in.uv).rgb, 1.0);
}
)";

struct Quad {
    float place[4];
    float part[4];
};

} // namespace

struct RendererMetal::State {
    id<MTLDevice> device;
    id<MTLCommandQueue> queue;
    CAMetalLayer* layer;
    id<MTLRenderPipelineState> pipeline;
    id<MTLSamplerState> linear;
    id<MTLSamplerState> nearest;
    /// The two screens' pictures, one pair per frame the GPU may still be reading
    std::array<std::array<id<MTLTexture>, 2>, FramesInFlight> screens;
    std::array<bool, 2> shown{}; ///< Whether the game has set up that screen yet
    dispatch_semaphore_t free_frames;
    std::size_t frame = 0;
    std::vector<u8> pixels; ///< One screen, RGBA, rows from the top
};

RendererMetal::RendererMetal(Core::System& system_, Pica::PicaCore& pica_,
                             Frontend::EmuWindow& window)
    : VideoCore::RendererBase{system_, window, nullptr}, memory{system_.Memory()}, pica{pica_},
      rasterizer{memory, pica_}, state{std::make_unique<State>()} {
    @autoreleasepool {
        State& s = *state;
        s.device = MTLCreateSystemDefaultDevice();
        s.queue = [s.device newCommandQueue];
        s.layer = (__bridge CAMetalLayer*)window.GetWindowInfo().render_surface;
        s.layer.device = s.device;
        s.layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
        s.layer.framebufferOnly = YES;

        NSError* error = nil;
        id<MTLLibrary> library = [s.device newLibraryWithSource:@(ShaderSource)
                                                        options:nil
                                                          error:&error];
        if (!library) {
            LOG_CRITICAL(Render, "Metal: the screen shader didn't compile: {}",
                         error.localizedDescription.UTF8String);
        }
        MTLRenderPipelineDescriptor* pipeline = [MTLRenderPipelineDescriptor new];
        pipeline.vertexFunction = [library newFunctionWithName:@"screen_vertex"];
        pipeline.fragmentFunction = [library newFunctionWithName:@"screen_fragment"];
        pipeline.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
        s.pipeline = [s.device newRenderPipelineStateWithDescriptor:pipeline error:&error];
        if (!s.pipeline) {
            LOG_CRITICAL(Render, "Metal: the screen pipeline failed: {}",
                         error.localizedDescription.UTF8String);
        }

        MTLSamplerDescriptor* sampler = [MTLSamplerDescriptor new];
        sampler.sAddressMode = MTLSamplerAddressModeClampToEdge;
        sampler.tAddressMode = MTLSamplerAddressModeClampToEdge;
        sampler.minFilter = MTLSamplerMinMagFilterLinear;
        sampler.magFilter = MTLSamplerMinMagFilterLinear;
        s.linear = [s.device newSamplerStateWithDescriptor:sampler];
        sampler.minFilter = MTLSamplerMinMagFilterNearest;
        sampler.magFilter = MTLSamplerMinMagFilterNearest;
        s.nearest = [s.device newSamplerStateWithDescriptor:sampler];

        for (auto& pair : s.screens) {
            for (std::size_t i = 0; i < pair.size(); ++i) {
                MTLTextureDescriptor* texture = [MTLTextureDescriptor
                    texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                 width:ScreenWidths[i]
                                                height:ScreenHeight
                                             mipmapped:NO];
                texture.usage = MTLTextureUsageShaderRead;
                texture.storageMode = MTLStorageModeShared;
                pair[i] = [s.device newTextureWithDescriptor:texture];
            }
        }
        s.free_frames = dispatch_semaphore_create(FramesInFlight);
        s.pixels.resize(ScreenWidths[0] * ScreenHeight * 4);
        LOG_INFO(Render, "Metal renderer on {}", s.device.name.UTF8String);
    }
}

RendererMetal::~RendererMetal() {
    // Lets the GPU finish what reads the textures.
    for (std::size_t i = 0; i < FramesInFlight; ++i) {
        dispatch_semaphore_wait(state->free_frames, DISPATCH_TIME_FOREVER);
    }
    for (std::size_t i = 0; i < FramesInFlight; ++i) {
        dispatch_semaphore_signal(state->free_frames);
    }
}

namespace {

/// The screen's current picture from emulated memory, upright, into `pixels` (RGBA).
bool LoadScreen(const Pica::PicaCore& pica, Memory::MemorySystem& memory, std::size_t index,
                std::vector<u8>& pixels) {
    const auto& config = pica.regs.framebuffer_config[index];
    const auto& fill = index == 0 ? pica.regs_lcd.color_fill_top : pica.regs_lcd.color_fill_bottom;
    const u32 width = ScreenWidths[index];
    if (fill.is_enabled) {
        for (u32 i = 0; i < width * ScreenHeight; ++i) {
            u8* const out = pixels.data() + i * 4;
            out[0] = static_cast<u8>(fill.color_r);
            out[1] = static_cast<u8>(fill.color_g);
            out[2] = static_cast<u8>(fill.color_b);
            out[3] = 255;
        }
        return true;
    }
    const PAddr address = config.active_fb == 0 ? config.address_left1 : config.address_left2;
    const auto format = static_cast<Pica::PixelFormat>(config.color_format.Value());
    const u32 pixel_size = Pica::BytesPerPixel(format);
    if (address == 0 || pixel_size == 0 || config.stride < ScreenHeight * pixel_size) {
        return false;
    }
    const u8* const data = memory.GetPhysicalPointer(address);
    if (!data) {
        return false;
    }
    // The 3DS's screens are on their side: each row in memory is one column of the picture, from
    // the bottom up.
    for (u32 y = 0; y < ScreenHeight; ++y) {
        u8* out = pixels.data() + static_cast<std::size_t>(y) * width * 4;
        const u8* in = data + (ScreenHeight - 1 - y) * pixel_size;
        for (u32 x = 0; x < width; ++x, out += 4, in += config.stride) {
            Common::Vec4<u8> color;
            switch (format) {
            case Pica::PixelFormat::RGBA8:
                color = Common::Color::DecodeRGBA8(in);
                break;
            case Pica::PixelFormat::RGB8:
                color = Common::Color::DecodeRGB8(in);
                break;
            case Pica::PixelFormat::RGB565:
                color = Common::Color::DecodeRGB565(in);
                break;
            case Pica::PixelFormat::RGB5A1:
                color = Common::Color::DecodeRGB5A1(in);
                break;
            case Pica::PixelFormat::RGBA4:
                color = Common::Color::DecodeRGBA4(in);
                break;
            default:
                return false;
            }
            std::memcpy(out, color.AsArray(), 4);
        }
    }
    return true;
}

/// Draws the screens where `layout` places them, on a target of `width` x `height` pixels.
void EncodeScreens(id<MTLRenderCommandEncoder> encoder, const Layout::FramebufferLayout& layout,
                   u32 width, u32 height, const std::array<id<MTLTexture>, 2>& screens,
                   const std::array<bool, 2>& shown, id<MTLSamplerState> sampler) {
    // The layout is in the layout's pixels; the target may differ while the app resizes it.
    const float scale_x = static_cast<float>(width) / static_cast<float>(std::max(layout.width, 1U));
    const float scale_y =
        static_cast<float>(height) / static_cast<float>(std::max(layout.height, 1U));
    const auto draw = [&](const Common::Rectangle<u32>& place, std::size_t index) {
        if (!shown[index]) {
            return;
        }
        const float left = static_cast<float>(place.left) * scale_x;
        const float top = static_cast<float>(place.top) * scale_y;
        const float right = static_cast<float>(place.right) * scale_x;
        const float bottom = static_cast<float>(place.bottom) * scale_y;
        Quad quad{{left / static_cast<float>(width) * 2 - 1, 1 - top / static_cast<float>(height) * 2,
                   right / static_cast<float>(width) * 2 - 1,
                   1 - bottom / static_cast<float>(height) * 2},
                  {0, 0, 1, 1}};
        [encoder setVertexBytes:&quad length:sizeof(quad) atIndex:0];
        [encoder setFragmentTexture:screens[index] atIndex:0];
        [encoder setFragmentSamplerState:sampler atIndex:0];
        [encoder drawPrimitives:MTLPrimitiveTypeTriangleStrip vertexStart:0 vertexCount:4];
    };
    if (layout.top_screen_enabled) {
        draw(layout.top_screen, 0);
    }
    if (layout.bottom_screen_enabled) {
        draw(layout.bottom_screen, 1);
    }
}

MTLRenderPassDescriptor* ClearingPass(id<MTLTexture> target) {
    MTLRenderPassDescriptor* pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = target;
    pass.colorAttachments[0].loadAction = MTLLoadActionClear;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1);
    return pass;
}

} // namespace

void RendererMetal::SwapBuffers() {
    system.perf_stats->StartSwap();
    State& s = *state;
    @autoreleasepool {
        dispatch_semaphore_wait(s.free_frames, DISPATCH_TIME_FOREVER);
        s.frame = (s.frame + 1) % FramesInFlight;
        const auto& screens = s.screens[s.frame];
        for (std::size_t i = 0; i < screens.size(); ++i) {
            s.shown[i] = LoadScreen(pica, memory, i, s.pixels);
            if (s.shown[i]) {
                [screens[i] replaceRegion:MTLRegionMake2D(0, 0, ScreenWidths[i], ScreenHeight)
                              mipmapLevel:0
                                withBytes:s.pixels.data()
                              bytesPerRow:ScreenWidths[i] * 4];
            }
        }
        id<MTLSamplerState> sampler = Settings::values.filter_mode.GetValue() ? s.linear : s.nearest;

        id<MTLCommandBuffer> commands = [s.queue commandBuffer];
        dispatch_semaphore_t free_frames = s.free_frames;
        [commands addCompletedHandler:^(id<MTLCommandBuffer>) {
          dispatch_semaphore_signal(free_frames);
        }];

        RequestFrameScreenshot();
        id<MTLTexture> screenshot = nil;
        if (settings.screenshot_requested.exchange(false)) {
            const Layout::FramebufferLayout& layout = settings.screenshot_framebuffer_layout;
            MTLTextureDescriptor* texture =
                [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                                                   width:layout.width
                                                                  height:layout.height
                                                               mipmapped:NO];
            texture.usage = MTLTextureUsageRenderTarget;
            texture.storageMode = MTLStorageModeShared;
            screenshot = [s.device newTextureWithDescriptor:texture];
            id<MTLRenderCommandEncoder> encoder =
                [commands renderCommandEncoderWithDescriptor:ClearingPass(screenshot)];
            [encoder setRenderPipelineState:s.pipeline];
            EncodeScreens(encoder, layout, layout.width, layout.height, screens, s.shown, sampler);
            [encoder endEncoding];
        }

        id<CAMetalDrawable> drawable = [s.layer nextDrawable];
        if (drawable) {
            id<MTLTexture> target = drawable.texture;
            id<MTLRenderCommandEncoder> encoder =
                [commands renderCommandEncoderWithDescriptor:ClearingPass(target)];
            [encoder setRenderPipelineState:s.pipeline];
            EncodeScreens(encoder, render_window.GetFramebufferLayout(),
                          static_cast<u32>(target.width), static_cast<u32>(target.height),
                          screens, s.shown, sampler);
            [encoder endEncoding];
            [commands presentDrawable:drawable];
        }
        [commands commit];

        if (screenshot) {
            [commands waitUntilCompleted];
            [screenshot getBytes:settings.screenshot_bits
                     bytesPerRow:screenshot.width * 4
                      fromRegion:MTLRegionMake2D(0, 0, screenshot.width, screenshot.height)
                     mipmapLevel:0];
            settings.screenshot_complete_callback(false);
        }
    }
    system.perf_stats->EndSwap();
    EndFrame();
}

} // namespace Metal
