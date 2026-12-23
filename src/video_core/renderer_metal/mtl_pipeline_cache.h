// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <algorithm>
#include <array>
#include <chrono>
#include <deque>
#include <memory>
#include <mutex>
#include <optional>
#include <unordered_map>
#include <atomic>
#include <unordered_set>
#include <utility>
#include <vector>
#include "video_core/pica/regs_framebuffer.h"
#include "video_core/pica/regs_internal.h"
#include "video_core/pica/regs_rasterizer.h"
#include "video_core/renderer_metal/mtl_common.h"
#include "video_core/renderer_metal/mtl_libraries.h"
#include "video_core/shader/generator/glsl_fs_uber_shader_gen.h"
#include "video_core/shader/generator/pica_fs_config.h"
#include "video_core/shader/generator/profile.h"
#include "video_core/shader/generator/shader_gen.h"

namespace Pica {
struct ShaderSetup;
}

namespace Metal {

/// What a render pipeline is made of besides its shaders.
struct PipelineKey { // No padding: hashed as bytes
    u64 fs_hash = 0;
    VideoCore::PixelFormat color = VideoCore::PixelFormat::Invalid;
    VideoCore::PixelFormat depth = VideoCore::PixelFormat::Invalid;
    u8 blend_enable = 0;
    u8 write_mask = 0; ///< PICA order: red 1, green 2, blue 4, alpha 8
    u8 shadow = 0;
    u8 pad = 0;
    Pica::FramebufferRegs::BlendEquation color_eq{};
    Pica::FramebufferRegs::BlendEquation alpha_eq{};
    Pica::FramebufferRegs::BlendFactor src_color{};
    Pica::FramebufferRegs::BlendFactor dst_color{};
    Pica::FramebufferRegs::BlendFactor src_alpha{};
    Pica::FramebufferRegs::BlendFactor dst_alpha{};
    u32 pad2 = 0;
    u64 vs_hash = 0;     ///< 0: the trivial vertex shader (vertices from the CPU)
    u64 layout_hash = 0; ///< 0: RasterizerAccelerated::HardwareVertex

    bool operator==(const PipelineKey&) const = default;
};

/// How a draw's vertex data reaches the PICA program's input registers (on the GPU path).
struct VertexLayout { // No padding: hashed as bytes
    struct Attribute {
        u8 binding = 0;
        u8 type = 0; ///< Pica::PipelineRegs::VertexAttributeFormat
        u8 size = 0; ///< 1 to 4 components
        u8 pad = 0;
        u32 offset = 0;
    };
    std::array<Attribute, 16> attributes{}; ///< By input register
    std::array<u32, 16> strides{};          ///< By binding; 0: the same data for every vertex
    u32 binding_count = 0;
};

/// The depth and stencil tests, which Metal keeps in an object of their own.
struct DepthStencilKey { // No padding: hashed as bytes
    u8 depth_test = 0; ///< Off means always passing and never writing.
    u8 depth_write = 0;
    u8 stencil_test = 0;
    u8 read_mask = 0;
    u8 write_mask = 0;
    u8 pad[3]{};
    Pica::FramebufferRegs::CompareFunc depth_func{};
    Pica::FramebufferRegs::CompareFunc stencil_func{};
    Pica::FramebufferRegs::StencilAction stencil_fail{};
    Pica::FramebufferRegs::StencilAction depth_fail{};
    Pica::FramebufferRegs::StencilAction depth_pass{};

    bool operator==(const DepthStencilKey&) const = default;
};

/**
 * Compiles the MSL shaders for the PICA's configurations and makes the pipelines that draw with
 * them. While a shader compiles, the ubershader draws in its place.
 */
class PipelineCache {
public:
    PipelineCache(Device& device);
    ~PipelineCache();

    const Pica::Shader::Profile& GetProfile() const {
        return profile;
    }

    /**
     * Selects the fragment shader for the configuration. A new one that the ubershader can stand
     * in for compiles in the background (unless HONEYBEE_METAL_SYNC=1); others compile now.
     */
    void UseFragmentShader(const Pica::Shader::FSConfig& config);

