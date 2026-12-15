// Copyright 2026 Honeybee Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <chrono>
#include "common/alignment.h"
#include "common/logging/log.h"
#include "video_core/perf_counters.h"
#include "video_core/renderer_vulkan/pica_to_vk.h"
#include "video_core/renderer_vulkan/vk_instance.h"
#include "video_core/renderer_vulkan/vk_pipeline_library.h"
#include "video_core/renderer_vulkan/vk_render_manager.h"
#include "video_core/shader/generator/shader_gen.h"

namespace Vulkan {

using Pica::Shader::Generator::ProgramType;

namespace {

constexpr vk::PipelineMultisampleStateCreateInfo MULTISAMPLING = {
    .rasterizationSamples = vk::SampleCountFlagBits::e1,
    .sampleShadingEnable = false,
};

constexpr vk::Viewport DUMMY_VIEWPORT = {
    .x = 0.0f, .y = 0.0f, .width = 1.0f, .height = 1.0f, .minDepth = 0.0f, .maxDepth = 1.0f};
constexpr vk::Rect2D DUMMY_SCISSOR = {.offset = {0, 0}, .extent = {1, 1}};

u64 AttachmentKey(const AttachmentInfo& attachments) {
    return Common::HashCombine(static_cast<u64>(attachments.color),
                               static_cast<u64>(attachments.depth));
}

Pica::FramebufferRegs::LogicOp EffectiveLogicOp(const PipelineInfo& info) {
    // The logic op only applies while blending is disabled.
    return info.state.blending.blend_enable ? Pica::FramebufferRegs::LogicOp::Copy
                                            : info.state.blending.logic_op;
}

} // Anonymous namespace

PipelineLibraries::PipelineLibraries(const Instance& instance_, RenderManager& renderpass_cache_,
                                     vk::PipelineLayout layout, vk::PipelineCache pipeline_cache_,
                                     Common::ThreadWorker& worker_, Shader& uber_fragment_shader_)
    : instance{instance_}, renderpass_cache{renderpass_cache_}, pipeline_layout{layout},
      pipeline_cache{pipeline_cache_}, worker{worker_},
      uber_fragment_shader{uber_fragment_shader_} {}

PipelineLibraries::~PipelineLibraries() = default;

void PipelineLibraries::PrewarmFragment(const AttachmentInfo& attachments,
                                        Common::ThreadWorker& prewarm_worker) {
    pending_prewarm.push_back(GetFragment(attachments, &prewarm_worker));
}

void PipelineLibraries::PrewarmPreRasterization(const PipelineInfo& info, Shader* vertex_shader,
                                                Common::ThreadWorker& prewarm_worker) {
    pending_prewarm.push_back(GetPreRasterization(info, vertex_shader, nullptr, &prewarm_worker));
}

void PipelineLibraries::WaitPrewarm() {
    for (Library* library : pending_prewarm) {
        library->WaitDone();
    }
    pending_prewarm.clear();
}

GraphicsPipeline* PipelineLibraries::Get(const PipelineInfo& info, Shader* vertex_shader,
                                         Shader* geometry_shader) {
    if (!vertex_shader || !vertex_shader->IsDone() ||
        (geometry_shader && !geometry_shader->IsDone())) {
        return nullptr;
    }

    Library* const vi = GetVertexInput(info, vertex_shader == interpreter_shader);
    Library* const pre = GetPreRasterization(info, vertex_shader, geometry_shader);
    Library* const frag = GetFragment(info.state.attachments);
    Library* const out = GetFragmentOutput(info);
    if (!pre->IsDone() || !frag->IsDone()) {
        return nullptr;
    }
    if (!vi->pipeline || !pre->pipeline || !frag->pipeline || !out->pipeline) {
        return nullptr; // A library failed to build; let the caller use another fallback.
    }

    const u64 key = Common::HashCombine(
        Common::ComputeStructHash64(info.state.vertex_layout),
        static_cast<u64>(info.state.rasterization.topology.Value()),
        info.state.shader_ids[ProgramType::VS], info.state.shader_ids[ProgramType::GS],
        AttachmentKey(info.state.attachments), static_cast<u64>(EffectiveLogicOp(info)));
    auto [it, is_new] = linked.try_emplace(key);
    if (is_new) {
        const auto start = std::chrono::steady_clock::now();
        vk::UniquePipeline handle =
            Link({*vi->pipeline, *pre->pipeline, *frag->pipeline, *out->pipeline});
        const auto us = std::chrono::duration_cast<std::chrono::microseconds>(
                            std::chrono::steady_clock::now() - start)
                            .count();
        VideoCore::Bump(VideoCore::g_perf_counters.gpl_links);
        VideoCore::Bump(VideoCore::g_perf_counters.gpl_link_us, static_cast<u64>(us));
        if (!handle) {
            linked.erase(it);
            return nullptr;
        }
        auto pipeline = std::make_unique<GraphicsPipeline>(
            instance, renderpass_cache, info, pipeline_cache, pipeline_layout,
            std::array<Shader*, 3>{vertex_shader, &uber_fragment_shader, geometry_shader}, nullptr);
        pipeline->SetDynamicBlend(true);
        pipeline->Adopt(std::move(handle));
        it.value() = std::move(pipeline);
    }
    return it.value().get();
}

PipelineLibraries::Library* PipelineLibraries::GetVertexInput(const PipelineInfo& info,
                                                              bool all_locations) {
    const u64 key = Common::HashCombine(Common::ComputeStructHash64(info.state.vertex_layout),
                                        static_cast<u64>(info.state.rasterization.topology.Value()),
                                        static_cast<u64>(all_locations));
    auto [it, is_new] = vertex_input.try_emplace(key);
    if (is_new) {
        // No shaders involved: creating it is instant, so do it right here.
        it.value() = std::make_unique<Library>();
        it.value()->pipeline = BuildVertexInput(info, all_locations);
        it.value()->MarkDone();
    }
    return it.value().get();
}

PipelineLibraries::Library* PipelineLibraries::GetPreRasterization(
    const PipelineInfo& info, Shader* vertex_shader, Shader* geometry_shader,
    Common::ThreadWorker* build_worker) {
    const u64 key = Common::HashCombine(info.state.shader_ids[ProgramType::VS],
                                        info.state.shader_ids[ProgramType::GS],
                                        AttachmentKey(info.state.attachments));
    auto [it, is_new] = pre_rasterization.try_emplace(key);
    if (is_new) {
        it.value() = std::make_unique<Library>();
        Library* const library = it.value().get();
        (build_worker ? *build_worker : worker)
            .QueueWork([this, library, info, vertex_shader, geometry_shader] {
                library->pipeline = BuildPreRasterization(info, vertex_shader, geometry_shader);
                library->MarkDone();
            });
    }
    return it.value().get();
}

PipelineLibraries::Library* PipelineLibraries::GetFragment(const AttachmentInfo& attachments,
                                                           Common::ThreadWorker* build_worker) {
    auto [it, is_new] = fragment.try_emplace(AttachmentKey(attachments));
    if (is_new) {
        it.value() = std::make_unique<Library>();
        Library* const library = it.value().get();
        (build_worker ? *build_worker : worker).QueueWork([this, library, attachments] {
            library->pipeline = BuildFragment(attachments);
            library->MarkDone();
        });
    }
    return it.value().get();
}

PipelineLibraries::Library* PipelineLibraries::GetFragmentOutput(const PipelineInfo& info) {
    const u64 key = Common::HashCombine(AttachmentKey(info.state.attachments),
                                        static_cast<u64>(EffectiveLogicOp(info)));
    auto [it, is_new] = fragment_output.try_emplace(key);
    if (is_new) {
        // No shaders involved: creating it is instant, so do it right here.
        it.value() = std::make_unique<Library>();
        it.value()->pipeline = BuildFragmentOutput(info);
        it.value()->MarkDone();
    }
    return it.value().get();
}

vk::UniquePipeline PipelineLibraries::CreateLibrary(
    vk::GraphicsPipelineCreateInfo create_info, vk::GraphicsPipelineLibraryFlagsEXT flags) const {
    const vk::GraphicsPipelineLibraryCreateInfoEXT library_info = {.flags = flags};
    create_info.pNext = &library_info;
    create_info.flags |= vk::PipelineCreateFlagBits::eLibraryKHR;

    const auto start = std::chrono::steady_clock::now();
    auto result = instance.GetDevice().createGraphicsPipelineUnique(pipeline_cache, create_info);
    const auto us = std::chrono::duration_cast<std::chrono::microseconds>(
                        std::chrono::steady_clock::now() - start)
                        .count();
    VideoCore::Bump(VideoCore::g_perf_counters.pipelines_compiled);
    VideoCore::Bump(VideoCore::g_perf_counters.pipeline_compile_us, static_cast<u64>(us));
    if (result.result != vk::Result::eSuccess) {
        LOG_ERROR(Render_Vulkan, "Failed to create pipeline library: {}",
                  vk::to_string(result.result));
        return {};
    }
    return std::move(result.value);
}

vk::UniquePipeline PipelineLibraries::BuildVertexInput(const PipelineInfo& info,
                                                       bool all_locations) const {
    // Same vertex input setup as GraphicsPipeline::Build.
    const u32 stride_alignment = instance.GetMinVertexStrideAlignment();
    const auto& layout = info.state.vertex_layout;
    std::array<vk::VertexInputBindingDescription, MAX_VERTEX_BINDINGS> bindings;
    for (u32 i = 0; i < layout.binding_count; ++i) {
        const auto& binding = layout.bindings[i];
        bindings[i] = vk::VertexInputBindingDescription{
            .binding = binding.binding,
            .stride = Common::AlignUp(binding.byte_count.Value(), stride_alignment),
            .inputRate = binding.fixed.Value() ? vk::VertexInputRate::eInstance
                                               : vk::VertexInputRate::eVertex,
        };
    }
    std::array<vk::VertexInputAttributeDescription, MAX_VERTEX_ATTRIBUTES> attributes;
    for (u32 i = 0; i < layout.attribute_count; ++i) {
        const auto& attr = layout.attributes[i];
        const FormatTraits& traits = instance.GetTraits(attr.type, attr.size);
        attributes[i] = vk::VertexInputAttributeDescription{
            .location = attr.location,
            .binding = attr.binding,
            .format = traits.native,
            .offset = attr.offset,
        };
        if (traits.needs_emulation) {
            attributes[i].format = instance.GetTraits(attr.type, 4).native;
        }
    }
    u32 attribute_count = layout.attribute_count;
    if (all_locations && attribute_count != 0) {
        // Every location the shader declares needs an attribute. Locations the game doesn't
        // supply read a real attribute's data instead; the program doesn't use them.
        u32 supplied = 0;
        for (u32 i = 0; i < attribute_count; ++i) {
            supplied |= 1u << attributes[i].location;
        }
        const vk::VertexInputAttributeDescription alias = attributes[0];
        std::array<vk::VertexInputAttributeDescription, 16> all;
        std::copy_n(attributes.begin(), attribute_count, all.begin());
        for (u32 location = 0; location < 16; ++location) {
            if (!(supplied & (1u << location))) {
                all[attribute_count] = alias;
                all[attribute_count++].location = location;
            }
        }
        const vk::PipelineVertexInputStateCreateInfo all_info = {
            .vertexBindingDescriptionCount = layout.binding_count,
            .pVertexBindingDescriptions = bindings.data(),
            .vertexAttributeDescriptionCount = attribute_count,
            .pVertexAttributeDescriptions = all.data(),
        };
        return BuildVertexInputLibrary(info, all_info);
    }
    const vk::PipelineVertexInputStateCreateInfo vertex_input_info = {
        .vertexBindingDescriptionCount = layout.binding_count,
        .pVertexBindingDescriptions = bindings.data(),
        .vertexAttributeDescriptionCount = layout.attribute_count,
        .pVertexAttributeDescriptions = attributes.data(),
    };
    return BuildVertexInputLibrary(info, vertex_input_info);
}

vk::UniquePipeline PipelineLibraries::BuildVertexInputLibrary(
    const PipelineInfo& info,
    const vk::PipelineVertexInputStateCreateInfo& vertex_input_info) const {
    const vk::PipelineInputAssemblyStateCreateInfo input_assembly = {
        .topology = PicaToVK::PrimitiveTopology(info.state.rasterization.topology),
        .primitiveRestartEnable = false,
    };
    constexpr std::array dynamic_states = {vk::DynamicState::ePrimitiveTopologyEXT};
    const vk::PipelineDynamicStateCreateInfo dynamic_info = {
        .dynamicStateCount = static_cast<u32>(dynamic_states.size()),
        .pDynamicStates = dynamic_states.data(),
    };
    return CreateLibrary(
        {
            .pVertexInputState = &vertex_input_info,
            .pInputAssemblyState = &input_assembly,
            .pDynamicState = &dynamic_info,
        },
        vk::GraphicsPipelineLibraryFlagBitsEXT::eVertexInputInterface);
}

vk::UniquePipeline PipelineLibraries::BuildPreRasterization(const PipelineInfo& info,
                                                            Shader* vertex_shader,
                                                            Shader* geometry_shader) const {
    vertex_shader->WaitDone(); // Prewarmed libraries can be queued before their module exists.
    if (!vertex_shader->Handle()) {
        return {}; // Its module failed to compile.
    }
    std::array<vk::PipelineShaderStageCreateInfo, 2> stages;
    u32 stage_count = 0;
    stages[stage_count++] = {
        .stage = vk::ShaderStageFlagBits::eVertex,
        .module = vertex_shader->Handle(),
        .pName = "main",
    };
    if (geometry_shader) {
        geometry_shader->WaitDone();
        stages[stage_count++] = {
            .stage = vk::ShaderStageFlagBits::eGeometry,
            .module = geometry_shader->Handle(),
            .pName = "main",
        };
    }
    const vk::PipelineViewportStateCreateInfo viewport_info = {
        .viewportCount = 1,
        .pViewports = &DUMMY_VIEWPORT,
        .scissorCount = 1,
        .pScissors = &DUMMY_SCISSOR,
    };
    const vk::PipelineRasterizationStateCreateInfo raster_state = {
        .depthClampEnable = instance.IsDepthClampSupported(), // The shaders clip.
        .rasterizerDiscardEnable = false,
        .cullMode = PicaToVK::CullMode(info.state.rasterization.cull_mode,
                                       info.state.rasterization.flip_viewport),
        .frontFace = PicaToVK::FrontFace(info.state.rasterization.cull_mode),
        .depthBiasEnable = false,
        .lineWidth = 1.0f,
    };
    constexpr std::array dynamic_states = {
        vk::DynamicState::eViewport,
        vk::DynamicState::eScissor,
        vk::DynamicState::eCullModeEXT,
        vk::DynamicState::eFrontFaceEXT,
    };
    const vk::PipelineDynamicStateCreateInfo dynamic_info = {
        .dynamicStateCount = static_cast<u32>(dynamic_states.size()),
        .pDynamicStates = dynamic_states.data(),
    };
    return CreateLibrary(
        {
            .stageCount = stage_count,
            .pStages = stages.data(),
            .pViewportState = &viewport_info,
            .pRasterizationState = &raster_state,
            .pDynamicState = &dynamic_info,
            .layout = pipeline_layout,
            .renderPass = renderpass_cache.GetRenderpass(info.state.attachments.color,
                                                         info.state.attachments.depth, false),
        },
        vk::GraphicsPipelineLibraryFlagBitsEXT::ePreRasterizationShaders);
}

vk::UniquePipeline PipelineLibraries::BuildFragment(const AttachmentInfo& attachments) const {
    uber_fragment_shader.WaitDone();
    const vk::PipelineShaderStageCreateInfo stage = {
        .stage = vk::ShaderStageFlagBits::eFragment,
        .module = uber_fragment_shader.Handle(),
        .pName = "main",
    };
    // All depth/stencil state is dynamic (extended dynamic state).
    const vk::PipelineDepthStencilStateCreateInfo depth_info = {
        .depthTestEnable = false,
        .depthWriteEnable = false,
        .depthCompareOp = vk::CompareOp::eAlways,
        .depthBoundsTestEnable = false,
        .stencilTestEnable = false,
    };
    constexpr std::array dynamic_states = {
        vk::DynamicState::eStencilCompareMask, vk::DynamicState::eStencilWriteMask,
        vk::DynamicState::eStencilReference,   vk::DynamicState::eDepthCompareOpEXT,
        vk::DynamicState::eDepthTestEnableEXT, vk::DynamicState::eDepthWriteEnableEXT,
        vk::DynamicState::eStencilOpEXT,       vk::DynamicState::eStencilTestEnableEXT,
    };
    const vk::PipelineDynamicStateCreateInfo dynamic_info = {
        .dynamicStateCount = static_cast<u32>(dynamic_states.size()),
        .pDynamicStates = dynamic_states.data(),
    };
    return CreateLibrary(
        {
            .stageCount = 1,
            .pStages = &stage,
            .pMultisampleState = &MULTISAMPLING,
            .pDepthStencilState = &depth_info,
            .pDynamicState = &dynamic_info,
            .layout = pipeline_layout,
            .renderPass =
                renderpass_cache.GetRenderpass(attachments.color, attachments.depth, false),
        },
        vk::GraphicsPipelineLibraryFlagBitsEXT::eFragmentShader);
}

vk::UniquePipeline PipelineLibraries::BuildFragmentOutput(const PipelineInfo& info) const {
    // Blending, the write mask and logic-op enable are dynamic; only the logic op is baked.
    const vk::PipelineColorBlendAttachmentState colorblend_attachment = {
        .blendEnable = false,
        .srcColorBlendFactor = vk::BlendFactor::eOne,
        .dstColorBlendFactor = vk::BlendFactor::eZero,
        .colorBlendOp = vk::BlendOp::eAdd,
        .srcAlphaBlendFactor = vk::BlendFactor::eOne,
        .dstAlphaBlendFactor = vk::BlendFactor::eZero,
        .alphaBlendOp = vk::BlendOp::eAdd,
        .colorWriteMask = vk::ColorComponentFlagBits::eR | vk::ColorComponentFlagBits::eG |
                          vk::ColorComponentFlagBits::eB | vk::ColorComponentFlagBits::eA,
    };
    const vk::PipelineColorBlendStateCreateInfo color_blending = {
        .logicOpEnable = !instance.NeedsLogicOpEmulation(),
        .logicOp = PicaToVK::LogicOp(EffectiveLogicOp(info)),
        .attachmentCount = 1,
        .pAttachments = &colorblend_attachment,
        .blendConstants = std::array{1.0f, 1.0f, 1.0f, 1.0f},
    };
    constexpr std::array dynamic_states = {
        vk::DynamicState::eBlendConstants,        vk::DynamicState::eColorBlendEnableEXT,
        vk::DynamicState::eColorBlendEquationEXT, vk::DynamicState::eColorWriteMaskEXT,
        vk::DynamicState::eLogicOpEnableEXT,
    };
    const vk::PipelineDynamicStateCreateInfo dynamic_info = {
        .dynamicStateCount = static_cast<u32>(dynamic_states.size()),
        .pDynamicStates = dynamic_states.data(),
    };
    return CreateLibrary(
        {
            .pMultisampleState = &MULTISAMPLING,
            .pColorBlendState = &color_blending,
            .pDynamicState = &dynamic_info,
            .renderPass = renderpass_cache.GetRenderpass(info.state.attachments.color,
                                                         info.state.attachments.depth, false),
        },
        vk::GraphicsPipelineLibraryFlagBitsEXT::eFragmentOutputInterface);
}

vk::UniquePipeline PipelineLibraries::Link(const std::array<vk::Pipeline, 4>& libraries) const {
    const vk::PipelineLibraryCreateInfoKHR library_info = {
        .libraryCount = static_cast<u32>(libraries.size()),
        .pLibraries = libraries.data(),
    };
    // No link-time optimization: this is the fast link that is cheap enough to do inline.
    const vk::GraphicsPipelineCreateInfo create_info = {
        .pNext = &library_info,
        .layout = pipeline_layout,
    };
    auto result = instance.GetDevice().createGraphicsPipelineUnique(pipeline_cache, create_info);
    if (result.result != vk::Result::eSuccess) {
        LOG_ERROR(Render_Vulkan, "Failed to link pipeline libraries: {}",
                  vk::to_string(result.result));
        return {};
    }
    return std::move(result.value);
}

} // namespace Vulkan
