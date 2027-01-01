// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#pragma once

#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <optional>
#include <unordered_map>
#include <unordered_set>
#include <utility>
#include <vector>
#include "video_core/pica/regs_framebuffer.h"
#include "video_core/pica/regs_internal.h"
#include "video_core/pica/regs_rasterizer.h"
#include "video_core/renderer_metal/mtl_common.h"
#include "video_core/renderer_metal/mtl_libraries.h"
#include "video_core/renderer_metal/mtl_shader_list.h"
#include "video_core/shader/generator/glsl_fs_uber_shader_gen.h"
#include "video_core/shader/generator/msl_pollen.h"
#include "video_core/shader/generator/pica_fs_config.h"
#include "video_core/shader/generator/profile.h"
#include "video_core/shader/generator/shader_gen.h"

namespace Pica {
struct ShaderSetup;
}

namespace Metal {

/// The depth and stencil tests, which Metal keeps in an object of their own.
struct DepthStencilKey { // No padding: hashed as bytes
    u8 depth_test = 0;   ///< Off means always passing and never writing.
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
    /// fs_hash of the ubershaders' pipelines, plus the ubershader's index
    static constexpr u64 UberHashBase = 0x55424552'00000000ULL;

public:
    PipelineCache();
    ~PipelineCache();

    const Pica::Shader::Profile& GetProfile() const {
        return profile;
    }

    /// Whether the shaders that loading makes are there
    bool IsReady() const {
        return startup_ready;
    }
    /// Whether everything that every game needs is there: the ubershaders with all their pipelines
    bool IsPrepared() const {
        return !use_ubershaders || (rest_done && HasReadyPollen());
    }
    /// Makes all of Pollen's ready shaders that aren't there, once what every game needs is.
    void PrepareEverything();
    /// Leaves out what of it hasn't been started.
    void StopPreparing();
    /// Loads Pollen's blocks as they come with the app.
    void LoadBlocks();
    /// Finishes Pollen's blocks for this device, until that's done or stop says so.
    void PrepareBlocks(const std::function<bool()>& stop);
    /// Whether that's still to do
    bool WantsBlocks() const;
    /// How much of everything is made, from 0 to 1
    double Prepared() const;
    /// No game waits for shaders, so what every game needs may use everything there is.
    void SetAlone(bool alone_) {
        alone = alone_;
    }
    /// Whether the current fragment configuration was first drawn just before this frame, or in it
    bool IsNew(u64 frame);
    /// Draws a little with an ubershader, unseen, and with some of Pollen's shaders and blocks, to
    /// see how fast this GPU is with them. What comes out is kept: a device does it once.
    void MeasureCosts(const std::function<bool()>& stop, bool only_ubershader = false);
    /// Whether that's still to do
    bool WantsCosts() const {
        return use_pollen && !costs_known;
    }
    /// Milliseconds per million pixels, 0 if it isn't known
    double UbershaderTime() const {
        return uber_time;
    }
    /// What belongs to the game that drew with it, but not its shaders
    void ForgetGame();
    std::size_t NumShaders() const {
        return fragment_shaders.size() + vertex_shaders.size();
    }

    /// See VideoCore::RasterizerInterface.
    void StartShaderList();
    void SaveShaderList(const std::string& path, const std::atomic_bool& stop);
    void LoadShaderList(const std::string& path);

    /// Whether a material can be made ahead without a draw's shader waiting for it.
    bool HasRoomForLater() const {
        return queen_queue.empty() && queen_running.size() == queen_later.size() && !loading;
    }
    /// Makes the shader for a configuration's material ahead of any draw with it.
    void PrepareMaterial(const Pica::Shader::FSConfig& config);
    /// Joins Pollen's shader for a configuration that no draw has yet, if no ready one fits.
    void PreparePollen(const Pica::Shader::FSConfig& config);
    /// Whether one of those is still being joined
    bool IsPreparingPollen() const {
        return joining_ahead != 0;
    }
    /**
     * Starts what a draw that was sent, but isn't drawn yet, will need. Between draws only.
     * @param key What it's drawn to and how
     * @param arrays Its vertex program can run on the GPU.
     */
    void PrepareDraw(const Pica::Shader::FSConfig& config, PipelineKey key,
                     Pica::FramebufferRegs::LogicOp logic_op, bool arrays);
    /// After those: starts the game's own shaders, if nothing comes before them.
    void ReleaseQueen() {
        if (std::exchange(queen_held, false)) {
            QueenPump();
        }
    }