    /**
     * Selects the vertex shader for the PICA's vertex program and the draw's vertex layout. False
     * while it compiles in the background (the draw then goes through the CPU), or if it can't
     * be made.
     */
    bool UseProgrammableVertexShader(const Pica::RegsInternal& regs, Pica::ShaderSetup& setup,
                                     const VertexLayout& layout);

    /**
     * Selects the vertex interpreter, which runs the program UseProgrammableVertexShader was last
     * given, reading the vertices itself. Its configuration, or null if the interpreter isn't
     * there.
     */
    const Pica::Shader::Generator::PicaVSConfig* UseVertexInterpreter();

    bool AccurateMul() const {
        return profile.enable_accurate_mul != 0;
    }

    /// Whether the interpreter wants decoded programs (Jelly).
    bool Jelly() const {
        return jelly;
    }
    bool JellyInputs() const {
        return jelly && jelly_inputs;
    }

    /// Selects the vertex shader for vertices the CPU has processed.
    void UseTrivialVertexShader() {
        current_vs = 0;
        current_layout = 0;
    }

    /// The draw's blending, for the ubershader that blends by itself: the key as SyncDrawState
    /// left it, and the PICA's logic op.
    void SetBlendState(const PipelineKey& key, Pica::FramebufferRegs::LogicOp logic_op);

    /**
     * The pipeline for the selected fragment shader and the rest of the state: the shader's own
     * when it's ready, else the ubershader's. nil if it failed.
     */
    id<MTLRenderPipelineState> GetPipeline(PipelineKey key);

    /// For HONEYBEE_METAL_DRAW_TIMING: the ubershader's index, 100 for a shader compiled from its
    /// own source, 101 for one specialized from Bloom's library, plus 10 if it's lit. With
    /// HONEYBEE_METAL_DRAW_TIMING=2, a lit draw's tag is its lighting setup instead:
    /// 10000 + kind (0 own, 1 Bloom, 2 ubershader) * 1000 + lights * 100 + tables * 10
    /// + 1 if a light has distance attenuation + 2 if one has a spotlight.
    u32 DrawTag() const {
        if (current && timing_setups && current->config.lighting.enable) {
            const auto& lighting = current->config.lighting;
            const u32 kind = using_ubershader ? 2 : current->bloom ? 1 : 0;
            const u32 lights = std::min<u32>(lighting.src_num.Value(), 8);
            u32 tables = 0;
            for (const auto* lut : {&lighting.lut_d0, &lighting.lut_d1, &lighting.lut_fr,
                                    &lighting.lut_rr, &lighting.lut_rg, &lighting.lut_rb}) {
                tables += lut->enable ? 1 : 0;
            }
            u32 atten = 0;
            for (u32 i = 0; i < lights; ++i) {
                atten |= lighting.lights[i].dist_atten_enable ? 1 : 0;
                atten |= lighting.lights[i].spot_atten_enable && lighting.lut_sp.enable ? 2 : 0;
            }
            return 10000 + kind * 1000 + lights * 100 + tables * 10 + atten;
        }
        if (using_ubershader) {
            return last_uber_index;
        }
        if (!current) {
            return 100;
        }
        return (current->bloom ? 101 : 100) + (current->config.lighting.enable ? 10 : 0);
    }

    /// HONEYBEE_METAL_LUT_FILTERED=1: the ubershaders and Bloom read the lighting tables from a
    /// texture with the GPU's filtering (for comparisons; not exact).
    bool LutFiltered() const {
        return lut_filtered;
    }
    /// HONEYBEE_METAL_LUT_TEXEL=1: the same, exact: the entries unfiltered from a texture.
    bool LutTexel() const {
        return lut_texel;
    }
    /// HONEYBEE_METAL_LUT_PACKED=1: exact too, the 3DS's own 24-bit entries in an integer texture.
    bool LutPacked() const {
        return lut_packed;
    }

    /// Whether GetPipeline gave the ubershader's pipeline, which needs UberConfig().
    bool UsingUbershader() const {
        return using_ubershader;
    }

    const Pica::Shader::Generator::GLSL::UberFSConfigData& UberConfig() const {
        return uber_config;
    }

