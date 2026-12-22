// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>

#include <algorithm>
#include <cstdlib>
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
#include "video_core/renderer_metal/mtl_rasterizer.h"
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
    float2 uv[4]; // at the top left, top right, bottom left and bottom right corners
};

struct Out {
    float4 position [[position]];
    float2 uv;
};

vertex Out screen_vertex(uint id [[vertex_id]], constant Quad& quad [[buffer(0)]]) {
    const float2 corner = float2(float(id & 1), float(id >> 1));
    Out out;
    out.position = float4(mix(quad.place.xy, quad.place.zw, corner), 0.0, 1.0);
    out.uv = quad.uv[id];
    return out;
}

fragment float4 screen_fragment(Out in [[stage_in]], texture2d<float> picture [[texture(0)]],
                                sampler sample [[sampler(0)]]) {
    return float4(picture.sample(sample, in.uv).rgb, 1.0);
}
)";

struct Quad {
    float place[4];
    float uv[4][2];
};

/// What to show for a screen.
struct Screen {
    id<MTLTexture> texture;
    std::array<std::array<float, 2>, 4> uv; ///< As in Quad
};

} // namespace

struct RendererMetal::State {
    State(Core::System& system, Pica::PicaCore& pica, VideoCore::RendererBase& renderer)
        : scheduler{device}, render_manager{scheduler},
          rasterizer{system.Memory(), pica, system.CustomTexManager(), renderer,
                     device,          scheduler, render_manager} {}

    Device device;
    Scheduler scheduler;
    RenderManager render_manager;
    RasterizerMetal rasterizer;
    CAMetalLayer* layer;
    id<MTLRenderPipelineState> pipeline;
    id<MTLSamplerState> linear;
    id<MTLSamplerState> nearest;
    /// Pictures made on the CPU (a color fill), one pair per frame the GPU may still be reading
    std::array<std::array<id<MTLTexture>, 2>, FramesInFlight> screens;
    std::array<u64, FramesInFlight> frame_ticks{}; ///< The GPU work of each frame in flight
    std::size_t frame = 0;
    std::vector<u8> pixels; ///< One screen, RGBA, rows from the top
};