    /// Whether the last ubershader's stencil test comes before its work, so what fails that costs
    /// nothing: not if it can discard pixels or writes the depth.
    bool UbershaderTestsFirst() const {
        return using_pollen ? using_pollen->tests_first
                            : Libraries::UbershaderTestsFirst(uber_given);
    }
    bool UsesPollen() const {
        return use_pollen;
    }
    /// Whether the last pipeline's shader leaves out pixels by itself, in blocks of 8x8: those of
    /// Pollen that don't test first
    bool LeavesOutItself() const {
        return using_pollen && !using_pollen->tests_first && !using_pollen->finish.shadow;
    }
    /// The part of the work that's left after halving the pixels that often
    double ShareLeft(u32 halvings, bool by_itself) const {
        const double drawn = 1.0 / static_cast<double>(1u << halvings);
        return by_itself ? drawn + (1.0 - drawn) * costs.left_out : drawn;
    }

    /**
     * Selects the fragment shader for the configuration. A new one that the ubershader can stand
     * in for compiles in the background; others compile now.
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

    /// Whether GetPipeline gives the selected fragment shader's own pipeline now. If not, it's
    /// started.
    bool HasOwnPipeline(PipelineKey key);

    /// Whether GetPipeline gave a pipeline that needs UberConfig(): the ubershader's, one's for a
    /// shape of layers or the material's.
    bool UsingUberConfig() const {
        return using_ubershader || using_material || using_shape || using_pollen;
    }
    /**
     * After GetPipeline gave an ubershader's pipeline for a draw without a depth buffer: the same
     * for a pass that has BlitHelper::MarksFor's in its place. nil until it's made.
     */
    id<MTLRenderPipelineState> GetMarkedPipeline(PipelineKey key);
    /// The shape of layers (MSL::GetLayer) it's the ready-made shader for, quicker than the others
    std::optional<u32> UsingShape() const {
        return using_shape;
    }
    /// The mini shader of the last pipeline, which takes its own numbers for the color stages, and
    /// 0 or something that's different for each of them.
    const Pica::Shader::Generator::MSL::Pollen::Mini* UsingPollen(u64& hash) const {
        hash = using_pollen ? using_pollen->hash : 0;
        return using_pollen ? &using_pollen->mini : nullptr;
    }
    /// A pipeline that calls Pollen's blocks, for one mini shader and output
    struct Called {
        id<MTLRenderPipelineState> state;     ///< nil: it's being made, or can't be
        id<MTLVisibleFunctionTable> table;    ///< Only with the blocks it calls
        Pica::Shader::Generator::MSL::Pollen::BlockCalls calls{}; ///< With places in that table
        double share = 0.0; ///< What the calls add to its mini shader's
        std::shared_ptr<Called> soon;      ///< While it's being made: what it will be,
        dispatch_semaphore_t done = nil;   ///< once this says so.
    };
    /// What the last pipeline calls, null if it calls no blocks
    const Called* UsingCalled() const {
        return using_called;
    }
    /// What a pixel costs with the last pipeline's ubershader, as a share of the wide ones'. 0 if
    /// it's the game's own shader or the material's.
    double UbershaderShare() const {
        return using_called       ? using_pollen->share + using_called->share
               : using_pollen     ? using_pollen->share
               : using_shape      ? Libraries::ShapeShare(*using_shape)
               : using_ubershader ? 1.0
                                  : 0.0;
    }
    /// Notes that for the last configuration, for LastShare.
    void NoteShare() {
        if (current) {
            current->last_share = UbershaderShare();
        }
    }
    struct Known {
        double share;
        bool is_new; ///< As IsNew
    };
    /// UbershaderShare when a configuration was last drawn with, nothing if that never happened
    /// and its own shader isn't there
    std::optional<Known> LastShare(const Pica::Shader::FSConfig& config, u64 frame) const;
    /// UbershaderShare as it will be for one that was never drawn, if a ready mini shader draws it
    std::optional<double> ExpectedShare(const Pica::Shader::FSConfig& config, bool has_depth);

    /// How the last pipeline's mini shader came to the draw, for tests
    const char* PollenKind() const {
        return !using_pollen             ? ""
               : using_called             ? "pollen blocks"
               : using_pollen->self_blend ? "pollen blends"
               : pollen_fits             ? "pollen"
                                         : "pollen bigger";
    }
    /// The ubershader of the last pipeline given for one
    u32 GivenUbershader() const {
        return uber_given;
    }
    /// How many background compiles and pipelines wait for their turn
    std::size_t QueenWaiting() const {
        return queen_queue.size();
    }
    bool UsingUbershader() const {
        return using_ubershader;
    }
    bool UsingMaterial() const {
        return using_material;
    }