    id<MTLDepthStencilState> GetDepthStencil(const DepthStencilKey& key);

    /// Compiles shaders for many configurations and logs the ones that fail (a test).
    void SelfTest(u32 count);

private:
    struct FragmentShader {
        Pica::Shader::FSConfig config;
        id<MTLFunction> function; ///< nil until it's compiled
        bool reads_destination = false;
        bool compiling = false;
        bool failed = false;
        bool uber_compatible = false;
        bool bloom = false; ///< Specialized from the Bloom library (else its own source)
        Pica::Shader::Generator::GLSL::UberFSConfigData uber{};
    };

    struct Pipeline {
        id<MTLRenderPipelineState> state; ///< nil while it's built, or if it failed
        bool building = false;
    };

    /// Where a function came from, for Petal's pipeline descriptors (which name functions by
    /// library, name and constants rather than taking the function).
    struct FunctionSource {
        id<MTLFunction> function; ///< Kept, so its address isn't reused
        id<MTLLibrary> library;
        NSString* name;
        MTLFunctionConstantValues* constants; ///< Bloom's configuration; nil otherwise
    };

    /// What Metal's compiler threads hand back, picked up on the GPU thread.
    struct Finished {
        std::mutex mutex;
        std::vector<std::pair<u64, id<MTLFunction>>> shaders; ///< nil: failed
        std::vector<std::pair<u64, id<MTLRenderPipelineState>>> pipelines;
        std::vector<std::pair<u32, id<MTLFunction>>> ubershaders;
        std::vector<std::pair<u64, id<MTLFunction>>> vertex_shaders; ///< nil: failed
        std::vector<std::pair<u32, id<MTLLibrary>>> bloom_libraries;
        std::vector<FunctionSource> sources;
        std::vector<std::pair<u64, id<MTLRenderPipelineState>>> petal_bases; ///< nil: failed
        /// Pipelines Petal couldn't specialize: made the usual way instead.
        std::vector<std::pair<u64, PipelineKey>> petal_retries;
        std::vector<id<MTLFunction>> petal_retry_functions;
    };

    struct VertexShader {
        id<MTLFunction> function;
        bool compiling = false;
        bool failed = false;
    };

    static constexpr u32 NumUbershaders =
        static_cast<u32>(Pica::Shader::Generator::GLSL::UberVariant::Count) * 2;
    /// Plus the General ubershader without a depth output (for draws that don't need one, with
    /// and without self-blending), and the one for shadow rendering.
    /// Then the lean ones: lit tiers, simple combiners, lit tiers writing the depth
    /// (Libraries::TierUbershader).
    static constexpr u32 NumUberFunctions = NumUbershaders + 3 + 18;
    static constexpr u32 ShadowUbershader = NumUbershaders + 2;
    static_assert(NumUberFunctions == Libraries::NumUbershaders &&
                  ShadowUbershader == Libraries::ShadowUbershader);

    id<MTLFunction> Compile(const std::string& source, const char* name);
    id<MTLLibrary> CompileLibrary(const std::string& source);
    static MTLCompileOptions* CompileOptions();

    void StartUbershaders();
    void CollectFinished();

public:
    /// On unless HONEYBEE_METAL_QUEEN_WAIT=0: while the frame waits for the GPU, finished builds are
    /// collected and Queen starts the next ones, instead of at the next draw.
    bool QueenWaits() const {
        return queen && queen_wait;
    }
    void CollectWhileWaiting() {
        CollectFinished();
    }

    /// HONEYBEE_METAL_BOOT_WAIT: 0 none, 1 the startup set, 2 every ubershader pipeline. Waits
    /// for that while the game loads, at most 15 s (HONEYBEE_METAL_BOOT_WAIT_MS).
    void FinishStartupWork(const std::atomic_bool& stop);

    /// Whether the current fragment shader reads what's in the color target.
    bool CurrentReadsDestination() const {
        return current_reads_destination;
    }

