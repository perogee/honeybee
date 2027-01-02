// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <bit>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <utility>
#include <fmt/format.h>
#include "common/alignment.h"
#include "common/hash.h"
#include "common/literals.h"
#include "common/logging/log.h"
#include "common/math_util.h"
#include "common/scope_exit.h"
#include "common/settings.h"
#include "core/memory.h"
#include "video_core/perf_counters.h"
#include "video_core/pica/pica_core.h"
#include "video_core/renderer_metal/mtl_rasterizer.h"
#include "video_core/shader/generator/glsl_shader_gen.h"
#include "video_core/shader/generator/msl_shader_gen.h"
#include "video_core/texture/texture_decode.h"

namespace Metal {

namespace {

using namespace Common::Literals;
using VideoCore::PixelFormat;
using VideoCore::SurfaceType;
namespace Binding = Pica::Shader::Generator::MSL::Binding;

constexpr u32 VertexBufferSize = 32_MiB;
constexpr u32 TextureBufferSize = 4_MiB;
constexpr u32 LightingBufferSize = 8_MiB;
/// Milliseconds of ubershader work in a frame that aren't worth leaving pixels out for
constexpr double LittleTime = 4.0;
/// The console's pixels in the smallest picture that detail is lowered in
constexpr double SmallestPicture = 240.0 * 160.0;
/// What filling in a pixel costs, as a share of the wide ubershaders' time for one
constexpr double FillShare = 0.4;
/// How much of their rectangles draws cover, before anything is known about them
constexpr double UsuallyCovered = 0.1;

/// Registers that only choose vertices, start something, or load data that is compared by itself:
/// the rest is a draw's setup.
constexpr std::array<u64, Pica::RegsInternal::NUM_REGS / 64> SetupRegisters = [] {
    std::array<u64, Pica::RegsInternal::NUM_REGS / 64> masks{};
    masks.fill(~0ULL);
    const auto leave_out = [&masks](u32 first, u32 last) {
        for (u32 reg = first; reg <= last; ++reg) {
            masks[reg / 64] &= ~(1ULL << (reg % 64));
        }
    };
    leave_out(0x010, 0x010); // Interrupt request
    leave_out(0x0AF, 0x0B7); // Proctex table data
    leave_out(0x0E6, 0x0EF); // Fog table data
    leave_out(0x110, 0x111); // Framebuffer cache commands
    leave_out(0x1C5, 0x1C5); // Lighting table data
    leave_out(0x1C8, 0x1CF);
    leave_out(0x200, 0x200); // Vertex data's base address
    for (u32 loader = 0; loader < 12; ++loader) {
        leave_out(0x203 + loader * 3, 0x203 + loader * 3); // And each buffer's place
    }
    leave_out(0x227, 0x228); // Indices, number of vertices
    leave_out(0x22A, 0x22A); // First vertex
    leave_out(0x22E, 0x22F); // Draw
    leave_out(0x231, 0x23D); // Fixed attributes, command lists
    leave_out(0x245, 0x245); // Drawing or configuring
    leave_out(0x25F, 0x25F); // Restarts the primitive
    leave_out(0x2B0, 0x2B4); // The vertex program's uniforms
    leave_out(0x2BF, 0x2DD); // And its code
    return masks;
}();

static_assert(sizeof(Pica::Shader::Generator::FSUniformData) == 0x530,
              "FSUniformData must match FSData in msl_shader_gen.cpp");
static_assert(sizeof(Pica::Shader::Generator::VSUniformData) == 32,
              "VSUniformData must match VSData in msl_shader_gen.cpp");

/// Games draw opaque surfaces with blending that keeps the new color and nothing of the old one.
bool IsPlainCopy(const PipelineKey& key) {
    using Equation = Pica::FramebufferRegs::BlendEquation;
    using Factor = Pica::FramebufferRegs::BlendFactor;
    const auto is_copy = [](Equation equation, Factor source, Factor dest) {
        return (equation == Equation::Add || equation == Equation::Subtract) &&
               source == Factor::One && dest == Factor::Zero;
    };
    return key.blend_enable && is_copy(key.color_eq, key.src_color, key.dst_color) &&
           is_copy(key.alpha_eq, key.src_alpha, key.dst_alpha);
}

} // Anonymous namespace

RasterizerMetal::RasterizerMetal(Memory::MemorySystem& memory, Pica::PicaCore& pica,
                                 VideoCore::CustomTexManager& custom_tex_manager,
                                 VideoCore::RendererBase& renderer, Device& device_,
                                 Scheduler& scheduler_, RenderManager& render_manager_)
    : RasterizerAccelerated{memory, pica}, device{device_}, scheduler{scheduler_},
      render_manager{render_manager_}, own_pipeline_cache{TakePipelineCache()},
      pipeline_cache{*own_pipeline_cache},
      runtime{device_, scheduler_, render_manager_},
      res_cache{memory, custom_tex_manager, runtime, regs, renderer},
      vertex_buffer{device_, scheduler_, VertexBufferSize, "Vertices"},
      texture_buffer{device_, scheduler_, TextureBufferSize, "Proctex tables"},
      texture_lf_buffer{device_, scheduler_, LightingBufferSize, "Lighting tables"} {
    const auto is_off = [](const char* name) {
        const char* value = std::getenv(name);
        return value && *value == '0';
    };
    // For tests, HONEYBEE_COSTS=0: everything a picture takes counts for its pixels
    use_costs = !is_off("HONEYBEE_COSTS");
    usually_covered = {UsuallyCovered * 1e6, 1e6};
    if (use_costs && !is_off("HONEYBEE_COUNT")) {
        pixel_counter.emplace(device_, scheduler_);
        render_manager.before_draw_pass = [this](MTLRenderPassDescriptor* pass) {
            pixel_counter->Attach(pass);
        };
    }
    uber_time = FirstUberTime();
    vertex_depth_range = pipeline_cache.GetProfile().has_vertex_depth_range;
    scheduler.AddOnSubmit([this](id<MTLCommandBuffer>) {
        bound_pass = ~0ULL;
        if (uber_pixels > 0.0) {
            if (pieces.empty()) {
                front_since = std::chrono::steady_clock::now();
            }
            pieces.push_back({scheduler.CurrentTick(), uber_pixels, other_pixels, has_lowered});
        }
        uber_pixels = other_pixels = 0.0;
        has_lowered = false;
    });
    // For tests, HONEYBEE_LIST_AHEAD=0: doesn't read command lists ahead
    if (const char* value = std::getenv("HONEYBEE_LIST_AHEAD"); value && *value == '0') {
        ahead.use = false;
    }
    if (const char* value = std::getenv("HONEYBEE_PIECES"); value && *value == '0') {
        use_pieces = false;
    }
    // How often the pixels are always halved, 0 for never
    if (const char* value = std::getenv("HONEYBEE_CHECKERBOARD"); value && *value) {
        halvings_set = std::min<u32>(std::atoi(value), BlitHelper::MostHalvings);
    }
    if (is_off("HONEYBEE_DETAIL")) {
        most_halvings = 1; // Only the checkerboard, and only with the game's depth buffer
    }
    use_shape_detail = !is_off("HONEYBEE_SHAPE_DETAIL");
    use_pollen_detail = !is_off("HONEYBEE_POLLEN_DETAIL");
    use_one_size = !is_off("HONEYBEE_ONE_SIZE");
    use_in_place = !is_off("HONEYBEE_IN_PLACE");
    use_leave_out = !is_off("HONEYBEE_LEAVE_OUT");
    use_clean_up = !is_off("HONEYBEE_CLEAN_UP");
    use_corner_check = !is_off("HONEYBEE_CORNER_CHECK");
    use_sent = !is_off("HONEYBEE_SENT");
    learns_from_frames = !is_off("HONEYBEE_LEARN_FRAMES");
    use_large_blocks = !is_off("HONEYBEE_LARGE_BLOCKS");
    use_deadline = !is_off("HONEYBEE_DEADLINE");
    if (!is_off("HONEYBEE_STAGE_SEARCH")) {
        const std::size_t size =
            Settings::values.is_new_3ds.GetValue() ? Memory::FCRAM_N3DS_SIZE : Memory::FCRAM_SIZE;
        stage_search.emplace(std::span<const u8>{memory.GetFCRAMPointer(0), size});
    }
}

std::string RasterizerMetal::DescribeLaps() {
    const auto [uploads, downloads] = runtime.Laps();
    return fmt::format("vertices {}, proctex {}, lighting {}, uploads {}, downloads {}",
                       vertex_buffer.Lap(), texture_buffer.Lap(), texture_lf_buffer.Lap(), uploads,
                       downloads);
}

RasterizerMetal::~RasterizerMetal() {
    scheduler.Finish();
    render_manager.before_draw_pass = {};
    KeepPipelineCache(std::move(own_pipeline_cache));
}

void RasterizerMetal::FlushSwarm() {
    repeat.valid = false;
    runtime.GetBlitHelper().FlushPending();
}

void RasterizerMetal::CountWork() {
    // The same draw covers less than its rectangle, but the measured speed goes by that too.
    frame_draws = true;
    ++frame_num_draws;
    frame_ubershaders |= pipeline_cache.UsingUberConfig();
    const double pixels = Pixels(static_cast<double>(bound.scissor.width),
                                 static_cast<double>(bound.scissor.height));
    const u32 block_width = runtime.GetBlitHelper().BlockWidth();
    const double share = CanLeaveOut() ? pipeline_cache.UbershaderShare() : 0.0;
    if (share > 0.0) {
        constexpr double Newest = 0.1;
        usual_share += (share - usual_share) * Newest;
        const bool by_itself = pipeline_cache.LeavesOutItself();
        const double work = pixels * DrawShare();
        const double drawn = work * pipeline_cache.ShareLeft(halvings, by_itself, block_width);
        frame_uber_pixels += work;
        frame_drawn_pixels += drawn;
        frame_uber_time += drawn * draw_time;
        if (draw_is_new) {
            frame_new_time += work * draw_time;
        }
        uber_pixels += drawn;
        has_lowered |= halvings != 0;
        if (by_itself) {
            frame_itself_time += work * draw_time;
        }
        if (target_work && (by_itself || pipeline_cache.UbershaderTestsFirst())) {
            target_work->now += work;
        }
    } else {
        other_pixels += pixels;
    }
}

bool RasterizerMetal::CanLeaveOut() const {
    u64 pollen_id = 0;
    return pipeline_cache.UsingPollen(pollen_id) ? use_pollen_detail
           : pipeline_cache.UsingShape()         ? use_shape_detail
                                                 : pipeline_cache.UsingUbershader();
}

Pica::Shader::FSConfig RasterizerMetal::MakeConfig(const Pica::RegsInternal& from,
                                                   bool no_depth_output) const {
    Pica::Shader::FSConfig config{from};
    if (use_leave_out) {
        config.lighting.LeaveOutUnused(from.lighting);
    }
    config.texture.always_corrects_corners.Assign(!use_corner_check && from.lighting.disable == 0);
    if (use_one_size) {
        config.texture.FindOneSizeUnits(from);
    }
    if (no_depth_output) {
        config.framebuffer.no_depth_output.Assign(1);
    }
    if (use_clean_up) {
        config.LeaveOutUnused(pipeline_cache.GetProfile());
    }
    return config;
}

bool RasterizerMetal::IsPicture(const Framebuffer& framebuffer) {
    const double scale = framebuffer.Scale();
    return static_cast<double>(framebuffer.Width()) * framebuffer.Height() >=
           SmallestPicture * scale * scale;
}

void RasterizerMetal::LookAhead(u32 scale) {
    const u64 list = pica.ListNumber();
    if (!ahead.use || ahead.list == list || (ahead.complete && KnowsAhead())) {
        return;
    }
    const VideoCore::ScopedPerfTimer timer{VideoCore::g_perf_counters.lists_ahead_us};
    ahead.list = list;
    ahead.first = pica.DrawNumber();
    ahead.rest.clear();
    ahead.into.clear();
    const double new_time = NewUberTime();
    PAddr last_target = 0;
    const auto add = [&](const Pica::RegsInternal& draw, bool drawn) {
        ahead.rest.push_back({});
        const auto& target = draw.framebuffer.framebuffer;
        const auto& merger = draw.framebuffer.output_merger;
        if (!drawn || draw.framebuffer.IsShadowRendering()) {
            return;
        }
        if (std::exchange(last_target, target.GetColorBufferPhysicalAddress()) !=
            target.GetColorBufferPhysicalAddress()) {
            ahead.rest.back().passes = 1.0;
        }
        const s32 width = static_cast<s32>(target.GetWidth());
        const s32 height = static_cast<s32>(target.GetHeight());
        const Common::Rectangle<s32> view = draw.rasterizer.GetViewportRect();
        s32 left = std::max(view.left, 0);
        s32 right = std::min(view.right, width);
        s32 bottom = std::max(view.bottom, 0);
        s32 top = std::min(view.top, height);
        const auto& scissor = draw.rasterizer.scissor_test;
        if (scissor.mode == Pica::RasterizerRegs::ScissorMode::Include) {
            left = std::max(left, static_cast<s32>(scissor.x1));
            right = std::min(right, static_cast<s32>(scissor.x2) + 1);
            bottom = std::max(bottom, static_cast<s32>(scissor.y1));
            top = std::min(top, static_cast<s32>(scissor.y2) + 1);
        }
        if (left >= right || bottom >= top) {
            return;
        }
        // As for the draw itself, except that there may be no depth buffer.
        const bool writes_depth = target.allow_depth_write != 0 && merger.depth_write_enable;
        const bool uses_depth =
            writes_depth || (merger.depth_test_enable &&
                             merger.depth_test_func != Pica::FramebufferRegs::CompareFunc::Always);
        Pica::Shader::FSConfig config =
            MakeConfig(draw, !uses_depth && pipeline_cache.LeanDepth());
        auto known = pipeline_cache.LastShare(config, frame_number);
        if (!known && config.framebuffer.no_depth_output == 0) {
            config.framebuffer.no_depth_output.Assign(1);
            known = pipeline_cache.LastShare(config, frame_number);
        }
        const auto& texture = draw.texturing.texture0;
        if (use_in_place && draw.texturing.main_config.texture0_enable &&
            texture.GetPhysicalAddress() == target.GetColorBufferPhysicalAddress()) {
            // Its own shader may be the one that reads the target.
            config.framebuffer.texture0_in_place.Assign(1);
            if (const auto own = pipeline_cache.LastShare(config, frame_number)) {
                known = own;
            }
        }
        // Its target may have half the columns.
        const double columns = res_cache.TargetHasHalfWidth(draw.framebuffer) ? scale / 2.0 : scale;
        // One that was never drawn has a stand-in for sure.
        const double share =
            known ? known->share
                  : pipeline_cache.ExpectedShare(config, uses_depth).value_or(usual_share);
        const double work = Pixels(static_cast<double>(right - left) * columns,
                                   static_cast<double>(top - bottom) * scale) *
                            share * (pixel_counter ? CoveredBy(config.Hash()) : 1.0);
        const double time = work * (!known || known->is_new ? new_time : uber_time);
        const bool can_discard =
            merger.alpha_test.enable &&
            merger.alpha_test.func != Pica::FramebufferRegs::CompareFunc::Always;
        const bool outputs_depth =
            uses_depth &&
            draw.rasterizer.depthmap_enable == Pica::RasterizerRegs::DepthBuffering::WBuffering;
        const bool by_itself =
            (can_discard || outputs_depth) && use_large_blocks && pipeline_cache.UsesPollen();
        using CompareFunc = Pica::FramebufferRegs::CompareFunc;
        const bool can_mark = !merger.stencil_test.enable ||
                              merger.stencil_test.func == CompareFunc::Always ||
                              merger.stencil_test.func == CompareFunc::Equal;
        const bool can_leave_out = (by_itself || (!can_discard && !outputs_depth && can_mark)) &&
                                   width * columns * height >= SmallestPicture * scale;
        if (can_leave_out) {
            (by_itself ? ahead.rest.back().by_itself : ahead.rest.back().divisible) = time;
            ahead.into[target.GetColorBufferPhysicalAddress()] += work;
        } else {
            ahead.rest.back().fixed = time;
        }
    };
    add(regs, true);
    const auto read = pica.LookAhead(add);
    ahead.last = list + read.waiting;
    ahead.complete = read.complete;
    for (std::size_t i = ahead.rest.size() - 1; i-- > 0;) {
        ahead.rest[i].divisible += ahead.rest[i + 1].divisible;
        ahead.rest[i].by_itself += ahead.rest[i + 1].by_itself;
        ahead.rest[i].fixed += ahead.rest[i + 1].fixed;
        ahead.rest[i].passes += ahead.rest[i + 1].passes;
    }
    VideoCore::Bump(VideoCore::g_perf_counters.lists_ahead);
    VideoCore::Bump(VideoCore::g_perf_counters.lists_waiting, read.waiting);
}

bool RasterizerMetal::KnowsAhead() const {
    const u64 list = pica.ListNumber();
    return ahead.list <= list && list <= ahead.last &&
           pica.DrawNumber() - ahead.first < ahead.rest.size();
}

RasterizerMetal::Ahead::Work RasterizerMetal::WorkAhead() const {
    return KnowsAhead() ? ahead.rest[pica.DrawNumber() - ahead.first] : Ahead::Work{};
}

void RasterizerMetal::ChooseBlocks(double pixels, u32 scale) {
    const Ahead::Work work = WorkAhead();
    const double now = pixels * draw_time;
    const double all = last_uber_pixels * uber_time;
    double by_itself = std::max(work.by_itself, last_itself_time - frame_itself_time);
    const double done = frame_uber_pixels * uber_time;
    double others = std::max(work.divisible,
                             all - last_itself_time - (done - frame_itself_time));
    double& mine = pipeline_cache.LeavesOutItself() ? by_itself : others;
    mine = std::max(mine, now);
    const bool own = use_large_blocks && by_itself > others;
    runtime.GetBlitHelper().UseBlocks(own ? OwnBlocks(scale) : BlitHelper::SmallBlocks);
}

u32 RasterizerMetal::HalvingsFor(const Framebuffer& framebuffer, double pixels, u32 most_marks) {
    using VideoCore::SurfaceType;
    if (framebuffer.shadow_rendering || framebuffer.color_level != 0 ||
        framebuffer.depth_level != 0 || !framebuffer.Attachment(SurfaceType::Color) ||
        !IsPicture(framebuffer)) {
        return 0;
    }
    const u32 scale = framebuffer.Scale();
    ChooseBlocks(pixels, scale);
    const u32 block_width = runtime.GetBlitHelper().BlockWidth();
    const bool own_blocks = use_large_blocks && block_width == OwnBlocks(scale);
    const bool by_itself = pipeline_cache.LeavesOutItself();
    if (by_itself && !own_blocks) {
        return 0;
    }
    const u32 most = std::min(most_halvings, by_itself ? BlitHelper::MostHalvings : most_marks);
    if (halvings_set) {
        return std::min(*halvings_set, most);
    }
    // Before the GPU's times say it (MeasureFrames): by the ubershaders' measured speed, and by
    // the command lists for what's still to come. Until the picture's last one is known, others may
    // follow, as in the last picture, or as much of a new scene as there was so far.
    const Ahead::Work work = WorkAhead();
    const bool knows_all = ahead.complete && KnowsAhead();
    const double others =
        knows_all ? 0.0
                  : std::max((last_uber_pixels - frame_uber_pixels) * uber_time - work.fixed,
                             frame_new_time);
    const double now = pixels * draw_time;
    const double rest = std::max({others, now, work.divisible + work.by_itself});
    const double itself =
        std::min(rest, std::max({work.by_itself, by_itself ? now : 0.0,
                                 knows_all ? 0.0 : last_itself_time - frame_itself_time}));
    const double plain = RestTime();
    const double left = std::max(TimeForStandIns() - plain - frame_uber_time - work.fixed, 0.0);
    // What's expected is often too much. So that alone leaves as many pixels as the console has, or
    // a quarter of them. Fewer only if the GPU's times say so, and if the picture can be there in
    // time at all.
    constexpr u32 SmallPixels = BlitHelper::SmallBlocks * BlitHelper::SmallBlocks;
    const u32 blocks = scale * scale * SmallPixels / (block_width * block_width);
    u32 expected_most =
        std::min(most, std::max(static_cast<u32>(std::bit_width(std::max(blocks, 1u))) - 1, 2u));
    u32 wanted = std::min(std::max(measured_detail.Least(), frame_halvings),
                          plain < TimeForFrame() ? most : expected_most);
    if (frame_uber_time + work.fixed + rest > LittleTime) {
        const auto after = [&](u32 halved) {
            return (rest - itself) * pipeline_cache.ShareLeft(halved, false, block_width) +
                   itself *
                       (own_blocks ? pipeline_cache.ShareLeft(halved, true, block_width) : 1.0);
        };
        // Blocks cost something even when a shader leaves them out.
        constexpr double Worthwhile = 0.5; // Milliseconds
        while (wanted > expected_most && after(wanted - 1) - after(wanted) < Worthwhile) {
            --wanted;
        }
        if (frame_new_time == 0.0 && !draw_is_new) {
            expected_most = std::min(expected_most, measured_detail.Enough().value_or(most));
        }
        while (wanted < expected_most && after(wanted) > left) {
            ++wanted;
        }
    }
    return wanted;
}

void RasterizerMetal::LearnPieces() {
    while (!pieces.empty() && scheduler.IsFree(pieces.front().tick)) {
        const Piece& piece = pieces.front();
        const double time = scheduler.GpuTime(piece.tick);
        // Only from pieces that are mostly ubershaders: the time is that of all of it. Older ones
        // count less, and small ones too: much of their time goes to beginning and ending.
        if (!costs.IsStarted() && time > 0.0 && piece.uber_pixels >= piece.other_pixels) {
            Learn(time, piece.uber_pixels, piece.lowered);
        }
        pieces.pop_front();
        front_since = std::chrono::steady_clock::now();
    }
}

void RasterizerMetal::Learn(double time, double pixels, bool lowered) {
    if (lowered && uber_time > 0.0 && time > pixels * uber_time) {
        return;
    }
    constexpr double Kept = 0.7;
    learned_time = learned_time * Kept + time;
    learned_pixels = learned_pixels * Kept + pixels;
    uber_time = learned_time / learned_pixels;
}

void RasterizerMetal::BeginStandIns() {
    if (!std::exchange(begins_stand_ins, false)) {
        return;
    }
    measured_detail.Forget();
    if (learns_from_frames && !costs.IsStarted()) {
        uber_time = std::max(uber_time, FirstUberTime());
    }
}

PictureWork RasterizerMetal::WorkSoFar() const {
    return {static_cast<double>(scheduler.NumPasses() - frame_first_pass),
            static_cast<double>(frame_num_draws), frame_drawn_pixels};
}

PictureWork RasterizerMetal::ExpectedWork() const {
    PictureWork work = WorkSoFar();
    if (ahead.complete && KnowsAhead()) {
        const std::size_t next = pica.DrawNumber() - ahead.first;
        work.passes += ahead.rest[next].passes;
        work.draws += static_cast<double>(ahead.rest.size() - next);
    } else {
        work.passes = std::max(work.passes, last_work.passes);
        work.draws = std::max(work.draws, last_work.draws);
    }
    return work;
}

double RasterizerMetal::RestTime() const {
    return costs.IsStarted() ? costs.Rest(ExpectedWork()) : plain_time;
}

double RasterizerMetal::CoveredBy(u64 config) const {
    const auto it = covered.find(config);
    return it != covered.end() ? it->second.Part() : usually_covered.Part();
}

double RasterizerMetal::DrawShare() const {
    return pipeline_cache.UbershaderShare() *
           (pixel_counter ? CoveredBy(pipeline_cache.ConfigHash()) : 1.0);
}

void RasterizerMetal::BeginCount(id<MTLRenderCommandEncoder> encoder) {
    if (pixel_counter && CanLeaveOut()) {
        pixel_counter->Begin(encoder, pipeline_cache.ConfigHash(),
                             static_cast<double>(bound.scissor.width * bound.scissor.height) /
                                 (1u << halvings));
    }
}

void RasterizerMetal::EndCount(id<MTLRenderCommandEncoder> encoder) {
    if (pixel_counter) {
        pixel_counter->End(encoder);
    }
}

void RasterizerMetal::LearnCovered() {
    if (!pixel_counter) {
        return;
    }
    pixel_counter->Collect([this](u64 config, double pixels, double counted) {
        if (pixels > 0.0) {
            covered.try_emplace(config).first->second.Add(counted, pixels, 0.8);
            usually_covered.Add(counted, pixels, 0.99);
        }
    });
}

double RasterizerMetal::TimeForFrame() const {
    // Some of it is left for showing the picture, and for what else uses the GPU.
    constexpr double PerFrame = 13.0; // Milliseconds
    // Games draw every frame or every other one. More between two is only a pause.
    return PerFrame * static_cast<double>(std::clamp<u64>(frame_number - last_drawn_frame, 1, 2));
}

double RasterizerMetal::TimeForStandIns() {
    if (due_frame == frame_number) {
        return due_time;
    }
    due_frame = frame_number;
    const double usual = TimeForFrame();
    due_time = usual;
    // The GPU does everything in order: what's drawn now is done before the next picture is shown,
    // also if it's for a later one.
    const auto left = scheduler.Display()->TimeLeft(CACurrentMediaTime());
    if (!left || Settings::GetFrameLimit() == 0) { // Without a limit, nothing is due.
        return due_time;
    }
    constexpr double Spare = 2.0; // Milliseconds, for showing it
    constexpr double Least = 3.0; // With less it's late anyway.
    const double until_due = *left * 1000.0 - TimeAhead() - Spare;
    if (use_deadline) {
        // If pictures are finished early, they can use some of that.
        constexpr double Most = 1.25;
        due_time = std::clamp(until_due, Least, usual * Most);
    }
    // For tests: HONEYBEE_PLAN_LOG=<file> gets frame, milliseconds until it's due, those it gets.
    static std::FILE* const log = [] {
        const char* path = std::getenv("HONEYBEE_PLAN_LOG");
        return path ? std::fopen(path, "w") : nullptr;
    }();
    if (log) {
        std::fprintf(log, "%llu,%.3f,%.3f,%.3f\n",
                     static_cast<unsigned long long>(
                         VideoCore::g_perf_counters.frames_presented.load() + 1),
                     until_due, due_time, plain_time);
        std::fflush(log);
    }
    return due_time;
}

void RasterizerMetal::MeasureFrames() {
    if (frame_draws) {
        const double available =
            due_frame == frame_number ? std::max(due_time, TimeForFrame()) : TimeForFrame();
        frame_times.push_back({frame_tick, scheduler.CurrentTick(), available, frame_ubershaders,
                               frame_halvings, frame_uber_pixels * uber_time > LittleTime,
                               frame_drawn_pixels, WorkSoFar(), frame_fill_time, frame_number});
        last_work = WorkSoFar();
        if (frame_new_time > LittleTime) {
            scene_tick = frame_tick; // The times for the scene before say nothing about this one.
            measured_detail.Forget();
        }
        last_drawn_frame = frame_number;
        last_uber_pixels = frame_uber_pixels;
        last_itself_time = frame_itself_time;
        begins_stand_ins = frame_uber_pixels == 0.0;
    }
    frame_draws = frame_ubershaders = false;
    frame_num_draws = 0;
    frame_first_pass = scheduler.NumPasses();
    frame_fill_time = 0.0;
    frame_tick = scheduler.CurrentTick();
    while (!frame_times.empty() && scheduler.IsFree(frame_times.front().end - 1)) {
        const FrameTime& frame = frame_times.front();
        double time = 0.0;
        for (u64 tick = frame.begin; tick < frame.end; ++tick) {
            time += scheduler.GpuTime(tick);
        }
        if (!frame.ubershaders) {
            plain_time = time;
        }
        // What a picture takes longer than the last one with only its own shaders. How much a draw
        // covers isn't known, so this says more than any guess.
        const double longer = time - plain_time;
        constexpr double FewPixels = 5.0; // Their part in it would be lost in the rest.
        if (costs.IsStarted()) {
            LearnCosts(frame, time);
        } else if (learns_from_frames && plain_time > 0.0 && frame.uber_pixels > FewPixels &&
                   pipeline_cache.UbershaderTime() > 0.0) {
            // Drawing all their rectangles whole on a hot GPU is the most it can be.
            constexpr double Slowest = 2.5;
            Learn(std::clamp(longer, 0.0,
                             frame.uber_pixels * pipeline_cache.UbershaderTime() * Slowest),
                  frame.uber_pixels, frame.halvings != 0);
        }
        if (frame.begin >= scene_tick) {
            if (frame.halvings != 0 || (frame.could_halve && longer > LittleTime)) {
                measured_detail.Add(frame.halvings, plain_time, std::max(longer, 0.0),
                                    frame.available);
            } else {
                measured_detail.Forget();
            }
        }
        frame_times.pop_front();
    }
}

void RasterizerMetal::LearnCosts(const FrameTime& frame, double time) {
    // For tests: HONEYBEE_COSTS_LOG=<file> gets frame, passes, draws, stand-ins' pixels, halvings,
    // milliseconds to fill in, milliseconds expected and measured, and the costs.
    static std::FILE* const log = [] {
        const char* path = std::getenv("HONEYBEE_COSTS_LOG");
        return path ? std::fopen(path, "w") : nullptr;
    }();
    if (log) {
        const auto& all = costs.All();
        std::fprintf(log, "%llu,%.0f,%.0f,%.3f,%u,%.3f,%.3f,%.3f,%.4f,%.4f,%.5f,%.5f,%.3f\n",
                     static_cast<unsigned long long>(frame.number), frame.work.passes,
                     frame.work.draws, frame.work.pixels, frame.halvings, frame.fill_time,
                     costs.Time(frame.work) + frame.fill_time, time, all[0], all[1], all[2], all[3],
                     usually_covered.Part());
        std::fflush(log);
    }
    if (time > 0.0) {
        costs.Learn(frame.work, std::max(time - frame.fill_time, 0.0));
        uber_time = costs.PerPixels();
    }
}

double RasterizerMetal::TimeAhead() const {
    if (pieces.empty()) {
        return 0.0;
    }
    double pixels = 0.0;
    for (const Piece& piece : pieces) {
        pixels += piece.uber_pixels;
    }
    // Without what the GPU did of the first one since it began with it.
    const std::chrono::duration<double, std::milli> done =
        std::chrono::steady_clock::now() - front_since;
    return pixels * uber_time - std::min(done.count(), pieces.front().uber_pixels * uber_time);
}

void RasterizerMetal::HandOverPiece() {
    // Smaller pieces would cost more in passes, that begin again, than newer shaders save.
    constexpr double SmallestPiece = 8.0;
    // With more than this ahead of it, the GPU can't show pictures in time.
    constexpr double MostAhead = 25.0;
    if (!use_pieces || uber_pixels * uber_time < SmallestPiece) {
        return;
    }
    LearnPieces();
    const double time = uber_pixels * uber_time;
    if (time < SmallestPiece || TimeAhead() + time <= MostAhead) {
        return;
    }
    VideoCore::Bump(VideoCore::g_perf_counters.uber_pieces);
    FlushSwarm();
    render_manager.EndRendering();
    scheduler.Flush();
    // The GPU keeps at least one to work on: how long they take is only expected. And shortly
    // before the next picture is due, that one matters more than newer shaders.
    while (pieces.size() > 1 && TimeAhead() > MostAhead && TimeForStandIns() >= TimeForFrame()) {
        scheduler.WaitWhile(pieces.front().tick, [this] { pipeline_cache.CollectWhileWaiting(); });
        LearnPieces();
    }
}

void RasterizerMetal::AddFoundStages(const Pica::Shader::StageSearch::Stages& stages,
                                     const Pica::Shader::LightConfig& lighting) {
    // Only what decides the material matters: the rest is as a game starts, or as it is now.
    static constexpr std::array<u32, 6> Registers = {0xC0, 0xC8, 0xD0, 0xD8, 0xF0, 0xF8};
    auto found = std::make_unique<Pica::RegsInternal>();
    for (std::size_t stage = 0; stage < stages.size(); ++stage) {
        found->reg_array[Registers[stage]] = stages[stage][0];
        found->reg_array[Registers[stage] + 1] = stages[stage][1];
        found->reg_array[Registers[stage] + 2] = stages[stage][2];
        found->reg_array[Registers[stage] + 4] = stages[stage][3];
    }
    found->texturing.tev_combiner_buffer_input.update_mask_rgb.Assign(
        regs.texturing.tev_combiner_buffer_input.update_mask_rgb.Value());
    found->texturing.tev_combiner_buffer_input.update_mask_a.Assign(
        regs.texturing.tev_combiner_buffer_input.update_mask_a.Value());
    found->rasterizer.depthmap_enable.Assign(Pica::RasterizerRegs::DepthBuffering::ZBuffering);
    Pica::Shader::FSConfig config{*found};
    config.lighting = lighting;
    config.LeaveOutUnused(pipeline_cache.GetProfile());
    found_configs.push_back(config);
    if (uses_w_buffer) {
        // The game's draws may have either, and shaders that write the depth are others.
        config.framebuffer.depthmap_enable.Assign(Pica::RasterizerRegs::DepthBuffering::WBuffering);
        found_configs.push_back(config);
    }
}

void RasterizerMetal::PrepareFoundStages() {
    if (!stage_search || !pipeline_cache.IsReady()) {
        return;
    }
    stage_search->Continue();
    // At most one with each frame, so none of them takes noticeably longer
    if (!found_configs.empty()) {
        if (pipeline_cache.HasRoomForLater() && !pipeline_cache.IsPreparingPollen()) {
            pipeline_cache.PrepareMaterial(found_configs.front());
            pipeline_cache.PreparePollen(found_configs.front());
            found_configs.pop_front();
        }
        return;
    }
    const auto stages = stage_search->Take();
    if (!stages) {
        return;
    }
    VideoCore::Bump(VideoCore::g_perf_counters.found_stages);
    const bool lit = std::ranges::any_of(*stages, [](const auto& stage) {
        const auto uses_light = [&stage](u32 offset) {
            const u32 source = (stage[0] >> offset) & 0xF;
            return source == 1 || source == 2;
        };
        return uses_light(0) || uses_light(4) || uses_light(8) || uses_light(16) ||
               uses_light(20) || uses_light(24);
    });
    if (!lit) {
        Pica::LightingRegs unlit{};
        unlit.disable.Assign(1);
        AddFoundStages(*stages, Pica::Shader::LightConfig{unlit});
        return;
    }
    lit_stages.push_back(*stages);
    for (const auto& lighting : known_lighting) {
        AddFoundStages(*stages, lighting);
    }
}

void RasterizerMetal::TickFrame() {
    PrepareFoundStages();
    repeat.valid = false;
    LearnPieces();
    LearnCovered();
    MeasureFrames();
    VideoCore::Bump(VideoCore::g_perf_counters.uber_kpixels,
                    static_cast<u64>(frame_uber_pixels * 1000.0));
    VideoCore::Bump(VideoCore::g_perf_counters.uber_expected_us,
                    static_cast<u64>(frame_uber_pixels * uber_time * 1000.0));
    frame_uber_pixels = frame_drawn_pixels = frame_uber_time = frame_new_time = 0.0;
    frame_itself_time = 0.0;
    frame_halvings = 0;
    runtime.GetBlitHelper().TickFrame();
    res_cache.TickFrame();
    // What no draw used for a while
    constexpr u64 Unused = 64;
    if (++frame_number % Unused == 0) {
        for (auto it = kept_data.begin(); it != kept_data.end();) {
            it = it->second.frame + Unused < frame_number ? kept_data.erase(it) : std::next(it);
        }
        target_work = nullptr;
        std::erase_if(target_works, [this](const auto& work) {
            return work.second.frame + Unused < frame_number;
        });
    }
}

void RasterizerMetal::SetOutput(PipelineKey& key, const Pica::RegsInternal& from) {
    const auto& output_merger = from.framebuffer.output_merger;
    const auto& framebuffer = from.framebuffer.framebuffer;
    key.blend_enable = output_merger.alphablend_enable;
    key.color_eq = output_merger.alpha_blending.blend_equation_rgb;
    key.alpha_eq = output_merger.alpha_blending.blend_equation_a;
    key.src_color = output_merger.alpha_blending.factor_source_rgb;
    key.dst_color = output_merger.alpha_blending.factor_dest_rgb;
    key.src_alpha = output_merger.alpha_blending.factor_source_a;
    key.dst_alpha = output_merger.alpha_blending.factor_dest_a;
    const bool plain_copy = IsPlainCopy(key);
    if (!key.blend_enable || plain_copy) {
        key.blend_enable = 0;
        key.color_eq = key.alpha_eq = {};
        key.src_color = key.dst_color = key.src_alpha = key.dst_alpha = {};
    }

    u8 color_mask = framebuffer.allow_color_write != 0
                        ? static_cast<u8>((output_merger.depth_color_mask >> 8) & 0xF)
                        : 0;
    // Logic operations are done by the shader; this one keeps the color as it is.
    if (!output_merger.alphablend_enable &&
        output_merger.logic_op == Pica::FramebufferRegs::LogicOp::NoOp) {
        color_mask = 0;
    }
    key.write_mask = color_mask;
}

bool RasterizerMetal::SeeSent(const Pica::RegsInternal& from, bool arrays) {
    if (!use_sent) {
        return false;
    }
    const u64 hash = Pica::Shader::FSConfig{from}.Hash();
    if (hash == sent_last) {
        return false;
    }
    sent_last = hash;
    if (!sent_known.insert(hash).second) {
        return false;
    }
    Sent draw{std::make_unique<Pica::RegsInternal>(from), arrays, std::chrono::steady_clock::now()};
    std::scoped_lock lock{sent_mutex};
    sent.push_back(std::move(draw));
    any_sent = true;
    return true;
}

void RasterizerMetal::PrepareSent(std::size_t most) {
    if (!any_sent.load(std::memory_order_relaxed) || !pipeline_cache.IsReady()) {
        return;
    }
    repeat.valid = false; // The pipeline cache no longer has the last draw's shaders.
    SCOPE_EXIT({ pipeline_cache.ReleaseQueen(); });
    for (std::size_t i = 0; i < most; ++i) {
        Sent draw;
        {
            std::scoped_lock lock{sent_mutex};
            if (sent.empty()) {
                any_sent = false;
                return;
            }
            draw = std::move(sent.front());
            sent.pop_front();
        }
        const Pica::RegsInternal& from = *draw.regs;
        const auto& target = from.framebuffer.framebuffer;
        const auto& merger = from.framebuffer.output_merger;
        PipelineKey key{};
        SetOutput(key, from);
        key.shadow = from.framebuffer.IsShadowRendering();
        if (key.write_mask != 0 && !key.shadow) {
            key.color = VideoCore::PixelFormatFromColorFormat(target.color_format);
        }
        const bool writes_depth = target.allow_depth_write != 0 && merger.depth_write_enable;
        const bool uses_depth =
            writes_depth || (merger.depth_test_enable &&
                             merger.depth_test_func != Pica::FramebufferRegs::CompareFunc::Always);
        if (writes_depth || merger.depth_test_enable) {
            key.depth = VideoCore::PixelFormatFromDepthFormat(target.depth_format);
        }
        const auto config =
            MakeConfig(from, !uses_depth && !key.shadow && pipeline_cache.LeanDepth());
        pipeline_cache.PrepareDraw(config, key,
                                   merger.alphablend_enable ? Pica::FramebufferRegs::LogicOp::Copy
                                                            : merger.logic_op.Value(),
                                   draw.arrays &&
                                       from.pipeline.use_gs == Pica::PipelineRegs::UseGS::No &&
                                       from.rasterizer.flat_shading == 0);
    }
}

void RasterizerMetal::SyncDrawState() {
    SyncDrawUniforms();

    const auto& output_merger = regs.framebuffer.output_merger;
    const auto& framebuffer = regs.framebuffer.framebuffer;
    state.cull_mode = regs.rasterizer.cull_mode;
    state.flip_viewport = framebuffer.IsFlipped();
    state.blend_color = output_merger.blend_const.raw;
    SetOutput(state.pipeline, regs);

    // Like the depth test, a disabled stencil test still runs its operations as if it always
    // passed (games stamp IDs into it that way).
    const auto& stencil_test = output_merger.stencil_test;
    using StencilAction = Pica::FramebufferRegs::StencilAction;
    const bool has_stencil_buffer =
        framebuffer.depth_format == Pica::FramebufferRegs::DepthFormat::D24S8;
    const bool changes_stencil = framebuffer.allow_stencil_write != 0 &&
                                 stencil_test.write_mask != 0 &&
                                 (stencil_test.action_stencil_fail != StencilAction::Keep ||
                                  stencil_test.action_depth_fail != StencilAction::Keep ||
                                  stencil_test.action_depth_pass != StencilAction::Keep);
    DepthStencilKey& ds = state.depth_stencil;
    // One that always passes and changes nothing isn't one.
    const bool tests_stencil =
        stencil_test.enable && stencil_test.func != Pica::FramebufferRegs::CompareFunc::Always;
    ds.stencil_test = has_stencil_buffer && (tests_stencil || changes_stencil);
    ds.stencil_fail = stencil_test.action_stencil_fail;
    ds.depth_pass = stencil_test.action_depth_pass;
    ds.depth_fail = stencil_test.action_depth_fail;
    ds.stencil_func = stencil_test.enable ? stencil_test.func.Value()
                                          : Pica::FramebufferRegs::CompareFunc::Always;
    ds.read_mask = stencil_test.input_mask;
    ds.write_mask =
        framebuffer.allow_stencil_write != 0 ? static_cast<u8>(stencil_test.write_mask) : 0;
    state.stencil_reference = stencil_test.reference_value;

    ds.depth_test = output_merger.depth_test_enable == 1 || output_merger.depth_write_enable == 1;
    ds.depth_func = output_merger.depth_test_enable == 1
                        ? output_merger.depth_test_func.Value()
                        : Pica::FramebufferRegs::CompareFunc::Always;
    ds.depth_write = framebuffer.allow_depth_write != 0 && output_merger.depth_write_enable;
}

void RasterizerMetal::DrawTriangles() {
    if (vertex_batch.empty()) {
        return;
    }
    PrepareSent(MostSentAtOnce);
    pipeline_cache.UseTrivialVertexShader();
    Draw(false);
    vertex_batch.clear();
    HandOverPiece();
}

bool RasterizerMetal::AccelerateDrawBatch(bool is_indexed) {
    using TriangleTopology = Pica::PipelineRegs::TriangleTopology;
    // Without a geometry shader, the shader topology draws lists (as on Vulkan).
    if (regs.pipeline.use_gs != Pica::PipelineRegs::UseGS::No) {
        return false;
    }
    if (regs.rasterizer.flat_shading != 0) {
        return false; // Whole triangles are needed for that.
    }
    PrepareSent(MostSentAtOnce);
    const VertexArrayInfo info = AnalyzeVertexArray(is_indexed, 4);
    if (info.Invalid()) {
        return true; // Nothing to draw
    }
    VertexLayout layout{};
    if (!SetupVertexArray(info, layout)) {
        return false;
    }
    accelerated.interpreter = false;
    accelerated.strip = regs.pipeline.triangle_topology == TriangleTopology::Strip;
    SetupIndices(info, is_indexed);
    SyncProgramUniforms();
    if (RepeatsLast()) {
        RepeatDraw();
        HandOverPiece();
        return true;
    }
    // One that arrives from here on may not be this draw's.
    const u64 arrivals = pipeline_cache.Arrivals();
    const bool own_shader = pipeline_cache.UseProgrammableVertexShader(regs, pica.vs_setup, layout);
    // While its own shader (or pipeline) is being made, the interpreter runs the program.
    if (!own_shader && !UseVertexInterpreter(layout)) {
        VideoCore::Bump(VideoCore::g_perf_counters.sw_fallback_draws);
        pipeline_cache.UseTrivialVertexShader();
        return false;
    }
    const u64 others_changed = res_cache.others_changed;
    bool drawn = Draw(true);
    if (!drawn && own_shader && UseVertexInterpreter(layout)) {
        drawn = Draw(true);
    }
    if (drawn && accelerated.interpreter) {
        VideoCore::Bump(VideoCore::g_perf_counters.vs_interp_draws);
    }
    if (!drawn) {
        VideoCore::Bump(VideoCore::g_perf_counters.sw_fallback_draws);
    }
    pipeline_cache.UseTrivialVertexShader();
    // What a draw writes may be kept in another texture too, which the next has to make new.
    if (drawn && repeat.possible && res_cache.others_changed == others_changed) {
        KeepForRepeats(arrivals);
    }
    if (drawn) {
        HandOverPiece();
    }
    return drawn;
}

bool RasterizerMetal::RepeatsLast() {
    if (!repeat.valid) {
        return false;
    }
    // Anything that ended the pass, or drew in it, needs it all again.
    if (repeat.encoder != scheduler.RenderEncoder() ||
        repeat.pass != render_manager.PassNumber() || bound_pass != repeat.pass ||
        pica.lighting.lut_dirty || pica.fog.lut_dirty || pica.proctex.table_dirty) {
        return false;
    }
    for (u32 word = 0; word < SetupRegisters.size(); ++word) {
        for (u64 dirty = pica.dirty_regs.qwords[word] & SetupRegisters[word]; dirty != 0;
             dirty &= dirty - 1) {
            const u32 reg = word * 64 + static_cast<u32>(std::countr_zero(dirty));
            if (regs.reg_array[reg] != repeat.regs[reg]) {
                return false;
            }
        }
    }
    return repeat.program_hash == pica.vs_setup.GetProgramCodeHash() &&
           repeat.swizzle_hash == pica.vs_setup.GetSwizzleDataHash() &&
           repeat.arrivals == pipeline_cache.Arrivals();
}

void RasterizerMetal::KeepForRepeats(u64 arrivals) {
    repeat.regs = regs.reg_array;
    repeat.program_hash = pica.vs_setup.GetProgramCodeHash();
    repeat.swizzle_hash = pica.vs_setup.GetSwizzleDataHash();
    repeat.arrivals = arrivals;
    repeat.pass = render_manager.PassNumber();
    repeat.encoder = scheduler.RenderEncoder();
    repeat.valid = true;
}

void RasterizerMetal::RepeatDraw() {
    VideoCore::Bump(VideoCore::g_perf_counters.draws);
    VideoCore::Bump(VideoCore::g_perf_counters.repeated_draws);
    pica.dirty_regs.Reset(); // All as it was
    pipeline_cache.CountRepeat();
    CountUbershader(pipeline_cache.UsingUberConfig());
    if (accelerated.count == 0) {
        return;
    }
    id<MTLRenderCommandEncoder> encoder = render_manager.Encoder();
    BindVertices(encoder);
    if (ProgramUniformsChanged()) {
        BindProgramUniforms(encoder);
    }
    BeginCount(encoder);
    EncodeDraw(encoder);
    EndCount(encoder);
    CountWork();
}

void RasterizerMetal::BindVertexBuffer(id<MTLRenderCommandEncoder> encoder, u32 index,
                                       u32 offset) {
    const u32 bit = 1u << index;
    if ((bound.vertex_buffers & bit) == 0) {
        [encoder setVertexBuffer:vertex_buffer.Handle()
                          offset:offset
                         atIndex:Binding::VertexBuffers + index];
    } else if (bound.vertex_offsets[index] != offset) {
        [encoder setVertexBufferOffset:offset atIndex:Binding::VertexBuffers + index];
    }
    bound.vertex_buffers |= bit;
    bound.vertex_offsets[index] = offset;
}

void RasterizerMetal::BindVertices(id<MTLRenderCommandEncoder> encoder) {
    for (u32 i = 0; i < accelerated.binding_count; ++i) {
        BindVertexBuffer(encoder, i, accelerated.binding_offsets[i]);
    }
}

void RasterizerMetal::BindProgramUniforms(id<MTLRenderCommandEncoder> encoder) {
    if (bound.vs_pica) {
        [encoder setVertexBufferOffset:program_uniforms.offset atIndex:Binding::VSPicaUniforms];
    } else {
        [encoder setVertexBuffer:vertex_buffer.Handle()
                          offset:program_uniforms.offset
                         atIndex:Binding::VSPicaUniforms];
    }
    bound.vs_pica = true;
    bound.vs_pica_offset = program_uniforms.offset;
}

void RasterizerMetal::EncodeDraw(id<MTLRenderCommandEncoder> encoder) {
    const MTLPrimitiveType type =
        accelerated.strip ? MTLPrimitiveTypeTriangleStrip : MTLPrimitiveTypeTriangle;
    if (accelerated.indexed) {
        [encoder drawIndexedPrimitives:type
                            indexCount:accelerated.count
                             indexType:MTLIndexTypeUInt16
                           indexBuffer:vertex_buffer.Handle()
                     indexBufferOffset:accelerated.index_offset];
    } else {
        [encoder drawPrimitives:type vertexStart:0 vertexCount:accelerated.count];
    }
}

bool RasterizerMetal::UseVertexInterpreter(const VertexLayout& layout) {
    using namespace Pica::Shader::Generator;
    const PicaVSConfig* config = pipeline_cache.UseVertexInterpreter();
    if (!config) {
        return false;
    }
    std::array<GLSL::VSInterpreterAttribute, 16> attributes{};
    for (u32 reg = 0; reg < 16; ++reg) {
        const auto& attribute = layout.attributes[reg];
        attributes[reg] = {
            .offset = accelerated.binding_offsets[attribute.binding] + attribute.offset,
            .stride = layout.strides[attribute.binding],
            .type = attribute.type,
            .size = attribute.size,
        };
    }
    // Decoded once per program (and length).
    const u32 code_length = GLSL::InterpreterCodeLength(pica.vs_setup, *config);
    const u64 key = config->Hash() ^ (u64{code_length} << 48);
    auto [it, is_new] = jelly_programs.try_emplace(key);
    JellyProgram& program = it->second;
    if (is_new) {
        program.code = GLSL::DecodeJellyProgram(pica.vs_setup, code_length);
        program.inputs = GLSL::JellyInputMask(program.code);
    }
    const u32 max_words = GLSL::VSInterpreterData::CodeBase +
                          static_cast<u32>(program.code.size()) +
                          GLSL::VSInterpreterData::AttributeWords;
    // An instruction is read as one uint4.
    const auto mapping = vertex_buffer.Map(max_words * sizeof(u32), 16);
    const u32 words = GLSL::PackVertexInterpreterData(
        pica.vs_setup, *config, 0, pipeline_cache.AccurateMul(),
        std::span<u32>(reinterpret_cast<u32*>(mapping.data), max_words), attributes, program.code);
    reinterpret_cast<u32*>(mapping.data)[GLSL::JellyInputMaskWord] = program.inputs;
    vertex_buffer.Commit(words * sizeof(u32));
    accelerated.interp_offset = mapping.offset;
    accelerated.interpreter = true;
    return true;
}

bool RasterizerMetal::SetupVertexArray(const VertexArrayInfo& info, VertexLayout& layout) {
    const auto& vertex_attributes = regs.pipeline.vertex_attributes;
    const PAddr base_address = vertex_attributes.GetPhysicalBaseAddress();
    const u32 vertex_num = info.vs_input_index_max - info.vs_input_index_min + 1;
    std::array<bool, 16> enabled{};
    u32 binding = 0;

    for (const auto& loader : vertex_attributes.attribute_loaders) {
        if (loader.component_count == 0 || loader.byte_count == 0) {
            continue;
        }
        // Where each attribute is in the PICA's data, and where Metal wants it: at a multiple
        // of 4 bytes.
        struct Part {
            u32 from;
            u32 to;
            u32 bytes;
        };
        std::array<Part, 12> parts{};
        u32 num_parts = 0;
        u32 offset = 0;
        u32 packed = 0;
        bool moved = false;
        for (u32 comp = 0; comp < loader.component_count && comp < 12; ++comp) {
            const u32 attribute_index = loader.GetComponent(comp);
            if (attribute_index >= 12) {
                // Ids 12 to 15 are 4, 8, 12 and 16 bytes of padding.
                offset = Common::AlignUp(offset, 4u) + (attribute_index - 11) * 4;
                packed = Common::AlignUp(packed, 4u) + (attribute_index - 11) * 4;
                continue;
            }
            const u32 size = vertex_attributes.GetNumElements(attribute_index);
            if (size == 0) {
                continue;
            }
            offset =
                Common::AlignUp(offset, vertex_attributes.GetElementSizeInBytes(attribute_index));
            packed = Common::AlignUp(packed, 4u);
            const u32 bytes = vertex_attributes.GetStride(attribute_index);
            const u32 reg = regs.vs.GetRegisterForAttribute(attribute_index);
            if (reg >= 16) {
                return false;
            }
            layout.attributes[reg] = {
                .binding = static_cast<u8>(binding),
                .type = static_cast<u8>(vertex_attributes.GetFormat(attribute_index)),
                .size = static_cast<u8>(size),
                .offset = packed,
            };
            enabled[reg] = true;
            parts[num_parts++] = {offset, packed, bytes};
            moved |= offset != packed;
            offset += bytes;
            packed += bytes;
        }
        const u32 stride = Common::AlignUp(std::max<u32>(packed, loader.byte_count), 4u);

        const PAddr data_addr =
            base_address + loader.data_offset + info.vs_input_index_min * loader.byte_count;
        const u32 data_size = loader.byte_count * vertex_num;
        res_cache.FlushRegion(data_addr, data_size);
        // Through GetPhysicalPointer: on the PICA thread it gives the copy made with the draw.
        const u8* src = memory.GetPhysicalPointer(data_addr);
        if (!src) {
            return false;
        }
        const u32 size = stride * vertex_num;
        const auto write = [&](u8* dst) {
            if (!moved && stride == loader.byte_count) {
                std::memcpy(dst, src, data_size);
            } else if (!moved) {
                for (u32 vertex = 0; vertex < vertex_num; ++vertex) {
                    std::memcpy(dst + vertex * stride, src + vertex * loader.byte_count,
                                loader.byte_count);
                }
            } else {
                for (u32 vertex = 0; vertex < vertex_num; ++vertex) {
                    for (u32 part = 0; part < num_parts; ++part) {
                        std::memcpy(dst + vertex * stride + parts[part].to,
                                    src + vertex * loader.byte_count + parts[part].from,
                                    parts[part].bytes);
                    }
                }
            }
        };
        const u64 how =
            moved ? Common::ComputeHash64(parts.data(), num_parts * sizeof(Part)) : u64{0};
        accelerated.binding_offsets[binding] = PlaceDrawData(
            data_addr, data_size, size, {u64{stride} << 32 | loader.byte_count, how}, write);
        layout.strides[binding] = stride;
        ++binding;
    }

    // The last binding holds the fixed attributes and the default one, the same for every vertex.
    std::array<float, 17 * 4> fixed{};
    static const Common::Vec4f default_attribute{0.f, 0.f, 0.f, 1.f};
    std::memcpy(fixed.data(), default_attribute.AsArray(), sizeof(Common::Vec4f));
    u32 fixed_offset = sizeof(Common::Vec4f);
    for (u32 i = 0; i < 16; ++i) {
        if (!vertex_attributes.IsDefaultAttribute(i)) {
            continue;
        }
        const u32 reg = regs.vs.GetRegisterForAttribute(i);
        if (reg >= 16 || enabled[reg]) {
            continue;
        }
        const auto& attr = pica.input_default_attributes[i];
        const std::array<float, 4> data = {attr.x.ToFloat32(), attr.y.ToFloat32(),
                                           attr.z.ToFloat32(), attr.w.ToFloat32()};
        std::memcpy(fixed.data() + fixed_offset / sizeof(float), data.data(), sizeof(data));
        layout.attributes[reg] = {
            .binding = static_cast<u8>(binding),
            .type = static_cast<u8>(Pica::PipelineRegs::VertexAttributeFormat::FLOAT),
            .size = 4,
            .offset = fixed_offset,
        };
        enabled[reg] = true;
        fixed_offset += sizeof(data);
    }
    for (u32 i = 0; i < 16; ++i) {
        if (!enabled[i]) {
            layout.attributes[i] = {
                .binding = static_cast<u8>(binding),
                .type = static_cast<u8>(Pica::PipelineRegs::VertexAttributeFormat::FLOAT),
                .size = 4,
                .offset = 0,
            };
        }
    }
    FixedAttributes& last = fixed_attributes;
    if (last.tick != scheduler.CurrentTick() || last.size != fixed_offset ||
        std::memcmp(last.data.data(), fixed.data(), last.size) != 0) {
        const auto mapping = vertex_buffer.Map(fixed_offset, 4);
        std::memcpy(mapping.data, fixed.data(), fixed_offset);
        vertex_buffer.Commit(fixed_offset);
        last = {fixed, fixed_offset, mapping.offset, scheduler.CurrentTick()};
    }
    layout.strides[binding] = 0;
    accelerated.binding_offsets[binding] = last.offset;
    layout.binding_count = binding + 1;
    accelerated.binding_count = binding + 1;
    return true;
}

void RasterizerMetal::SetupIndices(const VertexArrayInfo& info, bool is_indexed) {
    const u32 count = regs.pipeline.num_vertices;
    const bool fan = regs.pipeline.triangle_topology == Pica::PipelineRegs::TriangleTopology::Fan;
    accelerated.indexed = is_indexed || fan;
    accelerated.count = count;
    if (!accelerated.indexed) {
        return;
    }
    const PAddr address =
        regs.pipeline.vertex_attributes.GetPhysicalBaseAddress() + regs.pipeline.index_array.offset;
    const u8* const data = is_indexed ? memory.GetPhysicalPointer(address) : nullptr;
    const bool u8_indices = regs.pipeline.index_array.format == 0;
    // Every index as the place of its vertex in the copied data.
    const auto index_at = [&](u32 i) -> u16 {
        if (!data) {
            return static_cast<u16>(i);
        }
        const u32 index = u8_indices ? data[i] : reinterpret_cast<const u16*>(data)[i];
        return static_cast<u16>(index - info.vs_input_index_min);
    };
    // Metal has no triangle fans: each triangle of one becomes three indices.
    const u32 out_count = fan ? (count >= 3 ? (count - 2) * 3 : 0) : count;
    const auto write = [&](u8* dst) {
        u16* out = reinterpret_cast<u16*>(dst);
        if (fan) {
            for (u32 i = 2; i < count; ++i) {
                *out++ = index_at(0);
                *out++ = index_at(i - 1);
                *out++ = index_at(i);
            }
        } else {
            for (u32 i = 0; i < count; ++i) {
                out[i] = index_at(i);
            }
        }
    };
    const u32 size = std::max(out_count, 1u) * sizeof(u16);
    const std::array<u64, 2> how{u64{info.vs_input_index_min} << 2 | u64{fan} << 1 | u8_indices,
                                 ~u64{0}};
    accelerated.index_offset =
        PlaceDrawData(data ? address : 0, count * (u8_indices ? 1 : 2), size, how, write);
    accelerated.count = out_count;
}

template <typename Write>
u32 RasterizerMetal::PlaceDrawData(PAddr addr, u32 read_size, u32 size,
                                   const std::array<u64, 2>& how, Write&& write) {
    KeptData* kept = nullptr;
    const auto* const copy = addr != 0 ? Memory::MemorySystem::FindGpuReadCopy(addr) : nullptr;
    const u32 into = copy ? addr - copy->start : 0;
    if (copy && copy->slot != 0 && read_size <= copy->size - into) {
        const std::array<u64, 4> key{copy->slot, u64{copy->slot_offset + into} << 32 | read_size,
                                     how[0], how[1]};
        kept = &kept_data[Common::ComputeHash64(key.data(), sizeof(key))];
        kept->frame = frame_number;
        if (kept->version == copy->version &&
            vertex_buffer.Reuse(kept->offset, size, kept->lap)) {
            return kept->offset;
        }
    }
    const auto mapping = vertex_buffer.Map(size, 4);
    write(mapping.data);
    vertex_buffer.Commit(size);
    if (kept) {
        kept->version = copy->version;
        kept->offset = mapping.offset;
        kept->lap = vertex_buffer.Lap();
    }
    return mapping.offset;
}

void RasterizerMetal::SyncProgramUniforms() {
    const bool changed = vs_pica_data.SetWritten(pica.vs_setup);
    // In the ring now: finding room may have to wait for the GPU, which ends the pass.
    if (!changed && program_uniforms.lap != 0 &&
        vertex_buffer.Reuse(program_uniforms.offset, sizeof(vs_pica_data),
                            program_uniforms.lap)) {
        return;
    }
    const auto mapping = vertex_buffer.Map(sizeof(vs_pica_data), 32);
    std::memcpy(mapping.data, &vs_pica_data, sizeof(vs_pica_data));
    vertex_buffer.Commit(sizeof(vs_pica_data));
    program_uniforms = {mapping.offset, vertex_buffer.Lap()};
}

bool RasterizerMetal::ProgramUniformsChanged() const {
    return !bound.vs_pica || bound.vs_pica_offset != program_uniforms.offset;
}

bool RasterizerMetal::Draw(bool accelerate) {
    VideoCore::Bump(VideoCore::g_perf_counters.draws);
    repeat.valid = false;
    repeat.possible = false;
    SyncDrawState();

    const bool shadow_rendering = regs.framebuffer.IsShadowRendering();
    const bool has_stencil = regs.framebuffer.HasStencil();
    const PipelineKey& key = state.pipeline;
    const DepthStencilKey& ds = state.depth_stencil;

    const bool write_color_fb = shadow_rendering || key.write_mask != 0;
    const bool write_depth_fb =
        (ds.depth_test && ds.depth_write) || (has_stencil && ds.stencil_test && ds.write_mask != 0);
    const bool using_color_fb =
        regs.framebuffer.framebuffer.GetColorBufferPhysicalAddress() != 0 && write_color_fb;
    const bool using_depth_fb =
        !shadow_rendering && regs.framebuffer.framebuffer.GetDepthBufferPhysicalAddress() != 0 &&
        (write_depth_fb || regs.framebuffer.output_merger.depth_test_enable != 0 ||
         (has_stencil && ds.stencil_test));

    // A draw that leaves depth alone would get a framebuffer without it, which ends the pass. Keep
    // the depth buffer of the pass that's going on instead, if it has the same targets. (One that
    // reads its own target ends the pass anyway.)
    const auto& config = regs.framebuffer.framebuffer;
    DepthTarget targets = {
        .textures = render_manager.OpenTargets(),
        .color_address = config.GetColorBufferPhysicalAddress(),
        .depth_address = config.GetDepthBufferPhysicalAddress(),
        .color_format = static_cast<u32>(config.color_format.Value()),
        .depth_format = static_cast<u32>(config.depth_format.Value()),
        .width = config.GetWidth(),
        .height = config.GetHeight(),
    };
    // The shader can read its own place in the target without a copy.
    const bool may_read_in_place =
        std::exchange(reads_in_place, false) && using_color_fb && !shadow_rendering;
    const auto draw_textures = regs.texturing.GetTextures();
    const bool keep_depth = !using_depth_fb && using_color_fb && !shadow_rendering &&
                            targets.depth_address != 0 && targets.textures[0] &&
                            targets == depth_target &&
                            (may_read_in_place ||
                             std::ranges::none_of(draw_textures, [&](const auto& texture) {
                                 return texture.enabled && texture.config.GetPhysicalAddress() ==
                                                               targets.color_address;
                             }));

    const auto fb_helper =
        res_cache.GetFramebufferSurfaces(using_color_fb, using_depth_fb || keep_depth);
    const Framebuffer* framebuffer = fb_helper.Framebuffer();
    if (!framebuffer->IsValid()) {
        return true;
    }
    if (framebuffer->Attachment(SurfaceType::Color) &&
        framebuffer->Attachment(SurfaceType::DepthStencil)) {
        targets.textures = {(__bridge void*)framebuffer->Attachment(SurfaceType::Color),
                            (__bridge void*)framebuffer->Attachment(SurfaceType::DepthStencil)};
        depth_target = targets;
    }

    const auto draw_rect = fb_helper.DrawRect();
    if (draw_rect.GetArea() == 0) {
        return true;
    }
    Common::Rectangle<u32> scissor_rect = draw_rect;
    if (regs.rasterizer.scissor_test.mode == Pica::RasterizerRegs::ScissorMode::Include) {
        const Common::Rectangle<s32> draw = draw_rect;
        const Common::Rectangle<s32> box = fb_helper.Scissor();
        const Common::Rectangle<s32> both{
            std::max(draw.left, box.left), std::min(draw.top, box.top),
            std::min(draw.right, box.right), std::max(draw.bottom, box.bottom)};
        if (both.left >= both.right || both.bottom >= both.top) {
            return true; // Nothing is inside of it.
        }
        scissor_rect = both;
    }

    fs_data.framebuffer_scale = static_cast<int>(framebuffer->Scale());
    const auto [scissor_x1, scissor_y2, scissor_x2, scissor_y1] = fb_helper.Scissor();
    if (fs_data.scissor_x1 != scissor_x1 || fs_data.scissor_x2 != scissor_x2 ||
        fs_data.scissor_y1 != scissor_y1 || fs_data.scissor_y2 != scissor_y2) {
        fs_data.scissor_x1 = scissor_x1;
        fs_data.scissor_x2 = scissor_x2;
        fs_data.scissor_y1 = scissor_y1;
        fs_data.scissor_y2 = scissor_y2;
    }

    // Without a depth test or write, nothing uses the depth the shader works out.
    const bool uses_depth =
        ds.depth_test &&
        (ds.depth_write || ds.depth_func != Pica::FramebufferRegs::CompareFunc::Always);
    const Pica::Shader::FSConfig fs_config =
        MakeConfig(regs, !framebuffer->Attachment(VideoCore::SurfaceType::DepthStencil) ||
                             (!uses_depth && !shadow_rendering && pipeline_cache.LeanDepth()));
    uses_w_buffer |= uses_depth && regs.rasterizer.depthmap_enable ==
                                       Pica::RasterizerRegs::DepthBuffering::WBuffering;
    if (stage_search && fs_config.lighting.enable) {
        // The lights themselves aren't part of a material.
        const auto material_part = [](Pica::Shader::LightConfig lighting) {
            lighting.src_num.Assign(0);
            lighting.lights = {};
            return lighting;
        };
        const auto lighting = material_part(fs_config.lighting);
        const auto same = [&](const auto& known) {
            const auto other = material_part(known);
            return std::memcmp(&other, &lighting, sizeof(other)) == 0;
        };
        constexpr std::size_t MostLighting = 8;
        if (known_lighting.size() < MostLighting && std::ranges::none_of(known_lighting, same)) {
            known_lighting.push_back(fs_config.lighting);
            for (const auto& stages : lit_stages) {
                AddFoundStages(stages, fs_config.lighting);
            }
        }
    }

    PipelineKey pipeline_key = key;
    pipeline_key.color = framebuffer->Format(SurfaceType::Color);
    pipeline_key.depth = framebuffer->Format(SurfaceType::DepthStencil);
    pipeline_key.shadow = shadow_rendering;
    // With blending on, the PICA ignores the logic op, even when the blend is a plain copy (and
    // the key says no blending).
    const auto& merger = regs.framebuffer.output_merger;
    pipeline_cache.SetBlendState(pipeline_key, merger.alphablend_enable
                                                   ? Pica::FramebufferRegs::LogicOp::Copy
                                                   : merger.logic_op.Value());
    bool in_place = false;
    if (may_read_in_place && use_in_place) {
        Surface& surface = res_cache.GetTextureSurface(draw_textures[0]);
        id<MTLTexture> target = framebuffer->Attachment(SurfaceType::Color);
        if (target && surface.Texture() == target) {
            // Until its own shader is there, it reads a copy as before.
            auto in_place_config = fs_config;
            in_place_config.framebuffer.texture0_in_place.Assign(1);
            pipeline_cache.UseFragmentShader(in_place_config);
            in_place = pipeline_cache.HasOwnPipeline(pipeline_key);
        }
    }
    SyncTextureUnits(framebuffer, in_place);
    if (!in_place) {
        pipeline_cache.UseFragmentShader(fs_config);
    }
    SyncAndUploadLUTs();
    SyncAndUploadLUTsLF();
    // A depth-only draw kept in the open color and depth pass: color writes off.
    const bool merged = !shadow_rendering && !pipeline_cache.CurrentReadsDestination() &&
                        render_manager.MergesDepthOnly(framebuffer);
    if (merged) {
        pipeline_key.color = render_manager.MergedColorFormat();
        pipeline_key.write_mask = 0;
        pipeline_key.blend_enable = 0;
        pipeline_key.color_eq = {};
        pipeline_key.alpha_eq = {};
        pipeline_key.src_color = {};
        pipeline_key.dst_color = {};
        pipeline_key.src_alpha = {};
        pipeline_key.dst_alpha = {};
        pipeline_cache.SetBlendState(pipeline_key, Pica::FramebufferRegs::LogicOp::Copy);
    }
    draw_is_new = pipeline_cache.IsNew(frame_number);
    if (begins_stand_ins && !pipeline_cache.HasOwnPipeline(pipeline_key)) {
        BeginStandIns();
    }
    draw_time = draw_is_new ? NewUberTime() : uber_time;
    if (use_costs && !costs.IsStarted() && pipeline_cache.UbershaderTime() > 0.0 &&
        IsPicture(*framebuffer)) {
        const double pixels = Pixels(framebuffer->Width(), framebuffer->Height());
        const double whole = pixels * pipeline_cache.UbershaderTime();
        costs.Start(pixels * pipeline_cache.PassTime(), FirstUberTime(), whole,
                    whole * UsuallyCovered);
        uber_time = costs.PerPixels();
    }
    if (pipeline_key.write_mask != 0 && IsPicture(*framebuffer) &&
        !pipeline_cache.HasOwnPipeline(pipeline_key)) {
        LookAhead(framebuffer->Scale());
    }
    id<MTLRenderPipelineState> pipeline = pipeline_cache.GetPipeline(pipeline_key);
    if (!pipeline) {
        return false;
    }
    pipeline_cache.NoteShare();
    DepthStencilKey ds_key = ds;
    if (pipeline_key.depth == PixelFormat::Invalid || shadow_rendering) {
        ds_key = {};
    } else if (pipeline_key.depth != PixelFormat::D24S8) {
        ds_key.stencil_test = 0;
    }
    if (!ds_key.depth_test) {
        ds_key.depth_write = 0;
        ds_key.depth_func = {};
    }
    if (!ds_key.stencil_test) {
        ds_key.read_mask = ds_key.write_mask = 0;
        ds_key.stencil_func = {};
        ds_key.stencil_fail = ds_key.depth_fail = ds_key.depth_pass = {};
    }
    BlitHelper& blit_helper = runtime.GetBlitHelper();
    id<MTLTexture> color_target = framebuffer->Attachment(SurfaceType::Color);
    id<MTLTexture> depth_stencil_target = framebuffer->Attachment(SurfaceType::DepthStencil);
    u8 stencil_reference = state.stencil_reference;
    const u8 stencil_needed = ds_key.BitsNeeded(stencil_reference);
    const u8 stencil_written = ds_key.BitsWritten();
    const bool reads_depth =
        (ds_key.depth_test && ds_key.depth_func != Pica::FramebufferRegs::CompareFunc::Always) ||
        (ds_key.stencil_test && ds_key.stencil_func != Pica::FramebufferRegs::CompareFunc::Always);
    stencil_use.Use(stencil_needed, frame_number);
    // Such a shader needs no marks, so the game can have the stencil buffer.
    const bool by_itself = pipeline_cache.LeavesOutItself();
    const bool can_mark =
        framebuffer->Attachment(SurfaceType::DepthStencil) && framebuffer->HasStencil() && !merged;
    const bool own_marks = !framebuffer->Attachment(SurfaceType::DepthStencil) && most_halvings > 1;
    u32 most_marks = 0;
    if (own_marks) {
        most_marks = BlitHelper::MostHalvings;
    } else if (can_mark) {
        most_marks = std::min(stencil_use.FreeBits(frame_number), BlitHelper::MostHalvings);
    }
    const u8 mark_bits = BlitHelper::MarkBits(most_marks);
    const auto can_share = [&] {
        DepthStencilKey both = ds_key;
        u8 reference = stencil_reference;
        return both.LeaveOutMarked(BlitHelper::LeftOutBit(1), mark_bits, reference);
    };
    const bool can_halve =
        CanLeaveOut() && pipeline_key.write_mask != 0 &&
        (by_itself || (pipeline_cache.UbershaderTestsFirst() && most_marks != 0 && can_share()));
    halvings = 0;
    if (can_halve) {
        halvings = HalvingsFor(*framebuffer,
                               Pixels(static_cast<double>(scissor_rect.GetWidth()),
                                      static_cast<double>(scissor_rect.GetHeight())) *
                                   (costs.IsStarted() ? DrawShare() : 1.0),
                               most_marks);
    }
    target_work = &target_works[(__bridge const void*)color_target];
    if (target_work->frame != frame_number) {
        *target_work = {.frame = frame_number,
                        .before = target_work->now,
                        .fills_before = target_work->fills};
    }
    if (ahead.list == pica.ListNumber() && ahead.first == pica.DrawNumber()) {
        // This is the draw the list was read at.
        ahead.into[regs.framebuffer.framebuffer.GetColorBufferPhysicalAddress()] +=
            target_work->now;
    }
    if (KnowsAhead()) {
        const auto into =
            ahead.into.find(regs.framebuffer.framebuffer.GetColorBufferPhysicalAddress());
        target_work->ahead = into != ahead.into.end() ? into->second : 0.0;
    }
    if (halvings != 0 && use_shape_detail && !blit_helper.HasGaps(color_target)) {
        // Only if all that's drawn into it saves more than filling it in takes
        const double pixels = Pixels(static_cast<double>(scissor_rect.GetWidth()),
                                     static_cast<double>(scissor_rect.GetHeight()));
        const double now = target_work->now + pixels * DrawShare();
        const double work = std::max({target_work->before, target_work->ahead, now});
        const double filled = Pixels(static_cast<double>(scissor_rect.right),
                                     static_cast<double>(scissor_rect.top)) *
                              FillShare;
        // As often as in the last picture: each time something reads it in between
        const u32 fills = std::max(target_work->fills_before, target_work->fills + 1);
        const double left = pipeline_cache.ShareLeft(halvings, by_itself, blit_helper.BlockWidth());
        if (work * (1.0 - left) <= filled * fills) {
            halvings = 0;
        }
    }
    id<MTLTexture> marks = nil;
    if (halvings != 0 && !can_mark && !by_itself) {
        id<MTLRenderPipelineState> marked = pipeline_cache.GetMarkedPipeline(pipeline_key);
        if (marked && pipeline_cache.UbershaderTestsFirst()) {
            pipeline = marked;
            marks = blit_helper.MarksFor(color_target);
        } else {
            halvings = 0;
        }
    }
    frame_halvings = std::max(frame_halvings, halvings);
    const bool uses_marks = halvings != 0 && !by_itself;
    if (uses_marks) {
        ds_key.LeaveOutMarked(BlitHelper::LeftOutBit(halvings), mark_bits, stencil_reference);
    }
    if (halvings != 0) {
        VideoCore::Bump(VideoCore::g_perf_counters.checkered_draws);
        VideoCore::Bump(VideoCore::g_perf_counters.halvings, halvings);
    }
    id<MTLDepthStencilState> depth_stencil = pipeline_cache.GetDepthStencil(ds_key);

    u32 vertex_count = 0;
    u32 vertex_offset = 0;
    if (!accelerate) {
        vertex_count = static_cast<u32>(vertex_batch.size());
        const u32 vertex_size = vertex_count * sizeof(HardwareVertex);
        const auto mapping = vertex_buffer.Map(vertex_size, 4);
        std::memcpy(mapping.data, vertex_batch.data(), vertex_size);
        vertex_buffer.Commit(vertex_size);
        vertex_offset = mapping.offset;
    }

    // Swarm: copies waiting on this draw's targets or textures go out first.
    if (blit_helper.HasPending()) {
        blit_helper.FlushIfTouches(color_target, depth_stencil_target);
        blit_helper.FlushIfTouches(framebuffer->ShadowTexture());
        for (id<MTLTexture> texture : textures) {
            blit_helper.FlushIfTouches(texture);
        }
    }
    // A clear waits for the next pass that draws to its texture; one this draw reads must be done
    // first, so the open pass ends and the next one starts after it. The same goes for a shadow
    // map, which isn't an attachment of its pass.
    if (scheduler.ClearPending(framebuffer->ShadowTexture())) {
        render_manager.EndRendering();
    }
    for (id<MTLTexture> texture : textures) {
        if (scheduler.ClearPending(texture)) {
            render_manager.EndRendering();
            break;
        }
    }
    if (blit_helper.HasGaps()) {
        for (id<MTLTexture> texture : textures) {
            if (texture != color_target) {
                blit_helper.FillIfRead(texture);
            }
        }
    }
    const u32 fb_width = framebuffer->Width();
    const u32 fb_height = framebuffer->Height();
    const u32 scissor_left = std::min(scissor_rect.left, fb_width);
    const u32 scissor_top = std::min(scissor_rect.bottom, fb_height);
    const u32 scissor_right = std::min(scissor_rect.right, fb_width);
    const u32 scissor_bottom = std::min(scissor_rect.top, fb_height);
    if (scissor_right <= scissor_left || scissor_bottom <= scissor_top) {
        return true;
    }
    if (marks) {
        id<MTLRenderCommandEncoder> before = render_manager.Encoder();
        render_manager.BeginRendering(framebuffer, scissor_right, scissor_bottom, marks);
        if (render_manager.Encoder() != before) {
            blit_helper.ForgetMarks();
        }
    } else {
        render_manager.BeginRendering(framebuffer, scissor_right, scissor_bottom, merged);
    }
    const u8 marked = blit_helper.MarkedBits(depth_stencil_target);
    if ((stencil_needed & marked) != 0 && color_target) {
        blit_helper.UnmarkBlocks(depth_stencil_target);
    } else if ((stencil_written & blit_helper.KeptMarks(depth_stencil_target)) != 0) {
        blit_helper.OverwroteMarks();
    }
    if (uses_marks) {
        blit_helper.MarkBlocks(marks ? marks : depth_stencil_target, mark_bits);
    }
    if (halvings != 0 && (ds_key.depth_write || stencil_written != 0)) {
        blit_helper.LeftDepthGaps(depth_stencil_target, scissor_right, scissor_bottom, halvings);
    }
    const u32 gaps =
        std::max(halvings, reads_depth ? blit_helper.DepthGaps(depth_stencil_target) : 0u);
    if (color_target && gaps != 0) {
        if (!blit_helper.HasGaps(color_target)) {
            ++target_work->fills;
            // Time that the pictures' other draws don't have
            const double fill_time =
                Pixels(static_cast<double>(scissor_right), static_cast<double>(scissor_bottom)) *
                FillShare * pipeline_cache.UbershaderTime();
            frame_uber_time += fill_time;
            frame_fill_time += fill_time;
        }
        blit_helper.LeftGaps(color_target, scissor_right, scissor_bottom, gaps);
    }
    id<MTLRenderCommandEncoder> encoder = render_manager.Encoder();
    const bool new_pass = bound_pass != render_manager.PassNumber();
    if (new_pass) {
        bound_pass = render_manager.PassNumber();
        bound_pipeline = nil;
        bound_depth_stencil = nil;
        bound = {};
        [encoder setDepthClipMode:MTLDepthClipModeClamp];
    }

    if (accelerate && accelerated.count == 0) {
        return true;
    }

    // The same viewport and winding as the Vulkan backend.
    const auto view = fb_helper.Viewport();
    const MTLViewport viewport{static_cast<double>(view.x),
                               static_cast<double>(view.y),
                               static_cast<double>(view.width),
                               static_cast<double>(view.height),
                               0.0,
                               1.0};
    const MTLScissorRect scissor{scissor_left, scissor_top, scissor_right - scissor_left,
                                 scissor_bottom - scissor_top};
    using CullMode = Pica::RasterizerRegs::CullMode;
    MTLCullMode cull = MTLCullModeNone;
    if (state.cull_mode == CullMode::KeepClockWise ||
        state.cull_mode == CullMode::KeepCounterClockWise) {
        cull = state.flip_viewport ? MTLCullModeFront : MTLCullModeBack;
    }
    const MTLWinding winding = state.cull_mode == CullMode::KeepCounterClockWise
                                   ? MTLWindingClockwise
                                   : MTLWindingCounterClockwise;
    const bool uses_uber = pipeline_cache.UsingUberConfig();
    const auto& uber = pipeline_cache.UberConfig();

    // Not when it reads what it draws to: each draw needs its own copy of that.
    repeat.possible = accelerate && !accelerated.interpreter && !reads_target;

    // Only what changed since the pass's last draw is sent.
    const auto same_bytes = [](const auto& a, const auto& b) {
        static_assert(sizeof(a) == sizeof(b));
        return std::memcmp(&a, &b, sizeof(a)) == 0;
    };
    if (pipeline != bound_pipeline) {
        [encoder setRenderPipelineState:pipeline];
        bound_pipeline = pipeline;
    }
    if (depth_stencil != bound_depth_stencil) {
        [encoder setDepthStencilState:depth_stencil];
        bound_depth_stencil = depth_stencil;
    }
    if (!bound.output || !same_bytes(viewport, bound.viewport)) {
        [encoder setViewport:viewport];
        bound.viewport = viewport;
    }
    if (!bound.output || !same_bytes(scissor, bound.scissor)) {
        [encoder setScissorRect:scissor];
        bound.scissor = scissor;
    }
    if (!bound.output || cull != bound.cull) {
        [encoder setCullMode:cull];
        bound.cull = cull;
    }
    if (!bound.output || winding != bound.winding) {
        [encoder setFrontFacingWinding:winding];
        bound.winding = winding;
    }
    if (!bound.output || state.blend_color != bound.blend_color) {
        const Common::Vec4f blend{static_cast<float>(state.blend_color & 0xFF) / 255.0f,
                                  static_cast<float>((state.blend_color >> 8) & 0xFF) / 255.0f,
                                  static_cast<float>((state.blend_color >> 16) & 0xFF) / 255.0f,
                                  static_cast<float>((state.blend_color >> 24) & 0xFF) / 255.0f};
        [encoder setBlendColorRed:blend.r() green:blend.g() blue:blend.b() alpha:blend.a()];
        bound.blend_color = state.blend_color;
    }
    if (!bound.output || stencil_reference != bound.stencil_reference) {
        [encoder setStencilReferenceValue:stencil_reference];
        bound.stencil_reference = stencil_reference;
    }
    bound.output = true;

    if (!bound.vs || !same_bytes(vs_data, bound.vs_data)) {
        [encoder setVertexBytes:&vs_data length:sizeof(vs_data) atIndex:Binding::VSUniforms];
        bound.vs_data = vs_data;
        bound.vs = true;
    }
    if (accelerate) {
        BindVertices(encoder);
        if (ProgramUniformsChanged()) {
            BindProgramUniforms(encoder);
        }
        if (accelerated.interpreter) {
            [encoder setVertexBuffer:vertex_buffer.Handle()
                              offset:accelerated.interp_offset
                             atIndex:Binding::VSInterpData];
            if (!bound.vertex_data) {
                [encoder setVertexBuffer:vertex_buffer.Handle()
                                  offset:0
                                 atIndex:Binding::VertexData];
                bound.vertex_data = true;
            }
        }
    } else {
        BindVertexBuffer(encoder, 0, vertex_offset);
    }
    if (!bound.fs || !same_bytes(fs_data, bound.fs_data)) {
        [encoder setFragmentBytes:&fs_data length:sizeof(fs_data) atIndex:Binding::FSUniforms];
        bound.fs_data = fs_data;
        bound.fs = true;
        bound.uber = false; // Its lights and color stages are made from them too.
    }
    if (!bound.luts) {
        [encoder setFragmentBuffer:texture_lf_buffer.Handle() offset:0 atIndex:Binding::LutLF];
        [encoder setFragmentBuffer:texture_buffer.Handle() offset:0 atIndex:Binding::LutRG];
        [encoder setFragmentBuffer:texture_buffer.Handle() offset:0 atIndex:Binding::LutRGBA];
        bound.luts = true;
    }
    const std::optional<u32> shape = pipeline_cache.UsingShape();
    u64 pollen_id = 0;
    const auto* const mini = pipeline_cache.UsingPollen(pollen_id);
    const std::array<f32, 2> own_blocks =
        by_itself && halvings != 0
            ? std::array{static_cast<f32>(halvings),
                         static_cast<f32>(std::countr_zero(blit_helper.BlockWidth()))}
            : std::array<f32, 2>{};
    if (uses_uber && (!bound.uber || bound.uber_shape != shape || bound.uber_pollen != pollen_id ||
                      bound.uber_blocks != own_blocks || !same_bytes(uber, bound.uber_data))) {
        auto prepared = uber;
        prepared.proctex_lod[2] = own_blocks[0];
        prepared.proctex_lod[3] = own_blocks[1];
        auto draw = Pica::Shader::Generator::MSL::PrepareUberDraw(prepared, fs_data, shape);
        if (mini) {
            const auto numbers =
                Pica::Shader::Generator::MSL::Pollen::Numbers(*mini, uber, fs_data);
            if (numbers) {
                draw.stages = numbers->stages;
            } else {
                LOG_ERROR(Render, "Metal: no numbers for {}", mini->Name());
            }
            constexpr std::size_t MostBytes = 4096; // What setFragmentBytes takes
            const std::size_t size =
                numbers ? numbers->slots.size() * sizeof(numbers->slots[0]) : 0;
            if (size > MostBytes) {
                // Not from a stream buffer: making room there can end the encoder.
                id<MTLBuffer> slots =
                    [encoder.device newBufferWithBytes:numbers->slots.data()
                                                length:size
                                               options:MTLResourceStorageModeShared];
                [encoder setFragmentBuffer:slots offset:0 atIndex:Binding::WideSlots];
            } else if (size != 0) {
                [encoder setFragmentBytes:numbers->slots.data()
                                   length:size
                                  atIndex:Binding::WideSlots];
            }
        }
        bound.uber_shape = shape;
        bound.uber_pollen = pollen_id;
        bound.uber_blocks = own_blocks;
        [encoder setFragmentBytes:&prepared length:sizeof(prepared) atIndex:Binding::UberConfig];
        [encoder setFragmentBytes:&draw length:sizeof(draw) atIndex:Binding::UberDraw];
        bound.uber_data = uber;
        bound.uber = true;
    }
    if (const auto* called = pipeline_cache.UsingCalled();
        called && bound.blocks != (__bridge const void*)called->table) {
        bound.blocks = (__bridge const void*)called->table;
        [encoder setFragmentBytes:&called->calls
                           length:sizeof(called->calls)
                          atIndex:Binding::BlockCalls];
        [encoder setFragmentVisibleFunctionTable:called->table atBufferIndex:Binding::Blocks];
    }
    CountUbershader(uses_uber);
    for (u32 i = 0; i < textures.size(); ++i) {
        if (textures[i] && textures[i] != bound.textures[i]) {
            [encoder setFragmentTexture:textures[i] atIndex:i];
            scheduler.MarkUsed(textures[i]);
            bound.textures[i] = textures[i];
        }
    }
    for (u32 i = 0; i < samplers.size(); ++i) {
        if (samplers[i] != bound.samplers[i]) {
            [encoder setFragmentSamplerState:samplers[i] atIndex:i];
            bound.samplers[i] = samplers[i];
        }
    }
    vs_data_dirty = false;
    fs_data_dirty = false;
    CountWork();

    BeginCount(encoder);
    if (accelerate) {
        EncodeDraw(encoder);
    } else {
        [encoder drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:vertex_count];
    }
    EndCount(encoder);
    return true;
}

void RasterizerMetal::CountUbershader(bool uses_uber) const {
    // For tests: HONEYBEE_DRAWN_LOG=<file> gets what each draw's pixels are worked out with:
    // frame, kind, ubershader, scissor and halvings, compiles waiting.
    static std::FILE* const drawn_log = [] {
        const char* path = std::getenv("HONEYBEE_DRAWN_LOG");
        return path ? std::fopen(path, "w") : nullptr;
    }();
    if (drawn_log) {
        const char* const kind = !uses_uber                        ? "own"
                                 : pipeline_cache.UsingMaterial() ? "material"
                                 : pipeline_cache.UsingShape()    ? "shape"
                                 : bound.uber_pollen != 0         ? pipeline_cache.PollenKind()
                                                                  : "uber";
        std::fprintf(drawn_log, "%llu,%s,%u,%u,%u,%u,%zu\n",
                     static_cast<unsigned long long>(
                         VideoCore::g_perf_counters.frames_presented.load() + 1),
                     kind, uses_uber ? pipeline_cache.GivenUbershader() : 0,
                     static_cast<u32>(bound.scissor.width), static_cast<u32>(bound.scissor.height),
                     halvings, pipeline_cache.QueenWaiting());
    }
    if (!uses_uber) {
        return;
    }
    const auto& uber = pipeline_cache.UberConfig();
    auto& counters = VideoCore::g_perf_counters;
    if (pipeline_cache.UsingMaterial()) {
        VideoCore::Bump(counters.material_draws);
        return;
    }
    if (bound.uber_pollen != 0) {
        VideoCore::Bump(counters.pollen_draws);
        return;
    }
    if (pipeline_cache.UsingShape()) {
        VideoCore::Bump(counters.simple_draws);
        return;
    }
    VideoCore::Bump(counters.uber_draws);
    if (uber.light[0][0] != 0) {
        VideoCore::Bump(counters.uber_lit_draws);
    }
    if (uber.tex[3] != 0) {
        VideoCore::Bump(counters.uber_fog_draws);
    }
    if ((uber.tex2[3] & 8) != 0 && uber.tex2[2] != 0) {
        VideoCore::Bump(counters.uber_proctex_draws);
    }
}

void RasterizerMetal::FinishStartupWork(const std::atomic_bool& stop_loading,
                                        const VideoCore::DiskResourceLoadCallback& callback) {
    pipeline_cache.FinishStartupWork(
        stop_loading, [&callback](std::size_t value, std::size_t total) {
            if (callback) {
                callback(VideoCore::LoadCallbackStage::Build, value, total, {});
            }
        });
    if (uber_time == 0.0) {
        uber_time = FirstUberTime();
    }
}

double RasterizerMetal::FirstUberTime() const {
    // That test fills everything.
    return pipeline_cache.UbershaderTime() * (pixel_counter ? 1.0 : UsuallyCovered);
}

double RasterizerMetal::NewUberTime() const {
    if (costs.IsStarted()) {
        return uber_time;
    }
    // The last scene's speed says little about a new one, which can cover far more, even all of its
    // rectangles more than once. Expecting too much only takes detail from its first pictures.
    return std::max(uber_time, pipeline_cache.UbershaderTime());
}

void RasterizerMetal::StartShaderList() {
    pipeline_cache.StartShaderList();
}

void RasterizerMetal::SaveShaderList(const std::string& path, const std::atomic_bool& stop) {
    pipeline_cache.SaveShaderList(path, stop);
}

void RasterizerMetal::LoadShaderList(const std::string& path) {
    // For tests: HONEYBEE_SHADER_LIST=0
    if (const char* value = std::getenv("HONEYBEE_SHADER_LIST"); value && *value == '0') {
        return;
    }
    pipeline_cache.LoadShaderList(path);
}

void RasterizerMetal::SyncTextureUnits(const Framebuffer* framebuffer, bool in_place) {
    using TextureType = Pica::TexturingRegs::TextureConfig::TextureType;
    textures.fill(nil);
    reads_target = false;

    // Not a reference to the surface: getting a texture's surface can add surfaces, which moves
    // them all.
    id<MTLTexture> null_texture = res_cache.GetSurface(VideoCore::NULL_SURFACE_ID).Texture();
    id<MTLSamplerState> null_sampler = res_cache.GetSampler(VideoCore::NULL_SAMPLER_ID).Handle();
    id<MTLTexture> color_attachment = framebuffer->Attachment(SurfaceType::Color);

    const auto pica_textures = regs.texturing.GetTextures();
    for (u32 index = 0; index < pica_textures.size(); ++index) {
        const auto& texture = pica_textures[index];
        textures[index] = null_texture;
        samplers[index] = null_sampler;
        if (!texture.enabled) {
            continue;
        }
        if (index == 0 && in_place) {
            reads_target = true;
            continue;
        }
        if (index == 0) {
            switch (texture.config.type.Value()) {
            case TextureType::Shadow2D: {
                Surface& surface = res_cache.GetTextureSurface(texture);
                surface.flags |= VideoCore::SurfaceFlagBits::ShadowSource;
                textures[Binding::ShadowTexture] = surface.StorageView();
                color_attachment = framebuffer->Attachment(SurfaceType::Color); // Made anew?
                continue;
            }
            case TextureType::ShadowCube: {
                using CubeFace = Pica::TexturingRegs::CubeFace;
                auto info =
                    Pica::Texture::TextureInfo::FromPicaRegister(texture.config, texture.format);
                constexpr std::array faces = {
                    CubeFace::PositiveX, CubeFace::NegativeX, CubeFace::PositiveY,
                    CubeFace::NegativeY, CubeFace::PositiveZ, CubeFace::NegativeZ,
                };
                for (CubeFace face : faces) {
                    info.physical_address = regs.texturing.GetCubePhysicalAddress(face);
                    const VideoCore::SurfaceId id = res_cache.GetTextureSurface(info);
                    Surface& surface = res_cache.GetSurface(id);
                    surface.flags |= VideoCore::SurfaceFlagBits::ShadowSource;
                    textures[Binding::ShadowCubeFaces + static_cast<u32>(face)] =
                        surface.StorageView();
                }
                color_attachment = framebuffer->Attachment(SurfaceType::Color); // Made anew?
                continue;
            }
            case TextureType::TextureCube: {
                using CubeFace = Pica::TexturingRegs::CubeFace;
                const VideoCore::TextureCubeConfig config = {
                    .px = regs.texturing.GetCubePhysicalAddress(CubeFace::PositiveX),
                    .nx = regs.texturing.GetCubePhysicalAddress(CubeFace::NegativeX),
                    .py = regs.texturing.GetCubePhysicalAddress(CubeFace::PositiveY),
                    .ny = regs.texturing.GetCubePhysicalAddress(CubeFace::NegativeY),
                    .pz = regs.texturing.GetCubePhysicalAddress(CubeFace::PositiveZ),
                    .nz = regs.texturing.GetCubePhysicalAddress(CubeFace::NegativeZ),
                    .width = texture.config.width,
                    .levels = texture.config.lod.max_level + 1,
                    .format = texture.format,
                };
                const PAddr target = regs.framebuffer.framebuffer.GetColorBufferPhysicalAddress();
                reads_target |= target == config.px || target == config.nx ||
                                target == config.py || target == config.ny ||
                                target == config.pz || target == config.nz;
                Surface& surface = res_cache.GetTextureCube(config);
                textures[Binding::TextureCube] = surface.Texture();
                samplers[0] = res_cache.GetSampler(texture.config).Handle();
                continue;
            }
            default:
                break;
            }
        }
        Surface& surface = res_cache.GetTextureSurface(texture);
        Sampler& sampler = res_cache.GetSampler(texture.config);
        id<MTLTexture> view = surface.Texture();
        if (view && view == color_attachment) {
            // Drawing reads what it draws to: a copy of it as it is before the draw.
            view = surface.CopyTexture();
            reads_target = true;
        }
        textures[index] = view;
        samplers[index] = sampler.Handle();
    }
    if (framebuffer->shadow_rendering) {
        textures[Binding::ShadowBuffer] = framebuffer->ShadowTexture();
        scheduler.MarkWritten(textures[Binding::ShadowBuffer]); // Shadow rendering writes it
    }
}

void RasterizerMetal::SyncAndUploadLUTsLF() {
    constexpr std::size_t max_size =
        sizeof(Common::Vec2f) * 256 * Pica::LightingRegs::NumLightingSampler +
        sizeof(Common::Vec2f) * 128; // fog

    if (!pica.lighting.lut_dirty && !pica.fog.lut_dirty) {
        return;
    }

    std::size_t bytes_used = 0;
    auto [buffer, offset, invalidate] = texture_lf_buffer.Map(max_size, sizeof(Common::Vec4f));
    if (invalidate) {
        pica.lighting.lut_dirty = pica.lighting.LutAllDirty;
        pica.fog.lut_dirty = true;
    }

    while (pica.lighting.lut_dirty) {
        const u32 index = std::countr_zero(pica.lighting.lut_dirty);
        pica.lighting.lut_dirty &= ~(1 << index);

        Common::Vec2f* new_data = reinterpret_cast<Common::Vec2f*>(buffer + bytes_used);
        const auto& source_lut = pica.lighting.luts[index];
        for (u32 i = 0; i < source_lut.size(); i++) {
            new_data[i] = {source_lut[i].ToFloat(), source_lut[i].DiffToFloat()};
        }
        fs_data.lighting_lut_offset[index / 4][index % 4] =
            static_cast<int>((offset + bytes_used) / sizeof(Common::Vec2f));
        bytes_used += source_lut.size() * sizeof(Common::Vec2f);
    }

    if (pica.fog.lut_dirty) {
        Common::Vec2f* new_data = reinterpret_cast<Common::Vec2f*>(buffer + bytes_used);
        FillFogTable(new_data);
        fs_data.fog_lut_offset = static_cast<int>((offset + bytes_used) / sizeof(Common::Vec2f));
        bytes_used += pica.fog.lut.size() * sizeof(Common::Vec2f);
        pica.fog.lut_dirty = false;
    }

    texture_lf_buffer.Commit(static_cast<u32>(bytes_used));
}

void RasterizerMetal::SyncAndUploadLUTs() {
    const auto& proctex = pica.proctex;
    constexpr std::size_t max_size = sizeof(Common::Vec2f) * 128 * 3 + // noise, color, alpha
                                     sizeof(Common::Vec4f) * 256 +     // proctex
                                     sizeof(Common::Vec4f) * 256;      // proctex diff

    if (!pica.proctex.table_dirty) {
        return;
    }

    std::size_t bytes_used = 0;
    auto [buffer, offset, invalidate] = texture_buffer.Map(max_size, sizeof(Common::Vec4f));
    if (invalidate) {
        pica.proctex.table_dirty = pica.proctex.TableAllDirty;
    }

    const auto sync_proctex_value_lut =
        [&](const std::array<Pica::PicaCore::ProcTex::ValueEntry, 128>& lut, int& lut_offset) {
            Common::Vec2f* new_data = reinterpret_cast<Common::Vec2f*>(buffer + bytes_used);
            for (u32 i = 0; i < lut.size(); i++) {
                new_data[i] = {lut[i].ToFloat(), lut[i].DiffToFloat()};
            }
            lut_offset = static_cast<int>((offset + bytes_used) / sizeof(Common::Vec2f));
            bytes_used += lut.size() * sizeof(Common::Vec2f);
        };

    if (pica.proctex.noise_lut_dirty) {
        sync_proctex_value_lut(proctex.noise_table, fs_data.proctex_noise_lut_offset);
    }
    if (pica.proctex.color_map_dirty) {
        sync_proctex_value_lut(proctex.color_map_table, fs_data.proctex_color_map_offset);
    }
    if (pica.proctex.alpha_map_dirty) {
        sync_proctex_value_lut(proctex.alpha_map_table, fs_data.proctex_alpha_map_offset);
    }
    if (pica.proctex.lut_dirty) {
        Common::Vec4f* new_data = reinterpret_cast<Common::Vec4f*>(buffer + bytes_used);
        for (u32 i = 0; i < proctex.color_table.size(); i++) {
            new_data[i] = proctex.color_table[i].ToVector() / 255.0f;
        }
        fs_data.proctex_lut_offset =
            static_cast<int>((offset + bytes_used) / sizeof(Common::Vec4f));
        bytes_used += proctex.color_table.size() * sizeof(Common::Vec4f);
    }
    if (pica.proctex.diff_lut_dirty) {
        Common::Vec4f* new_data = reinterpret_cast<Common::Vec4f*>(buffer + bytes_used);
        for (u32 i = 0; i < proctex.color_diff_table.size(); i++) {
            new_data[i] = proctex.color_diff_table[i].ToVector() / 255.0f;
        }
        fs_data.proctex_diff_lut_offset =
            static_cast<int>((offset + bytes_used) / sizeof(Common::Vec4f));
        bytes_used += proctex.color_diff_table.size() * sizeof(Common::Vec4f);
    }

    pica.proctex.table_dirty = 0;
    texture_buffer.Commit(static_cast<u32>(bytes_used));
}

void RasterizerMetal::FlushAll() {
    repeat.valid = false;
    res_cache.FlushAll();
}

void RasterizerMetal::FlushRegion(PAddr addr, u32 size) {
    // Changes no texture. If it has to read one back, that ends the pass, and repeats with it.
    res_cache.FlushRegion(addr, size);
}

void RasterizerMetal::InvalidateRegion(PAddr addr, u32 size) {
    repeat.valid = false;
    res_cache.InvalidateRegion(addr, size);
}

void RasterizerMetal::FlushAndInvalidateRegion(PAddr addr, u32 size) {
    repeat.valid = false;
    res_cache.FlushRegion(addr, size);
    res_cache.InvalidateRegion(addr, size);
}

void RasterizerMetal::ClearAll(bool flush) {
    repeat.valid = false;
    res_cache.ClearAll(flush);
}

bool RasterizerMetal::AccelerateDisplayTransfer(const Pica::DisplayTransferConfig& config) {
    repeat.valid = false;
    return res_cache.AccelerateDisplayTransfer(config);
}

bool RasterizerMetal::AccelerateTextureCopy(const Pica::DisplayTransferConfig& config) {
    repeat.valid = false;
    return res_cache.AccelerateTextureCopy(config);
}

bool RasterizerMetal::AccelerateFill(const Pica::MemoryFillConfig& config) {
    repeat.valid = false;
    return res_cache.AccelerateFill(config);
}

bool RasterizerMetal::AccelerateDisplay(const Pica::FramebufferConfig& config,
                                        PAddr framebuffer_addr, u32 pixel_stride,
                                        ScreenTexture& screen) {
    repeat.valid = false;
    if (framebuffer_addr == 0) [[unlikely]] {
        return false;
    }
    VideoCore::SurfaceParams src_params;
    src_params.addr = framebuffer_addr;
    src_params.width = std::min(config.width.Value(), pixel_stride);
    src_params.height = config.height;
    src_params.stride = pixel_stride;
    src_params.is_tiled = false;
    src_params.pixel_format = VideoCore::PixelFormatFromGPUPixelFormat(config.color_format);
    src_params.UpdateParams();

    const auto [src_surface_id, src_rect] =
        res_cache.GetSurfaceSubRect(src_params, VideoCore::ScaleMatch::Ignore, true);
    if (!src_surface_id) {
        return false;
    }
    Surface& src_surface = res_cache.GetSurface(src_surface_id);
    const u32 scaled_width = src_surface.GetScaledWidth();
    const u32 scaled_height = src_surface.GetScaledHeight();
    screen.texcoords = Common::Rectangle<f32>(
        (float)src_rect.bottom / (float)scaled_height, (float)src_rect.left / (float)scaled_width,
        (float)src_rect.top / (float)scaled_height, (float)src_rect.right / (float)scaled_width);
    screen.texture = src_surface.Texture();
    screen.rect = src_rect;
    screen.res_scale = src_surface.GetResScale();
    screen.format = src_surface.pixel_format;
    return screen.texture != nil;
}

} // namespace Metal
