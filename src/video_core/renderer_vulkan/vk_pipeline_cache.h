// Copyright 2023-2026 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <bitset>
#include <chrono>
#include <unordered_set>
#include <vector>

#include "video_core/rasterizer_interface.h"
#include "video_core/renderer_vulkan/vk_graphics_pipeline.h"
#include "video_core/renderer_vulkan/vk_pipeline_library.h"
#include "video_core/renderer_vulkan/vk_resource_pool.h"
#include "video_core/renderer_vulkan/vk_shader_disk_cache.h"
#include "video_core/renderer_vulkan/vk_stream_buffer.h"
#include "video_core/shader/generator/glsl_fs_uber_shader_gen.h"
#include "video_core/shader/generator/pica_fs_config.h"
#include "video_core/shader/generator/profile.h"
#include "video_core/shader/generator/shader_gen.h"

namespace Pica {
struct RegsInternal;
struct ShaderSetup;
} // namespace Pica

namespace Pica::Shader::Generator::GLSL {
struct GeometryInterpreterDraw;
}

namespace Vulkan {

/// Pseudo shader id standing in for the geometry interpreter in pipeline keys.
constexpr u64 INTERP_GEOMETRY_ID = 0x47454F494E545250ULL;

class Instance;
class Scheduler;
class RenderManager;
class DescriptorUpdateQueue;

enum class DescriptorHeapType : u32 {
    Buffer,
    Texture,
    Utility,
};

/**
 * Stores a collection of rasterizer pipelines used during rendering.
 */
class PipelineCache {
    static constexpr u32 NumRasterizerSets = 3;
    static constexpr u32 NumDescriptorHeaps = 3;
    static constexpr u32 NumDynamicOffsets = 5;
    static constexpr u32 NumVertexBindings = 16;

public:
    explicit PipelineCache(const Instance& instance, Scheduler& scheduler,
                           RenderManager& renderpass_cache, DescriptorUpdateQueue& update_queue);
    ~PipelineCache();

    /// Acquires and binds a free descriptor set from the appropriate heap.
    vk::DescriptorSet Acquire(DescriptorHeapType type) {
        const u32 index = static_cast<u32>(type);
        const auto descriptor_set = descriptor_heaps[index].Commit();
        bound_descriptor_sets[index] = descriptor_set;
        return descriptor_set;
    }

    /// Sets the dynamic offset for the uniform buffer at binding
    void UpdateRange(u8 binding, u32 offset) {
        offsets[binding] = offset;
    }

    /// Loads the driver pipeline cache and the disk shader cache
    void LoadCache(const std::atomic_bool& stop_loading = std::atomic_bool{false},
                   const VideoCore::DiskResourceLoadCallback& callback = {});

    /// Switches the driver pipeline cache and the shader disk cache to the specified title
    void SwitchCache(u64 title_id, const std::atomic_bool& stop_loading = std::atomic_bool{false},
                     const VideoCore::DiskResourceLoadCallback& callback = {});

    /// Binds a pipeline using the provided information
    bool BindPipeline(PipelineInfo& info, bool wait_built = false);

    Pica::Shader::Generator::ExtraVSConfig CalcExtraConfig(
        const Pica::Shader::Generator::PicaVSConfig& config);

    /// Binds a PICA decompiled vertex shader
    /// @param binding_offsets Offset in the stream buffer of each of the layout's bindings
    bool UseProgrammableVertexShader(const Pica::RegsInternal& regs, Pica::ShaderSetup& setup,
                                     const VertexLayout& layout,
                                     const std::array<u32, NumVertexBindings>& binding_offsets);

    /// Whether geometry shader draws can go to the geometry interpreter.
    bool UsesGeometryInterpreter() {
        return use_gs_interpreter && geometry_interp_shader.IsDone() &&
               geometry_interp_shader.Handle();
    }

    /**
     * Binds the geometry interpreter (see GLSL::GenerateGeometryInterpreterShader). The program
     * offsets of the draw are filled in here.
     */
    void UseGeometryInterpreter(Pica::Shader::Generator::GLSL::GeometryInterpreterDraw& draw,
                                Pica::ShaderSetup& vs_setup, Pica::ShaderSetup& gs_setup);