    /**
     * The game list (HONEYBEE_METAL_GAME_LIST=1): every fragment configuration, vertex program,
     * vertex layout and pipeline the game used goes in a file for the game (by program id); the
     * next time it starts, Queen compiles and builds them all in the background, in the order the
     * game first used them, below anything a draw is waiting on. Call before the loading wait.
     */
    void OpenGameList(u64 program_id);

private:
    void CompileInBackground(u64 hash, const std::string& source, bool vertex = false);
    MTLRenderPipelineDescriptor* Describe(id<MTLFunction> fragment, const PipelineKey& key);
    id<MTLRenderPipelineState> BuildNow(MTLRenderPipelineDescriptor* desc);
    void BuildInBackground(u64 hash, MTLRenderPipelineDescriptor* desc, u64 owner = 0);
    /// A draw's pipeline in the background (Petal's way when it's on); it arrives like
    /// BuildInBackground's.
    void Build(u64 hash, id<MTLFunction> fragment, const PipelineKey& key);
    /// The same, made now.
    id<MTLRenderPipelineState> BuildNowFor(id<MTLFunction> fragment, const PipelineKey& key);

    void Register(id<MTLFunction> function, id<MTLLibrary> library, NSString* name,
                  MTLFunctionConstantValues* constants = nil);
    std::unordered_map<const void*, FunctionSource> sources;

