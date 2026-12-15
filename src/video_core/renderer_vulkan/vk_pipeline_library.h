// Copyright 2026 Honeybee Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <memory>
#include <tsl/robin_map.h>
#include "common/hash.h"
#include "common/thread_worker.h"
#include "video_core/renderer_vulkan/vk_graphics_pipeline.h"

namespace Vulkan {

class Instance;
class RenderManager;

/**
 * Builds fragment-ubershader pipelines out of VK_EXT_graphics_pipeline_library parts, so that a
 * draw whose specialized pipeline is still compiling can be drawn on the GPU right away:
 *  - vertex input interface: per vertex layout + topology (no shaders, created instantly)
 *  - pre-rasterization shaders: per vertex/geometry shader + render pass (compiled on a worker)
 *  - fragment shader: the ubershader, per render pass (prewarmed at startup)
 *  - fragment output interface: per render pass + logic op; blending is dynamic (EDS3)
 * The parts are combined with a fast link (no link-time optimization), which is cheap enough to
 * do on the emulation thread.
 */
class PipelineLibraries {
public:
    explicit PipelineLibraries(const Instance& instance, RenderManager& renderpass_cache,
                               vk::PipelineLayout layout, vk::PipelineCache pipeline_cache,
                               Common::ThreadWorker& worker, Shader& uber_fragment_shader);
    ~PipelineLibraries();

    /// Queues the ubershader fragment library for an attachment combination on prewarm_worker.
    void PrewarmFragment(const AttachmentInfo& attachments, Common::ThreadWorker& prewarm_worker);

    /**
     * Queues the pre-rasterization library of `vertex_shader` (no geometry shader) for the
     * attachments of info on prewarm_worker; WaitPrewarm waits for it too.
     */
    void PrewarmPreRasterization(const PipelineInfo& info, Shader* vertex_shader,
                                 Common::ThreadWorker& prewarm_worker);

    /// Waits until every library queued by PrewarmFragment / PrewarmPreRasterization is built.
    void WaitPrewarm();

    /**
     * The vertex interpreter declares all 16 input locations; pipelines with it get a vertex
     * input interface that supplies every location (unused ones alias a real attribute).
     */
    void SetInterpreterShader(Shader* shader) {
        interpreter_shader = shader;
    }

    /**
     * Returns a fast-linked ubershader pipeline with the fixed state of info and the given
     * vertex/geometry shaders, or nullptr if one of its libraries is still being built (it is
     * queued so a later draw can use it).
     */
    GraphicsPipeline* Get(const PipelineInfo& info, Shader* vertex_shader, Shader* geometry_shader);

private:
    struct Library : Common::AsyncHandle {
        vk::UniquePipeline pipeline;
    };
    using LibraryMap = tsl::robin_map<u64, std::unique_ptr<Library>, Common::IdentityHash<u64>>;

    Library* GetVertexInput(const PipelineInfo& info, bool all_locations);
    /// A new library is built on build_worker (default: this object's worker).
    Library* GetPreRasterization(const PipelineInfo& info, Shader* vertex_shader,
                                 Shader* geometry_shader,
                                 Common::ThreadWorker* build_worker = nullptr);
    /// A new library is built on build_worker (default: this object's worker).
    Library* GetFragment(const AttachmentInfo& attachments,
                         Common::ThreadWorker* build_worker = nullptr);
    Library* GetFragmentOutput(const PipelineInfo& info);

    vk::UniquePipeline BuildVertexInput(const PipelineInfo& info, bool all_locations) const;
    vk::UniquePipeline BuildVertexInputLibrary(
        const PipelineInfo& info, const vk::PipelineVertexInputStateCreateInfo& vertex_input) const;
    vk::UniquePipeline BuildPreRasterization(const PipelineInfo& info, Shader* vertex_shader,
                                             Shader* geometry_shader) const;
    vk::UniquePipeline BuildFragment(const AttachmentInfo& attachments) const;
    vk::UniquePipeline BuildFragmentOutput(const PipelineInfo& info) const;
    vk::UniquePipeline Link(const std::array<vk::Pipeline, 4>& libraries) const;

    vk::UniquePipeline CreateLibrary(vk::GraphicsPipelineCreateInfo create_info,
                                     vk::GraphicsPipelineLibraryFlagsEXT flags) const;

    const Instance& instance;
    RenderManager& renderpass_cache;
    vk::PipelineLayout pipeline_layout;
    vk::PipelineCache pipeline_cache;
    Common::ThreadWorker& worker;
    Shader& uber_fragment_shader;
    Shader* interpreter_shader = nullptr;

    LibraryMap vertex_input;
    LibraryMap pre_rasterization;
    LibraryMap fragment;
    LibraryMap fragment_output;
    tsl::robin_map<u64, std::unique_ptr<GraphicsPipeline>, Common::IdentityHash<u64>> linked;
    std::vector<Library*> pending_prewarm;
};

} // namespace Vulkan