    /// Binds a passthrough vertex shader
    void UseTrivialVertexShader();

    /// Binds a PICA decompiled geometry shader
    bool UseFixedGeometryShader(const Pica::RegsInternal& regs);

    /// Binds a passthrough geometry shader
    void UseTrivialGeometryShader();

    /// Binds a fragment shader generated from PICA state
    void UseFragmentShader(const Pica::RegsInternal& regs, const Pica::Shader::UserConfig& user);

    /**
     * Whether the ubershader does its own blending, for drivers that can't change the blend state
     * of a finished pipeline (MoltenVK). One fixed set of pipelines, built at startup, then
     * covers every draw of every game.
     */
    bool UsesSelfBlending() const {
        return self_blend;
    }

    /// Whether the vertex shaders apply the depth range (see Profile::has_vertex_depth_range).
    bool HasVertexDepthRange() const {
        return profile.has_vertex_depth_range;
    }

    /// Hands the draw's blend state to the self-blending ubershader.
    void SetBlendState(const BlendingState& blending);

    /// Whether the bound pipeline reads the pixels below it for the current draw.
    bool ReadsDestination() const {
        return bound_self_blend && blend_reads_destination;
    }

    /**
     * Returns the ubershader configuration of the current fragment state when it changed since
     * the last call, or nullptr. The caller uploads it to the ubershader uniform binding.
     */
    const Pica::Shader::Generator::GLSL::UberFSConfigData* ConsumeUberConfigUpdate(
        bool force = false) {
        if (force) {
            uber_config_dirty = false;
            return &uber_config;
        }
        if (!uber_config_dirty) {
            return nullptr;
        }
        uber_config_dirty = false;
        return &uber_config;
    }

    /// Gets the current program ID
    u64 GetProgramID() const {
        return current_program_id;
    }

    void SetProgramID(u64 program_id) {
        current_program_id = program_id;
    }

    /// Whether draws may fall back to the ubershader / software vertex path while compiling.
    bool UsesUbershaders() const {
        return use_ubershaders;
    }

    /**
     * Starts compiling the software-vertex ubershader pipelines (at startup, on the prewarm
     * pool); FinishPrewarm waits for them.
     */
    void PrewarmUberPipelines(const VertexLayout& software_layout);

    /**
     * Waits for the prewarm started by PrewarmUberPipelines (no-op once done). Called before the
     * driver pipeline cache is replaced and before the first draw.
     */
    void FinishPrewarm(const VideoCore::DiskResourceLoadCallback& callback = nullptr);

    void SetAccurateMul(bool _accurate_mul) {
        profile.enable_accurate_mul = _accurate_mul;
    }

    /// The geometry interpreter's programs (set 0, binding 9).
    vk::Buffer ProgramBuffer() const {
        return program_buffer.Handle();
    }

    /// The buffer the vertex interpreter reads its program from (set 0, binding 7, dynamic).
    vk::Buffer InterpreterBuffer() const {
        return interp_buffer.Handle();
    }

private:
    friend ShaderDiskCache;

    /// Loads the driver pipeline cache
    void LoadDriverPipelineDiskCache(const std::atomic_bool& stop_loading = std::atomic_bool{false},
                                     const VideoCore::DiskResourceLoadCallback& callback = {});

    /// Stores the generated pipeline cache
    void SaveDriverPipelineDiskCache();

    /// Loads the shader disk cache
    void LoadDiskCache(const std::atomic_bool& stop_loading = std::atomic_bool{false},
                       const VideoCore::DiskResourceLoadCallback& callback = {});

    /// Switches the disk cache at runtime to use a different title ID
    void SwitchDiskCache(u64 title_id, const std::atomic_bool& stop_loading,
                         const VideoCore::DiskResourceLoadCallback& callback);

    /// Builds the rasterizer pipeline layout
    void BuildLayout();

    /// Returns true when the disk data can be used by the current driver
    bool IsCacheValid(std::span<const u8> cache_data) const;

    /// Create pipeline cache directories. Returns true on success.
    bool EnsureDirectories() const;