    /// Changes when shaders or pipelines arrived, so a draw may get a better one than the last.
    u64 Arrivals() {
        CollectFinished();
        return arrivals;
    }
    /// The last draw's pipeline draws once more.
    void CountRepeat() {
        if (using_ubershader || using_pollen) {
            CountUberDraw();
        }
    }

    const Pica::Shader::Generator::GLSL::UberFSConfigData& UberConfig() const {
        return uber_config;
    }

    id<MTLDepthStencilState> GetDepthStencil(const DepthStencilKey& key);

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
        u64 material = 0; ///< Its material's shader, 0 if it has none
        std::optional<u64> first_frame; ///< See IsNew
        std::optional<double> last_share; ///< UbershaderShare of its last draw
        std::array<std::optional<u64>, 2> pollen; ///< Its PollenShader, without and with depth
        /// The ready ones for the same, each without and with a color target, then the one that
        /// blends by itself
        struct Ready {
            u64 hash = 0;      ///< 0 if there's none
            bool fits = false; ///< It does no more than the draws need.
        };
        std::array<std::array<Ready, 3>, 2> pollen_ready{};
        /// Pollen::Needed, without and with a color target. Known once one of `pollen` is.
        std::array<Pica::Shader::Generator::GLSL::UberFSConfigData, 2> pollen_configs{};
        Pica::Shader::Generator::MSL::Layer layer{};
        u32 light_tier = 0;        ///< MSL::UberLightingTier
        bool stages_ready = false; ///< MSL::StagesReady
        /// Pipelines its draws asked for while it's compiled: they're started once it's there.
        std::vector<PipelineKey> wanted;
    };

    /**
     * Bloom's shader for a material: how colors and light are worked out is fixed, and it reads
     * the rest like the ubershader (MSL::ClearSceneSettings, ClearDrawSettings). New draws mostly
     * bring known materials with other lights, fog, textures or tests, so they have this one until
     * their own is made. Its open pipelines are made ahead, so any draw soon has one.
     */
    struct Material {
        Pica::Shader::Generator::GLSL::UberFSConfigData uber{};
        id<MTLFunction> function; ///< nil until it's specialized
        bool failed = false;
        u32 shaders = 0;               ///< Configurations that are this material
        std::vector<PipelineKey> keys; ///< Pipelines its draws needed before it was there
    };

    /**
     * Pollen: a shader joined from pieces that were compiled ahead of time, for what a
     * configuration's color stages and lights come to (MSL::Pollen). It draws first, until the
     * configuration's own shader is there. Many configurations are the same one.
     */
    struct PollenShader {
        u64 hash = 0;
        Pica::Shader::Generator::MSL::Pollen::Mini mini{};
        u32 frame = 0;
        std::vector<std::pair<id<MTLLibrary>, NSString*>> linked; ///< What its frame calls
        bool joining = false;
        bool holds_queen = false; ///< A draw waits for it: see PipelineCache::joining.
        bool failed = false;
        bool ready = false; ///< Made at the start (Pollen::ReadyMinis), before any draw
        Pica::Shader::Generator::MSL::Pollen::Finish finish{};
        bool self_blend = false;  ///< It blends and masks its color, whatever a draw wants.
        bool tests_first = false; ///< See UbershaderTestsFirst
        double share = 0.0;       ///< See UbershaderShare
        id<MTLFunction> whole; ///< If it isn't joined, but came whole with the app
        /// Its PetalBases (ReadyBase), if it's ready or joined; 0 if there's none
        std::array<u64, 4> ready_bases{};
        std::vector<u64> ready_pipelines; ///< If it's ready, those that had to be made here
        std::vector<PipelineKey> keys; ///< Pipelines its draws needed before it was there
        // If it's joined, how long that took
        std::chrono::steady_clock::time_point wanted_since{};
        double joined_ms = 0.0;
        bool drawn = false;
    };

    struct Pipeline {
        id<MTLRenderPipelineState> state; ///< nil while it's built, or if it failed
        bool building = false;
    };