    /**
     * Petal (HONEYBEE_METAL_PETAL=1, Metal 4): a pipeline is compiled once per fragment function,
     * vertex function and vertex layout with its color output left open (format, blending, write
     * mask; Metal 4 pipelines have no depth format), then each draw's output setup is a
     * specialization of it (under a millisecond instead of 50-130 ms).
     */
    bool petal = false;
    /// 1 (default): ubershader pipelines only; 2: every pipeline (HONEYBEE_METAL_PETAL).
    u32 petal_mode = 0;
    id<MTL4Compiler> petal_compiler; ///< For pipelines made now
    /// HONEYBEE_METAL_PETAL_COMPILERS=n (default 4): background compiles take turns among these
    /// (one compiler seemed to work through its jobs one at a time).
    std::vector<id<MTL4Compiler>> petal_compilers;
    std::size_t petal_next = 0;
    id<MTL4Compiler> NextPetalCompiler() {
        return petal_compilers[petal_next++ % petal_compilers.size()];
    }
    /// HONEYBEE_METAL_JELLY=1: the vertex interpreter runs programs decoded once on the CPU
    /// (GLSL::DecodeJellyProgram) instead of decoding every instruction for every vertex.
    /// HONEYBEE_METAL_LEAN_LIGHTING=1: lit draws without bump/tangent maps, shadow or fresnel
    /// (most of them) use lean lit ubershaders and Bloom libraries without that code.
    u32 light_tiers = 0; ///< Bit t-1: lean lit tier t (HONEYBEE_METAL_LEAN_LIGHTING=1, _TIERS)
    /// HONEYBEE_METAL_LEAN_COMBINERS=1: unlit draws whose combiners only replace, modulate and add
    /// use ubershaders with just that.
    bool lean_combiners = false;
    /// On unless HONEYBEE_METAL_LEAN_WBUFFER=0: W-buffered lit draws use the lean lit tiers (those writing
    /// the depth where there's a depth buffer) instead of General.
    bool lean_wbuffer = false;
    /// HONEYBEE_METAL_FS_DEFINES (measuring): defines put before every specialized fragment shader.
    std::string fs_defines;
    std::string FragmentSource(const Pica::Shader::FSConfig& config) const;
    bool UberEnabled(u32 index) const {
        if (index >= Libraries::DepthTierUbershaderBase) {
            return lean_wbuffer &&
                   (light_tiers >> ((index - Libraries::DepthTierUbershaderBase) / 4) & 1) != 0;
        }
        if (index >= Libraries::CombinerUbershaderBase) {
            return lean_combiners;
        }
        if (index >= Libraries::TierUbershaderBase) {
            return (light_tiers >> ((index - Libraries::TierUbershaderBase) / 4) & 1) != 0;
        }
        return true;
    }
    /// The narrowest lean lit ubershader writing the depth that fits a W-buffered draw (else 0).
    u32 DepthTierUber(Pica::Shader::Generator::GLSL::UberVariant variant, bool self_blend,
                      const Pica::Shader::Generator::GLSL::UberFSConfigData& config) const;
    /// The narrowest lean ubershader (else 0) or Bloom library (else ~0) that fits.
    u32 LeanUber(Pica::Shader::Generator::GLSL::UberVariant variant, bool self_blend,
                 const Pica::Shader::Generator::GLSL::UberFSConfigData& config) const;
    u32 LeanBloom(Pica::Shader::Generator::GLSL::UberVariant variant,
                  const Pica::Shader::Generator::GLSL::UberFSConfigData& config) const;
    /**
     * Queen (HONEYBEE_METAL_QUEEN=1): background compiles and pipeline builds wait in one queue and
     * go to Metal a few at a time (HONEYBEE_METAL_QUEEN_LIMIT, default 4), the one worth the most
     * GPU time first: a lit configuration the ubershader draws often before an unlit one, before
     * a vertex program the interpreter covers, before prewarming. Otherwise each goes to Metal the
     * moment a draw asks, in Metal's order.
     */
    bool queen = false;
    std::size_t queen_limit = 4; ///< As many as Metal compiles at once
    enum QueenKind : u32 { QueenFragment, QueenVertex, QueenPipeline, QueenPetalBase };
    struct QueenJob {
        u32 kind;
        u64 hash;
        u64 owner; ///< The fragment shader (or vertex program) it serves; 0 if none
        dispatch_block_t start;
        std::chrono::steady_clock::time_point since;
    };
    std::vector<QueenJob> queen_queue;
    std::unordered_set<u64> queen_running;
    std::unordered_map<u64, u32> queen_draws;    ///< Ubershader draws by fragment shader
    std::unordered_map<u64, u32> queen_vs_draws; ///< Interpreter draws by vertex program
    static u64 QueenId(u32 kind, u64 hash) {
        return hash ^ (u64{kind} * 0x9E3779B97F4A7C15ULL);
    }
    /// urgent: straight to Metal, outside the queue (the startup set: the game's first draws need
    /// it, and nothing else is waiting yet).
    void QueenDispatch(u32 kind, u64 hash, u64 owner, dispatch_block_t start, bool urgent = false);
    void QueenDone(u32 kind, u64 hash);
    void QueenPump();
    double QueenScore(const QueenJob& job) const;
    /// Once per presented frame (from CollectFinished): the frame budget, the game list's builds.
    void QueenFrame();
    /**
     * The frame budget (HONEYBEE_METAL_QUEEN_BUDGET=1): after a frame whose emulation work (not
     * counting waits for the GPU or the frame limiter) took over 80% of a frame's time, only jobs
     * a draw waits on start; prewarming and the game list wait for a frame with room.
     */
    bool queen_budget = false;
    bool queen_tight = false;
    bool queen_wait = false;
    /// HONEYBEE_METAL_QUEEN_VERTEX=n: at most n vertex shaders build at once (default 1, 0: no
    /// limit), so fragment shaders and pipelines don't queue behind them inside Metal.
    u32 queen_vertex_max = 1;
    u32 queen_vertex_running = 0;
    u64 queen_frame_seen = 0;
    u64 queen_last_idle = 0;
    std::chrono::steady_clock::time_point queen_last_frame{};
    // The game list.
    std::FILE* game_list = nullptr;
    bool game_list_loading = false; ///< What it adds now came from the file
    std::unordered_set<u64> foreseen; ///< Fragment and vertex hashes from the file, not drawn yet
    std::vector<PipelineKey> foreseen_pipelines; ///< Built once their shaders are
    std::unordered_set<u64> listed_pipelines;
    void ListRecord(u8 type, const void* data, std::size_t size, const void* extra = nullptr,
                    std::size_t extra_size = 0);
    void AddFragmentShader(const Pica::Shader::FSConfig& config, u64 hash);
    void AddVertexShader(u64 hash, const std::string& source);
    u64 AddVertexLayout(const VertexLayout& layout);
    void BuildForeseen();
    /// Queues a list's records; partial: fragment configurations and pipelines without a vertex
    /// program only (a list from another build, or one shipped with the app). Returns how far the
    /// whole records go.
    std::size_t ReadList(const std::vector<u8>& data, bool partial, std::array<u32, 4>& counts);
    bool jelly = false;
    bool jelly_inputs = false; ///< HONEYBEE_METAL_JELLY_INPUTS=1: only the inputs it reads
    bool jelly_select = false; ///< HONEYBEE_METAL_JELLY_SELECT=1: registers out of memory
    /// HONEYBEE_METAL_INTERP_ALWAYS=1: no vertex program compiles, the interpreter draws all.
    bool interpreter_always = false;
    struct PetalWaiter {
        u64 hash;
        PipelineKey key;
        id<MTLFunction> fragment;
    };
    struct PetalBase {
        id<MTLRenderPipelineState> state;
        MTL4RenderPipelineDescriptor* desc;
        bool building = false;
        bool failed = false;
        std::vector<PetalWaiter> waiting;
    };
    std::unordered_map<u64, PetalBase> petal_bases;
    /// Petal's open pipeline for a draw, with its hash; nil if a function's source is unknown.
    MTL4RenderPipelineDescriptor* DescribePetal(id<MTLFunction> fragment, const PipelineKey& key,
                                                u64& base_hash, bool& color);
    void SetPetalOutput(MTL4RenderPipelineDescriptor* desc, const PipelineKey& key);
    void PetalSpecialize(const PetalBase& base, const PetalWaiter& waiter);
    void PetalFallback(const PetalWaiter& waiter);
    /// With Petal, a Bloom configuration isn't specialized on its own: its pipeline's compile
    /// does that. Until then its "function" is a stand-in naming library and constants.
    id<MTLFunction> PetalBloomHandle(const FragmentShader& shader, id<MTLLibrary> library);
    /// A real function for the usual pipeline path (a stand-in specialized now).
    id<MTLFunction> LegacyFunction(id<MTLFunction> fragment);
    std::unordered_map<const void*, id<MTLFunction>> petal_legacy; ///< Stand-in -> specialized
    void CountDrawPipeline(u64 hash);
    /// The key of the ubershader's pipeline for a draw; false if that ubershader isn't compiled.
    /// @param fixed_blend The pipeline blends and masks (fixed function), not the shader.
    bool UberKey(const PipelineKey& key, PipelineKey& uber_key, __strong id<MTLFunction>& function,
                 bool fixed_blend = false, bool lean = true) const;
    /// The library the build compiled from this source ahead of time, or nil.
    id<MTLLibrary> Prebuilt(const std::string& name, const std::string& source);
    bool use_prebuilt = true; ///< HONEYBEE_METAL_PREBUILT=0: compiles every library at startup
    u32 prebuilt_count = 0;

