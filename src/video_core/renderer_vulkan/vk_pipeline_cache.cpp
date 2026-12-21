// Copyright 2023-2026 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <chrono>
#include <cstdlib>
#include <boost/container/static_vector.hpp>

#include "common/common_paths.h"
#include "common/file_util.h"
#include "common/logging/log.h"
#include "common/microprofile.h"
#include "common/scope_exit.h"
#include "common/settings.h"
#include "core/core.h"
#include "core/loader/loader.h"
#include "video_core/perf_counters.h"
#include "video_core/pica/shader_setup.h"
#include "video_core/renderer_vulkan/pica_to_vk.h"
#include "video_core/renderer_vulkan/vk_descriptor_update_queue.h"
#include "video_core/renderer_vulkan/vk_instance.h"
#include "video_core/renderer_vulkan/vk_pipeline_cache.h"
#include "video_core/renderer_vulkan/vk_render_manager.h"
#include "video_core/renderer_vulkan/vk_scheduler.h"
#include "video_core/renderer_vulkan/vk_shader_util.h"
#include "video_core/shader/generator/glsl_fs_shader_gen.h"
#include "video_core/shader/generator/glsl_fs_uber_shader_gen.h"
#include "video_core/shader/generator/glsl_shader_gen.h"
#include "video_core/shader/generator/spv_fs_shader_gen.h"

using namespace Pica::Shader::Generator;
using Pica::Shader::FSConfig;

MICROPROFILE_DEFINE(Vulkan_Bind, "Vulkan", "Pipeline Bind", MP_RGB(192, 32, 32));