    /// Where an ubershader or vertex function came from, for Petal's pipeline descriptors (which
    /// name functions by library and name rather than taking the function).
    struct FunctionSource {
        id<MTLFunction> function; ///< Kept, so its address isn't reused
        id<MTLLibrary> library;
        NSString* name;
        MTLFunctionConstantValues* constants = nil; ///< If it's specialized
    };

    /// A draw's pipeline waiting for the open one Petal makes it from.
    struct PetalWaiter {
        u64 hash;
        PipelineKey key;
        id<MTLFunction> fragment;
    };

    /// What Metal's compiler threads hand back, picked up on the GPU thread.
    struct Finished {
        std::mutex mutex;
        std::vector<std::pair<u64, id<MTLFunction>>> shaders; ///< nil: failed
        std::vector<std::pair<u64, id<MTLRenderPipelineState>>> pipelines;
        std::vector<std::pair<u32, id<MTLFunction>>> ubershaders;
        std::vector<std::pair<u64, id<MTLFunction>>> vertex_shaders; ///< nil: failed
        std::vector<std::pair<u32, id<MTLLibrary>>> bloom_libraries;
        std::vector<std::pair<u32, id<MTLLibrary>>> pollen_libraries;
        std::vector<std::pair<u64, id<MTLLibrary>>> pollen_joined; ///< nil: failed
        std::vector<std::pair<u64, Called>> called;
        std::vector<FunctionSource> sources;
        std::vector<std::pair<u64, id<MTLRenderPipelineState>>> petal_bases; ///< nil: failed
        /// Pipelines Petal couldn't specialize: made the usual way instead.
        std::vector<PetalWaiter> petal_retries;
        /// The open pipelines of Pollen's ready shaders that came with the app, once all have been
        /// looked for
        std::vector<std::pair<u64, id<MTLRenderPipelineState>>> ready_bases;
        bool ready_found = false;
        bool ready_finished = false;
        /// For PrepareEverything
        std::atomic_size_t prepared{};
        std::atomic_bool stop_preparing{};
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
    /// Then the lean ones: lit tiers, ready stages, lit tiers and unlit writing the depth
    /// (Libraries::TierUbershader), those for plain layers and for each shape of layers.
    static constexpr u32 NumUberFunctions =
        NumUbershaders + 3 + 34 + Pica::Shader::Generator::MSL::NumLayerShapes * 2;
    static constexpr u32 ShadowUbershader = NumUbershaders + 2;
    static_assert(NumUberFunctions == Libraries::NumUbershaders &&
                  ShadowUbershader == Libraries::ShadowUbershader);

    /// Compiles a vertex or fragment shader now, while the game waits.
    id<MTLFunction> Compile(const std::string& source, bool vertex);
    static MTLCompileOptions* CompileOptions();

    void StartUbershaders();
    void CollectFinished();

public:
    /// Whether something compiles, or waits for its turn to
    bool IsCompiling() const {
        return !queen_running.empty() || !queen_queue.empty();
    }
    /// Whether W-buffered draws get lean shaders, and none of the depth work when nothing uses it.
    bool LeanDepth() const {
        return lean_depth;
    }
    /// While the frame waits for the GPU: collects finished builds and starts the next ones,
    /// instead of at the next draw.
    void CollectWhileWaiting() {
        CollectFinished();
    }

    /// Waits, while the game loads, until every ubershader pipeline is made and those of the list
    /// that LoadShaderList got (StartupWait at most).
    void FinishStartupWork(const std::atomic_bool& stop,
                           const std::function<void(std::size_t, std::size_t)>& progress);

    /// Whether the current fragment shader reads what's in the color target.
    bool CurrentReadsDestination() const {
        return current_reads_destination;
    }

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
     * Petal (Metal 4): an ubershader's pipeline is compiled once per fragment function, vertex
     * function and vertex layout with its color output left open (format, blending, write mask;
     * Metal 4 pipelines have no depth format), then each draw's output setup is a specialization
     * of it, which is far quicker than compiling it again.
     */
    bool petal = false;
    id<MTL4Compiler> petal_compiler; ///< For pipelines made now
    /// The open pipelines the build finished for this GPU, nil where there are none
    Archives finished_pipelines{};
    static_assert(std::tuple_size_v<Archives> == Libraries::FinishedGroups.size());
    u32 finished_found = 0;
    u32 finished_missing = 0;
    /// Takes an open pipeline from those, if it's one they should have.
    struct PetalBase;
    void TakeFinished(PetalBase& base, MTL4RenderPipelineDescriptor* desc, const PipelineKey& key);
    /// For tests: notes every pipeline's description (HONEYBEE_PIPELINE_SCRIPT=<file>)
    id<MTL4PipelineDataSetSerializer> petal_script;
    void SavePipelineScript();
    /// Background compiles take turns among these, one for each that Metal does at once: each works
    /// through its jobs one at a time.
    std::vector<id<MTL4Compiler>> petal_compilers;
    std::size_t petal_next = 0;
    id<MTL4Compiler> NextPetalCompiler() {
        return petal_compilers[petal_next++ % petal_compilers.size()];
    }