RendererMetal::RendererMetal(Core::System& system_, Pica::PicaCore& pica_,
                             Frontend::EmuWindow& window)
    : VideoCore::RendererBase{system_, window, nullptr}, memory{system_.Memory()}, pica{pica_},
      state{std::make_unique<State>(system_, pica_, *this)} {
    @autoreleasepool {
        State& s = *state;
        id<MTLDevice> device = s.device.Get();
        s.layer = (__bridge CAMetalLayer*)window.GetWindowInfo().render_surface;
        s.layer.device = device;
        s.layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
        s.layer.framebufferOnly = YES;

        NSError* error = nil;
        id<MTLLibrary> library = [device newLibraryWithSource:@(ShaderSource)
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
        s.pipeline = [device newRenderPipelineStateWithDescriptor:pipeline error:&error];
        if (!s.pipeline) {
            LOG_CRITICAL(Render, "Metal: the screen pipeline failed: {}",
                         error.localizedDescription.UTF8String);
        }

        MTLSamplerDescriptor* sampler = [MTLSamplerDescriptor new];
        sampler.sAddressMode = MTLSamplerAddressModeClampToEdge;
        sampler.tAddressMode = MTLSamplerAddressModeClampToEdge;
        sampler.minFilter = MTLSamplerMinMagFilterLinear;
        sampler.magFilter = MTLSamplerMinMagFilterLinear;
        s.linear = [device newSamplerStateWithDescriptor:sampler];
        sampler.minFilter = MTLSamplerMinMagFilterNearest;
        sampler.magFilter = MTLSamplerMinMagFilterNearest;
        s.nearest = [device newSamplerStateWithDescriptor:sampler];

        for (auto& pair : s.screens) {
            for (std::size_t i = 0; i < pair.size(); ++i) {
                MTLTextureDescriptor* texture = [MTLTextureDescriptor
                    texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
                                                 width:ScreenWidths[i]
                                                height:ScreenHeight
                                             mipmapped:NO];
                texture.usage = MTLTextureUsageShaderRead;
                texture.storageMode = MTLStorageModeShared;
                pair[i] = [device newTextureWithDescriptor:texture];
            }
        }
        s.pixels.resize(ScreenWidths[0] * ScreenHeight * 4);
        LOG_INFO(Render, "Metal renderer on {}", device.name.UTF8String);
    }
    if (std::getenv("HONEYBEE_MSL_SELFTEST")) {
        state->rasterizer.GetPipelineCache().SelfTest(
            static_cast<u32>(std::max(1, std::atoi(std::getenv("HONEYBEE_MSL_SELFTEST")))));
    }
}

RendererMetal::~RendererMetal() {
    // Lets the GPU finish what reads the textures.
    state->render_manager.EndRendering();
    state->scheduler.Finish();
}

VideoCore::RasterizerInterface* RendererMetal::Rasterizer() {
    return &state->rasterizer;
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
                   u32 width, u32 height, const std::array<Screen, 2>& screens,
                   id<MTLSamplerState> sampler) {
    // The layout is in the layout's pixels; the target may differ while the app resizes it.
    const float scale_x = static_cast<float>(width) / static_cast<float>(std::max(layout.width, 1U));
    const float scale_y =
        static_cast<float>(height) / static_cast<float>(std::max(layout.height, 1U));
    const auto draw = [&](const Common::Rectangle<u32>& place, std::size_t index) {
        const Screen& screen = screens[index];
        if (!screen.texture) {
            return;
        }
        const float left = static_cast<float>(place.left) * scale_x;
        const float top = static_cast<float>(place.top) * scale_y;
        const float right = static_cast<float>(place.right) * scale_x;
        const float bottom = static_cast<float>(place.bottom) * scale_y;
        Quad quad{{left / static_cast<float>(width) * 2 - 1, 1 - top / static_cast<float>(height) * 2,
                   right / static_cast<float>(width) * 2 - 1,
                   1 - bottom / static_cast<float>(height) * 2},
                  {}};
        for (std::size_t corner = 0; corner < 4; ++corner) {
            quad.uv[corner][0] = screen.uv[corner][0];
            quad.uv[corner][1] = screen.uv[corner][1];
        }
        [encoder setVertexBytes:&quad length:sizeof(quad) atIndex:0];
        [encoder setFragmentTexture:screen.texture atIndex:0];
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

/// Where the corners of a screen are in its framebuffer's texture (see Vulkan's DrawSingleScreen).
std::array<std::array<float, 2>, 4> ScreenCorners(const Common::Rectangle<f32>& t, bool rotated) {
    if (rotated) {
        return {{{t.bottom, t.left}, {t.bottom, t.right}, {t.top, t.left}, {t.top, t.right}}};
    }
    return {{{t.bottom, t.right}, {t.top, t.right}, {t.bottom, t.left}, {t.top, t.left}}};
}

} // namespace

void RendererMetal::SwapBuffers() {
    system.perf_stats->StartSwap();
    State& s = *state;
    @autoreleasepool {
        // At most FramesInFlight frames ahead of the GPU.
        s.frame = (s.frame + 1) % FramesInFlight;
        s.scheduler.Wait(s.frame_ticks[s.frame]);

        const Layout::FramebufferLayout& window_layout = render_window.GetFramebufferLayout();
        std::array<Screen, 2> screens{};
        for (std::size_t i = 0; i < screens.size(); ++i) {
            const auto& config = pica.regs.framebuffer_config[i];
            const auto& fill = i == 0 ? pica.regs_lcd.color_fill_top : pica.regs_lcd.color_fill_bottom;
            const PAddr address = config.active_fb == 0 ? config.address_left1 : config.address_left2;
            const u32 bpp =
                Pica::BytesPerPixel(static_cast<Pica::PixelFormat>(config.color_format.Value()));
            ScreenTexture cached{};
            if (!fill.is_enabled && bpp != 0 &&
                s.rasterizer.AccelerateDisplay(config, address, config.stride / bpp, cached)) {
                screens[i] = {cached.texture,
                              ScreenCorners(cached.texcoords, window_layout.is_rotated)};
                continue;
            }
            // A color fill, or a picture the GPU hasn't seen: made on the CPU.
            if (LoadScreen(pica, memory, i, s.pixels)) {
                id<MTLTexture> texture = s.screens[s.frame][i];
                [texture replaceRegion:MTLRegionMake2D(0, 0, ScreenWidths[i], ScreenHeight)
                           mipmapLevel:0
                             withBytes:s.pixels.data()
                           bytesPerRow:ScreenWidths[i] * 4];
                screens[i] = {texture, {{{0, 0}, {1, 0}, {0, 1}, {1, 1}}}};
            }
        }
        id<MTLSamplerState> sampler = Settings::values.filter_mode.GetValue() ? s.linear : s.nearest;
        s.render_manager.EndRendering();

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
            screenshot = [s.device.Get() newTextureWithDescriptor:texture];
            id<MTLRenderCommandEncoder> encoder = s.scheduler.BeginRender(ClearingPass(screenshot));
            [encoder setRenderPipelineState:s.pipeline];
            EncodeScreens(encoder, layout, layout.width, layout.height, screens, sampler);
            s.scheduler.EndEncoding();
        }

        id<CAMetalDrawable> drawable = [s.layer nextDrawable];
        if (drawable) {
            id<MTLTexture> target = drawable.texture;
            id<MTLRenderCommandEncoder> encoder = s.scheduler.BeginRender(ClearingPass(target));
            [encoder setRenderPipelineState:s.pipeline];
            EncodeScreens(encoder, window_layout, static_cast<u32>(target.width),
                          static_cast<u32>(target.height), screens, sampler);
            s.scheduler.EndEncoding();
            [s.scheduler.CommandBuffer() presentDrawable:drawable];
        }
        s.frame_ticks[s.frame] = s.scheduler.CurrentTick();
        if (screenshot) {
            s.scheduler.Finish();
            [screenshot getBytes:settings.screenshot_bits
                     bytesPerRow:screenshot.width * 4
                      fromRegion:MTLRegionMake2D(0, 0, screenshot.width, screenshot.height)
                     mipmapLevel:0];
            settings.screenshot_complete_callback(false);
        } else {
            s.scheduler.Flush();
        }
    }
    s.rasterizer.TickFrame();
    system.perf_stats->EndSwap();
    EndFrame();
}

} // namespace Metal