namespace Vulkan {

u32 AttribBytes(Pica::PipelineRegs::VertexAttributeFormat format, u32 size) {
    switch (format) {
    case Pica::PipelineRegs::VertexAttributeFormat::FLOAT:
        return sizeof(float) * size;
    case Pica::PipelineRegs::VertexAttributeFormat::SHORT:
        return sizeof(u16) * size;
    case Pica::PipelineRegs::VertexAttributeFormat::BYTE:
    case Pica::PipelineRegs::VertexAttributeFormat::UBYTE:
        return sizeof(u8) * size;
    }
    return 0;
}

AttribLoadFlags MakeAttribLoadFlag(Pica::PipelineRegs::VertexAttributeFormat format) {
    switch (format) {
    case Pica::PipelineRegs::VertexAttributeFormat::BYTE:
    case Pica::PipelineRegs::VertexAttributeFormat::SHORT:
        return AttribLoadFlags::Sint;
    case Pica::PipelineRegs::VertexAttributeFormat::UBYTE:
        return AttribLoadFlags::Uint;
    default:
        return AttribLoadFlags::Float;
    }
}

constexpr std::array<vk::DescriptorSetLayoutBinding, 10> BUFFER_BINDINGS = {{
    {0, vk::DescriptorType::eUniformBufferDynamic, 1, vk::ShaderStageFlagBits::eVertex},
    {1, vk::DescriptorType::eUniformBufferDynamic, 1,
     vk::ShaderStageFlagBits::eVertex | vk::ShaderStageFlagBits::eGeometry},
    {2, vk::DescriptorType::eUniformBufferDynamic, 1, vk::ShaderStageFlagBits::eFragment},
    {3, vk::DescriptorType::eUniformTexelBuffer, 1, vk::ShaderStageFlagBits::eFragment},
    {4, vk::DescriptorType::eUniformTexelBuffer, 1, vk::ShaderStageFlagBits::eFragment},
    {5, vk::DescriptorType::eUniformTexelBuffer, 1, vk::ShaderStageFlagBits::eFragment},
    {6, vk::DescriptorType::eUniformBufferDynamic, 1, vk::ShaderStageFlagBits::eFragment},
    // Program and configuration for the vertex interpreter.
    {7, vk::DescriptorType::eStorageBufferDynamic, 1, vk::ShaderStageFlagBits::eVertex},
    // The vertex buffer, for a vertex interpreter that fetches its own vertices.
    {8, vk::DescriptorType::eStorageBuffer, 1, vk::ShaderStageFlagBits::eVertex},
    // The programs of geometry shader draws.
    {9, vk::DescriptorType::eStorageBuffer, 1, vk::ShaderStageFlagBits::eVertex},
}};

/// Pseudo shader id standing in for the fragment ubershader in pipeline keys.
constexpr u64 UBER_FS_ID = 0x5542455246534844ULL;
/// Pseudo shader id standing in for the vertex interpreter in pipeline keys.
constexpr u64 INTERP_VS_ID = 0x5653494E54455250ULL;
/// Size of the vertex interpreter's buffer; one draw's data is at most about 17 KiB.
constexpr u64 INTERP_BUFFER_SIZE = 4 * 1024 * 1024;
/// Size of the geometry interpreter's program store. Programs are kept, so it hardly ever fills up.
constexpr u64 PROGRAM_BUFFER_SIZE = 8 * 1024 * 1024;

template <u32 NumTex0>
constexpr std::array<vk::DescriptorSetLayoutBinding, 5> TEXTURE_BINDINGS = {{
    {0, vk::DescriptorType::eCombinedImageSampler, NumTex0,
     vk::ShaderStageFlagBits::eFragment},                                                  // tex0
    {1, vk::DescriptorType::eCombinedImageSampler, 1, vk::ShaderStageFlagBits::eFragment}, // tex1
    {2, vk::DescriptorType::eCombinedImageSampler, 1, vk::ShaderStageFlagBits::eFragment}, // tex2
    // tex0 as a cube map. Kept separate from binding 0 so no shader ever declares one binding
    // with two image types (the ubershader needs both).
    {3, vk::DescriptorType::eCombinedImageSampler, 1, vk::ShaderStageFlagBits::eFragment},
    // tex0 as the six faces of a shadow cube map (integer texels).
    {4, vk::DescriptorType::eCombinedImageSampler, 6, vk::ShaderStageFlagBits::eFragment},
}};

constexpr std::array<vk::DescriptorSetLayoutBinding, 3> UTILITY_BINDINGS = {{
    {0, vk::DescriptorType::eStorageImage, 1, vk::ShaderStageFlagBits::eFragment}, // shadow_buffer
    {1, vk::DescriptorType::eCombinedImageSampler, 1,
     vk::ShaderStageFlagBits::eFragment}, // tex_normal
    // The color buffer being drawn to, for the self-blending ubershader.
    {2, vk::DescriptorType::eInputAttachment, 1, vk::ShaderStageFlagBits::eFragment},
}};

static u32 EnvU32(const char* name, u32 fallback) {
    const char* value = std::getenv(name);
    return value && *value ? static_cast<u32>(std::strtoul(value, nullptr, 10)) : fallback;
}

PipelineCache::PipelineCache(const Instance& instance_, Scheduler& scheduler_,
                             RenderManager& renderpass_cache_, DescriptorUpdateQueue& update_queue_)
    : instance{instance_}, scheduler{scheduler_}, renderpass_cache{renderpass_cache_},
      update_queue{update_queue_},
      num_worker_threads{
          std::max(1U, EnvU32("HONEYBEE_PIPELINE_THREADS",
                              std::max(std::thread::hardware_concurrency(), 2U) / 2))},
      pipeline_workers{num_worker_threads, "Pipeline workers"},
      shader_workers{num_worker_threads, "Shader workers", {}, Common::ThreadPriority::Low},
      uber_workers{2, "Uber pipeline workers"}, refine_workers{2, "Refine pipeline workers"},
      // All but two hardware threads: nothing else runs while the prewarm blocks startup.
      prewarm_threads{std::max(1U, EnvU32("HONEYBEE_PREWARM_THREADS",
                                          std::max(std::thread::hardware_concurrency(), 4U) - 2))},
      // The game waits for the prewarm, so it doesn't run as low as the other compiles.
      prewarm_workers{prewarm_threads, "Uber prewarm", Common::ThreadPriority::Normal},
      descriptor_heaps{
          DescriptorHeap{instance, scheduler.GetMasterSemaphore(), BUFFER_BINDINGS, 32},
          DescriptorHeap{instance, scheduler.GetMasterSemaphore(), TEXTURE_BINDINGS<1>},
          DescriptorHeap{instance, scheduler.GetMasterSemaphore(), UTILITY_BINDINGS, 32}},
      trivial_vertex_shader{
          instance, vk::ShaderStageFlagBits::eVertex,
          GLSL::GenerateTrivialVertexShader(instance.IsShaderClipDistanceSupported(), true)},
      use_ubershaders{Settings::values.use_ubershaders.GetValue()},
      dynamic_blend{instance.IsDynamicBlendSupported()}, uber_fragment_shader{instance},
      uber_fragment_shader_blend{instance}, uber_fragment_shader_no_bary{instance},
      interp_vertex_shader{instance},
      interp_buffer{instance, scheduler, vk::BufferUsageFlagBits::eStorageBuffer,
                    INTERP_BUFFER_SIZE},
      geometry_interp_shader{instance},
      program_buffer{instance, scheduler, vk::BufferUsageFlagBits::eStorageBuffer,
                     PROGRAM_BUFFER_SIZE} {
    scheduler.RegisterOnDispatch([this] { update_queue.Flush(); });
    profile = Pica::Shader::Profile{
        .enable_accurate_mul = false,
        .has_separable_shaders = true,
        .has_clip_planes = instance.IsShaderClipDistanceSupported(),
        .has_geometry_shader = instance.UseGeometryShaders(),
        .has_custom_border_color = instance.IsCustomBorderColorSupported(),
        .has_fragment_shader_interlock = instance.IsFragmentShaderInterlockSupported(),
        .has_fragment_shader_barycentric = instance.IsFragmentShaderBarycentricSupported(),
        .has_only_barycentric_coordinates = instance.HasOnlyBarycentricCoordinates(),
        .has_blend_minmax_factor = false,
        .has_minus_one_to_one_range = false,
        .has_logic_op = !instance.NeedsLogicOpEmulation(),
        .has_vertex_depth_range =
            instance.IsShaderClipDistanceSupported() && instance.IsDepthClampSupported(),
        .has_hardware_scissor = true,
        .vk_disable_spirv_optimizer = Settings::values.disable_spirv_optimizer.GetValue(),
        .vk_use_spirv_generator = Settings::values.spirv_shader_gen.GetValue(),
        .is_vulkan = true,
    };

    LOG_INFO(Render_Vulkan, "TEMP profile: vertex depth range {} fetch {} raster order {}",
             profile.has_vertex_depth_range, instance.IsAttachmentFetchSupported(),
             instance.UsesRasterizationOrderAccess());
    const auto& traits = instance.GetAllTraits();
    size_t i = 0;
    for (const auto& it : traits) {
        profile.vk_format_traits[i].transfer_support = it.transfer_support;
        profile.vk_format_traits[i].blit_support = it.blit_support;
        profile.vk_format_traits[i].attachment_support = it.attachment_support;
        profile.vk_format_traits[i].storage_support = it.storage_support;
        profile.vk_format_traits[i].needs_conversion = it.needs_conversion;
        profile.vk_format_traits[i].needs_emulation = it.needs_emulation;
        profile.vk_format_traits[i].usage_flags = static_cast<u32>(it.usage);
        profile.vk_format_traits[i].aspect_flags = static_cast<u32>(it.aspect);
        profile.vk_format_traits[i].native_format = static_cast<u32>(it.native);
        ++i;
    }

    BuildLayout();

    if (const char* force = std::getenv("HONEYBEE_FORCE_UBERSHADER"); force && *force == '1') {
        use_ubershaders = true;
        force_ubershaders = true;
        LOG_WARNING(Render_Vulkan, "Forcing the fragment ubershader for all compatible draws");
    }
    self_blend = use_ubershaders && instance.IsAttachmentFetchSupported() &&
                 instance.IsExtendedDynamicStateSupported() &&
                 !(dynamic_blend && instance.IsGraphicsPipelineLibrarySupported());
    if (self_blend) {
        dynamic_blend = false;
        LOG_INFO(Render_Vulkan, "The ubershader does its own blending");
    }
    if (use_ubershaders && dynamic_blend && instance.IsGraphicsPipelineLibrarySupported()) {
        const bool no_barycentric = std::getenv("HONEYBEE_GPL_NO_BARYCENTRIC") != nullptr;
        Shader& library_fragment_shader =
            no_barycentric ? uber_fragment_shader_no_bary : uber_fragment_shader;
        if (no_barycentric) {
            shader_workers.QueueWork([this] {
                const auto code = GLSL::GenerateUberFragmentShader(profile, false);
                const auto spirv = CompileGLSL(code, vk::ShaderStageFlagBits::eFragment);
                uber_fragment_shader_no_bary.module = CompileSPV(spirv, this->instance.GetDevice());
                uber_fragment_shader_no_bary.MarkDone();
            });
        }
        libraries = std::make_unique<PipelineLibraries>(
            instance, renderpass_cache, *pipeline_layout, vk::PipelineCache{},
            uber_workers.Workers(), library_fragment_shader);
        LOG_INFO(Render_Vulkan, "Pipeline-library ubershader fallback enabled (barycentric: {})",
                 !no_barycentric);
    }
    if ((libraries || self_blend) && std::getenv("HONEYBEE_NO_VS_INTERP") == nullptr) {
        use_vs_interpreter = true;
        if (const char* force = std::getenv("HONEYBEE_FORCE_VS_INTERP"); force && *force == '1') {
            force_vs_interpreter = true;
            LOG_WARNING(Render_Vulkan, "Forcing the vertex interpreter for all compatible draws");
        }
        if (libraries) {
            libraries->SetInterpreterShader(&interp_vertex_shader);
        }
        shader_workers.QueueWork([this] {
            const auto code =
                GLSL::GenerateVertexInterpreterShader(profile.has_clip_planes, self_blend);
            const auto spirv = CompileGLSL(code, vk::ShaderStageFlagBits::eVertex);
            interp_vertex_shader.module = CompileSPV(spirv, this->instance.GetDevice());
            interp_vertex_shader.MarkDone();
            LOG_INFO(Render_Vulkan, "Vertex interpreter ready");
        });
    }
    if (use_ubershaders) {
        shader_workers.QueueWork([this] {
            const auto code = GLSL::GenerateUberFragmentShader(profile);
            const auto spirv = CompileGLSL(code, vk::ShaderStageFlagBits::eFragment);
            uber_fragment_shader.module = CompileSPV(spirv, this->instance.GetDevice());
            uber_fragment_shader.MarkDone();
            LOG_INFO(Render_Vulkan, "Fragment ubershader ready");
        });
    }
    if (self_blend && use_vs_interpreter && std::getenv("HONEYBEE_NO_GS_INTERP") == nullptr) {
        use_gs_interpreter = true;
        shader_workers.QueueWork([this] {
            const auto code = GLSL::GenerateGeometryInterpreterShader(profile.has_clip_planes);
            const auto spirv = CompileGLSL(code, vk::ShaderStageFlagBits::eVertex);
            geometry_interp_shader.module = CompileSPV(spirv, this->instance.GetDevice());
            geometry_interp_shader.MarkDone();
            LOG_INFO(Render_Vulkan, "Geometry interpreter ready");
        });
    }
    if (self_blend) {
        shader_workers.QueueWork([this] {
            const auto code = GLSL::GenerateUberFragmentShader(profile, true, true);
            const auto spirv = CompileGLSL(code, vk::ShaderStageFlagBits::eFragment);
            uber_fragment_shader_blend.module = CompileSPV(spirv, this->instance.GetDevice());
            uber_fragment_shader_blend.MarkDone();
            LOG_INFO(Render_Vulkan, "Self-blending fragment ubershader ready");
        });
        if (profile.has_vertex_depth_range) {
            // The general one at index 0 exists already.
            uber_variant_shaders.emplace_back();
            for (u32 i = 1; i < static_cast<u32>(GLSL::UberVariant::Count); ++i) {
                auto& shader =
                    uber_variant_shaders.emplace_back(std::make_unique<Shader>(instance));
                shader_workers.QueueWork([this, &shader = *shader, i] {
                    const auto variant = static_cast<GLSL::UberVariant>(i);
                    const bool reads_color = variant == GLSL::UberVariant::Lean ||
                                             variant == GLSL::UberVariant::LeanUnlit;
                    const auto code =
                        GLSL::GenerateUberFragmentShader(profile, true, reads_color, variant);
                    const auto spirv = CompileGLSL(code, vk::ShaderStageFlagBits::eFragment);
                    shader.module = CompileSPV(spirv, this->instance.GetDevice());
                    shader.MarkDone();
                });
            }
        }
    }
    // Reading source code is most of the work for Metal. Others don't gain from this.
    const char* use_constants = std::getenv("HONEYBEE_CONSTANT_SHADERS");
    if ((use_constants ? *use_constants == '1'
                       : instance.GetDriverID() == vk::DriverIdKHR::eMoltenvk) &&
        use_ubershaders && profile.has_vertex_depth_range) {
        LOG_INFO(Render_Vulkan, "New surfaces start with quick shaders");
        constant_shaders.emplace_back(); // The rest isn't worth it.
        for (u32 i = 1; i < static_cast<u32>(GLSL::UberVariant::Count); ++i) {
            auto& shader = constant_shaders.emplace_back(std::make_unique<Shader>(instance));
            shader_workers.QueueWork([this, &shader = *shader, i] {
                const auto code = GLSL::GenerateUberFragmentShader(
                    profile, true, false, static_cast<GLSL::UberVariant>(i), true);
                const auto spirv = CompileGLSL(code, vk::ShaderStageFlagBits::eFragment);
                shader.module = CompileSPV(spirv, this->instance.GetDevice());
                shader.MarkDone();
            });
        }
    }
}

void PipelineCache::BuildLayout() {
    std::array<vk::DescriptorSetLayout, NumRasterizerSets> descriptor_set_layouts;
    descriptor_set_layouts[0] = descriptor_heaps[0].Layout();
    descriptor_set_layouts[1] = descriptor_heaps[1].Layout();
    descriptor_set_layouts[2] = descriptor_heaps[2].Layout();

    const vk::PipelineLayoutCreateInfo layout_info = {
        .setLayoutCount = NumRasterizerSets,
        .pSetLayouts = descriptor_set_layouts.data(),
        .pushConstantRangeCount = 0,
        .pPushConstantRanges = nullptr,
    };
    pipeline_layout = instance.GetDevice().createPipelineLayoutUnique(layout_info);
}

PipelineCache::~PipelineCache() {
    FinishPrewarm();
    prewarm_workers.WaitForRequests();
    pipeline_workers.WaitForRequests();
    shader_workers.WaitForRequests();
    uber_workers.WaitForRequests();
    refine_workers.WaitForRequests();
    SaveDriverPipelineDiskCache();
}

void PipelineCache::LoadCache(const std::atomic_bool& stop_loading,
                              const VideoCore::DiskResourceLoadCallback& callback) {
    // The prewarm compiles with the driver cache that loading replaces.
    FinishPrewarm(callback);
    LoadDriverPipelineDiskCache(stop_loading, callback);
    LoadDiskCache(stop_loading, callback);
    PrewarmConstantShaders();
}

void PipelineCache::SwitchCache(u64 title_id, const std::atomic_bool& stop_loading,
                                const VideoCore::DiskResourceLoadCallback& callback) {
    FinishPrewarm();
    if (GetProgramID() == title_id) {
        LOG_DEBUG(Render_Vulkan,
                  "Skipping pipeline cache switch - already using cache for title_id={:016X}",
                  title_id);
        return;
    }

    // Make sure we have a valid pipeline cache before switching
    if (!driver_pipeline_cache) {
        vk::PipelineCacheCreateInfo cache_info{};
        try {
            driver_pipeline_cache = instance.GetDevice().createPipelineCacheUnique(cache_info);
        } catch (const vk::SystemError& err) {
            LOG_ERROR(Render_Vulkan, "Failed to create pipeline cache: {}", err.what());
            return;
        }
    }

    LOG_INFO(Render_Vulkan, "Switching pipeline cache to title_id={:016X}", title_id);

    // Pipelines that are still being built use the current driver cache.
    pipeline_workers.WaitForRequests();
    uber_workers.WaitForRequests();
    refine_workers.WaitForRequests();

    // Save current driver cache, update program ID and load the new driver cache
    SaveDriverPipelineDiskCache();
    SetProgramID(title_id);
    LoadDriverPipelineDiskCache(stop_loading, nullptr);

    // Switch the disk shader cache after driver cache is switched
    SwitchDiskCache(title_id, stop_loading, callback);
}

void PipelineCache::LoadDriverPipelineDiskCache(
    const std::atomic_bool& stop_loading, const VideoCore::DiskResourceLoadCallback& callback) {
    vk::PipelineCacheCreateInfo cache_info{};

    if (callback) {
        callback(VideoCore::LoadCallbackStage::Build, 0, 1, "Driver Pipeline Cache");
    }

    auto load_cache = [this, &cache_info, &callback](bool allow_fallback) {
        const vk::Device device = instance.GetDevice();
        try {
            driver_pipeline_cache = device.createPipelineCacheUnique(cache_info);
        } catch (const vk::SystemError& err) {
            LOG_ERROR(Render_Vulkan, "Failed to create pipeline cache: {}", err.what());
            if (allow_fallback) {
                // Fall back to empty cache
                cache_info.initialDataSize = 0;
                cache_info.pInitialData = nullptr;
                try {
                    driver_pipeline_cache = device.createPipelineCacheUnique(cache_info);
                } catch (const vk::SystemError& err) {
                    LOG_ERROR(Render_Vulkan, "Failed to create fallback pipeline cache: {}",
                              err.what());
                }
            }
        }
        if (callback) {
            callback(VideoCore::LoadCallbackStage::Build, 1, 1, "Driver Pipeline Cache");
        }
    };

    // Try to load existing pipeline cache if disk cache is enabled and directories exist
    if (!Settings::values.use_disk_shader_cache || !EnsureDirectories()) {
        load_cache(false);
        return;
    }

    // Try to load existing pipeline cache for this game/device combination
    const auto cache_dir = GetPipelineCacheDir();
    const u32 vendor_id = instance.GetVendorID();
    const u32 device_id = instance.GetDeviceID();
    const u64 program_id = GetProgramID();
    const auto cache_file_path =
        fmt::format("{}{:016X}-{:X}{:X}.bin", cache_dir, program_id, vendor_id, device_id);

    std::vector<u8> cache_data;
    FileUtil::IOFile cache_file{cache_file_path, "rb"};

    if (!cache_file.IsOpen()) {
        LOG_INFO(Render_Vulkan, "No pipeline cache found for title_id={:016X}", program_id);
        load_cache(false);
        return;
    }

    const u64 cache_file_size = cache_file.GetSize();
    cache_data.resize(cache_file_size);

    if (cache_file.ReadBytes(cache_data.data(), cache_file_size) != cache_file_size) {
        LOG_ERROR(Render_Vulkan, "Error reading pipeline cache");
        load_cache(false);
        return;
    }

    if (!IsCacheValid(cache_data)) {
        LOG_WARNING(Render_Vulkan, "Pipeline cache invalid, removing");
        cache_file.Close();
        FileUtil::Delete(cache_file_path);
        load_cache(false);
        return;
    }

    LOG_INFO(Render_Vulkan, "Loading pipeline cache for title_id={:016X} with size {} KB",
             program_id, cache_file_size / 1024);

    cache_info.initialDataSize = cache_file_size;
    cache_info.pInitialData = cache_data.data();
    load_cache(true);
}

void PipelineCache::SaveDriverPipelineDiskCache() {
    // Save Vulkan pipeline cache
    if (!Settings::values.use_disk_shader_cache || !driver_pipeline_cache) {
        return;
    }

    const auto cache_dir = GetPipelineCacheDir();
    const u32 vendor_id = instance.GetVendorID();
    const u32 device_id = instance.GetDeviceID();
    const u64 program_id = GetProgramID();
    // Include both device info and program id in cache path to handle both GPU changes and
    // different games
    const auto cache_file_path =
        fmt::format("{}{:016X}-{:X}{:X}.bin", cache_dir, program_id, vendor_id, device_id);

    FileUtil::IOFile cache_file{cache_file_path, "wb"};
    if (!cache_file.IsOpen()) {
        LOG_ERROR(Render_Vulkan, "Unable to open pipeline cache for writing");
        return;
    }

    const vk::Device device = instance.GetDevice();
    const auto cache_data = device.getPipelineCacheData(*driver_pipeline_cache);
    if (cache_file.WriteBytes(cache_data.data(), cache_data.size()) != cache_data.size()) {
        LOG_ERROR(Render_Vulkan, "Error during pipeline cache write");
        return;
    }
}

void PipelineCache::LoadDiskCache(const std::atomic_bool& stop_loading,
                                  const VideoCore::DiskResourceLoadCallback& callback) {

    quick_pipelines.clear();
    disk_caches.clear();
    curr_disk_cache =
        disk_caches.emplace_back(std::make_shared<ShaderDiskCache>(*this, GetProgramID()));

    curr_disk_cache->Init(stop_loading, callback);
}

void PipelineCache::SwitchDiskCache(u64 title_id, const std::atomic_bool& stop_loading,
                                    const VideoCore::DiskResourceLoadCallback& callback) {
    // NOTE: curr_disk_cache can be null if emulation restarted without calling
    // LoadDefaultDiskResources

    // Check if the current cache is for the specified TID.
    if (curr_disk_cache && curr_disk_cache->GetProgramID() == title_id) {
        return;
    }

    quick_pipelines.clear();

    // Search for an existing manager
    size_t new_pos = 0;
    for (new_pos = 0; new_pos < disk_caches.size(); new_pos++) {
        if (disk_caches[new_pos]->GetProgramID() == title_id) {
            break;
        }
    }
    // Manager does not exist, create it and append to the end
    if (new_pos >= disk_caches.size()) {
        new_pos = disk_caches.size();
        auto& new_manager =
            disk_caches.emplace_back(std::make_shared<ShaderDiskCache>(*this, title_id));

        new_manager->Init(stop_loading, callback);
    }

    auto is_applet = [](u64 tid) {
        constexpr u32 APPLET_TID_HIGH = 0x00040030;
        return static_cast<u32>(tid >> 32) == APPLET_TID_HIGH;
    };

    bool prev_applet = curr_disk_cache ? is_applet(curr_disk_cache->GetProgramID()) : false;
    bool new_applet = is_applet(disk_caches[new_pos]->GetProgramID());
    curr_disk_cache = disk_caches[new_pos];

    if (prev_applet) {
        // If we came from an applet, clean up all other applets
        for (auto it = disk_caches.begin(); it != disk_caches.end();) {
            if (it == disk_caches.begin() || *it == curr_disk_cache ||
                !is_applet((*it)->GetProgramID())) {
                it++;
                continue;
            }
            it = disk_caches.erase(it);
        }
    }
    if (!new_applet) {
        // If we are going into a non-applet, clean up everything
        for (auto it = disk_caches.begin(); it != disk_caches.end();) {
            if (it == disk_caches.begin() || *it == curr_disk_cache) {
                it++;
                continue;
            }
            it = disk_caches.erase(it);
        }
    }
}

bool PipelineCache::BindPipeline(PipelineInfo& info, bool wait_built) {
    MICROPROFILE_SCOPE(Vulkan_Bind);
    VideoCore::ScopedPerfTimer perf_timer{VideoCore::g_perf_counters.shader_emu_us};
    FinishPrewarm(); // Normally done already, while the game loaded.

    for (u32 i = 0; i < MAX_SHADER_STAGES; i++) {
        info.state.shader_ids[i] = shader_hashes[i];
    }

    // Only the self-blending ubershader can emulate the logic ops that read the destination.
    using LogicOp = Pica::FramebufferRegs::LogicOp;
    const LogicOp logic_op = info.state.blending.logic_op;
    const bool needs_self_blend =
        self_blend && instance.NeedsLogicOpEmulation() && !info.state.blending.blend_enable &&
        info.state.attachments.color != VideoCore::PixelFormat::Invalid &&
        logic_op != LogicOp::Copy && logic_op != LogicOp::Clear && logic_op != LogicOp::Set &&
        logic_op != LogicOp::NoOp && logic_op != LogicOp::CopyInverted;

    GraphicsPipeline* pipeline = nullptr;
    if (shader_hashes[ProgramType::VS] == INTERP_GEOMETRY_ID) {
        // The programs run on the geometry interpreter; only the fragment shader is specialized.
        pipeline = curr_disk_cache->GetPipeline(info);
        const bool use_uber =
            force_ubershaders || needs_self_blend || !GetReadyPipeline(pipeline, info);
        if (use_uber && fs_uber_compatible) {
            pipeline = GetFastestUberPipeline(info, current_shaders);
            CountUberDraw();
        }
    } else if (shader_hashes[ProgramType::VS] == INTERP_VS_ID) {
        // The vertex program runs on the interpreter (with the fragment ubershader).
        pipeline = fs_uber_compatible ? GetInterpreterPipeline(info) : nullptr;
        if (!fs_uber_compatible && !(interp_refusals_logged & (1u << 5))) {
            interp_refusals_logged |= 1u << 5;
            LOG_INFO(Render_Vulkan, "Vertex interpreter can't draw: fragment state not covered by "
                                    "the ubershader");
        }
        if (!pipeline) {
            return false; // The caller redraws through the software vertex path.
        }
        CountUberDraw();
    } else if (pipeline = curr_disk_cache->GetPipeline(info);
               (force_ubershaders || needs_self_blend) && fs_uber_compatible) {
        // Debug path: always draw with the ubershader, waiting for its pipeline if needed.
        // Hardware-shader draws prefer the fast-linked library pipeline once it is available.
        GraphicsPipeline* linked = nullptr;
        if (self_blend && shader_hashes[ProgramType::VS] != 0) {
            linked = GetCompiledVertexUberPipeline(pipeline, info);
            if (!linked && use_vs_interpreter) {
                linked = GetInterpreterPipeline(info);
            }
        }
        if (libraries && shader_hashes[ProgramType::VS] != 0) {
            linked = libraries->Get(info, current_shaders[ProgramType::VS],
                                    current_shaders[ProgramType::GS]);
        }
        pipeline = linked ? linked : GetUberPipeline(info, current_shaders);
        if (linked && libraries) {
            VideoCore::Bump(VideoCore::g_perf_counters.gpl_draws);
        }
        if (!pipeline->IsDone()) {
            pipeline->TryBuild(true);
        }
        CountUberDraw();
    } else if (!GetReadyPipeline(pipeline, info)) {
        // With ubershaders there is always a fallback, so skip the synchronous driver-cache
        // probe (it can cost milliseconds per new pipeline on the emulation thread).
        // The specialized pipeline is still compiling. Draw with the ubershader instead of
        // stalling (or skipping the draw) when its pipeline for this state is ready.
        VideoCore::Bump(VideoCore::g_perf_counters.pipeline_misses);
        // With prewarmed software-vertex ubershader pipelines, a hardware-shader draw is better
        // off redrawn through the software path (the caller does that when we return false)
        // than compiling yet another, heavy, per-vertex-shader ubershader pipeline that would
        // compete with the specialized compile it is meant to cover.
        const bool hw_vertex_shader = shader_hashes[ProgramType::VS] != 0;
        GraphicsPipeline* fallback = nullptr;
        if (use_ubershaders && fs_uber_compatible) {
            if (hw_vertex_shader && self_blend) {
                fallback = GetCompiledVertexUberPipeline(pipeline, info);
                if (!fallback && use_vs_interpreter) {
                    fallback = GetInterpreterPipeline(info);
                }
            } else if (hw_vertex_shader && libraries) {
                // Fast-link the ubershader with this draw's vertex shader (no full compile).
                fallback = libraries->Get(info, current_shaders[ProgramType::VS],
                                          current_shaders[ProgramType::GS]);
                if (fallback) {
                    VideoCore::Bump(VideoCore::g_perf_counters.gpl_draws);
                } else if (use_vs_interpreter) {
                    // This draw's vertex-shader library is still compiling: interpret instead.
                    fallback = GetInterpreterPipeline(info);
                }
            } else if (self_blend) {
                fallback = GetFastestUberPipeline(info, current_shaders);
            } else if (!(hw_vertex_shader && prewarm_done)) {
                fallback = GetUberPipeline(info, current_shaders);
            }
        }
        if (fallback && (fallback->IsDone() || fallback->TryBuild(false))) {
            CountUberDraw();
            pipeline = fallback;
        } else if (pipeline->TryBuild(wait_built)) {
            VideoCore::Bump(VideoCore::g_perf_counters.pipeline_waits);
            if (!fs_uber_compatible) {
                VideoCore::Bump(VideoCore::g_perf_counters.uber_uncovered_draws);
            }
        } else {
            // The caller either drops the draw or redraws it through the software path, and
            // counts it accordingly.
            return false;
        }
    }

    // Have the stand-in ready for the next new fragment shader with this vertex shader, unless
    // there are pipelines to compile that something waits for.
    if (const u64 vs_hash = shader_hashes[ProgramType::VS];
        self_blend && vs_hash != 0 && vs_hash != INTERP_VS_ID && vs_hash != INTERP_GEOMETRY_ID &&
        !pipeline->HasSelfBlend() && !pipeline->stand_in && pipeline_workers.IsIdle() &&
        uber_workers.IsIdle()) {
        GetCompiledVertexUberPipeline(pipeline, info);
    }

    if (pipeline->IsDone() && !pipeline->Handle()) {
        return false; // It failed to compile.
    }

    const bool is_dirty = scheduler.IsStateDirty(StateFlags::Pipeline);
    const bool pipeline_dirty = (current_pipeline != pipeline) || is_dirty;
    const bool set_dynamic_blend = pipeline->HasDynamicBlend();
    bound_self_blend = pipeline->HasSelfBlend();
    const BlendingState blending = info.state.blending;
    const u16 color_write_mask = info.GetFinalColorWriteMask(instance);
    scheduler.Record([this, is_dirty, pipeline_dirty, pipeline, set_dynamic_blend, blending,
                      color_write_mask, current_dynamic = current_info.dynamic_info,
                      dynamic = info.dynamic_info, descriptor_sets = bound_descriptor_sets,
                      offsets = offsets, current_rasterization = current_info.state.rasterization,
                      current_depth_stencil = current_info.state.depth_stencil,
                      rasterization = info.state.rasterization,
                      depth_stencil = info.state.depth_stencil](vk::CommandBuffer cmdbuf) {
        if (dynamic.viewport != current_dynamic.viewport || is_dirty) {
            const vk::Viewport vk_viewport = {
                .x = static_cast<f32>(dynamic.viewport.left),
                .y = static_cast<f32>(dynamic.viewport.top),
                .width = static_cast<f32>(dynamic.viewport.GetWidth()),
                .height = static_cast<f32>(dynamic.viewport.GetHeight()),
                .minDepth = 0.f,
                .maxDepth = 1.f,
            };
            cmdbuf.setViewport(0, vk_viewport);
        }

        if (dynamic.scissor != current_dynamic.scissor || is_dirty) {
            const vk::Rect2D scissor = {
                .offset{
                    .x = static_cast<s32>(dynamic.scissor.left),
                    .y = static_cast<s32>(dynamic.scissor.bottom),
                },
                .extent{
                    .width = dynamic.scissor.GetWidth(),
                    .height = dynamic.scissor.GetHeight(),
                },
            };
            cmdbuf.setScissor(0, scissor);
        }

        if (dynamic.stencil_compare_mask != current_dynamic.stencil_compare_mask || is_dirty) {
            cmdbuf.setStencilCompareMask(vk::StencilFaceFlagBits::eFrontAndBack,
                                         dynamic.stencil_compare_mask);
        }

        if (dynamic.stencil_write_mask != current_dynamic.stencil_write_mask || is_dirty) {
            cmdbuf.setStencilWriteMask(vk::StencilFaceFlagBits::eFrontAndBack,
                                       dynamic.stencil_write_mask);
        }

        if (dynamic.stencil_reference != current_dynamic.stencil_reference || is_dirty) {
            cmdbuf.setStencilReference(vk::StencilFaceFlagBits::eFrontAndBack,
                                       dynamic.stencil_reference);
        }

        if (dynamic.blend_color != current_dynamic.blend_color || is_dirty) {
            const Common::Vec4f color = PicaToVK::ColorRGBA8(dynamic.blend_color);
            cmdbuf.setBlendConstants(color.AsArray());
        }

        if (instance.IsExtendedDynamicStateSupported()) {
            const bool needs_flip =
                rasterization.flip_viewport != current_rasterization.flip_viewport;
            if (rasterization.cull_mode != current_rasterization.cull_mode || needs_flip ||
                is_dirty) {
                cmdbuf.setCullModeEXT(
                    PicaToVK::CullMode(rasterization.cull_mode, rasterization.flip_viewport));
                cmdbuf.setFrontFaceEXT(PicaToVK::FrontFace(rasterization.cull_mode));
            }

            if (depth_stencil.depth_compare_op != current_depth_stencil.depth_compare_op ||
                is_dirty) {
                cmdbuf.setDepthCompareOpEXT(PicaToVK::CompareFunc(depth_stencil.depth_compare_op));
            }

            if (depth_stencil.depth_test_enable != current_depth_stencil.depth_test_enable ||
                is_dirty) {
                cmdbuf.setDepthTestEnableEXT(depth_stencil.depth_test_enable);
            }

            if (depth_stencil.depth_write_enable != current_depth_stencil.depth_write_enable ||
                is_dirty) {
                cmdbuf.setDepthWriteEnableEXT(depth_stencil.depth_write_enable);
            }

            if (rasterization.topology != current_rasterization.topology || is_dirty) {
                cmdbuf.setPrimitiveTopologyEXT(PicaToVK::PrimitiveTopology(rasterization.topology));
            }

            if (depth_stencil.stencil_test_enable != current_depth_stencil.stencil_test_enable ||
                is_dirty) {
                cmdbuf.setStencilTestEnableEXT(depth_stencil.stencil_test_enable);
            }

            if (depth_stencil.stencil_fail_op != current_depth_stencil.stencil_fail_op ||
                depth_stencil.stencil_pass_op != current_depth_stencil.stencil_pass_op ||
                depth_stencil.stencil_depth_fail_op !=
                    current_depth_stencil.stencil_depth_fail_op ||
                depth_stencil.stencil_compare_op != current_depth_stencil.stencil_compare_op ||
                is_dirty) {
                cmdbuf.setStencilOpEXT(vk::StencilFaceFlagBits::eFrontAndBack,
                                       PicaToVK::StencilOp(depth_stencil.stencil_fail_op),
                                       PicaToVK::StencilOp(depth_stencil.stencil_pass_op),
                                       PicaToVK::StencilOp(depth_stencil.stencil_depth_fail_op),
                                       PicaToVK::CompareFunc(depth_stencil.stencil_compare_op));
            }
        }

        if (pipeline_dirty) {
            if (!pipeline->IsDone()) {
                pipeline->WaitDone();
            }
            if (pipeline->Handle()) {
                cmdbuf.bindPipeline(vk::PipelineBindPoint::eGraphics, pipeline->Handle());
            }
        }

        if (set_dynamic_blend) {
            // Blend-agnostic ubershader pipeline: supply this draw's blend state dynamically.
            cmdbuf.setColorBlendEnableEXT(0, vk::Bool32{blending.blend_enable != 0});
            const vk::ColorBlendEquationEXT equation = {
                .srcColorBlendFactor = PicaToVK::BlendFunc(blending.src_color_blend_factor),
                .dstColorBlendFactor = PicaToVK::BlendFunc(blending.dst_color_blend_factor),
                .colorBlendOp = PicaToVK::BlendEquation(blending.color_blend_eq),
                .srcAlphaBlendFactor = PicaToVK::BlendFunc(blending.src_alpha_blend_factor),
                .dstAlphaBlendFactor = PicaToVK::BlendFunc(blending.dst_alpha_blend_factor),
                .alphaBlendOp = PicaToVK::BlendEquation(blending.alpha_blend_eq),
            };
            cmdbuf.setColorBlendEquationEXT(0, equation);
            cmdbuf.setColorWriteMaskEXT(0, static_cast<vk::ColorComponentFlags>(color_write_mask));
            cmdbuf.setLogicOpEnableEXT(!blending.blend_enable && !instance.NeedsLogicOpEmulation());
        }

        cmdbuf.bindDescriptorSets(vk::PipelineBindPoint::eGraphics, *pipeline_layout, 0,
                                  descriptor_sets, offsets);
    });

    current_info = info;
    current_pipeline = pipeline;
    scheduler.MarkStateNonDirty(StateFlags::Pipeline | StateFlags::DescriptorSets);

    return true;
}

u32 PipelineCache::StoreProgram(Pica::ShaderSetup& setup) {
    const u64 hash = Common::HashCombine(setup.GetProgramCodeHash(), setup.GetSwizzleDataHash());
    if (const auto it = stored_programs.find(hash); it != stored_programs.end()) {
        return it->second;
    }
    constexpr u32 max_words = GLSL::VSInterpreterData::SwizzleWords + Pica::MAX_PROGRAM_CODE_LENGTH;
    auto [data, offset, invalidate] = program_buffer.Map(max_words * sizeof(u32), sizeof(u32));
    if (invalidate) {
        // Started over from the beginning, which draws in flight may still be reading.
        scheduler.Finish();
        stored_programs.clear();
    }
    const u32 words = GLSL::PackInterpreterProgram(
        setup, std::span<u32>(reinterpret_cast<u32*>(data), max_words));
    program_buffer.Commit(words * sizeof(u32));
    const u32 word_offset = offset / sizeof(u32);
    stored_programs.insert_or_assign(hash, word_offset);
    return word_offset;
}

void PipelineCache::UseGeometryInterpreter(GLSL::GeometryInterpreterDraw& draw,
                                           Pica::ShaderSetup& vs_setup,
                                           Pica::ShaderSetup& gs_setup) {
    draw.vs_program = StoreProgram(vs_setup);
    draw.gs_program = StoreProgram(gs_setup);
    if (!stored_programs.contains(
            Common::HashCombine(vs_setup.GetProgramCodeHash(), vs_setup.GetSwizzleDataHash()))) {
        draw.vs_program = StoreProgram(vs_setup); // The second one started the buffer over.
    }
    draw.vs_code_length = vs_setup.GetBiggestProgramSize();
    draw.gs_code_length = gs_setup.GetBiggestProgramSize();

    // The whole range the descriptor covers is reserved, so offset + range stays in the buffer.
    constexpr u32 reserve = GLSL::VSInterpreterData::MaxWords * sizeof(u32);
    static_assert(sizeof(draw) <= reserve);
    auto [data, offset, invalidate] = interp_buffer.Map(reserve, instance.StorageMinAlignment());
    std::memcpy(data, &draw, sizeof(draw));
    interp_buffer.Commit(sizeof(draw));
    UpdateRange(4, offset);

    current_shaders[ProgramType::VS] = &geometry_interp_shader;
    shader_hashes[ProgramType::VS] = INTERP_GEOMETRY_ID;
    UseTrivialGeometryShader();
}

GraphicsPipeline* PipelineCache::GetInterpreterPipeline(const PipelineInfo& info) {
    // Logs the first draw refused for each reason.
    const auto refuse = [this](u32 reason, const char* why) -> GraphicsPipeline* {
        if (!(interp_refusals_logged & (1u << reason))) {
            interp_refusals_logged |= 1u << reason;
            LOG_INFO(Render_Vulkan, "Vertex interpreter can't draw: {}", why);
        }
        return nullptr;
    };
    if (!use_vs_interpreter || !interp_vertex_shader.IsDone() || !interp_vertex_shader.Handle() ||
        !interp_regs || !interp_setup || !interp_layout) {
        return nullptr;
    }
    // A fixed geometry shader is only kept where the GPU needs it (ShaderDiskCache::GetPipeline
    // drops it otherwise); the interpreter has no geometry stage.
    if (shader_hashes[ProgramType::GS] != 0 && instance.UseGeometryShaders() &&
        !instance.IsFragmentShaderBarycentricSupported()) {
        return refuse(0, "geometry shader stage");
    }
    if (interp_layout->attribute_count == 0) {
        return refuse(1, "no vertex attributes");
    }
    // The same configuration the disk cache builds for this draw's hardware vertex shader.
    PicaVSConfig config{*interp_regs, *interp_setup};
    config.state.used_input_vertex_attributes = interp_layout->attribute_count;
    for (u32 i = 0; i < interp_layout->attribute_count; ++i) {
        auto& dst = config.state.input_vertex_attributes[i];
        const auto& src = interp_layout->attributes[i];
        dst.location = src.location;
        dst.type = static_cast<u8>(src.type.Value());
        dst.size = src.size;
    }
    const ExtraVSConfig extra = CalcExtraConfig(config);
    if (extra.use_geometry_shader) {
        // Its outputs would go through the quaternion fix-up geometry shader.
        return refuse(2, "needs the quaternion geometry shader");
    }
    u32 zero_w_mask = 0;
    for (u32 location = 0; location < 16 && !self_blend; ++location) {
        const AttribLoadFlags flags = extra.load_flags[location];
        if (True(flags & (AttribLoadFlags::Sint | AttribLoadFlags::Uint))) {
            return refuse(3, "integer vertex attribute"); // Its inputs are all floating point.
        }
        if (True(flags & AttribLoadFlags::ZeroW)) {
            zero_w_mask |= 1u << location;
        }
    }

    PipelineInfo interp_info = info;
    interp_info.state.shader_ids[ProgramType::VS] = INTERP_VS_ID;
    interp_info.state.shader_ids[ProgramType::GS] = 0; // Matches the prewarmed libraries.
    GraphicsPipeline* pipeline = nullptr;
    std::array<GLSL::VSInterpreterAttribute, MAX_VERTEX_ATTRIBUTES> attributes{};
    u32 num_attributes = 0;
    if (self_blend) {
        interp_info.state.vertex_layout = {}; // The shader fetches the vertices.
        pipeline = GetFastestUberPipeline(interp_info, {&interp_vertex_shader, nullptr, nullptr});
        const u32 stride_alignment = instance.GetMinVertexStrideAlignment();
        num_attributes = MAX_VERTEX_ATTRIBUTES;
        for (u32 i = 0; i < interp_layout->attribute_count; ++i) {
            const auto& src = interp_layout->attributes[i];
            const auto& binding = interp_layout->bindings[src.binding];
            attributes[src.location] = {
                .offset = (*interp_binding_offsets)[src.binding] + src.offset,
                .stride =
                    binding.fixed ? 0u : Common::AlignUp<u32>(binding.byte_count, stride_alignment),
                .type = static_cast<u32>(src.type.Value()),
                .size = src.size,
            };
        }
    } else {
        pipeline = libraries->Get(interp_info, &interp_vertex_shader, nullptr);
    }
    if (!pipeline) {
        return refuse(4, "pipeline libraries not ready");
    }

    // The whole range the descriptor covers is reserved, so offset + range stays in the buffer.
    constexpr u32 reserve = GLSL::VSInterpreterData::MaxWords * sizeof(u32);
    const u64 alignment = instance.StorageMinAlignment();
    auto [data, offset, invalidate] = interp_buffer.Map(reserve, alignment);
    const u32 words = GLSL::PackVertexInterpreterData(
        *interp_setup, config, zero_w_mask, profile.enable_accurate_mul,
        std::span<u32>(reinterpret_cast<u32*>(data), GLSL::VSInterpreterData::MaxWords),
        std::span<const GLSL::VSInterpreterAttribute>(attributes.data(), num_attributes));
    interp_buffer.Commit(words * sizeof(u32));
    UpdateRange(4, offset);
    VideoCore::Bump(VideoCore::g_perf_counters.vs_interp_draws);
    return pipeline;
}

ExtraVSConfig PipelineCache::CalcExtraConfig(const PicaVSConfig& config) {
    auto res = ExtraVSConfig();

    // Enable the geometry-shader only if we are actually doing per-fragment lighting
    // and care about proper quaternions. Otherwise just use standard vertex+fragment shaders.
    // We also don't need the geometry shader if we have the barycentric extension.
    const bool use_geometry_shader = instance.UseGeometryShaders() &&
                                     !config.state.lighting_disable &&
                                     !instance.IsFragmentShaderBarycentricSupported();

    res.use_clip_planes = instance.IsShaderClipDistanceSupported();
    res.use_geometry_shader = use_geometry_shader;
    res.sanitize_mul = profile.enable_accurate_mul;
    res.separable_shader = true;
    res.load_flags.fill(AttribLoadFlags::Float);

    for (u32 i = 0; i < config.state.used_input_vertex_attributes; i++) {
        const auto& attr = config.state.input_vertex_attributes[i];
        const u32 location = attr.location;
        const Pica::PipelineRegs::VertexAttributeFormat type =
            static_cast<Pica::PipelineRegs::VertexAttributeFormat>(attr.type);
        const FormatTraits& traits = instance.GetTraits(type, attr.size);
        AttribLoadFlags& flags = res.load_flags[location];

        if (traits.needs_conversion) {
            flags = MakeAttribLoadFlag(type);
        }
        if (traits.needs_emulation) {
            flags |= AttribLoadFlags::ZeroW;
        }
    }

    return res;
}

bool PipelineCache::UseProgrammableVertexShader(
    const Pica::RegsInternal& regs, Pica::ShaderSetup& setup, const VertexLayout& layout,
    const std::array<u32, NumVertexBindings>& binding_offsets) {
    VideoCore::ScopedPerfTimer perf_timer{VideoCore::g_perf_counters.shader_emu_us};

    auto res = curr_disk_cache->UseProgrammableVertexShader(regs, setup, layout);
    interp_regs = &regs;
    interp_setup = &setup;
    interp_layout = &layout;
    interp_binding_offsets = &binding_offsets;

    // While the hardware vertex shader compiles, run the program on the vertex interpreter.
    if (res.has_value() && use_vs_interpreter &&
        (force_vs_interpreter || !(*res).second->IsDone())) {
        current_shaders[ProgramType::VS] = &interp_vertex_shader;
        shader_hashes[ProgramType::VS] = INTERP_VS_ID;
        return true;
    }

    // Without it, let the caller draw through the software vertex path (trivial vertex shader +
    // fragment ubershader fallback) instead of stalling or skipping.
    if (res.has_value() && use_ubershaders && !(*res).second->IsDone()) {
        VideoCore::Bump(VideoCore::g_perf_counters.sw_fallback_draws);
        return false;
    }

    if (res.has_value()) {
        current_shaders[ProgramType::VS] = (*res).second;
        shader_hashes[ProgramType::VS] = (*res).first;
        return true;
    }

    return false;
}

void PipelineCache::UseTrivialVertexShader() {
    current_shaders[ProgramType::VS] = &trivial_vertex_shader;
    shader_hashes[ProgramType::VS] = 0;
}

bool PipelineCache::UseFixedGeometryShader(const Pica::RegsInternal& regs) {

    auto res = curr_disk_cache->UseFixedGeometryShader(regs);

    if (res.has_value()) {
        current_shaders[ProgramType::GS] = (*res).second;
        shader_hashes[ProgramType::GS] = (*res).first;
        return true;
    }

    return false;
}

void PipelineCache::UseTrivialGeometryShader() {
    current_shaders[ProgramType::GS] = nullptr;
    shader_hashes[ProgramType::GS] = 0;
}

void PipelineCache::UseFragmentShader(const Pica::RegsInternal& regs,
                                      const Pica::Shader::UserConfig& user) {
    VideoCore::ScopedPerfTimer perf_timer{VideoCore::g_perf_counters.shader_emu_us};

    auto res = curr_disk_cache->UseFragmentShader(regs, user);

    if (res.has_value()) {
        current_shaders[ProgramType::FS] = (*res).second;
        shader_hashes[ProgramType::FS] = (*res).first;
    }

    if (!use_ubershaders) {
        return;
    }
    const u64 fs_key = Common::HashCombine(shader_hashes[ProgramType::FS], u64{user.raw});
    if (fs_key == last_fs_hash) {
        return;
    }
    last_fs_hash = fs_key;
    const Pica::Shader::FSConfig fs_config{regs};
    const auto tex0_type = fs_config.texture.texture0_type.Value();
    const bool shadow_texture = tex0_type == Pica::TexturingRegs::TextureConfig::Shadow2D ||
                                tex0_type == Pica::TexturingRegs::TextureConfig::ShadowCube;
    if ((fs_config.framebuffer.shadow_rendering || shadow_texture) &&
        logged_shadow.insert(shader_hashes[ProgramType::FS]).second) {
        LOG_INFO(Render_Vulkan, "FS config {:016X} uses {}", shader_hashes[ProgramType::FS],
                 fs_config.framebuffer.shadow_rendering ? "shadow rendering"
                 : tex0_type == Pica::TexturingRegs::TextureConfig::Shadow2D
                     ? "a Shadow2D texture"
                     : "a ShadowCube texture");
    }
    const char* incompatibility =
        GLSL::UberShaderIncompatibility(fs_config, user, profile, self_blend);
    fs_uber_compatible = incompatibility == nullptr;
    if (!fs_uber_compatible && logged_uncovered.insert(shader_hashes[ProgramType::FS]).second) {
        LOG_WARNING(Render_Vulkan, "Ubershader cannot cover FS config {:016X}: {}",
                    shader_hashes[ProgramType::FS], incompatibility);
    }
    if (fs_uber_compatible) {
        GLSL::UberFSConfigData packed;
        GLSL::PackUberFSConfig(fs_config, profile, packed);
        packed.fb2[2] = self_blend_state;
        if (packed != uber_config) {
            uber_config = packed;
            uber_config_dirty = true;
        }
    }
}

void PipelineCache::SetBlendState(const BlendingState& blending) {
    const auto copy = Pica::FramebufferRegs::LogicOp::Copy;
    const bool blend_enable = blending.blend_enable != 0;
    const auto logic_op = blend_enable ? copy : blending.logic_op; // Only without blending.
    blend_reads_destination = blend_enable || logic_op != copy || blending.color_write_mask != 0xF;
    const s32 state =
        GLSL::PackSelfBlendState(blend_enable ? blending.value : 0, static_cast<u32>(logic_op),
                                 blending.color_write_mask, blend_enable);
    if (state != self_blend_state) {
        self_blend_state = state;
        uber_config.fb2[2] = state;
        uber_config_dirty = true;
    }
}

void PipelineCache::CountUberDraw() {
    auto& counters = VideoCore::g_perf_counters;
    VideoCore::Bump(counters.uber_draws);
    if (uber_config.light[0][0] != 0) {
        VideoCore::Bump(counters.uber_lit_draws);
    }
    if (uber_config.tex[3] != 0) {
        VideoCore::Bump(counters.uber_fog_draws);
    }
    if ((uber_config.tex2[3] & 8) != 0 && uber_config.tex2[2] != 0) {
        VideoCore::Bump(counters.uber_proctex_draws);
    }
}

GraphicsPipeline* PipelineCache::GetUberPipeline(
    const PipelineInfo& info, const std::array<Shader*, MAX_SHADER_STAGES>& stages,
    PipelineQueue* queue, GLSL::UberVariant variant) {
    PipelineInfo uber_info = info;
    uber_info.state.shader_ids[ProgramType::FS] = UBER_FS_ID + static_cast<u64>(variant);
    if (self_blend) {
        uber_info.state.shader_ids[ProgramType::GS] = 0;
        uber_info.state.blending = {};
        uber_info.state.blending.logic_op = Pica::FramebufferRegs::LogicOp::Copy;
        uber_info.state.blending.color_write_mask = 0xF;
    }
    if (dynamic_blend) {
        // The logic op only applies while blending is disabled, so it is irrelevant otherwise.
        const auto logic_op = info.state.blending.blend_enable
                                  ? Pica::FramebufferRegs::LogicOp::Copy
                                  : info.state.blending.logic_op;
        uber_info.state.blending = {};
        uber_info.state.blending.logic_op = logic_op;
    }
    const u64 hash = uber_info.state.OptimizedHash(instance);

    auto [it, is_new] = uber_pipelines.try_emplace(hash);
    if (is_new && prewarm_done && !queue) {
        VideoCore::Bump(VideoCore::g_perf_counters.uber_pipelines_on_demand);
        LOG_WARNING(Render_Vulkan,
                    "Compiling ubershader pipeline on demand: vs={:016X} color={} depth={} "
                    "logic_op={}",
                    uber_info.state.shader_ids[ProgramType::VS],
                    static_cast<u32>(uber_info.state.attachments.color),
                    static_cast<u32>(uber_info.state.attachments.depth),
                    static_cast<u32>(uber_info.state.blending.logic_op));
    }
    if (is_new) {
        auto uber_stages = stages;
        const bool reads_color =
            self_blend && info.state.attachments.color != VideoCore::PixelFormat::Invalid;
        if (variant == GLSL::UberVariant::General) {
            uber_stages[ProgramType::FS] =
                reads_color ? &uber_fragment_shader_blend : &uber_fragment_shader;
        } else {
            uber_stages[ProgramType::FS] = uber_variant_shaders[static_cast<u32>(variant)].get();
        }
        it.value() = std::make_unique<GraphicsPipeline>(instance, renderpass_cache, uber_info,
                                                        *driver_pipeline_cache, *pipeline_layout,
                                                        uber_stages, queue ? queue : &uber_workers);
        it.value()->SetDynamicBlend(dynamic_blend);
        it.value()->SetSelfBlend(reads_color);
    }
    return it.value().get();
}

bool PipelineCache::GetReadyPipeline(GraphicsPipeline*& pipeline, const PipelineInfo& info) {
    if (pipeline->IsDone()) {
        return true;
    }
    if (!pipeline->quick && !pipeline->IsPending()) {
        auto stages = pipeline->Stages();
        Shader* const shader = stages[ProgramType::FS];
        // It's not worth it if only the GPU's code is missing.
        if (shader && shader->IsDone() && shader->quick && !shader->is_known) {
            stages[ProgramType::FS] = shader->quick.get();
            pipeline->quick = std::make_unique<GraphicsPipeline>(
                instance, renderpass_cache, info, *driver_pipeline_cache, *pipeline_layout, stages,
                &pipeline_workers);
            pipeline->SetQueue(&refine_workers);
        }
    }
    GraphicsPipeline* const quick = pipeline->quick.get();
    if (!quick || (quick->IsDone() && !quick->Handle())) {
        return pipeline->TryBuild(false, !use_ubershaders);
    }
    if (!quick->IsDone()) {
        return quick->TryBuild(false, false);
    }
    pipeline->CountMiss();
    if (!pipeline->IsPending() &&
        std::ranges::find(quick_pipelines, pipeline) == quick_pipelines.end()) {
        quick_pipelines.push_back(pipeline);
    }
    ReplaceQuickPipeline();
    pipeline = quick;
    VideoCore::Bump(VideoCore::g_perf_counters.quick_draws);
    return true;
}

void PipelineCache::ReplaceQuickPipeline() {
    // Never more than there are threads, so that new surfaces don't wait for this.
    if (quick_pipelines.empty() || !refine_workers.HasFreeWorker() || !pipeline_workers.IsIdle() ||
        !uber_workers.IsIdle()) {
        return;
    }
    const auto now = std::chrono::steady_clock::now();
    const auto rank = [now](const GraphicsPipeline* pipeline) {
        const Shader* const shader = pipeline->Stages()[ProgramType::FS];
        const u32 urgency = pipeline->Urgency(now);
        if (urgency == 0 || (shader->is_replacing_quick && !shader->is_known)) {
            return std::pair{0, 0U}; // Not needed now, or its source code is being read already
        }
        // It takes much less time if the driver has read the source code already.
        return std::pair{shader->is_known ? 2 : 1, urgency};
    };
    const auto best = std::ranges::max_element(quick_pipelines, {}, rank);
    if (rank(*best).first == 0) {
        return;
    }
    GraphicsPipeline* const pipeline = *best;
    quick_pipelines.erase(best);
    pipeline->Stages()[ProgramType::FS]->is_replacing_quick = true;
    pipeline->TryBuild(false, false);
}

void PipelineCache::PrewarmConstantShaders() {
    if (constant_shaders.empty() || !constant_prewarm_pipelines.empty()) {
        return;
    }
    // A surface with the vertex color.
    GLSL::UberFSConfigData config{};
    config.fb[0] = static_cast<s32>(Pica::FramebufferRegs::CompareFunc::Always);
    config.fb[3] = static_cast<s32>(Pica::FramebufferRegs::LogicOp::Copy);
    config.tex[0] = static_cast<s32>(Pica::TexturingRegs::TextureConfig::Disabled);
    config.fb2[3] = 1;

    // MoltenVK needs separate source code for each kind of depth buffer.
    using VideoCore::PixelFormat;
    for (const auto depth : {PixelFormat::D24S8, PixelFormat::D24, PixelFormat::Invalid}) {
        for (const auto& shader : constant_shaders) {
            if (!shader) {
                continue;
            }
            auto& prewarm_shader =
                constant_prewarm_shaders.emplace_back(std::make_unique<Shader>(instance));
            prewarm_shader->SetConstants(*shader, config);
            PipelineInfo info{};
            info.state.vertex_layout = prewarm_layout;
            info.state.blending.logic_op = Pica::FramebufferRegs::LogicOp::Copy;
            info.state.blending.color_write_mask = 0xF;
            info.state.rasterization.topology.Assign(Pica::PipelineRegs::TriangleTopology::List);
            info.state.attachments.color = PixelFormat::RGBA8;
            info.state.attachments.depth = depth;
            const std::array<Shader*, MAX_SHADER_STAGES> stages = {&trivial_vertex_shader,
                                                                   prewarm_shader.get(), nullptr};
            constant_prewarm_pipelines
                .emplace_back(std::make_unique<GraphicsPipeline>(
                    instance, renderpass_cache, info, *driver_pipeline_cache, *pipeline_layout,
                    stages, &uber_workers))
                ->TryBuild(false, false);
        }
    }
}

GLSL::UberVariant PipelineCache::CurrentUberVariant(const PipelineInfo& info) const {
    // Without a color buffer there is nothing to blend with, which only the general one handles.
    return info.state.attachments.color != VideoCore::PixelFormat::Invalid
               ? GLSL::GetUberVariant(uber_config, profile, blend_reads_destination)
               : GLSL::UberVariant::General;
}

GraphicsPipeline* PipelineCache::GetFastestUberPipeline(
    const PipelineInfo& info, const std::array<Shader*, MAX_SHADER_STAGES>& stages) {
    if (const auto variant = CurrentUberVariant(info); variant != GLSL::UberVariant::General) {
        GraphicsPipeline* pipeline = GetUberPipeline(info, stages, &uber_workers, variant);
        if (pipeline->IsDone() && pipeline->Handle()) {
            return pipeline;
        }
        pipeline->TryBuild(false, false);
    }
    GraphicsPipeline* pipeline = GetUberPipeline(info, stages);
    if (!pipeline->IsDone()) {
        pipeline->TryBuild(true, false); // They are all built at startup, so this is unexpected.
    }
    return pipeline;
}

GraphicsPipeline* PipelineCache::GetCompiledVertexUberPipeline(GraphicsPipeline* pipeline,
                                                               const PipelineInfo& info) {
    if (!fs_uber_compatible) {
        return nullptr;
    }
    // The variant depends on state that's part of the specialized pipeline's key.
    if (!pipeline->stand_in) {
        pipeline->stand_in =
            GetUberPipeline(info, current_shaders, &uber_workers, CurrentUberVariant(info));
    }
    if (!pipeline->stand_in->IsDone()) {
        pipeline->stand_in->TryBuild(false, false);
        return nullptr;
    }
    return pipeline->stand_in->Handle() ? pipeline->stand_in : nullptr;
}

void PipelineCache::PrewarmUberPipelines(const VertexLayout& software_layout) {
    if (!use_ubershaders || !(dynamic_blend || self_blend) ||
        !instance.IsExtendedDynamicStateSupported()) {
        return;
    }
    using VideoCore::PixelFormat;
    constexpr std::array color_formats = {PixelFormat::Invalid, PixelFormat::RGBA8,
                                          PixelFormat::RGB8,    PixelFormat::RGB5A1,
                                          PixelFormat::RGB565,  PixelFormat::RGBA4};
    constexpr std::array depth_formats = {PixelFormat::Invalid, PixelFormat::D16, PixelFormat::D24,
                                          PixelFormat::D24S8};

    // Mirror what a software-vertex draw binds: trivial vertex shader, no geometry shader.
    PipelineInfo info{};
    info.state.shader_ids = {0, 0, 0};
    info.state.vertex_layout = software_layout;
    prewarm_layout = software_layout;
    info.state.blending.logic_op = Pica::FramebufferRegs::LogicOp::Copy;
    info.state.rasterization.topology.Assign(Pica::PipelineRegs::TriangleTopology::List);
    const std::array<Shader*, MAX_SHADER_STAGES> stages = {&trivial_vertex_shader, nullptr,
                                                           nullptr};
    prewarm_start = std::chrono::steady_clock::now();
    prewarm_pending = true;
    std::vector<GraphicsPipeline*>& prewarmed = prewarm_pipelines;
    for (const auto color : color_formats) {
        for (const auto depth : depth_formats) {
            // Shadow map draws have neither. Self-blending has no cheap way to make that pipeline
            // later, so it's included there.
            if (color == PixelFormat::Invalid && depth == PixelFormat::Invalid && !self_blend) {
                continue;
            }
            info.state.attachments.color = color;
            info.state.attachments.depth = depth;
            GraphicsPipeline* pipeline = GetUberPipeline(info, stages, &prewarm_workers);
            if (!pipeline->IsDone()) {
                pipeline->TryBuild(true); // Queued on the prewarm workers.
            }
            prewarmed.push_back(pipeline);
            if (self_blend && use_vs_interpreter) {
                PipelineInfo interp_info = info;
                interp_info.state.shader_ids = {INTERP_VS_ID, 0, 0};
                interp_info.state.vertex_layout = {};
                GraphicsPipeline* interp_pipeline = GetUberPipeline(
                    interp_info, {&interp_vertex_shader, nullptr, nullptr}, &prewarm_workers);
                if (!interp_pipeline->IsDone()) {
                    interp_pipeline->TryBuild(true);
                }
                prewarmed.push_back(interp_pipeline);
                if (use_gs_interpreter) {
                    interp_info.state.shader_ids = {INTERP_GEOMETRY_ID, 0, 0};
                    GraphicsPipeline* gs_pipeline = GetUberPipeline(
                        interp_info, {&geometry_interp_shader, nullptr, nullptr}, &prewarm_workers);
                    if (!gs_pipeline->IsDone()) {
                        gs_pipeline->TryBuild(true);
                    }
                    prewarmed.push_back(gs_pipeline);
                }
            }
            if (libraries) {
                libraries->PrewarmFragment(info.state.attachments, prewarm_workers.Workers());
                if (use_vs_interpreter) {
                    PipelineInfo interp_info = info;
                    interp_info.state.shader_ids = {INTERP_VS_ID, 0, 0};
                    libraries->PrewarmPreRasterization(interp_info, &interp_vertex_shader,
                                                       prewarm_workers.Workers());
                }
            }
        }
    }

    // The compiles run while the game loads (and its CPU code compiles); FinishPrewarm waits
    // for them before the first draw.
}

void PipelineCache::FinishPrewarm(const VideoCore::DiskResourceLoadCallback& callback) {
    if (!prewarm_pending) {
        return;
    }
    prewarm_pending = false;
    // Block until they exist: this is what guarantees software-vertex fallback draws never wait
    // for a compile. Seconds on a cold driver cache; afterwards the driver cache makes it
    // instant.
    const auto wait_start = std::chrono::steady_clock::now();
    const std::size_t total = prewarm_pipelines.size();
    for (std::size_t i = 0; i < total; ++i) {
        if (callback) {
            callback(VideoCore::LoadCallbackStage::Decompile, i, total, "");
        }
        prewarm_pipelines[i]->WaitDone();
    }
    if (libraries) {
        libraries->WaitPrewarm();
    }
    const auto now = std::chrono::steady_clock::now();
    const auto ms = [](auto d) {
        return std::chrono::duration_cast<std::chrono::milliseconds>(d).count();
    };
    LOG_INFO(Render_Vulkan,
             "Prewarmed {} ubershader pipelines in {} ms ({} threads; {} ms of "
             "that spent waiting)",
             prewarm_pipelines.size(), ms(now - prewarm_start), prewarm_threads,
             ms(now - wait_start));
    prewarm_pipelines.clear();
    prewarm_done = true;
}

bool PipelineCache::IsCacheValid(std::span<const u8> data) const {
    if (data.size() < sizeof(vk::PipelineCacheHeaderVersionOne)) {
        LOG_ERROR(Render_Vulkan, "Pipeline cache failed validation: Invalid header");
        return false;
    }

    vk::PipelineCacheHeaderVersionOne header;
    std::memcpy(&header, data.data(), sizeof(header));
    if (header.headerSize < sizeof(header)) {
        LOG_ERROR(Render_Vulkan, "Pipeline cache failed validation: Invalid header length");
        return false;
    }

    if (header.headerVersion != vk::PipelineCacheHeaderVersion::eOne) {
        LOG_ERROR(Render_Vulkan, "Pipeline cache failed validation: Invalid header version");
        return false;
    }

    if (u32 vendor_id = instance.GetVendorID(); header.vendorID != vendor_id) {
        LOG_ERROR(
            Render_Vulkan,
            "Pipeline cache failed validation: Incorrect vendor ID (file: {:#X}, device: {:#X})",
            header.vendorID, vendor_id);
        return false;
    }

    if (u32 device_id = instance.GetDeviceID(); header.deviceID != device_id) {
        LOG_ERROR(
            Render_Vulkan,
            "Pipeline cache failed validation: Incorrect device ID (file: {:#X}, device: {:#X})",
            header.deviceID, device_id);
        return false;
    }

    if (header.pipelineCacheUUID != instance.GetPipelineCacheUUID()) {
        LOG_ERROR(Render_Vulkan, "Pipeline cache failed validation: Incorrect UUID");
        return false;
    }

    return true;
}

bool PipelineCache::EnsureDirectories() const {
    const auto create_dir = [](const std::string& dir) {
        if (!FileUtil::CreateDir(dir)) {
            LOG_ERROR(Render_Vulkan, "Failed to create directory={}", dir);
            return false;
        }

        return true;
    };

    return create_dir(FileUtil::GetUserPath(FileUtil::UserPath::ShaderDir)) &&
           create_dir(GetVulkanDir()) && create_dir(GetPipelineCacheDir()) &&
           create_dir(GetTransferableDir());
}

std::string PipelineCache::GetVulkanDir() const {
    return FileUtil::GetUserPath(FileUtil::UserPath::ShaderDir) + "vulkan" + DIR_SEP;
}

std::string PipelineCache::GetPipelineCacheDir() const {
    return GetVulkanDir() + "pipeline" + DIR_SEP;
}

std::string PipelineCache::GetTransferableDir() const {
    return GetVulkanDir() + DIR_SEP + "transferable";
}

} // namespace Vulkan