    struct PetalBase {
        id<MTLRenderPipelineState> state;
        MTL4RenderPipelineDescriptor* desc;
        bool building = false;
        bool failed = false;
        std::vector<PetalWaiter> waiting;
    };
    std::unordered_map<u64, PetalBase> petal_bases;
    /// Petal's open pipeline for a draw, with its hash; nil if it isn't an ubershader's.
    MTL4RenderPipelineDescriptor* DescribePetal(id<MTLFunction> fragment, const PipelineKey& key,
                                                u64& base_hash, bool& color);
    void SetPetalOutput(MTL4RenderPipelineDescriptor* desc, const PipelineKey& key);
    void PetalSpecialize(const PetalBase& base, const PetalWaiter& waiter);
    void PetalFallback(const PetalWaiter& waiter);

    std::string FragmentSource(const Pica::Shader::FSConfig& config) const;
    /// The lean lit tier (1 or 2) of Bloom that fits a draw of this variant, 0 if none does.
    static u32 LeanTier(Pica::Shader::Generator::GLSL::UberVariant variant,
                        const Pica::Shader::Generator::GLSL::UberFSConfigData& config);
    /// The lean variant for a W-buffered draw that only its depth makes General (else General).
    Pica::Shader::Generator::GLSL::UberVariant LeanDepthVariant(
        const Pica::Shader::Generator::GLSL::UberFSConfigData& uber, bool self_blend) const;
    /// The lean ubershader writing the depth that fits a W-buffered draw (else 0).
    u32 LeanDepthUber(Pica::Shader::Generator::GLSL::UberVariant variant, bool self_blend,
                      const FragmentShader& shader) const;
    /// The lean ubershader (else 0) or Bloom library (else ~0) that fits.
    static u32 LeanUber(Pica::Shader::Generator::GLSL::UberVariant variant, bool self_blend,
                        const FragmentShader& shader);
    static u32 LeanBloom(Pica::Shader::Generator::GLSL::UberVariant variant,
                         const Pica::Shader::Generator::GLSL::UberFSConfigData& config);

    /**
     * Queen: background compiles and pipeline builds wait in one queue and go to Metal a few at a
     * time, the one worth the most GPU time first: a lit configuration the ubershader draws often
     * before an unlit one, before a vertex program the interpreter covers, before prewarming,
     * before materials that nothing draws with yet.
     */
    std::size_t queen_limit = 4; ///< As many as Metal compiles at once on this device
    /// Vertex shaders at once, so fragment shaders and pipelines don't queue behind them in Metal.
    static constexpr u32 QueenVertexLimit = 1;
    /// Jobs for later at once, so one for a draw never waits for all of them.
    std::size_t queen_later_limit = 2;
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
    std::unordered_set<u64> queen_later; ///< Those running for a material nothing draws with
    u32 queen_vertex_running = 0;
    u64 arrivals = 0;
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
    /// From when a draw brings something new until it's known whether Pollen has to make something
    /// for it. That comes first: it takes several times as long next to other compiles.
    bool queen_held = false;
    double QueenScore(const QueenJob& job) const;
    /// Whether it's for a material that no draw waits for.
    bool IsForLater(const QueenJob& job) const;