    /// Returns the Vulkan shader directory
    std::string GetVulkanDir() const;

    /// Returns the pipeline cache storage dir
    std::string GetPipelineCacheDir() const;

    /// Returns the transferable shader dir
    std::string GetTransferableDir() const;

    /// Which of the self-blending ubershaders covers the current draw at the lowest cost.
    Pica::Shader::Generator::GLSL::UberVariant CurrentUberVariant(const PipelineInfo& info) const;

    /**
     * Whether the pipeline can draw. If only its quick version can, that replaces it. Otherwise
     * this gets one of them built.
     */
    bool GetReadyPipeline(GraphicsPipeline*& pipeline, const PipelineInfo& info);

    /**
     * Builds the pipeline that the game draws with the most of those that quick ones stand in for,
     * if there is nothing else to do.
     */
    void ReplaceQuickPipeline();

    /// Has the driver read the source code for the quick fragment shaders, in the background.
    void PrewarmConstantShaders();

    /**
     * Returns a pipeline equal to the one described by info, but with the fragment ubershader
     * and the given vertex/geometry stages. With dynamic blend support the pipeline is shared by
     * all blend states (only the logic op, which cannot be dynamic here, stays in the key).
     * A new pipeline is built on worker (default: the uber workers).
     */
    GraphicsPipeline* GetUberPipeline(const PipelineInfo& info,
                                      const std::array<Shader*, MAX_SHADER_STAGES>& stages,
                                      PipelineQueue* queue = nullptr,
                                      Pica::Shader::Generator::GLSL::UberVariant variant = {});

    /**
     * Returns the cheapest finished ubershader pipeline for the current draw. The general variant
     * of these stages must have been built at startup.
     */
    GraphicsPipeline* GetFastestUberPipeline(const PipelineInfo& info,
                                             const std::array<Shader*, MAX_SHADER_STAGES>& stages);

    /**
     * Returns the ubershader pipeline that keeps the draw's compiled vertex shader, or nullptr
     * while it's still compiling. Games use few vertex shaders, so it's usually ready long before
     * a new fragment shader turns up.
     */
    GraphicsPipeline* GetCompiledVertexUberPipeline(GraphicsPipeline* pipeline,
                                                    const PipelineInfo& info);

    /// Returns the word offset of a program in the program buffer, adding it if it's new.
    u32 StoreProgram(Pica::ShaderSetup& setup);

    /// Bumps the ubershader draw counters for the current fragment configuration.
    void CountUberDraw();

    /**
     * A fast-linked pipeline that runs the current draw's vertex program on the vertex
     * interpreter, with the fragment ubershader, after uploading the program for it. nullptr
     * when the interpreter can't draw this (geometry shader, integer attributes, its libraries
     * still building); the caller then uses the software vertex path.
     */
    GraphicsPipeline* GetInterpreterPipeline(const PipelineInfo& info);

private:
    const Instance& instance;
    Scheduler& scheduler;
    RenderManager& renderpass_cache;
    DescriptorUpdateQueue& update_queue;

    Pica::Shader::Profile profile{};
    vk::UniquePipelineCache driver_pipeline_cache;
    vk::UniquePipelineLayout pipeline_layout;
    std::size_t num_worker_threads;
    PipelineQueue pipeline_workers;
    Common::ThreadWorker shader_workers;
    /// Dedicated queue for ubershader pipelines so they never wait behind specialized ones.
    PipelineQueue uber_workers;
    /// Builds the pipelines that replace quick ones, when there is nothing else to do.
    PipelineQueue refine_workers;
    std::vector<GraphicsPipeline*> quick_pipelines; ///< Those waiting for refine_workers
    /**
     * The startup prewarm's own pool: it runs while the game loads, before it runs, so it gets
     * all but two hardware threads (HONEYBEE_PREWARM_THREADS overrides).
     */
    u32 prewarm_threads;
    PipelineQueue prewarm_workers;
    PipelineInfo current_info{};
    GraphicsPipeline* current_pipeline{};
    std::array<DescriptorHeap, NumDescriptorHeaps> descriptor_heaps;
    std::array<vk::DescriptorSet, NumRasterizerSets> bound_descriptor_sets{};
    std::array<u32, NumDynamicOffsets> offsets{};