    void LogUberDraw(const PipelineKey& key, const PipelineKey& uber_key) const;
    /// The ubershader's pipeline; if it isn't made yet, made now, or with wait false started in
    /// the background (nil until it's done).
    id<MTLRenderPipelineState> GetUberPipeline(const PipelineKey& key, bool wait);
    /// Compiles the selected shader and its pipeline now, while the game waits.
    id<MTLRenderPipelineState> WaitForShader(PipelineKey key);

    Device& device;
    Pica::Shader::Profile profile{};
    MTLVertexDescriptor* vertex_descriptor;
    id<MTLFunction> vertex_function;
    std::shared_ptr<Finished> finished;
    std::unordered_map<u64, FragmentShader> fragment_shaders;
    std::unordered_map<u64, Pipeline> pipelines;
    std::unordered_map<u64, id<MTLDepthStencilState>> depth_stencil_states;
    std::unordered_map<u64, VertexShader> vertex_shaders;
    std::unordered_map<u64, MTLVertexDescriptor*> vertex_layouts;
    u64 current_vs = 0;
    u64 current_layout = 0;
    std::optional<Pica::Shader::Generator::PicaVSConfig> vs_config; ///< Of the last program
    bool interpreter_prewarmed = false;

    /// Starts the pipelines most draws will want with an ubershader and a vertex shader.
    void PrewarmUber(u32 index, u64 vs_hash);
    /// Then the targets fewer draws use: other color formats, with and without depth, and depth
    /// alone. Each pipeline takes Metal 70-220 ms to make, which a draw that needs it would
    /// otherwise wait for; they're made a few at a time (PumpUberRest).
    void QueueUberRest();
    void PumpUberRest();
    void Prewarm(const PipelineKey& key, u32 index);
    std::unordered_set<u64> prewarming; ///< The first ones, until they're made
    bool rest_prewarmed = false;
    std::deque<std::pair<PipelineKey, u32>> rest_queue; ///< Key, ubershader index
    std::unordered_set<u64> rest_in_flight;
    std::size_t rest_total = 0;
    std::size_t compiles_in_flight = 0; ///< Shaders compiling or specializing in the background
    /// HONEYBEE_METAL_VS_ORDER=1: a scene's new vertex programs compile after its fragment
    /// shaders and pipelines (or after a second at most), the interpreter covering them meanwhile.
    /// Off: on Dark Moon it halved ubershader draws but only cheap unlit ones, and the longer
    /// interpreter stretch doubled the frames over 40 ms.
    bool defer_vertex = false;
    std::size_t fragment_jobs = 0;      ///< Fragment shaders compiling or specializing
    std::size_t draw_pipeline_jobs = 0; ///< Pipelines being made for draws (not prewarming)
    struct DeferredVertex {
        u64 hash;
        std::string source;
        std::chrono::steady_clock::time_point since;
    };
    std::deque<DeferredVertex> deferred_vertex;
    bool InterpreterReady() const;
    void StartDeferredVertex();
    bool async_shaders = false; ///< Vertex shaders compile in the background
    std::array<id<MTLFunction>, NumUberFunctions> ubershaders;
    /// Bloom: the ubershader with its configuration in function constants, by variant (without
    /// self-blending). A configuration's own shader is this specialized, not compiled.
    std::array<id<MTLLibrary>, Libraries::NumBloomLibraries> bloom_libraries;
    bool use_bloom = true;
    bool startup_logged = false;
    bool rest_done = false; ///< The queued ubershader pipelines (QueueUberRest) are all made
    std::chrono::steady_clock::time_point created = std::chrono::steady_clock::now();
    /// HONEYBEE_METAL_SLOW_LOG=1: when each background compile and build began, to log how long
    /// it took and what else was waiting
    using Started = std::unordered_map<u64, std::chrono::steady_clock::time_point>;
    Started started_fs;
    Started started_vs;
    Started started_pipelines;
    void LogReady(Started& started, u64 hash, const char* what);