    void CountUberDraw();
    /// The Bloom library that fits a configuration.
    u32 BloomIndex(const Pica::Shader::FSConfig& config,
                   const Pica::Shader::Generator::GLSL::UberFSConfigData& uber) const;
    void AddFragmentShader(const Pica::Shader::FSConfig& config, u64 hash);
    /// The hash of the material a configuration is, new or known; 0 if it can't be split.
    u64 AddMaterial(const Pica::Shader::Generator::GLSL::UberFSConfigData& config,
                    u32 bloom_index);
    /// The pipeline with the current shader's material, nil while it's made (which this starts).
    id<MTLRenderPipelineState> GetMaterialPipeline(PipelineKey key);
    /// Loads what Pollen's shaders are joined from.
    void StartPollen();
    /// The current shader's PollenShader, 0 if there's none for it.
    u64 PollenOf(bool has_depth);
    /// Joins a shader and makes its open pipeline for a draw.
    /// @param ahead No draw needs it yet.
    void JoinPollen(PollenShader& shader, const PipelineKey& key, bool ahead = false);
    /// Starts those to have from the start, once their parts are loaded.
    void StartReadyPollen();
    /// Makes what didn't come finished with the app, if draws need it often.
    void CompileReadyPollen();
    /// The place of a ready shader's open pipeline for a draw in its ready_bases. nullopt if it's
    /// for another vertex program.
    static std::optional<u32> ReadyBase(const PipelineKey& key);
    /// The ready shader that can draw the current configuration, if its open pipeline for these
    /// vertices is there
    /// @param fits Whether it does no more than the draw needs
    PollenShader* FindReadyPollen(const PipelineKey& key, bool self_blend, bool* fits = nullptr);
    /// The pipeline with that, nil if its output isn't finished yet (which this starts).
    /// @param is_drawn A draw needs it now, so it can wait a little.
    id<MTLRenderPipelineState> GetReadyPollen(PipelineKey key, PollenShader& shader,
                                              bool is_drawn = true);
    /// The same with one joined for the current shader, nil while it's made (which this starts).
    id<MTLRenderPipelineState> GetJoinedPollen(PipelineKey key);
    /// The same, but one that calls blocks. That's there almost at once, but slower to draw with
    /// than a joined one.
    /// @param is_drawn Or it's only started, for a draw that's still to come.
    id<MTLRenderPipelineState> GetCalledPollen(PipelineKey key, bool is_drawn = true);
    /// The open pipeline of a shader that calls blocks
    /// @param single It's for a single call, which is quicker when it's known.
    MTL4RenderPipelineDescriptor* DescribeCaller(u32 frame, bool interpreted, bool single);
    /// All of them, still without outputs
    NSArray<MTL4RenderPipelineDescriptor*>* DescribeCallers();
    /// What draws do with their colors, each in a description with nothing else
    NSArray<MTL4RenderPipelineDescriptor*>* DescribeOutputs(bool rare);
    /// Has what most called blocks need loaded, once it's there, before a draw asks for it.
    void WarmUpCalls();
    bool calls_warm = false;
    /// What all open pipelines have in common
    static void DescribeOpen(MTL4RenderPipelineDescriptor* desc, MTLVertexDescriptor* layout,
                             bool color);
    std::unordered_map<u64, Called> called;
    /// What it takes to make one
    struct CalledPlan {
        Pica::Shader::Generator::MSL::Pollen::BlockCalls calls{};
        std::vector<u32> blocks; ///< For its table
        MTL4RenderPipelineDescriptor* desc;
        MTL4RenderPipelineDescriptor* output; ///< With the draw's output
    };
    /// Nothing if blocks can't draw it
    std::optional<CalledPlan> PlanCalled(const Pica::Shader::Generator::MSL::Pollen::Mini& mini,
                                         u32 frame, const PipelineKey& key);
    /// From any thread. Without a state if it fails
    static Called MakeCalled(const CalledPlan& plan, id<MTL4Compiler> compiler,
                             const std::string& name);
    const Called* using_called = nullptr;
    /// Whether that's what a fragment shader's hash stands for
    bool IsJoined(u64 fs_hash) const;
    /// Notes that a draw gets a pipeline with that one.
    id<MTLRenderPipelineState> UsePollen(const PollenShader& shader, bool fits,
                                         id<MTLRenderPipelineState> state);
    bool SuitsPollen() const {
        return use_pollen && current->uber_compatible;
    }
    /// Finishes ready shaders' open pipelines for the outputs most draws have.
    void FinishReadyPollen();
    /// Open pipelines are finished one after another, apart from all other compiling: at the start,
    /// for draws, and one of a kind each, in between, so that more like it take no time.
    enum class Finishing { First, Draw, Ahead };
    /// What a draw's was finished as
    struct FinishedSoon {
        id<MTLRenderPipelineState> state = nil;
        dispatch_semaphore_t done = nil;
    };
    void FinishInBackground(std::vector<PetalWaiter> waiters, Finishing what,
                            std::shared_ptr<FinishedSoon> soon = nullptr);
    /// Finishes one for a draw, which takes microseconds if there was one like it. nil if it isn't
    /// there almost at once: then it comes later.
    id<MTLRenderPipelineState> FinishForDraw(const PetalWaiter& waiter);
    /// Whether a draw may still wait this many milliseconds in this frame
    bool MayWait(double longest);
    /// Waits that long at most. Whether it's done
    bool WaitFor(dispatch_semaphore_t done, double longest);
    double finish_waited = 0.0; ///< Milliseconds, in this frame
    u64 finish_frame = 0;
    id<MTL4Compiler> finish_compiler;
    dispatch_queue_t finish_queue;
    /// For Pollen's joined shaders and those that call blocks: draws wait for them, so they don't
    /// wait for others.
    std::vector<id<MTL4Compiler>> join_compilers;
    std::size_t join_next = 0;
    id<MTL4Compiler> NextJoinCompiler() {
        return join_compilers[join_next++ % join_compilers.size()];
    }
    dispatch_queue_t join_queue; ///< One after another: side by side, each takes longer.
    /// For those that call blocks and the outputs of draws: what's joined takes much longer.
    dispatch_queue_t call_queue;
    std::vector<id<MTL4Compiler>> call_compilers;
    std::size_t call_next = 0;
    /// How many are being joined that draws wait for. Queen starts nothing meanwhile.
    std::size_t joining = 0;
    std::size_t joining_ahead = 0; ///< All others
    bool ready_finished = false; ///< FinishReadyPollen's are here.
    std::vector<u64> ready_pollen; ///< In the order of Pollen::ReadyMinis
    bool ready_found = false;      ///< What came with the app is here.
    bool pollen_glue = true;
    bool pollen_call = true;
    bool outputs_ahead = false; ///< For tests: every ready one's outputs at the start
    u64 pollen_missing = 0; ///< For tests: every so many ready ones don't count as fitting.
    /// Whether the open pipelines of those are all made, or there won't be any
    bool HasReadyPollen() const;
    std::size_t preparing = 0; ///< How many PrepareEverything makes
    /// The pipeline with that, nil while it's made (which this starts).
    id<MTLRenderPipelineState> GetPollenPipeline(PipelineKey key);
    u64 AddVertexLayout(const VertexLayout& layout);
    /// The key of the ubershader's pipeline for a draw; false if that ubershader isn't compiled.
    /// @param fixed_blend The pipeline blends and masks (fixed function), not the shader.
    bool UberKey(const PipelineKey& key, PipelineKey& uber_key, __strong id<MTLFunction>& function,
                 bool fixed_blend = false, bool lean = true) const;
    /// The library the build compiled from this source ahead of time, or nil.
    id<MTLLibrary> Prebuilt(const std::string& name, const std::string& source);
    u32 prebuilt_count = 0;