    std::array<u64, MAX_SHADER_STAGES> shader_hashes;
    std::array<Shader*, MAX_SHADER_STAGES> current_shaders;

    Shader trivial_vertex_shader;

    // Fragment ubershader fallback, used while specialized pipelines compile.
    bool use_ubershaders{};
    bool dynamic_blend{}; ///< Ubershader pipelines use dynamic blend state (EDS3)
    bool self_blend{};    ///< They blend in the shader instead (see UsesSelfBlending)
    bool bound_self_blend{};
    bool blend_reads_destination{};
    s32 self_blend_state{};
    bool prewarm_done{}; ///< Later ubershader pipelines are reported as on-demand
    bool
        prewarm_pending{}; ///< PrewarmUberPipelines queued compiles FinishPrewarm hasn't waited for
    std::vector<GraphicsPipeline*> prewarm_pipelines;
    std::chrono::steady_clock::time_point prewarm_start;
    std::unordered_set<u64> logged_uncovered; ///< FS configs already reported as uncovered
    std::unordered_set<u64> logged_shadow;    ///< FS configs already reported as using shadows
    /// Fast-linked ubershader pipelines for hardware vertex shaders (GPL). Null if unsupported.
    std::unique_ptr<PipelineLibraries> libraries;
    bool force_ubershaders{}; ///< Debug: HONEYBEE_FORCE_UBERSHADER=1 uses it for every draw
    Shader uber_fragment_shader;
    Shader uber_fragment_shader_blend; ///< The self-blending one, for draws with a color buffer
    /// Cheaper ones for draws that don't need everything (see UberVariant).
    std::vector<std::unique_ptr<Shader>> uber_variant_shaders;
    /**
     * The same with the configuration as specialization constants. New surfaces get a shader
     * from these first, so that the driver doesn't have to read source code for each.
     */
    std::vector<std::unique_ptr<Shader>> constant_shaders;
    std::vector<std::unique_ptr<Shader>> constant_prewarm_shaders;
    std::vector<std::unique_ptr<GraphicsPipeline>> constant_prewarm_pipelines;
    VertexLayout prewarm_layout{};
    /**
     * Debug variant without barycentric inputs, for the pipeline-library path
     * (HONEYBEE_GPL_NO_BARYCENTRIC=1).
     */
    Shader uber_fragment_shader_no_bary;
    /**
     * GPU vertex interpreter: draws whose vertex shader (or its pipeline) is still compiling
     * run their PICA program on it instead of going through the software vertex path.
     */
    Shader interp_vertex_shader;
    bool use_vs_interpreter{};
    bool force_vs_interpreter{}; ///< HONEYBEE_FORCE_VS_INTERP=1: every possible draw (testing)
    StreamBuffer interp_buffer;
    /// Runs the vertex and geometry programs of geometry shader draws.
    Shader geometry_interp_shader;
    bool use_gs_interpreter{};
    StreamBuffer program_buffer;
    tsl::robin_map<u64, u32, Common::IdentityHash<u64>> stored_programs;
    /// The current draw's state, kept by UseProgrammableVertexShader for GetInterpreterPipeline.
    const Pica::RegsInternal* interp_regs{};
    Pica::ShaderSetup* interp_setup{};
    const VertexLayout* interp_layout{};
    const std::array<u32, NumVertexBindings>* interp_binding_offsets{};
    u32 interp_refusals_logged{}; ///< Reasons GetInterpreterPipeline already logged
    tsl::robin_map<u64, std::unique_ptr<GraphicsPipeline>, Common::IdentityHash<u64>>
        uber_pipelines;
    u64 last_fs_hash{};
    bool fs_uber_compatible{};
    bool uber_config_dirty{true};
    Pica::Shader::Generator::GLSL::UberFSConfigData uber_config{};

    u64 current_program_id{0};
    std::vector<std::shared_ptr<ShaderDiskCache>> disk_caches;
    std::shared_ptr<ShaderDiskCache> curr_disk_cache{};
};

} // namespace Vulkan