    /// Makes the shader for a configuration from the Bloom library, in the background.
    void SpecializeInBackground(u64 hash, const FragmentShader& shader, id<MTLLibrary> library);
    FragmentShader* current = nullptr;
    std::optional<FragmentShader> current_storage; ///< For SelfTest
    u64 current_hash = 0;
    bool current_reads_destination = false;

    bool use_ubershaders = false;
    bool force_ubershaders = false; ///< HONEYBEE_FORCE_UBERSHADER=1: for every draw it can do
    bool uber_general = false; ///< HONEYBEE_METAL_UBER_GENERAL=1: the General variant when it can
    bool uber_log = false;     ///< HONEYBEE_METAL_UBER_LOG=1: logs each new ubershader draw setup
    bool timing_setups = false; ///< HONEYBEE_METAL_DRAW_TIMING=2: lit draws tagged by setup
    bool lut_filtered = false;
    bool lut_texel = false;
    bool lut_packed = false;
    std::unordered_set<u64> uber_logged;
    bool using_ubershader = false;
    u32 last_uber_index = 0;
    bool uber_self_blend = false;
    bool uber_logic_op = false; ///< A logic op only the shader can do
    bool uber_fixed_blend = true;
    /// HONEYBEE_METAL_UBER_DEFINES=A,B: defines for the ubershaders' sources (the EXP_ ones
    /// measure what parts cost, with wrong pictures)
    std::string uber_defines; ///< HONEYBEE_METAL_UBER_FIXED_BLEND=0: always self-blending
    s32 self_blend_state = 0;
    Pica::Shader::Generator::GLSL::UberFSConfigData uber_config{};
};

} // namespace Metal