    /// The ubershader's pipeline; if it isn't made yet, made now, or with wait false started in
    /// the background (nil until it's done).
    id<MTLRenderPipelineState> GetUberPipeline(const PipelineKey& key, bool wait);
    /// The key of the selected shader's own pipeline
    PipelineKey OwnKey(PipelineKey key) const;
    /// Compiles the selected shader and its pipeline now, while the game waits.
    id<MTLRenderPipelineState> WaitForShader(PipelineKey key);

    Device device;
    Pica::Shader::Profile profile{};
    MTLVertexDescriptor* vertex_descriptor;
    id<MTLFunction> vertex_function;
    std::shared_ptr<Finished> finished;
    std::unordered_map<u64, FragmentShader> fragment_shaders;
    std::unordered_map<u64, Pipeline> pipelines;
    std::unordered_map<u64, id<MTLDepthStencilState>> depth_stencil_states;
    std::unordered_map<u64, VertexShader> vertex_shaders;
    std::unordered_map<u64, MTLVertexDescriptor*> vertex_layouts;
    std::unordered_map<u64, VertexLayout> known_layouts; ///< What those were made from

    /// What the game draws with, for its list
    struct Noted {
        ShaderList list;
        std::unordered_map<u64, std::size_t> shaders; ///< Where they are in the list
        std::unordered_set<u64> programs;
        std::unordered_set<u64> layouts;
        std::unordered_set<u64> pipelines;
    };
    std::unique_ptr<Noted> noted; ///< Only while a list is made
    void Note(const PipelineKey& key);
    /// Compiles a vertex program's shader, or finds out that it can't be.
    void AddVertexShader(u64 hash, const Pica::ShaderSetup& setup,
                         const Pica::Shader::Generator::PicaVSConfig& config);

