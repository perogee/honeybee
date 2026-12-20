// Copyright 2024-2026 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <cstdio>  // TEMP
#include <cstdlib> // TEMP
#include <fmt/format.h> // TEMP
#include "common/assert.h"
#include "video_core/perf_counters.h"
#include "video_core/rasterizer_cache/pixel_format.h"
#include "video_core/renderer_vulkan/vk_instance.h"
#include "video_core/renderer_vulkan/vk_render_manager.h"
#include "video_core/renderer_vulkan/vk_scheduler.h"
#include "video_core/renderer_vulkan/vk_texture_runtime.h"

namespace Vulkan {

constexpr u32 MinDrawsToFlush = 20;

using VideoCore::PixelFormat;
using VideoCore::SurfaceType;

// TEMP pass log ------------------------------------------------------------------------------
namespace {
RenderManager* g_log_manager = nullptr;
std::array<u64, 4> LogFrames() {
    static const std::array<u64, 4> frames = [] {
        const char* range = std::getenv("HONEYBEE_PASS_FRAMES");
        unsigned long long a = 0, b = 0, c = 1, d = 0;
        if (!std::getenv("HONEYBEE_PASS_LOG") || !range ||
            std::sscanf(range, "%llu-%llu,%llu-%llu", &a, &b, &c, &d) < 2) {
            return std::array<u64, 4>{1, 0, 1, 0};
        }
        return std::array<u64, 4>{a, b, c, d};
    }();
    return frames;
}
u64 LogFrame() {
    return VideoCore::g_perf_counters.frames_presented.load(std::memory_order_relaxed) + 1;
}
} // namespace

bool PassLogOn() {
    const auto [a, b, c, d] = LogFrames();
    const u64 frame = LogFrame();
    return (frame >= a && frame <= b) || (frame >= c && frame <= d);
}

void PassLogNote(const std::string& text) {
    if (g_log_manager && PassLogOn()) {
        g_log_manager->log_lines_note(text);
    }
}

RenderManager::RenderManager(const Instance& instance, Scheduler& scheduler)
    : instance{instance}, scheduler{scheduler} {
    g_log_manager = this; // TEMP
}

RenderManager::~RenderManager() = default;

void RenderManager::BeginRendering(const Framebuffer* framebuffer,
                                   Common::Rectangle<u32> draw_rect) {
    log_extent = framebuffer->Extent(); // TEMP
    if (instance.UsesWholeRenderAreas()) {
        draw_rect = {0, framebuffer->Extent().height, framebuffer->Extent().width, 0};
    }
    const vk::Rect2D render_area = {
        .offset{
            .x = static_cast<s32>(draw_rect.left),
            .y = static_cast<s32>(draw_rect.bottom),
        },
        .extent{
            .width = draw_rect.GetWidth(),
            .height = draw_rect.GetHeight(),
        },
    };
    const RenderPass new_pass = {
        .framebuffer = framebuffer->Handle(),
        .render_pass = framebuffer->RenderPass(),
        .render_area = render_area,
        .clear = {},
        .do_clear = false,
    };
    images = framebuffer->Images();
    aspects = framebuffer->Aspects();
    shadow_rendering = framebuffer->shadow_rendering;
    BeginRendering(new_pass);
}

void RenderManager::BeginRendering(const RenderPass& new_pass) {
    if (pass == new_pass) [[likely]] {
        num_draws++;
        log_draws++; // TEMP
        return;
    }

    auto& counters = VideoCore::g_perf_counters;
    VideoCore::Bump(counters.render_passes);
    VideoCore::Bump(counters.pass_pixels, static_cast<u64>(new_pass.render_area.extent.width) *
                                              new_pass.render_area.extent.height);
    if (pass.render_pass && pass.framebuffer == new_pass.framebuffer) {
        VideoCore::Bump(counters.pass_area_restarts);
    } else if (!pass.render_pass && last_framebuffer == new_pass.framebuffer) {
        VideoCore::Bump(counters.pass_resumes);
    }

    EndRendering();
    // TEMP
    LogNoteEnd(); // A timed note ends where the next pass begins.
    int query = -1;
    if (PassLogOn()) {
        if (!log_pool) {
            log_pool = instance.GetDevice().createQueryPoolUnique(
                {.queryType = vk::QueryType::eTimestamp, .queryCount = 2048}); // Metal caps counter buffers
        }
        if (log_queries + 2 <= 2048) {
            query = static_cast<int>(log_queries);
            log_queries += 2;
        }
        log_lines.push_back(
            {fmt::format("P frame {} fb {:x} {}x{} area {},{} {}x{} clear {} images {}{} shadow {}",
                         LogFrame(), u64(static_cast<VkFramebuffer>(new_pass.framebuffer)) & 0xffffff,
                         log_extent.width, log_extent.height, new_pass.render_area.offset.x,
                         new_pass.render_area.offset.y, new_pass.render_area.extent.width,
                         new_pass.render_area.extent.height, new_pass.do_clear,
                         images[0] ? "C" : "-", images[1] ? "D" : "-", shadow_rendering),
             query});
        log_draws = 1;
        if (query >= 0) {
            // Each logged pass gets a command buffer of its own: Apple GPUs only take timestamps
            // where a command buffer starts and ends, so ones around a pass inside it read 0.
            scheduler.Flush();
            scheduler.Record([pool = *log_pool, query](vk::CommandBuffer cmdbuf) {
                cmdbuf.resetQueryPool(pool, query, 2);
                cmdbuf.writeTimestamp(vk::PipelineStageFlagBits::eTopOfPipe, pool, query);
            });
        }
    }
    log_extent = vk::Extent2D{};
    scheduler.Record([info = new_pass](vk::CommandBuffer cmdbuf) {
        const vk::RenderPassBeginInfo renderpass_begin_info = {
            .renderPass = info.render_pass,
            .framebuffer = info.framebuffer,
            .renderArea = info.render_area,
            .clearValueCount = info.do_clear ? 1u : 0u,
            .pClearValues = &info.clear,
        };
        cmdbuf.beginRenderPass(renderpass_begin_info, vk::SubpassContents::eInline);
    });

    pass = new_pass;
}

void RenderManager::EndRendering() {
    if (!pass.render_pass) {
        return;
    }

    // TEMP
    int log_query = -1;
    if (!log_lines.empty() && log_lines.back().second >= 0 &&
        log_lines.back().first.starts_with("P ")) {
        log_query = log_lines.back().second;
        log_lines.back().first += fmt::format(" draws {}", log_draws);
        log_lines.back().first[0] = 'p'; // ended
    }
    const vk::QueryPool log_pool_handle = log_pool ? *log_pool : vk::QueryPool{};
    scheduler.Record([images = images, aspects = aspects, shadow_rendering = shadow_rendering,
                      log_query, log_pool_handle](vk::CommandBuffer cmdbuf) {
        u32 num_barriers = 0;
        vk::PipelineStageFlags pipeline_flags{};
        vk::AccessFlags src_access_flags{};
        std::array<vk::ImageMemoryBarrier, 2> barriers;
        for (u32 i = 0; i < images.size(); i++) {
            if (!images[i]) {
                continue;
            }
            const bool is_color = static_cast<bool>(aspects[i] & vk::ImageAspectFlagBits::eColor);
            if (is_color) {
                pipeline_flags |= shadow_rendering
                                      ? vk::PipelineStageFlagBits::eFragmentShader
                                      : vk::PipelineStageFlagBits::eColorAttachmentOutput;
                src_access_flags = shadow_rendering ? vk::AccessFlagBits::eShaderWrite
                                                    : vk::AccessFlagBits::eColorAttachmentWrite;
            } else {
                pipeline_flags |= vk::PipelineStageFlagBits::eEarlyFragmentTests |
                                  vk::PipelineStageFlagBits::eLateFragmentTests;
                src_access_flags = vk::AccessFlagBits::eDepthStencilAttachmentWrite;
            }
            barriers[num_barriers++] = vk::ImageMemoryBarrier{
                .srcAccessMask = src_access_flags,
                .dstAccessMask =
                    vk::AccessFlagBits::eShaderRead | vk::AccessFlagBits::eTransferRead,
                .oldLayout = vk::ImageLayout::eGeneral,
                .newLayout = vk::ImageLayout::eGeneral,
                .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
                .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
                .image = images[i],
                .subresourceRange{
                    .aspectMask = aspects[i],
                    .baseMipLevel = 0,
                    .levelCount = 1,
                    .baseArrayLayer = 0,
                    .layerCount = VK_REMAINING_ARRAY_LAYERS,
                },
            };
        }
        cmdbuf.endRenderPass();
        if (log_query >= 0) { // TEMP
            cmdbuf.writeTimestamp(vk::PipelineStageFlagBits::eBottomOfPipe, log_pool_handle,
                                  log_query + 1);
        }
        if (num_barriers == 0) {
            return;
        }
        cmdbuf.pipelineBarrier(pipeline_flags,
                               vk::PipelineStageFlagBits::eFragmentShader |
                                   vk::PipelineStageFlagBits::eTransfer,
                               vk::DependencyFlagBits::eByRegion, 0, nullptr, 0, nullptr,
                               num_barriers, barriers.data());
    });

    // Reset state.
    last_framebuffer = pass.framebuffer;
    pass.render_pass = VK_NULL_HANDLE;
    images = {};
    aspects = {};
    shadow_rendering = false;

    if (log_query >= 0) { // TEMP: ends the logged pass's own command buffer
        scheduler.Flush();
        num_draws = 0;
        return;
    }

    // The Mali guide recommends flushing at the end of each major renderpass
    // Testing has shown this has a significant effect on rendering performance
    if (num_draws > MinDrawsToFlush && instance.ShouldFlush()) {
        scheduler.Flush();
        num_draws = 0;
    }
}

// TEMP
void RenderManager::log_lines_note(const std::string& text) {
    EndRendering();
    LogNoteEnd();
    if (!log_pool || log_queries + 2 > 2048) {
        log_lines.push_back({text, -1});
        return;
    }
    const int query = static_cast<int>(log_queries);
    log_queries += 2;
    log_lines.push_back({text, query});
    scheduler.Flush();
    scheduler.Record([pool = *log_pool, query](vk::CommandBuffer cmdbuf) {
        cmdbuf.resetQueryPool(pool, query, 2);
        cmdbuf.writeTimestamp(vk::PipelineStageFlagBits::eTopOfPipe, pool, query);
    });
    log_note_query = query;
}

void RenderManager::LogNoteEnd() {
    if (log_note_query < 0) {
        return;
    }
    scheduler.Record([pool = *log_pool, query = log_note_query](vk::CommandBuffer cmdbuf) {
        cmdbuf.writeTimestamp(vk::PipelineStageFlagBits::eBottomOfPipe, pool, query + 1);
    });
    log_note_query = -1;
    scheduler.Flush();
}

void RenderManager::PassLogFrameEnd() {
    static std::FILE* file = [] {
        const char* path = std::getenv("HONEYBEE_PASS_LOG");
        return path && *path ? std::fopen(path, "w") : nullptr;
    }();
    if (!file || log_lines.empty() || PassLogOn()) {
        return;
    }
    EndRendering();
    LogNoteEnd();
    scheduler.Finish();
    const double period_us =
        instance.GetPhysicalDevice().getProperties().limits.timestampPeriod / 1000.0;
    for (const auto& [text, query] : log_lines) {
        if (query >= 0) {
            std::array<u64, 2> times{};
            const vk::Result result = instance.GetDevice().getQueryPoolResults(
                *log_pool, query, 2, sizeof(times), times.data(), sizeof(u64),
                // MoltenVK fills timestamps in after the GPU work is done: wait for them.
                vk::QueryResultFlagBits::e64 | vk::QueryResultFlagBits::eWait);
            std::fprintf(file, "%s gpu_us %.1f\n", text.c_str(),
                         result == vk::Result::eSuccess ? (times[1] - times[0]) * period_us : -1.0);
        } else {
            std::fprintf(file, "%s\n", text.c_str());
        }
    }
    std::fflush(file);
    log_lines.clear();
    log_queries = 0;
}

void RenderManager::AttachmentFetchBarrier(vk::CommandBuffer cmdbuf) {
    const vk::MemoryBarrier barrier = {
        .srcAccessMask = vk::AccessFlagBits::eColorAttachmentWrite,
        .dstAccessMask = vk::AccessFlagBits::eInputAttachmentRead,
    };
    cmdbuf.pipelineBarrier(vk::PipelineStageFlagBits::eColorAttachmentOutput,
                           vk::PipelineStageFlagBits::eFragmentShader,
                           vk::DependencyFlagBits::eByRegion, barrier, {}, {});
}

vk::RenderPass RenderManager::GetRenderpass(VideoCore::PixelFormat color,
                                            VideoCore::PixelFormat depth, bool is_clear) {
    std::scoped_lock lock{cache_mutex};

    const u32 color_index =
        color == VideoCore::PixelFormat::Invalid ? NumColorFormats : static_cast<u32>(color);
    const u32 depth_index =
        depth == VideoCore::PixelFormat::Invalid
            ? NumDepthFormats
            : (static_cast<u32>(depth - VideoCore::PixelFormat::NumColorFormat));

    ASSERT_MSG(color_index <= NumColorFormats && depth_index <= NumDepthFormats,
               "Invalid color index {} and/or depth_index {}", color_index, depth_index);

    vk::UniqueRenderPass& renderpass = cached_renderpasses[color_index][depth_index][is_clear];
    if (!renderpass) {
        const vk::Format color_format = instance.GetTraits(color).native;
        const vk::Format depth_format = instance.GetTraits(depth).native;
        const vk::AttachmentLoadOp load_op =
            is_clear ? vk::AttachmentLoadOp::eClear : vk::AttachmentLoadOp::eLoad;
        renderpass = CreateRenderPass(color_format, depth_format, load_op);
    }

    return *renderpass;
}

vk::UniqueRenderPass RenderManager::CreateRenderPass(vk::Format color, vk::Format depth,
                                                     vk::AttachmentLoadOp load_op) const {
    u32 attachment_count = 0;
    std::array<vk::AttachmentDescription, 2> attachments;

    bool use_color = false;
    vk::AttachmentReference color_attachment_ref{};
    bool use_depth = false;
    vk::AttachmentReference depth_attachment_ref{};

    if (color != vk::Format::eUndefined) {
        attachments[attachment_count] = vk::AttachmentDescription{
            .format = color,
            .loadOp = load_op,
            .storeOp = vk::AttachmentStoreOp::eStore,
            .stencilLoadOp = vk::AttachmentLoadOp::eDontCare,
            .stencilStoreOp = vk::AttachmentStoreOp::eDontCare,
            .initialLayout = vk::ImageLayout::eGeneral,
            .finalLayout = vk::ImageLayout::eGeneral,
        };

        color_attachment_ref = vk::AttachmentReference{
            .attachment = attachment_count++,
            .layout = vk::ImageLayout::eGeneral,
        };

        use_color = true;
    }

    if (depth != vk::Format::eUndefined) {
        attachments[attachment_count] = vk::AttachmentDescription{
            .format = depth,
            .loadOp = load_op,
            .storeOp = vk::AttachmentStoreOp::eStore,
            .stencilLoadOp = load_op,
            .stencilStoreOp = vk::AttachmentStoreOp::eStore,
            .initialLayout = vk::ImageLayout::eGeneral,
            .finalLayout = vk::ImageLayout::eGeneral,
        };

        depth_attachment_ref = vk::AttachmentReference{
            .attachment = attachment_count++,
            .layout = vk::ImageLayout::eGeneral,
        };

        use_depth = true;
    }

    // The color attachment doubles as an input attachment when the ubershader does its own
    // blending. Every render pass has it then, so that all pipelines stay compatible.
    const bool fetch_color = use_color && instance.IsAttachmentFetchSupported();
    vk::SubpassDescriptionFlags subpass_flags{};
    if (fetch_color && instance.UsesRasterizationOrderAccess()) {
        subpass_flags |=
            vk::SubpassDescriptionFlagBits::eRasterizationOrderAttachmentColorAccessEXT;
    }

    const vk::SubpassDescription subpass = {
        .flags = subpass_flags,
        .pipelineBindPoint = vk::PipelineBindPoint::eGraphics,
        .inputAttachmentCount = fetch_color ? 1u : 0u,
        .pInputAttachments = fetch_color ? &color_attachment_ref : nullptr,
        .colorAttachmentCount = use_color ? 1u : 0u,
        .pColorAttachments = &color_attachment_ref,
        .pResolveAttachments = 0,
        .pDepthStencilAttachment = use_depth ? &depth_attachment_ref : nullptr,
    };

    // Lets AttachmentFetchBarrier make earlier color writes visible inside the render pass.
    const vk::SubpassDependency self_dependency = {
        .srcSubpass = 0,
        .dstSubpass = 0,
        .srcStageMask = vk::PipelineStageFlagBits::eColorAttachmentOutput,
        .dstStageMask = vk::PipelineStageFlagBits::eFragmentShader,
        .srcAccessMask = vk::AccessFlagBits::eColorAttachmentWrite,
        .dstAccessMask = vk::AccessFlagBits::eInputAttachmentRead,
        .dependencyFlags = vk::DependencyFlagBits::eByRegion,
    };

    const vk::RenderPassCreateInfo renderpass_info = {
        .attachmentCount = attachment_count,
        .pAttachments = attachments.data(),
        .subpassCount = 1,
        .pSubpasses = &subpass,
        .dependencyCount = fetch_color ? 1u : 0u,
        .pDependencies = fetch_color ? &self_dependency : nullptr,
    };

    return instance.GetDevice().createRenderPassUnique(renderpass_info);
}

} // namespace Vulkan