    /// The list whose shaders are made while the game loads
    struct Loading {
        ShaderList list;
        std::size_t next = 0;       ///< The next one that isn't started yet
        std::vector<u64> pipelines; ///< Those started
        std::size_t made = 0;       ///< How many of those are there, from the first on
    };
    std::unique_ptr<Loading> loading;
    /// Starts what can be; false once all of it is there.
    bool ContinueLoading();
    u64 current_vs = 0;
    u64 current_layout = 0;
    std::optional<Pica::Shader::Generator::PicaVSConfig> vs_config; ///< Of the last program
    bool interpreter_prewarmed = false;

    /// Starts the pipelines most draws will want with an ubershader and a vertex shader.
    void PrewarmUber(u32 index, u64 vs_hash);
    /// Then the targets fewer draws use: other color formats, with and without depth, and depth
    /// alone. Metal takes long to make each pipeline, which a draw that needs it would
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
    std::array<id<MTLFunction>, NumUberFunctions> ubershaders;
    /// Bloom: the ubershader with its configuration in function constants, by variant (without
    /// self-blending). A configuration's own shader is this specialized, not compiled.
    std::array<id<MTLLibrary>, Libraries::NumBloomLibraries> bloom_libraries;
    bool startup_ready = false; ///< The startup shaders are all made
    bool alone = false;
    bool rest_done = false;     ///< The queued ubershader pipelines (QueueUberRest) are all made
    std::chrono::steady_clock::time_point created = std::chrono::steady_clock::now();
    /// The longest a game's loading waits for them
    static constexpr std::chrono::seconds StartupWait{15};

    /// Makes the shader for a configuration from the Bloom library, in the background.
    void SpecializeInBackground(u64 hash,
                                const Pica::Shader::Generator::GLSL::UberFSConfigData& config,
                                id<MTLLibrary> library);
    static MTLFunctionDescriptor* DescribeBloom(
        const Pica::Shader::Generator::GLSL::UberFSConfigData& config);
    std::unordered_map<u64, Material> materials;
    std::unordered_map<u64, PollenShader> pollen_shaders;
    /// Its libraries: the frames, the pieces for color stages and those for lights
    std::array<id<MTLLibrary>, 64> pollen_libraries;
    std::array<id<MTLFunction>, 64> pollen_frames;
    const PollenShader* using_pollen = nullptr;
    id<MTLRenderPipelineState> pollen_state = nil; ///< The last pipeline with one
    bool pollen_fits = false;
    bool use_pollen = true;
    bool force_pollen = false;
    FragmentShader* current = nullptr;
    u64 current_hash = 0;
    bool current_reads_destination = false;

    bool use_ubershaders = false;
    bool lean_depth = true;
    bool force_ubershaders = false;
    bool using_ubershader = false;
    bool using_material = false;
    std::optional<u32> using_shape;
    bool use_shapes = true;
    bool use_plain = true;
    bool use_open_materials = true;
    /// The kind of Bloom library a material's shader comes from, for one a draw's own does.
    static u32 MaterialLibrary(
        u32 bloom_index, const Pica::Shader::Generator::GLSL::UberFSConfigData& config);
    double uber_time = 0.0; ///< UbershaderTime
    /// What Queen expects Pollen's shaders to take
    Pica::Shader::Generator::MSL::Pollen::Costs costs{};
    bool costs_known = false; ///< They're this device's.
    void LoadCosts();
    /// While no game runs
    void UseCosts(const Pica::Shader::Generator::MSL::Pollen::Costs& new_costs);
    static PipelineKey MeasuredKey();
    /// A pipeline for that, made now; nil if that fails
    id<MTLRenderPipelineState> MakeMeasured(u64 fs_hash, id<MTLFunction> function);
    std::unordered_map<u64, std::optional<double>> expected_shares; ///< ExpectedShare
    u32 uber_given = 0; ///< The ubershader of GetUberPipeline's last pipeline
    /// Notes that a draw gets the pipeline GetUberPipeline gave.
    void UseUberPipeline();
    bool uber_self_blend = false;
    bool uber_logic_op = false; ///< A logic op only the shader can do
    bool reads_color = false;   ///< The logic op takes the color that's there.
    s32 self_blend_state = 0;
    Pica::Shader::Generator::GLSL::UberFSConfigData uber_config{};
};

/// The one that PrepareAhead made, as far as it got, or a new one.
std::unique_ptr<PipelineCache> TakePipelineCache();
/// For the next game
void KeepPipelineCache(std::unique_ptr<PipelineCache> cache);

} // namespace Metal
