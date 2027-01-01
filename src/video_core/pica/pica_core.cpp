// Copyright 2023-2026 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <bit>
#include <cmath>
#include <numeric>
#include <optional>
#include <sstream>
#include <thread>
#include <boost/container/static_vector.hpp>
#include "common/arch.h"
#include "common/archives.h"
#include "common/hash.h"
#include "common/math_util.h"
#include "common/microprofile.h"
#include "common/scope_exit.h"
#include "common/settings.h"
#include "core/core.h"
#include "core/memory.h"
#include "video_core/cover_all.h"
#include "video_core/debug_utils/debug_utils.h"
#include "video_core/perf_counters.h"
#include "video_core/pica/pica_core.h"
#include "video_core/pica/vertex_loader.h"
#include "video_core/rasterizer_interface.h"
#include "video_core/right_eye_disabler.h"
#include "video_core/shader/shader.h"

namespace Pica {

MICROPROFILE_DEFINE(GPU_Drawing, "GPU", "Drawing", MP_RGB(50, 50, 240));

using namespace DebugUtils;

// Class representing implementation details of each internal register
// The set/get pattern is used instead of a bitfield union to allow
// constexpr evaluation.
class RegImplInfo {
private:
    using NeedsSpecialHandlingBF = BitField<0, 1, u16>;
    using SupportsBatchBF = BitField<1, 1, u16>;
    using RegsUntilSpecialBF = BitField<2, 14, u16>;

    u16 raw{};

public:
    constexpr bool NeedsSpecialHandling() const {
        return NeedsSpecialHandlingBF::ExtractValue(raw) != 0;
    }

    constexpr void SetNeedsSpecialHandling() {
        raw = (raw & ~NeedsSpecialHandlingBF::mask) | NeedsSpecialHandlingBF::FormatValue(1);
    }

    constexpr bool SupportsBatch() const {
        return SupportsBatchBF::ExtractValue(raw) != 0;
    }

    constexpr void SetSupportsBatch() {
        raw = (raw & ~SupportsBatchBF::mask) | SupportsBatchBF::FormatValue(1);
    }

    constexpr u16 RegsUntilSpecial() const {
        return RegsUntilSpecialBF::ExtractValue(raw);
    }

    constexpr void SetRegsUntilSpecial(u16 value) {
        raw = (raw & ~RegsUntilSpecialBF::mask) | RegsUntilSpecialBF::FormatValue(value);
    }
};

union CommandHeader {
    u32 hex;
    BitField<0, 16, u32> cmd_id;
    BitField<16, 4, u32> parameter_mask;
    BitField<20, 8, u32> extra_data_length;
    BitField<31, 1, u32> group_commands;
};
static_assert(sizeof(CommandHeader) == sizeof(u32), "CommandHeader has incorrect size!");

PicaCore::PicaCore(Memory::MemorySystem& memory_, std::shared_ptr<DebugContext> debug_context_,
                   bool parse_only_)
    : parse_only{parse_only_}, element_finder{*this, memory_}, memory{memory_},
      debug_context{std::move(debug_context_)}, geometry_pipeline{regs.internal, gs_unit, gs_setup},
      shader_engine{CreateEngine(Settings::values.use_shader_jit.GetValue())} {
    InitializeRegs();
    dirty_regs.SetAllDirty();

    const auto submit_vertex = [this](const AttributeBuffer& buffer) {
        const auto add_triangle = [this](const OutputVertex& v0, const OutputVertex& v1,
                                         const OutputVertex& v2) {
            rasterizer->AddTriangle(v0, v1, v2);
        };
        const auto vertex = OutputVertex(regs.internal.rasterizer, buffer);
        primitive_assembler.SubmitVertex(vertex, add_triangle);
    };

    gs_unit.SetVertexHandlers(submit_vertex, [this]() { primitive_assembler.SetWinding(); });
    geometry_pipeline.SetVertexHandler(submit_vertex);

    primitive_assembler.Reconfigure(PipelineRegs::TriangleTopology::List);

    // Parallel software vertex shading.
    const u32 num_workers =
        parse_only ? 0 : std::max(std::thread::hardware_concurrency(), 2U) / 2 - 1;
    if (num_workers > 0) {
        vs_workers = std::make_unique<ParallelWorkers>(num_workers);
        LOG_INFO(HW_GPU, "Parallel software vertex shading with {} worker threads", num_workers);
    }
}

PicaCore::~PicaCore() = default;

const u8* PicaCore::ListPointer(PAddr addr, u32 size) {
    if (list_source) {
        for (const auto& [start, bytes] : *list_source) {
            if (start == addr && bytes.size() >= size) {
                return bytes.data();
            }
        }
    }
    const u8* head = memory.GetPhysicalPointer(addr);
    if (list_capture && head && size != 0 && size <= 0x100000 &&
        memory.GetPhysicalPointer(addr + size - 1) == head + size - 1) {
        list_capture->emplace_back(addr, std::vector<u8>(head, head + size));
    }
    return head;
}

std::string PicaCore::SaveState() {
    std::ostringstream stream{std::ios_base::binary};
    {
        oarchive archive{stream, boost::archive::no_header};
        serialize(archive, 0);
    }
    return std::move(stream).str();
}

void PicaCore::LoadState(const std::string& state) {
    std::istringstream stream{state, std::ios_base::binary};
    {
        iarchive archive{stream, boost::archive::no_header};
        serialize(archive, 0);
    }
    vs_setup.MarkUniformsWritten();
    vs_setup.cached_shader = nullptr;
    gs_setup.uniforms_dirty = true;
    gs_setup.cached_shader = nullptr;
}

void PicaCore::InitializeRegs() {
    // Values initialized by GSP
    regs.internal.irq_autostop = 1;
    regs.internal.irq_mask = 0xFFFFFFF0;
    // Older versions of libctru didn't initialize this, initialize it here to avoid endless black
    // screen. Not needed on actual hardware due to previous software already having set it up
    regs.internal.irq_compare = 0x12345678;

    auto& framebuffer_top = regs.framebuffer_config[0];
    auto& framebuffer_sub = regs.framebuffer_config[1];

    // Set framebuffer defaults from nn::gx::Initialize
    framebuffer_top.address_left1 = 0x181E6000;
    framebuffer_top.address_left2 = 0x1822C800;
    framebuffer_top.address_right1 = 0x18273000;
    framebuffer_top.address_right2 = 0x182B9800;
    framebuffer_sub.address_left1 = 0x1848F000;
    framebuffer_sub.address_left2 = 0x184C7800;

    framebuffer_top.width.Assign(240);
    framebuffer_top.height.Assign(400);
    framebuffer_top.stride = 3 * 240;
    framebuffer_top.color_format.Assign(PixelFormat::RGB8);
    framebuffer_top.active_fb = 0;

    framebuffer_sub.width.Assign(240);
    framebuffer_sub.height.Assign(320);
    framebuffer_sub.stride = 3 * 240;
    framebuffer_sub.color_format.Assign(PixelFormat::RGB8);
    framebuffer_sub.active_fb = 0;

    // Tales of Abyss expects this register to have the following default values.
    auto& gs = regs.internal.gs;
    gs.max_input_attribute_index.Assign(1);
    gs.shader_mode.Assign(ShaderRegs::ShaderMode::VS);
}

void PicaCore::BindRasterizer(VideoCore::RasterizerInterface* rasterizer) {
    this->rasterizer = rasterizer;
}

void PicaCore::FlushTexture(PAddr address, u32 size) {
    rasterizer->FlushRegion(address, size);
}

bool PicaCore::IsTextureDirty(PAddr address, u32 size) const {
    return rasterizer->IsRegionDirty(address, size);
}

void PicaCore::SetInterruptHandler(Service::GSP::InterruptHandler& signal_interrupt) {
    this->signal_interrupt = signal_interrupt;
}

static consteval std::array<RegImplInfo, RegsInternal::NUM_REGS> BuildRegImplFlagsLUT() {
    std::array<RegImplInfo, RegsInternal::NUM_REGS> table{};

    // Marks the register as needing special handling.
    const auto mark_special = [&table](u32 index) { table[index].SetNeedsSpecialHandling(); };

    // Marks the register as supporting batch writes.
    const auto mark_batch = [&table](u32 index) { table[index].SetSupportsBatch(); };

    // Single registers
    mark_special(PICA_REG_INDEX(irq_request));
    mark_special(PICA_REG_INDEX(pipeline.triangle_topology));
    mark_special(PICA_REG_INDEX(pipeline.restart_primitive));
    mark_special(PICA_REG_INDEX(pipeline.vs_default_attributes_setup.index));
    mark_special(PICA_REG_INDEX(pipeline.trigger_draw));
    mark_special(PICA_REG_INDEX(pipeline.trigger_draw_indexed));
    mark_special(PICA_REG_INDEX(gs.bool_uniforms));
    mark_special(PICA_REG_INDEX(vs.output_mask));
    mark_special(PICA_REG_INDEX(vs.bool_uniforms));

    // Array based registers
    for (u32 i = 0; i < 2; ++i) {
        mark_special(PICA_REG_INDEX(pipeline.command_buffer.trigger[0]) + i);
    }
    for (u32 i = 0; i < 3; ++i) {
        mark_special(PICA_REG_INDEX(pipeline.vs_default_attributes_setup.set_value[0]) + i);
        mark_batch(PICA_REG_INDEX(pipeline.vs_default_attributes_setup.set_value[0]) + i);
    }
    for (u32 i = 0; i < 4; ++i) {
        mark_special(PICA_REG_INDEX(vs.int_uniforms[0]) + i);
        mark_special(PICA_REG_INDEX(gs.int_uniforms[0]) + i);
    }
    for (u32 i = 0; i < 8; ++i) {
        mark_special(PICA_REG_INDEX(gs.uniform_setup.set_value[0]) + i);
        mark_batch(PICA_REG_INDEX(gs.uniform_setup.set_value[0]) + i);
        mark_special(PICA_REG_INDEX(vs.uniform_setup.set_value[0]) + i);
        mark_batch(PICA_REG_INDEX(vs.uniform_setup.set_value[0]) + i);
        mark_special(PICA_REG_INDEX(gs.program.set_word[0]) + i);
        mark_batch(PICA_REG_INDEX(gs.program.set_word[0]) + i);
        mark_special(PICA_REG_INDEX(vs.program.set_word[0]) + i);
        mark_batch(PICA_REG_INDEX(vs.program.set_word[0]) + i);
        mark_special(PICA_REG_INDEX(gs.swizzle_patterns.set_word[0]) + i);
        mark_batch(PICA_REG_INDEX(gs.swizzle_patterns.set_word[0]) + i);
        mark_special(PICA_REG_INDEX(vs.swizzle_patterns.set_word[0]) + i);
        mark_batch(PICA_REG_INDEX(vs.swizzle_patterns.set_word[0]) + i);
        mark_special(PICA_REG_INDEX(lighting.lut_data[0]) + i);
        mark_batch(PICA_REG_INDEX(lighting.lut_data[0]) + i);
        mark_special(PICA_REG_INDEX(texturing.fog_lut_data[0]) + i);
        mark_batch(PICA_REG_INDEX(texturing.fog_lut_data[0]) + i);
        mark_special(PICA_REG_INDEX(texturing.proctex_lut_data[0]) + i);
        mark_batch(PICA_REG_INDEX(texturing.proctex_lut_data[0]) + i);
    }

    // Build distances to next special register.
    u16 regs_since_special = std::numeric_limits<u16>::max();
    for (size_t i = RegsInternal::NUM_REGS; i-- > 0;) {
        if (table[i].NeedsSpecialHandling()) {
            regs_since_special = 0;
        }
        table[i].SetRegsUntilSpecial(regs_since_special);
        if (regs_since_special != std::numeric_limits<u16>::max()) {
            regs_since_special++;
        }
    }

    return table;
}

static constexpr std::array<RegImplInfo, RegsInternal::NUM_REGS> reg_impl_flags_lut =
    BuildRegImplFlagsLUT();

// Expand a 4-bit mask to 4-byte mask, e.g. 0b0101 -> 0x00FF00FF
static constexpr std::array<u32, 16> ExpandBitsToBytes = {
    0x00000000, 0x000000ff, 0x0000ff00, 0x0000ffff, 0x00ff0000, 0x00ff00ff, 0x00ffff00, 0x00ffffff,
    0xff000000, 0xff0000ff, 0xff00ff00, 0xff00ffff, 0xffff0000, 0xffff00ff, 0xffffff00, 0xffffffff,
};

/**
 * This is the main loop for processing GPU command lists. On Honeybee, it's the most
 * CPU expensive function (excluding the inner Draw calls) due to applications submitting
 * 10-50 command lists per frame, each with hundreds of commands in them. For this reason,
 * it is important that this function is well optimized to reduce the load on the CPU.
 *
 * Each command in the list has the following properties:
 *  - Commands come in [value (32 bit), header (32 bit)] pairs, most of the time.
 *  - The register ID that the 32 bit value should be written to is stored in the header.
 *  - The mask of bits that should be written comes in the header
 *    (to be able to write individual bytes of the 4-byte register)
 *  - Commands can have an extra length N, which means that N extra words follow
 *    after the header word.
 *    - If group_command is set in the header, N sequential registers are
 *      written to starting from the ID + 1 specified in the header.
 *    - If group_command is not set, the same register is written
 *      to with the N extra words. This is used for things like shader uploads
 *      which has a single register ID.
 *
 * Regarding implementation details, we store all register values in an array,
 * as well as a dirty array to indicate which registers have changed since
 * the last draw. Some registers need special handling, as they are "trigger"
 * registers that start the draw, or store the data in the shader units.
 *
 * To be able to determine if a register is special, we use a lookup table
 * generated by BuildRegImplFlagsLUT(). This allows determining if a register
 * is special or not in O(1). This LUT also determines if a register has
 * support for batch handling (extra_data_length != 0 && group_command == 0)
 * and the amount of commands away from the next special register, useful for
 * sequential writes (extra_data_length != 0 && group_command == 1).
 *
 * As much as possible, we want to target the following optimizations:
 *  - We should prevent branches and jumps to functions if they are not needed.
 *  - We should clearly separate special command handling from normal commands
 *    that are much cheaper to handle.
 *  - Commands with extra length should be processed in batch if possible.
 *  - Vectorization should be used as much as possible.
 *
 * On the other hand, if PICA debugging is enabled we should avoid optimizations
 * that would make debugging more complicated.
 */
void PicaCore::ProcessCmdList(PAddr list, u32 size, bool ignore_list) [[hot]] {
    // A list for the hidden right eye runs without drawing, so the game still sees the GPU take
    // as long as it would (the delay comes from its commands and vertices) and the same registers.
    dry_run = ignore_list || parse_only;
    struct EndDryRun {
        bool& dry_run;
        ~EndDryRun() {
            dry_run = false;
        }
    } end_dry_run{dry_run};

    const u8* head = ListPointer(list, size);
    cmd_list.Reset(list, head, size);
    ++list_number;
    list_copies.clear();
    if (head && !dry_run && VideoCore::PerfLogEnabled()) {
        VideoCore::Bump(VideoCore::g_perf_counters.cmdlist_hash, Common::ComputeHash64(head, size));
    }

    bool stop_requested = false;
    bool skip_fast_path = false;
    while (cmd_list.current_index < cmd_list.length) {
        if (stop_requested) [[unlikely]] {
            break;
        }
        if (cmd_list.current_index % 2 != 0) {
            cmd_list.current_index++;
        }

        // Early path that processes commands in batches of 4. If any of the commands
        // needs special handling or has extra length it stops and falls back to the
        // slower path. This pattern allows the compiler to auto-vectorize the function
        // if the current ISA allows it (that's why we process in batches of 4
        // as most SIMD operations work with 128 bit registers). MSVC is not able to
        // auto-vectorize this part with SSE4.2, due to the LUT read, instead it just
        // unrolls the loop. Other ISAs and/or compilers may be able to do it,
        // that's why it was decided to keep the structure like this.
        if (!debug_context) [[likely]] {
            if (!skip_fast_path) {
                constexpr u32 batch_size = 4;
                u32 index = cmd_list.current_index;
                u32 ids[batch_size], values[batch_size], masks[batch_size];
                u32 run = 0;

                while (run < batch_size && index + 1 < cmd_list.length) {
                    const u32 value = cmd_list.head[index];
                    const CommandHeader header{cmd_list.head[index + 1]};

                    // If extra handling is needed stop and fallback to slower path.
                    if (header.extra_data_length != 0 || header.cmd_id >= RegsInternal::NUM_REGS ||
                        reg_impl_flags_lut[header.cmd_id].NeedsSpecialHandling()) {
                        skip_fast_path = true;
                        break;
                    }

                    ids[run] = header.cmd_id;
                    values[run] = value;
                    masks[run] = header.parameter_mask;
                    ++run;
                    index += 2;
                }

                // Process the commands that we have read so far (up to 4).
                if (run > 0) {
                    delay_generator.AddCommands(run);
                    for (u32 i = 0; i < run; ++i) {
                        const u32 id = ids[i];
                        const u32 write_mask = ExpandBitsToBytes[masks[i]];
                        regs.internal.reg_array[id] =
                            (regs.internal.reg_array[id] & ~write_mask) | (values[i] & write_mask);
                        dirty_regs.Set(id);
                    }
                    cmd_list.current_index = index;

                    // Continue from the while loop in case we reached the end of the list.
                    continue;
                }
            }
        }
        // Slow path, command needs special handling.

        skip_fast_path = false;

        // Read the header and the value to write.
        const u32 value = cmd_list.head[cmd_list.current_index++];
        const CommandHeader header{cmd_list.head[cmd_list.current_index++]};

        // Write to the requested PICA register.
        WriteInternalReg(header.cmd_id, value, header.parameter_mask, stop_requested);

        // Write any extra paramters as well.
        const u32 count = header.extra_data_length;
        if (count == 0)
            continue;

        if (debug_context) [[unlikely]] {
            // Fallback to per word register writes if debugging is
            // enabled.
            for (u32 i = 0; i < count; ++i) {
                if (stop_requested) [[unlikely]] {
                    break;
                }
                const u32 cmd = header.cmd_id + (header.group_commands ? i + 1 : 0);
                const u32 extra_value = cmd_list.head[cmd_list.current_index++];
                WriteInternalReg(cmd, extra_value, header.parameter_mask, stop_requested);
            }
        } else {
            // Handle commands with extra length.
            const u32* extra = &cmd_list.head[cmd_list.current_index];
            cmd_list.current_index += count;

            if (!header.group_commands) {
                // Same register written count times in a row (program/swizzle upload, LUT, etc.).
                WriteInternalRegBatch(header.cmd_id, extra, count, header.parameter_mask,
                                      stop_requested);
            } else {
                // Sequential registers written from header.cmd_id+1 to header.cmd_id+count.
                WriteInternalRegSequential(header.cmd_id + 1, extra, count, header.parameter_mask,
                                           stop_requested);
            }
        }
    }
}

static bool any_byte_match(u32 a, u32 b) {
    return ((a & 0xFF) == (b & 0xFF)) || (((a >> 8) & 0xFF) == ((b >> 8) & 0xFF)) ||
           (((a >> 16) & 0xFF) == ((b >> 16) & 0xFF)) || (((a >> 24) & 0xFF) == ((b >> 24) & 0xFF));
}

// Handle registers which our backend support batch writes.
void PicaCore::HandleSpecialRegBatch(u32 id, const u32* values, u32 count) {
    switch (id) {
    case PICA_REG_INDEX(pipeline.vs_default_attributes_setup.set_value[0]):
    case PICA_REG_INDEX(pipeline.vs_default_attributes_setup.set_value[1]):
    case PICA_REG_INDEX(pipeline.vs_default_attributes_setup.set_value[2]): {
        for (u32 i = 0; i < count; i++) {
            SubmitImmediate(values[i]);
        }
        break;
    }
    case PICA_REG_INDEX(gs.uniform_setup.set_value[0]):
    case PICA_REG_INDEX(gs.uniform_setup.set_value[1]):
    case PICA_REG_INDEX(gs.uniform_setup.set_value[2]):
    case PICA_REG_INDEX(gs.uniform_setup.set_value[3]):
    case PICA_REG_INDEX(gs.uniform_setup.set_value[4]):
    case PICA_REG_INDEX(gs.uniform_setup.set_value[5]):
    case PICA_REG_INDEX(gs.uniform_setup.set_value[6]):
    case PICA_REG_INDEX(gs.uniform_setup.set_value[7]): {
        gs_setup.WriteUniformFloatRegRange(regs.internal.gs, values, count);
        break;
    }
    case PICA_REG_INDEX(gs.program.set_word[0]):
    case PICA_REG_INDEX(gs.program.set_word[1]):
    case PICA_REG_INDEX(gs.program.set_word[2]):
    case PICA_REG_INDEX(gs.program.set_word[3]):
    case PICA_REG_INDEX(gs.program.set_word[4]):
    case PICA_REG_INDEX(gs.program.set_word[5]):
    case PICA_REG_INDEX(gs.program.set_word[6]):
    case PICA_REG_INDEX(gs.program.set_word[7]): {
        u32& offset = regs.internal.gs.program.offset;
        if (offset + count > 4096) {
            LOG_ERROR(HW_GPU, "Invalid GS program offset {} count {}", offset, count);
        } else {
            gs_setup.UpdateProgramCodeRange(offset, values, count);
            offset += count;
        }
        break;
    }
    case PICA_REG_INDEX(gs.swizzle_patterns.set_word[0]):
    case PICA_REG_INDEX(gs.swizzle_patterns.set_word[1]):
    case PICA_REG_INDEX(gs.swizzle_patterns.set_word[2]):
    case PICA_REG_INDEX(gs.swizzle_patterns.set_word[3]):
    case PICA_REG_INDEX(gs.swizzle_patterns.set_word[4]):
    case PICA_REG_INDEX(gs.swizzle_patterns.set_word[5]):
    case PICA_REG_INDEX(gs.swizzle_patterns.set_word[6]):
    case PICA_REG_INDEX(gs.swizzle_patterns.set_word[7]): {
        u32& offset = regs.internal.gs.swizzle_patterns.offset;
        if (offset + count > gs_setup.GetSwizzleData().size()) {
            LOG_ERROR(HW_GPU, "Invalid GS swizzle pattern offset {} count {}", offset, count);
        } else {
            gs_setup.UpdateSwizzleDataRange(offset, values, count);
            offset += count;
        }
        break;
    }
    case PICA_REG_INDEX(vs.uniform_setup.set_value[0]):
    case PICA_REG_INDEX(vs.uniform_setup.set_value[1]):
    case PICA_REG_INDEX(vs.uniform_setup.set_value[2]):
    case PICA_REG_INDEX(vs.uniform_setup.set_value[3]):
    case PICA_REG_INDEX(vs.uniform_setup.set_value[4]):
    case PICA_REG_INDEX(vs.uniform_setup.set_value[5]):
    case PICA_REG_INDEX(vs.uniform_setup.set_value[6]):
    case PICA_REG_INDEX(vs.uniform_setup.set_value[7]): {
        const auto range = vs_setup.WriteUniformFloatRegRange(regs.internal.vs, values, count);
        if (range && !regs.internal.pipeline.gs_unit_exclusive_configuration &&
            regs.internal.pipeline.use_gs == PipelineRegs::UseGS::No) {
            for (u32 i = 0; i < range->count; ++i) {
                const u32 idx = range->first_index + i;
                gs_setup.uniforms.f[idx] = vs_setup.uniforms.f[idx];
            }
        }
        break;
    }
    case PICA_REG_INDEX(vs.program.set_word[0]):
    case PICA_REG_INDEX(vs.program.set_word[1]):
    case PICA_REG_INDEX(vs.program.set_word[2]):
    case PICA_REG_INDEX(vs.program.set_word[3]):
    case PICA_REG_INDEX(vs.program.set_word[4]):
    case PICA_REG_INDEX(vs.program.set_word[5]):
    case PICA_REG_INDEX(vs.program.set_word[6]):
    case PICA_REG_INDEX(vs.program.set_word[7]): {
        u32& offset = regs.internal.vs.program.offset;
        if (offset + count > 512) {
            LOG_ERROR(HW_GPU, "Invalid VS program offset {} count {}", offset, count);
        } else {
            vs_setup.UpdateProgramCodeRange(offset, values, count);
            if (!regs.internal.pipeline.gs_unit_exclusive_configuration &&
                regs.internal.pipeline.use_gs == PipelineRegs::UseGS::No) {
                gs_setup.UpdateProgramCodeRange(offset, values, count);
            }
            offset += count;
        }
        break;
    }
    case PICA_REG_INDEX(vs.swizzle_patterns.set_word[0]):
    case PICA_REG_INDEX(vs.swizzle_patterns.set_word[1]):
    case PICA_REG_INDEX(vs.swizzle_patterns.set_word[2]):
    case PICA_REG_INDEX(vs.swizzle_patterns.set_word[3]):
    case PICA_REG_INDEX(vs.swizzle_patterns.set_word[4]):
    case PICA_REG_INDEX(vs.swizzle_patterns.set_word[5]):
    case PICA_REG_INDEX(vs.swizzle_patterns.set_word[6]):
    case PICA_REG_INDEX(vs.swizzle_patterns.set_word[7]): {
        u32& offset = regs.internal.vs.swizzle_patterns.offset;
        if (offset + count > vs_setup.GetSwizzleData().size()) {
            LOG_ERROR(HW_GPU, "Invalid VS swizzle pattern offset {} count {}", offset, count);
        } else {
            vs_setup.UpdateSwizzleDataRange(offset, values, count);
            if (!regs.internal.pipeline.gs_unit_exclusive_configuration &&
                regs.internal.pipeline.use_gs == PipelineRegs::UseGS::No) {
                gs_setup.UpdateSwizzleDataRange(offset, values, count);
            }
            offset += count;
        }
        break;
    }
    case PICA_REG_INDEX(lighting.lut_data[0]):
    case PICA_REG_INDEX(lighting.lut_data[1]):
    case PICA_REG_INDEX(lighting.lut_data[2]):
    case PICA_REG_INDEX(lighting.lut_data[3]):
    case PICA_REG_INDEX(lighting.lut_data[4]):
    case PICA_REG_INDEX(lighting.lut_data[5]):
    case PICA_REG_INDEX(lighting.lut_data[6]):
    case PICA_REG_INDEX(lighting.lut_data[7]): {
        auto& lut_config = regs.internal.lighting.lut_config;

        for (u32 i = 0; i < count; i++) {
            const u32 prev =
                std::exchange(lighting
                                  .luts[lut_config.type][(lut_config.index + i) %
                                                         lighting.luts[lut_config.type].size()]
                                  .raw,
                              values[i]);
            lighting.lut_dirty |= (prev != values[i]) << lut_config.type;
        }
        lut_config.index.Assign(lut_config.index + count);
        break;
    }
    case PICA_REG_INDEX(texturing.fog_lut_data[0]):
    case PICA_REG_INDEX(texturing.fog_lut_data[1]):
    case PICA_REG_INDEX(texturing.fog_lut_data[2]):
    case PICA_REG_INDEX(texturing.fog_lut_data[3]):
    case PICA_REG_INDEX(texturing.fog_lut_data[4]):
    case PICA_REG_INDEX(texturing.fog_lut_data[5]):
    case PICA_REG_INDEX(texturing.fog_lut_data[6]):
    case PICA_REG_INDEX(texturing.fog_lut_data[7]): {
        for (u32 i = 0; i < count; i++) {
            const u32 prev = std::exchange(
                fog.lut[(regs.internal.texturing.fog_lut_offset + i) % 128].raw, values[i]);
            fog.lut_dirty |= prev != values[i];
        }
        regs.internal.texturing.fog_lut_offset.Assign(regs.internal.texturing.fog_lut_offset +
                                                      count);
        break;
    }
    case PICA_REG_INDEX(texturing.proctex_lut_data[0]):
    case PICA_REG_INDEX(texturing.proctex_lut_data[1]):
    case PICA_REG_INDEX(texturing.proctex_lut_data[2]):
    case PICA_REG_INDEX(texturing.proctex_lut_data[3]):
    case PICA_REG_INDEX(texturing.proctex_lut_data[4]):
    case PICA_REG_INDEX(texturing.proctex_lut_data[5]):
    case PICA_REG_INDEX(texturing.proctex_lut_data[6]):
    case PICA_REG_INDEX(texturing.proctex_lut_data[7]): {
        auto& index = regs.internal.texturing.proctex_lut_config.index;
        const auto lut_table = regs.internal.texturing.proctex_lut_config.ref_table.Value();

        for (u32 i = 0; i < count; i++) {

            const auto sync_lut = [&](auto& proctex_table) {
                const u32 prev =
                    std::exchange(proctex_table[(index + i) % proctex_table.size()].raw, values[i]);
                proctex.table_dirty |= (prev != values[i]) << u32(lut_table);
            };

            switch (lut_table) {
            case TexturingRegs::ProcTexLutTable::Noise:
                sync_lut(proctex.noise_table);
                break;
            case TexturingRegs::ProcTexLutTable::ColorMap:
                sync_lut(proctex.color_map_table);
                break;
            case TexturingRegs::ProcTexLutTable::AlphaMap:
                sync_lut(proctex.alpha_map_table);
                break;
            case TexturingRegs::ProcTexLutTable::Color:
                sync_lut(proctex.color_table);
                break;
            case TexturingRegs::ProcTexLutTable::ColorDiff:
                sync_lut(proctex.color_diff_table);
                break;
            }
        }
        index.Assign(index + count);
        break;
    }
    }
}

// Handle special registers. This function should also include the
// registers that support batch processing can be submitted
// individually.
void PicaCore::HandleSpecialReg(u32 id, u32 value, bool& stop_requested) {
    switch (id) {
    // Trigger IRQ
    case PICA_REG_INDEX(irq_request):
        // TODO(PabloMK7): This logic is not fully accurate, but close enough:
        // https://problemkaputt.de/gbatek-3ds-gpu-internal-registers-finalize-interrupt-registers.htm
        if (any_byte_match(regs.internal.reg_array[id], regs.internal.irq_compare)) [[likely]] {
            signal_interrupt(Service::GSP::InterruptId::P3D,
                             delay_generator.CalculateAndResetDelay());
            if (regs.internal.irq_autostop) [[likely]] {
                stop_requested = true;
            }
        }
        break;

    case PICA_REG_INDEX(pipeline.triangle_topology):
        primitive_assembler.Reconfigure(regs.internal.pipeline.triangle_topology);
        break;

    case PICA_REG_INDEX(pipeline.restart_primitive):
        primitive_assembler.Reset();
        break;

    case PICA_REG_INDEX(pipeline.vs_default_attributes_setup.index):
        immediate.Reset();
        break;

    // Load default vertex input attributes
    case PICA_REG_INDEX(pipeline.vs_default_attributes_setup.set_value[0]):
    case PICA_REG_INDEX(pipeline.vs_default_attributes_setup.set_value[1]):
    case PICA_REG_INDEX(pipeline.vs_default_attributes_setup.set_value[2]):
        SubmitImmediate(value);
        break;

    case PICA_REG_INDEX(pipeline.gpu_mode):
        // This register likely just enables vertex processing and doesn't need any special handling
        break;

    case PICA_REG_INDEX(pipeline.command_buffer.trigger[0]):
    case PICA_REG_INDEX(pipeline.command_buffer.trigger[1]): {
        const u32 index = static_cast<u32>(id - PICA_REG_INDEX(pipeline.command_buffer.trigger[0]));
        const PAddr addr = regs.internal.pipeline.command_buffer.GetPhysicalAddress(index);
        const u32 size = regs.internal.pipeline.command_buffer.GetSize(index);
        const u8* head = ListPointer(addr, size);
        cmd_list.Reset(addr, head, size);
        break;
    }

    // It seems like these trigger vertex rendering
    case PICA_REG_INDEX(pipeline.trigger_draw):
    case PICA_REG_INDEX(pipeline.trigger_draw_indexed): {
        const bool is_indexed = (id == PICA_REG_INDEX(pipeline.trigger_draw_indexed));
        DrawArrays(is_indexed);
        break;
    }

    case PICA_REG_INDEX(gs.bool_uniforms):
        gs_setup.WriteUniformBoolReg(regs.internal.gs.bool_uniforms.Value());
        break;

    case PICA_REG_INDEX(gs.int_uniforms[0]):
    case PICA_REG_INDEX(gs.int_uniforms[1]):
    case PICA_REG_INDEX(gs.int_uniforms[2]):
    case PICA_REG_INDEX(gs.int_uniforms[3]): {
        const u32 index = (id - PICA_REG_INDEX(gs.int_uniforms[0]));
        gs_setup.WriteUniformIntReg(index, regs.internal.gs.GetIntUniform(index));
        break;
    }

    case PICA_REG_INDEX(gs.uniform_setup.set_value[0]):
    case PICA_REG_INDEX(gs.uniform_setup.set_value[1]):
    case PICA_REG_INDEX(gs.uniform_setup.set_value[2]):
    case PICA_REG_INDEX(gs.uniform_setup.set_value[3]):
    case PICA_REG_INDEX(gs.uniform_setup.set_value[4]):
    case PICA_REG_INDEX(gs.uniform_setup.set_value[5]):
    case PICA_REG_INDEX(gs.uniform_setup.set_value[6]):
    case PICA_REG_INDEX(gs.uniform_setup.set_value[7]): {
        gs_setup.WriteUniformFloatReg(regs.internal.gs, value);
        break;
    }

    case PICA_REG_INDEX(gs.program.set_word[0]):
    case PICA_REG_INDEX(gs.program.set_word[1]):
    case PICA_REG_INDEX(gs.program.set_word[2]):
    case PICA_REG_INDEX(gs.program.set_word[3]):
    case PICA_REG_INDEX(gs.program.set_word[4]):
    case PICA_REG_INDEX(gs.program.set_word[5]):
    case PICA_REG_INDEX(gs.program.set_word[6]):
    case PICA_REG_INDEX(gs.program.set_word[7]): {
        u32& offset = regs.internal.gs.program.offset;
        if (offset >= 4096) {
            LOG_ERROR(HW_GPU, "Invalid GS program offset {}", offset);
        } else {
            gs_setup.UpdateProgramCode(offset, value);
            offset++;
        }
        break;
    }

    case PICA_REG_INDEX(gs.swizzle_patterns.set_word[0]):
    case PICA_REG_INDEX(gs.swizzle_patterns.set_word[1]):
    case PICA_REG_INDEX(gs.swizzle_patterns.set_word[2]):
    case PICA_REG_INDEX(gs.swizzle_patterns.set_word[3]):
    case PICA_REG_INDEX(gs.swizzle_patterns.set_word[4]):
    case PICA_REG_INDEX(gs.swizzle_patterns.set_word[5]):
    case PICA_REG_INDEX(gs.swizzle_patterns.set_word[6]):
    case PICA_REG_INDEX(gs.swizzle_patterns.set_word[7]): {
        u32& offset = regs.internal.gs.swizzle_patterns.offset;
        if (offset >= gs_setup.GetSwizzleData().size()) {
            LOG_ERROR(HW_GPU, "Invalid GS swizzle pattern offset {}", offset);
        } else {
            gs_setup.UpdateSwizzleData(offset, value);
            offset++;
        }
        break;
    }

    case PICA_REG_INDEX(vs.output_mask):
        if (!regs.internal.pipeline.gs_unit_exclusive_configuration &&
            regs.internal.pipeline.use_gs == PipelineRegs::UseGS::No) {
            regs.internal.gs.output_mask.Assign(value);
        }
        break;

    case PICA_REG_INDEX(vs.bool_uniforms):
        vs_setup.WriteUniformBoolReg(regs.internal.vs.bool_uniforms.Value());
        if (!regs.internal.pipeline.gs_unit_exclusive_configuration &&
            regs.internal.pipeline.use_gs == PipelineRegs::UseGS::No) {
            gs_setup.WriteUniformBoolReg(regs.internal.vs.bool_uniforms.Value());
        }
        break;

    case PICA_REG_INDEX(vs.int_uniforms[0]):
    case PICA_REG_INDEX(vs.int_uniforms[1]):
    case PICA_REG_INDEX(vs.int_uniforms[2]):
    case PICA_REG_INDEX(vs.int_uniforms[3]): {
        const u32 index = (id - PICA_REG_INDEX(vs.int_uniforms[0]));
        vs_setup.WriteUniformIntReg(index, regs.internal.vs.GetIntUniform(index));
        if (!regs.internal.pipeline.gs_unit_exclusive_configuration &&
            regs.internal.pipeline.use_gs == PipelineRegs::UseGS::No) {
            gs_setup.WriteUniformIntReg(index, regs.internal.vs.GetIntUniform(index));
        }
        break;
    }

    case PICA_REG_INDEX(vs.uniform_setup.set_value[0]):
    case PICA_REG_INDEX(vs.uniform_setup.set_value[1]):
    case PICA_REG_INDEX(vs.uniform_setup.set_value[2]):
    case PICA_REG_INDEX(vs.uniform_setup.set_value[3]):
    case PICA_REG_INDEX(vs.uniform_setup.set_value[4]):
    case PICA_REG_INDEX(vs.uniform_setup.set_value[5]):
    case PICA_REG_INDEX(vs.uniform_setup.set_value[6]):
    case PICA_REG_INDEX(vs.uniform_setup.set_value[7]): {
        const auto index = vs_setup.WriteUniformFloatReg(regs.internal.vs, value);
        if (!regs.internal.pipeline.gs_unit_exclusive_configuration &&
            regs.internal.pipeline.use_gs == PipelineRegs::UseGS::No && index) {
            gs_setup.uniforms.f[index.value()] = vs_setup.uniforms.f[index.value()];
        }
        break;
    }

    case PICA_REG_INDEX(vs.program.set_word[0]):
    case PICA_REG_INDEX(vs.program.set_word[1]):
    case PICA_REG_INDEX(vs.program.set_word[2]):
    case PICA_REG_INDEX(vs.program.set_word[3]):
    case PICA_REG_INDEX(vs.program.set_word[4]):
    case PICA_REG_INDEX(vs.program.set_word[5]):
    case PICA_REG_INDEX(vs.program.set_word[6]):
    case PICA_REG_INDEX(vs.program.set_word[7]): {
        u32& offset = regs.internal.vs.program.offset;
        if (offset >= 512) {
            LOG_ERROR(HW_GPU, "Invalid VS program offset {}", offset);
        } else {
            vs_setup.UpdateProgramCode(offset, value);
            if (!regs.internal.pipeline.gs_unit_exclusive_configuration &&
                regs.internal.pipeline.use_gs == PipelineRegs::UseGS::No) {
                gs_setup.UpdateProgramCode(offset, value);
            }
            offset++;
        }
        break;
    }

    case PICA_REG_INDEX(vs.swizzle_patterns.set_word[0]):
    case PICA_REG_INDEX(vs.swizzle_patterns.set_word[1]):
    case PICA_REG_INDEX(vs.swizzle_patterns.set_word[2]):
    case PICA_REG_INDEX(vs.swizzle_patterns.set_word[3]):
    case PICA_REG_INDEX(vs.swizzle_patterns.set_word[4]):
    case PICA_REG_INDEX(vs.swizzle_patterns.set_word[5]):
    case PICA_REG_INDEX(vs.swizzle_patterns.set_word[6]):
    case PICA_REG_INDEX(vs.swizzle_patterns.set_word[7]): {
        u32& offset = regs.internal.vs.swizzle_patterns.offset;
        if (offset >= vs_setup.GetSwizzleData().size()) {
            LOG_ERROR(HW_GPU, "Invalid VS swizzle pattern offset {}", offset);
        } else {
            vs_setup.UpdateSwizzleData(offset, value);
            if (!regs.internal.pipeline.gs_unit_exclusive_configuration &&
                regs.internal.pipeline.use_gs == PipelineRegs::UseGS::No) {
                gs_setup.UpdateSwizzleData(offset, value);
            }
            offset++;
        }
        break;
    }

    case PICA_REG_INDEX(lighting.lut_data[0]):
    case PICA_REG_INDEX(lighting.lut_data[1]):
    case PICA_REG_INDEX(lighting.lut_data[2]):
    case PICA_REG_INDEX(lighting.lut_data[3]):
    case PICA_REG_INDEX(lighting.lut_data[4]):
    case PICA_REG_INDEX(lighting.lut_data[5]):
    case PICA_REG_INDEX(lighting.lut_data[6]):
    case PICA_REG_INDEX(lighting.lut_data[7]): {
        auto& lut_config = regs.internal.lighting.lut_config;

        const u32 prev = std::exchange(lighting.luts[lut_config.type][lut_config.index].raw, value);
        lighting.lut_dirty |= (prev != value) << lut_config.type;
        lut_config.index.Assign(lut_config.index + 1);
        break;
    }

    case PICA_REG_INDEX(texturing.fog_lut_data[0]):
    case PICA_REG_INDEX(texturing.fog_lut_data[1]):
    case PICA_REG_INDEX(texturing.fog_lut_data[2]):
    case PICA_REG_INDEX(texturing.fog_lut_data[3]):
    case PICA_REG_INDEX(texturing.fog_lut_data[4]):
    case PICA_REG_INDEX(texturing.fog_lut_data[5]):
    case PICA_REG_INDEX(texturing.fog_lut_data[6]):
    case PICA_REG_INDEX(texturing.fog_lut_data[7]): {
        const u32 prev =
            std::exchange(fog.lut[regs.internal.texturing.fog_lut_offset % 128].raw, value);
        fog.lut_dirty |= prev != value;
        regs.internal.texturing.fog_lut_offset.Assign(regs.internal.texturing.fog_lut_offset + 1);
        break;
    }

    case PICA_REG_INDEX(texturing.proctex_lut_data[0]):
    case PICA_REG_INDEX(texturing.proctex_lut_data[1]):
    case PICA_REG_INDEX(texturing.proctex_lut_data[2]):
    case PICA_REG_INDEX(texturing.proctex_lut_data[3]):
    case PICA_REG_INDEX(texturing.proctex_lut_data[4]):
    case PICA_REG_INDEX(texturing.proctex_lut_data[5]):
    case PICA_REG_INDEX(texturing.proctex_lut_data[6]):
    case PICA_REG_INDEX(texturing.proctex_lut_data[7]): {
        auto& index = regs.internal.texturing.proctex_lut_config.index;
        const auto lut_table = regs.internal.texturing.proctex_lut_config.ref_table.Value();

        const auto sync_lut = [&](auto& proctex_table) {
            const u32 prev = std::exchange(proctex_table[index % proctex_table.size()].raw, value);
            proctex.table_dirty |= (prev != value) << u32(lut_table);
        };

        switch (lut_table) {
        case TexturingRegs::ProcTexLutTable::Noise:
            sync_lut(proctex.noise_table);
            break;
        case TexturingRegs::ProcTexLutTable::ColorMap:
            sync_lut(proctex.color_map_table);
            break;
        case TexturingRegs::ProcTexLutTable::AlphaMap:
            sync_lut(proctex.alpha_map_table);
            break;
        case TexturingRegs::ProcTexLutTable::Color:
            sync_lut(proctex.color_table);
            break;
        case TexturingRegs::ProcTexLutTable::ColorDiff:
            sync_lut(proctex.color_diff_table);
            break;
        }
        index.Assign(index + 1);
        break;
    }
    default:
        break;
    }
}

// Handle batch register writes
void PicaCore::WriteInternalRegBatch(u32 id, const u32* values, u32 count, u32 mask,
                                     bool& stop_requested) {
    if (id >= RegsInternal::NUM_REGS) [[unlikely]] {
        // Writes to OOB registers are no-op.
        LOG_DEBUG(HW_GPU,
                  "Commandlist tried to write to invalid register 0x{:03X} repeated 0x{:04X} times"
                  "(mask: {:X})",
                  id, count, mask);
        return;
    }

    delay_generator.AddCommands(count);
    const u32 write_mask = ExpandBitsToBytes[mask];
    // Only write the last value to the register array.
    // Batch handlers should take this in mind.
    regs.internal.reg_array[id] =
        (regs.internal.reg_array[id] & ~write_mask) | (values[count - 1] & write_mask);
    dirty_regs.Set(id);

    if (reg_impl_flags_lut[id].SupportsBatch()) {
        // If the register supports batch then call the handler.
        HandleSpecialRegBatch(id, values, count);
    } else if (reg_impl_flags_lut[id].NeedsSpecialHandling()) [[unlikely]] {
        // Unlikely as all special regs that make sense to use batch mode already
        // support batch handling.
        for (u32 i = 0; i < count && !stop_requested; ++i) {
            HandleSpecialReg(id, values[i], stop_requested);
        }
    }
}

// Handle sequential register writes.
void PicaCore::WriteInternalRegSequential(u32 id, const u32* __restrict values, u32 count, u32 mask,
                                          bool& stop_requested) {
    if (id + count > RegsInternal::NUM_REGS) [[unlikely]] {
        // Writes to OOB registers are no-op.
        LOG_DEBUG(
            HW_GPU,
            "Commandlist tried to write to invalid register range 0x{:03X}-0x{:03X} (mask: {:X})",
            id, id + count, mask);
        if (id >= RegsInternal::NUM_REGS) {
            return;
        } else {
            count = RegsInternal::NUM_REGS - id;
        }
    }
    const u32 write_mask = ExpandBitsToBytes[mask];
    u32* __restrict dst = &regs.internal.reg_array[id];
    u32 offset = 0;

    // This code is structured so that it uses the LUT to get the distance from the
    // register ID to the next special register. Then copies the range of normal registers
    // until it reaches the special register which is handled individually, and so on.
    while (offset < count) {
        if (stop_requested) [[unlikely]] {
            break;
        }
        const u32 reg = id + offset;
        // Distance to the next special register, capped by how many writes
        // are actually left in this write. If this register is special this is 0.
        const u32 batch_count =
            std::min<u32>(reg_impl_flags_lut[reg].RegsUntilSpecial(), count - offset);
        if (batch_count > 0) {
            delay_generator.AddCommands(batch_count);

            // Allows the compiler to auto-vectorize thanks to the __restrict keywords.
            // Verified in MSVC that vectorization is happening.
            u32* __restrict batch_dst = dst + offset;
            const u32* __restrict batch_src = values + offset;
            for (u32 i = 0; i < batch_count; ++i) {
                batch_dst[i] = (batch_dst[i] & ~write_mask) | (batch_src[i] & write_mask);
            }

            dirty_regs.SetRange(reg, batch_count);
            offset += batch_count;
        }
        // Whatever register stopped the batch (if we didn't reach the end)
        // needs individual handling, then resume batching after it.
        if (offset < count) {
            WriteInternalReg(id + offset, values[offset], mask, stop_requested);
            ++offset;
        }
    }
}

// Handle individual command write.
void PicaCore::WriteInternalReg(u32 id, u32 value, u32 mask, bool& stop_requested) {
    if (id >= RegsInternal::NUM_REGS) [[unlikely]] {
        // Writes to OOB registers are no-op.
        LOG_DEBUG(
            HW_GPU,
            "Commandlist tried to write to invalid register 0x{:03X} (value: {:08X}, mask: {:X})",
            id, value, mask);
        return;
    }

    delay_generator.AddCommands(1);

    // TODO: Figure out how register masking acts on e.g. vs.uniform_setup.set_value
    const u32 old_value = regs.internal.reg_array[id];
    const u32 write_mask = ExpandBitsToBytes[mask];
    regs.internal.reg_array[id] = (old_value & ~write_mask) | (value & write_mask);

    if (debug_context) [[unlikely]] {
        // Track register write.
        DebugUtils::OnPicaRegWrite(id, mask, regs.internal.reg_array[id]);
        // Track events.
        debug_context->OnEvent(DebugContext::Event::PicaCommandLoaded, &id);
    }

    if (reg_impl_flags_lut[id].NeedsSpecialHandling()) {
        HandleSpecialReg(id, value, stop_requested);
    }

    dirty_regs.Set(id);

    if (debug_context) [[unlikely]] {
        debug_context->OnEvent(DebugContext::Event::PicaCommandProcessed, &id);
    }
}

void PicaCore::SubmitImmediate(u32 value) {
    // Push to word to the queue. This returns true when a full attribute is formed.
    if (!immediate.queue.Push(value)) {
        return;
    }

    constexpr std::size_t IMMEDIATE_MODE_INDEX = 0xF;

    auto& setup = regs.internal.pipeline.vs_default_attributes_setup;
    if (setup.index > IMMEDIATE_MODE_INDEX) {
        LOG_ERROR(HW_GPU, "Invalid VS default attribute index {}", setup.index);
        return;
    }

    // Retrieve the attribute and place it in the default attribute buffer.
    const auto attribute = immediate.queue.Get();
    if (setup.index < IMMEDIATE_MODE_INDEX) {
        input_default_attributes[setup.index] = attribute;
        setup.index++;
        return;
    }

    // When index is 0xF the attribute is used for immediate mode drawing.
    immediate.input_vertex[immediate.current_attribute] = attribute;
    if (immediate.current_attribute < regs.internal.pipeline.max_input_attrib_index) {
        immediate.current_attribute++;
        return;
    }

    // We formed a vertex, flush.
    DrawImmediate();
}

namespace {
constexpr u32 MaxVertices = 24;

/// Whether every pixel of a draw surely has an alpha of 1, or of 0 if it's not meant to be full
bool HasAlpha(const TexturingRegs& regs, bool full, bool vertices_have) {
    using Stage = TexturingRegs::TevStageConfig;
    bool previous = false;
    for (const Stage& stage : regs.GetTevStages()) {
        const auto has = [&](Stage::Source source, Stage::AlphaModifier modifier) {
            return modifier == Stage::AlphaModifier::SourceAlpha &&
                   ((source == Stage::Source::PrimaryColor && vertices_have) ||
                    (source == Stage::Source::Constant && stage.const_a == (full ? 255 : 0)) ||
                    (source == Stage::Source::Previous && previous));
        };
        const bool first = has(stage.alpha_source1, stage.alpha_modifier1);
        const bool second = has(stage.alpha_source2, stage.alpha_modifier2);
        const auto operation = stage.alpha_op.Value();
        // That one puts its color into the alpha.
        const bool is_color = stage.color_op == Stage::Operation::Dot3_RGBA;
        previous = is_color                                  ? false
                   : operation == Stage::Operation::Replace  ? first
                   : operation != Stage::Operation::Modulate ? false
                   : full                                    ? first && second
                                                             : first || second;
    }
    return previous;
}
} // Anonymous namespace

bool PicaCore::ShadeCorners(bool is_indexed) {
    const auto& pipeline = regs.internal.pipeline;
    const u32 count = pipeline.num_vertices;
    shaded.clear();
    if (count == 0 || count > MaxVertices || pipeline.use_gs != PipelineRegs::UseGS::No) {
        return false;
    }
    const auto& attributes = pipeline.vertex_attributes;
    const PAddr base = attributes.GetPhysicalBaseAddress();
    const auto is_there = [this](PAddr start, u32 size) {
        if (before_copy) {
            before_copy(start, size);
        }
        return memory.GetPhysicalPointer(start) && memory.GetPhysicalPointer(start + size - 1);
    };
    std::array<u32, MaxVertices> ids{};
    if (is_indexed) {
        const bool u16_indices = pipeline.index_array.format != 0;
        const PAddr address = base + pipeline.index_array.offset;
        if (!is_there(address, count * (u16_indices ? 2 : 1))) {
            return false;
        }
        const u8* const indices = memory.GetPhysicalPointer(address);
        for (u32 i = 0; i < count; ++i) {
            ids[i] = u16_indices ? reinterpret_cast<const u16*>(indices)[i] : indices[i];
        }
    } else {
        std::iota(ids.begin(), ids.begin() + count, pipeline.vertex_offset);
    }
    const auto [first, last] = std::minmax_element(ids.begin(), ids.begin() + count);
    for (const auto& loader : attributes.attribute_loaders) {
        if (loader.component_count != 0 && loader.byte_count != 0 &&
            !is_there(base + loader.data_offset + *first * loader.byte_count,
                      (*last - *first + 1) * loader.byte_count)) {
            return false;
        }
    }

    const VertexLoader loader{memory, pipeline};
    shader_engine->SetupBatch(vs_setup, regs.internal.vs.main_offset);
    ShaderUnit unit;
    for (u32 i = 0; i < count; ++i) {
        AttributeBuffer input{};
        AttributeBuffer output{};
        loader.LoadVertex(base, i, ids[i], input, input_default_attributes);
        unit.LoadInput(regs.internal.vs, input);
        shader_engine->Run(vs_setup, unit);
        unit.WriteOutput(regs.internal.vs, output);
        shaded.emplace_back(regs.internal.rasterizer, output);
    }
    return true;
}

std::array<TextureRows, 3> PicaCore::GetTextureRows(bool is_indexed) {
    std::array<TextureRows, 3> units;
    if (!ShadeCorners(is_indexed)) {
        return units;
    }
    const float w = shaded[0].pos.w.ToFloat32();
    if (!(w > 0.0f) || std::any_of(shaded.begin(), shaded.end(), [w](const OutputVertex& vertex) {
            return vertex.pos.w.ToFloat32() != w;
        })) {
        return units; // Not flat
    }
    const auto& fb = regs.internal.framebuffer.framebuffer;
    const auto viewport = regs.internal.rasterizer.GetViewportRect();
    const double fb_height = fb.GetHeight();
    // The highest row comes first in memory, if it isn't flipped. In textures it always does.
    const auto fb_row = [&](const OutputVertex& vertex) {
        const double y = viewport.bottom + (vertex.pos.y.ToFloat32() / w + 1.0) / 2.0 *
                                               (viewport.top - viewport.bottom);
        return fb.IsFlipped() ? y : fb_height - y;
    };
    const auto [low, high] = std::minmax_element(
        shaded.begin(), shaded.end(),
        [&](const auto& a, const auto& b) { return fb_row(a) < fb_row(b); });

    const auto& texturing = regs.internal.texturing;
    const auto textures = texturing.GetTextures();
    for (std::size_t i = 0; i < textures.size(); ++i) {
        const auto& config = textures[i].config;
        const u32 nibbles = static_cast<u32>(textures[i].format) < 0xC
                                ? TexturingRegs::NibblesPerPixel(textures[i].format)
                                : 0;
        if (!textures[i].enabled || nibbles == 0 || config.lod.max_level != 0 ||
            (i == 0 && config.type != TexturingRegs::TextureConfig::Texture2D)) {
            continue;
        }
        const double height = config.height;
        const auto row = [&](const OutputVertex& vertex) {
            const auto& coord = i == 0 ? vertex.tc0
                                : i == 1 || texturing.main_config.texture2_use_coord1
                                    ? vertex.tc1
                                    : vertex.tc2;
            return (1.0 - coord.y.ToFloat32()) * height;
        };
        const auto [first, last] = std::minmax_element(
            shaded.begin(), shaded.end(),
            [&](const auto& a, const auto& b) { return row(a) < row(b); });
        TextureRows unit{.address = config.GetPhysicalAddress(),
                         .row = config.width * nibbles / 2,
                         .first = row(*first),
                         .last = row(*last)};
        constexpr double Rounding = 0.01;
        using TextureConfig = TexturingRegs::TextureConfig;
        unit.smooth = config.mag_filter == TextureConfig::Linear ||
                      config.min_filter == TextureConfig::Linear;
        const bool joins_edges = unit.smooth && config.wrap_t != TextureConfig::ClampToEdge &&
                                 config.wrap_t != TextureConfig::ClampToBorder &&
                                 config.wrap_t != TextureConfig::MirroredRepeat &&
                                 (unit.first < 1.0 || unit.last > height - 1.0);
        if (!(unit.first >= -Rounding) || !(unit.last <= height + Rounding) || joins_edges) {
            continue; // It repeats, or is smoothed with the row at the other end.
        }
        const double start = fb_row(*low);
        if (const double rows = fb_row(*high) - start; rows > 0) {
            unit.scale = (row(*high) - row(*low)) / rows;
            unit.offset = row(*low) - start * unit.scale;
        }
        if (std::any_of(shaded.begin(), shaded.end(), [&](const OutputVertex& vertex) {
                const double expected = fb_row(vertex) * unit.scale + unit.offset;
                return !(std::abs(expected - row(vertex)) < Rounding);
            })) {
            unit.scale = 0;
            unit.offset = 0;
        }
        units[i] = unit;
    }
    return units;
}

bool PicaCore::ReadsInPlace(bool is_indexed) {
    using TextureConfig = TexturingRegs::TextureConfig;
    using Topology = PipelineRegs::TriangleTopology;
    const auto& fb = regs.internal.framebuffer.framebuffer;
    const auto& texturing = regs.internal.texturing;
    const PAddr target = fb.GetColorBufferPhysicalAddress();
    const auto textures = texturing.GetTextures();
    const auto& config = textures[0].config;
    if (!textures[0].enabled || config.GetPhysicalAddress() != target) {
        return false; // As for nearly all draws
    }
    const auto& pipeline = regs.internal.pipeline;
    const bool is_list = pipeline.triangle_topology == Topology::List ||
                         pipeline.triangle_topology == Topology::Shader;
    if (config.type != TextureConfig::Texture2D || config.mag_filter != TextureConfig::Nearest ||
        config.min_filter != TextureConfig::Nearest || config.lod.max_level != 0 ||
        config.width != fb.GetWidth() || config.height != fb.GetHeight() ||
        textures[0].format != TexturingRegs::TextureFormat::RGBA8 ||
        fb.color_format != FramebufferRegs::ColorFormat::RGBA8 || fb.IsFlipped() ||
        pipeline.num_vertices != (is_list ? 6 : 4)) {
        return false;
    }
    for (std::size_t i = 1; i < textures.size(); ++i) {
        if (textures[i].enabled && textures[i].config.GetPhysicalAddress() == target) {
            return false;
        }
    }
    if (!ShadeCorners(is_indexed)) {
        return false;
    }

    // Flat, and each corner at its own place in the texture
    const auto viewport = regs.internal.rasterizer.GetViewportRect();
    const float w = shaded[0].pos.w.ToFloat32();
    if (!(w > 0.0f)) {
        return false;
    }
    Common::Rectangle<float> box{1e9f, -1e9f, -1e9f, 1e9f};
    for (const OutputVertex& vertex : shaded) {
        const float x = vertex.pos.x.ToFloat32() / w;
        const float y = vertex.pos.y.ToFloat32() / w;
        const float column =
            static_cast<float>(viewport.left) +
            (x + 1.0f) / 2.0f * static_cast<float>(viewport.right - viewport.left);
        const float row = static_cast<float>(viewport.bottom) +
                          (y + 1.0f) / 2.0f * static_cast<float>(viewport.top - viewport.bottom);
        const float u = vertex.tc0.x.ToFloat32() * static_cast<float>(config.width);
        const float v = vertex.tc0.y.ToFloat32() * static_cast<float>(config.height);
        constexpr float Rounding = 0.001f;
        if (vertex.pos.w.ToFloat32() != w || !(std::abs(column - u) < Rounding) ||
            !(std::abs(row - v) < Rounding) || !(u >= -Rounding) || !(v >= -Rounding) ||
            !(u <= static_cast<float>(config.width) + Rounding) ||
            !(v <= static_cast<float>(config.height) + Rounding)) {
            return false;
        }
        box = {std::min(box.left, x), std::max(box.top, y), std::max(box.right, x),
               std::min(box.bottom, y)};
    }

    // Two triangles, each with three corners of a rectangle, that leave out opposite ones: no
    // pixel is drawn twice.
    const std::array<u32, 6> order =
        is_list                                            ? std::array<u32, 6>{0, 1, 2, 3, 4, 5}
        : pipeline.triangle_topology == Topology::Strip ? std::array<u32, 6>{0, 1, 2, 2, 1, 3}
                                                        : std::array<u32, 6>{0, 1, 2, 0, 2, 3};
    std::array<u32, 2> has{};
    for (u32 i = 0; i < order.size(); ++i) {
        const float x = shaded[order[i]].pos.x.ToFloat32() / w;
        const float y = shaded[order[i]].pos.y.ToFloat32() / w;
        if ((x != box.left && x != box.right) || (y != box.bottom && y != box.top)) {
            return false;
        }
        has[i / 3] |= 1u << ((x == box.right ? 1 : 0) + (y == box.top ? 2 : 0));
    }
    const u32 first = has[0] ^ 0xF;
    const u32 second = has[1] ^ 0xF;
    return std::popcount(first) == 1 && std::popcount(second) == 1 && (first | second) != 0 &&
           (std::countr_zero(first) ^ std::countr_zero(second)) == 3;
}

ColorCover PicaCore::GetColorCover(bool is_indexed) {
    cover_boxes.clear();
    cover_keeps_alpha = false;
    const auto& pipeline = regs.internal.pipeline;
    const auto topology = pipeline.triangle_topology.Value();
    const bool is_list = topology == PipelineRegs::TriangleTopology::List ||
                         topology == PipelineRegs::TriangleTopology::Shader;
    const u32 count = pipeline.num_vertices;
    if (count == 0 || count > MaxVertices || (is_list ? count % 6 != 0 : count != 4) ||
        pipeline.use_gs != PipelineRegs::UseGS::No) {
        return ColorCover::None;
    }

    // Every pixel it reaches has to be replaced, whatever its color is.
    using Factor = FramebufferRegs::BlendFactor;
    using Equation = FramebufferRegs::BlendEquation;
    const auto& merger = regs.internal.framebuffer.output_merger;
    const auto& blending = merger.alpha_blending;
    const auto always = FramebufferRegs::CompareFunc::Always;
    using PixelMask = RasterizerRegs::PixelMask;
    const PixelMask mask = regs.internal.rasterizer.pixel_mask;
    if (merger.fragment_operation_mode != FramebufferRegs::FragmentOperationMode::Default ||
        (merger.alpha_test.enable != 0 && merger.alpha_test.func != always) ||
        merger.stencil_test.enable != 0 || (mask != PixelMask::All && mask != PixelMask::AllToo) ||
        (merger.depth_test_enable != 0 && merger.depth_test_func != always) ||
        merger.red_enable == 0 || merger.green_enable == 0 || merger.blue_enable == 0) {
        return ColorCover::None;
    }
    bool keeps_alpha = merger.alpha_enable == 0;
    // What the draw's own alpha has to be for that, if that matters
    std::optional<bool> needs_full;
    if (merger.alphablend_enable == 0) {
        if (merger.logic_op != FramebufferRegs::LogicOp::Copy) {
            return ColorCover::None;
        }
    } else {
        const auto ignores_dest = [](Factor source) {
            return source == Factor::Zero || source == Factor::One ||
                   source == Factor::SourceAlpha || source == Factor::OneMinusSourceAlpha;
        };
        const Factor dest = blending.factor_dest_rgb;
        if (dest == Factor::OneMinusSourceAlpha || dest == Factor::SourceAlpha) {
            needs_full = dest == Factor::OneMinusSourceAlpha;
        } else if (dest != Factor::Zero) {
            return ColorCover::None;
        }
        if (blending.blend_equation_rgb != Equation::Add ||
            !ignores_dest(blending.factor_source_rgb) ||
            (needs_full && !HasAlpha(regs.internal.texturing, *needs_full, true))) {
            return ColorCover::None;
        }
        const Factor dest_a = blending.factor_dest_a;
        if (!needs_full && dest_a == Factor::OneMinusSourceAlpha &&
            HasAlpha(regs.internal.texturing, true, true)) {
            needs_full = true;
        }
        const bool replaces_alpha =
            blending.blend_equation_a == Equation::Add && ignores_dest(blending.factor_source_a) &&
            (dest_a == Factor::Zero ||
             (needs_full && dest_a == (*needs_full ? Factor::OneMinusSourceAlpha
                                                   : Factor::SourceAlpha)));
        keeps_alpha |= !replaces_alpha;
    }

    // And it has to reach them all.
    const auto& rasterizer_regs = regs.internal.rasterizer;
    const auto& fb = regs.internal.framebuffer.framebuffer;
    const auto width = static_cast<s32>(fb.GetWidth());
    const auto height = static_cast<s32>(fb.GetHeight());
    const auto viewport = rasterizer_regs.GetViewportRect();
    const auto& scissor = rasterizer_regs.scissor_test;
    if (viewport.left != 0 || viewport.bottom != 0 || viewport.right != width ||
        viewport.top != height || rasterizer_regs.clip_enable != 0 ||
        scissor.mode == RasterizerRegs::ScissorMode::Exclude ||
        (scissor.mode == RasterizerRegs::ScissorMode::Include &&
         (scissor.x1 != 0 || scissor.y1 != 0 || static_cast<s32>(scissor.x2) < width - 1 ||
          static_cast<s32>(scissor.y2) < height - 1))) {
        return ColorCover::None;
    }

    if (!ShadeCorners(is_indexed)) {
        return ColorCover::None;
    }
    const auto has_alpha = [&needs_full](float alpha) {
        return *needs_full ? alpha >= 0.9999f : alpha == 0.0f;
    };
    std::array<Common::Vec2<float>, MaxVertices> positions;
    for (u32 i = 0; i < count; ++i) {
        const OutputVertex& vertex = shaded[i];
        const float z = vertex.pos.z.ToFloat32();
        const float w = vertex.pos.w.ToFloat32();
        if (!(w > 0.0f) || !(z <= 0.0f) || !(z >= -w) ||
            (needs_full && !has_alpha(vertex.color.w.ToFloat32()) &&
             !HasAlpha(regs.internal.texturing, *needs_full, false))) {
            return ColorCover::None;
        }
        positions[i] = {vertex.pos.x.ToFloat32() / w, vertex.pos.y.ToFloat32() / w};
    }

    // Two triangles, each with three corners of a rectangle, that leave out opposite ones
    using CullMode = RasterizerRegs::CullMode;
    decltype(cover_boxes) boxes;
    const std::array<u32, 6> order =
        is_list                                               ? std::array<u32, 6>{0, 1, 2, 3, 4, 5}
        : topology == PipelineRegs::TriangleTopology::Strip ? std::array<u32, 6>{0, 1, 2, 2, 1, 3}
                                                            : std::array<u32, 6>{0, 1, 2, 0, 2, 3};
    for (u32 quad = 0; quad < count; quad += 6) {
        std::array<Common::Vec2<float>, 6> corners;
        Common::Rectangle<float> box{1e9f, -1e9f, -1e9f, 1e9f};
        for (u32 i = 0; i < corners.size(); ++i) {
            corners[i] = positions[quad + order[i]];
            box = {std::min(box.left, corners[i].x), std::max(box.top, corners[i].y),
                   std::max(box.right, corners[i].x), std::min(box.bottom, corners[i].y)};
        }
        std::array<u32, 2> left_out{};
        for (u32 triangle = 0; triangle < 2; ++triangle) {
            u32 have = 0;
            for (u32 i = 0; i < 3; ++i) {
                const auto [x, y] = corners[triangle * 3 + i];
                if ((x != box.left && x != box.right) || (y != box.bottom && y != box.top)) {
                    return ColorCover::None;
                }
                have |= 1u << ((x == box.right ? 1 : 0) | (y == box.top ? 2 : 0));
            }
            const auto side = corners[triangle * 3 + 1] - corners[triangle * 3];
            const auto other = corners[triangle * 3 + 2] - corners[triangle * 3];
            const float area = side.x * other.y - side.y * other.x;
            const auto cull = rasterizer_regs.cull_mode.Value();
            if (std::popcount(have) != 3 || (cull == CullMode::KeepClockWise && area >= 0.0f) ||
                (cull == CullMode::KeepCounterClockWise && area <= 0.0f)) {
                return ColorCover::None;
            }
            left_out[triangle] = static_cast<u32>(std::countr_zero(~have));
        }
        if ((left_out[0] ^ left_out[1]) != 3) {
            return ColorCover::None;
        }
        boxes.push_back(box);
    }
    cover_boxes = boxes;
    cover_keeps_alpha = keeps_alpha;
    if (keeps_alpha) {
        return ColorCover::None;
    }
    using VideoCore::CoverAll;
    if (CoverAll(boxes, VideoCore::CoverEdge, VideoCore::CoverEdge)) {
        return ColorCover::Whole;
    }
    // Up to the middle of the outermost pixels
    const auto middle = [](s32 size) { return 1.0f - 0.98f / static_cast<float>(size); };
    return CoverAll(boxes, middle(width), middle(height)) ? ColorCover::Pixels : ColorCover::None;
}

void PicaCore::PredictDrawRegions(bool arrays, bool is_indexed) {
    const auto& fb = regs.internal.framebuffer.framebuffer;
    const u32 pixels = fb.GetWidth() * fb.GetHeight();
    // Unknown formats count as the largest, 4 bytes a pixel.
    const u32 color_format = static_cast<u32>(fb.color_format.Value());
    const u32 depth_format = static_cast<u32>(fb.depth_format.Value());
    region_sink(fb.GetColorBufferPhysicalAddress(),
                pixels * (color_format <= 4
                              ? FramebufferRegs::BytesPerColorPixel(fb.color_format.Value())
                              : 4),
                RegionUse::RenderTarget);
    region_sink(fb.GetDepthBufferPhysicalAddress(),
                pixels * (depth_format == 0 || depth_format >= 2
                              ? FramebufferRegs::BytesPerDepthPixel(fb.depth_format.Value())
                              : 4),
                RegionUse::RenderTarget);

    const auto& texturing = regs.internal.texturing;
    const auto textures = texturing.GetTextures();
    for (std::size_t i = 0; i < textures.size(); ++i) {
        if (!textures[i].enabled) {
            continue;
        }
        const auto& config = textures[i].config;
        // Compressed formats aren't in NibblesPerPixel: ETC1 is 4 bits a pixel, ETC1A4 8.
        // Anything unknown counts as the largest, 32 bits.
        const auto format = textures[i].format;
        const u32 nibbles = format == TexturingRegs::TextureFormat::ETC1     ? 1
                            : format == TexturingRegs::TextureFormat::ETC1A4 ? 2
                            : static_cast<u32>(format) <= 0xB
                                ? TexturingRegs::NibblesPerPixel(format)
                                : 8;
        u32 size = config.width * config.height * nibbles / 2;
        if (config.lod.max_level > 0) {
            size = size / 3 * 4 + 64; // the mip chain
        }
        const auto type = config.type.Value();
        if (i == 0 && (type == TexturingRegs::TextureConfig::TextureCube ||
                       type == TexturingRegs::TextureConfig::ShadowCube)) {
            for (u32 face = 0; face < 6; ++face) {
                region_sink(
                    texturing.GetCubePhysicalAddress(static_cast<TexturingRegs::CubeFace>(face)),
                    size, RegionUse::Texture);
            }
        } else {
            region_sink(config.GetPhysicalAddress(), size, RegionUse::Texture);
        }
    }

    auto fate = DrawFate::Draw;
    if (plan_draw) {
        cover_boxes.clear();
        cover_keeps_alpha = false;
        const auto cover = arrays ? GetColorCover(is_indexed) : ColorCover::None;
        DrawPlan& plan = draw_plans->emplace_back(plan_draw(cover, arrays, is_indexed));
        plan.arrays = arrays;
        fate = plan.fate;
    }
    if (sent_draw && fate != DrawFate::LeaveOut) {
        sent_draw(arrays);
    }
    if (!arrays) {
        return;
    }
    // Each draw gets its copies, maybe none, so the PICA copy can match them to its draws.
    DrawCopies* copies = nullptr;
    if (draw_copies && copy_storage) {
        copies = &draw_copies->emplace_back();
    }
    const auto copy = [&](PAddr start, u32 size) {
        if (!copies || size == 0 || size > 0x1000000) {
            return;
        }
        // An earlier draw of this list may have copied it already.
        for (const auto& made : list_copies) {
            if (start - made.start < made.size && size <= made.size - (start - made.start)) {
                copies->push_back({start, size, made.data + (start - made.start), made.slot,
                                   made.version, made.slot_offset + (start - made.start)});
                return;
            }
        }
        if (before_copy) {
            before_copy(start, size);
        }
        const u8* data = memory.GetPhysicalPointer(start);
        if (data && memory.GetPhysicalPointer(start + size - 1) == data + size - 1) {
            if (data_keeper) {
                const auto kept = data_keeper->Keep(start, {data, size});
                copies->push_back({start, size, kept.bytes->data(), kept.slot, kept.version});
                kept_storage->push_back(kept.bytes);
            } else {
                const auto& bytes = copy_storage->emplace_back(data, data + size);
                copies->push_back({start, size, bytes.data()});
            }
            list_copies.push_back(copies->back());
        }
    };
    const auto& pipeline = regs.internal.pipeline;
    const auto& attributes = pipeline.vertex_attributes;
    const PAddr base = attributes.GetPhysicalBaseAddress();
    const u32 count = pipeline.num_vertices;
    if (count == 0 || fate == DrawFate::LeaveOut) {
        return;
    }
    u32 vertex_min = pipeline.vertex_offset;
    u32 vertex_max = pipeline.vertex_offset + count - 1;
    if (is_indexed) {
        const auto& index_info = pipeline.index_array;
        const PAddr address = base + index_info.offset;
        const u8* indices = memory.GetPhysicalPointer(address);
        if (!indices) {
            return;
        }
        const bool u16_indices = index_info.format != 0;
        if (u16_indices) {
            const auto res = Common::FindMinMax(
                {reinterpret_cast<const u16*>(indices), static_cast<size_t>(count)});
            vertex_min = res.first;
            vertex_max = res.second;
        } else {
            const auto res = Common::FindMinMax({indices, static_cast<size_t>(count)});
            vertex_min = res.first;
            vertex_max = res.second;
        }
        copy(address, count * (u16_indices ? 2 : 1));
    }
    for (const auto& loader : attributes.attribute_loaders) {
        if (loader.component_count != 0 && loader.byte_count != 0) {
            copy(base + loader.data_offset + vertex_min * loader.byte_count,
                 (vertex_max - vertex_min + 1) * loader.byte_count);
        }
    }
}

void PicaCore::ReportTextures() {
    if (!eye_watch || !eye_watch->Watching()) {
        return;
    }
    std::array<PAddr, 3> addresses{};
    const auto textures = regs.internal.texturing.GetTextures();
    for (std::size_t i = 0; i < textures.size(); ++i) {
        if (textures[i].enabled) {
            addresses[i] = textures[i].config.GetPhysicalAddress();
        }
    }
    eye_watch->OnDraw(addresses);
}

void PicaCore::DrawImmediate() {
    if (dry_run) {
        if (region_sink) {
            PredictDrawRegions(false, false);
        }
        if (reports_textures) {
            ReportTextures();
        }
        immediate.current_attribute = 0;
        return;
    }
    if (NextPlan().fate == DrawFate::LeaveOut) {
        immediate.current_attribute = 0;
        return;
    }
    rasterizer->LimitRows(0, ~0u);
    rasterizer->ReadsInPlace(false);
    VideoCore::Bump(VideoCore::g_perf_counters.pica_draws);
    ReportTextures();
    // Compile the vertex shader.
    shader_engine->SetupBatch(vs_setup, regs.internal.vs.main_offset);

    // Track vertex in the debug recorder.
    if (debug_context) {
        debug_context->OnEvent(DebugContext::Event::VertexShaderInvocation,
                               std::addressof(immediate.input_vertex));
    }

    ShaderUnit shader_unit;
    AttributeBuffer output{};

    // Invoke the vertex shader for the vertex.
    shader_unit.LoadInput(regs.internal.vs, immediate.input_vertex);
    shader_engine->Run(vs_setup, shader_unit);
    shader_unit.WriteOutput(regs.internal.vs, output);

    // Reconfigure geometry pipeline if needed.
    if (immediate.reset_geometry_pipeline) {
        geometry_pipeline.Reconfigure();
        immediate.reset_geometry_pipeline = false;
    }

    // Send to geometry pipeline.
    ASSERT(!geometry_pipeline.NeedIndexInput());
    geometry_pipeline.Setup(shader_engine.get());
    geometry_pipeline.SubmitVertex(output);

    // Flush the immediate triangle.
    rasterizer->DrawTriangles();
    immediate.current_attribute = 0;

    if (debug_context) {
        debug_context->OnEvent(DebugContext::Event::FinishedPrimitiveBatch, nullptr);
    }
}

PicaCore::ReadAhead PicaCore::LookAhead(
    const std::function<void(const RegsInternal&, bool)>& draw) const {
    // Lists can jump back to where they were.
    constexpr u32 MostCommands = 0x40000;
    constexpr u32 MostDraws = 0x1000;
    RegsInternal next = regs.internal;
    CommandList list = cmd_list;
    u32 draws = 0;
    bool stop = false;
    // The list that's being read
    const ListCopies* copies = list_source;
    const std::vector<DrawPlan>* plans = draw_plans_in;
    std::size_t plan = draw_plan_next;
    bool drawn = true;
    const auto begin = [&](PAddr addr, u32 size) {
        if (copies) {
            for (const auto& [start, bytes] : *copies) {
                if (start == addr && bytes.size() >= size) {
                    list.Reset(addr, bytes.data(), size);
                    return;
                }
            }
        }
        const u8* head = memory.GetPhysicalPointer(addr);
        list.Reset(addr, head, head ? size : 0);
    };
    const auto jump = [&](u32 index) {
        const auto& buffer = next.pipeline.command_buffer;
        begin(buffer.GetPhysicalAddress(index), buffer.GetSize(index));
    };
    const auto write = [&](u32 id, u32 value, u32 write_mask) {
        if (id >= RegsInternal::NUM_REGS) {
            return;
        }
        next.reg_array[id] = (next.reg_array[id] & ~write_mask) | (value & write_mask);
        switch (id) {
        case PICA_REG_INDEX(irq_request):
            stop = next.irq_autostop && any_byte_match(next.reg_array[id], next.irq_compare);
            break;
        case PICA_REG_INDEX(pipeline.command_buffer.trigger[0]):
        case PICA_REG_INDEX(pipeline.command_buffer.trigger[1]):
            jump(id - static_cast<u32>(PICA_REG_INDEX(pipeline.command_buffer.trigger[0])));
            break;
        case PICA_REG_INDEX(pipeline.trigger_draw):
        case PICA_REG_INDEX(pipeline.trigger_draw_indexed): {
            while (plans && plan < plans->size() && !(*plans)[plan].arrays) {
                ++plan;
            }
            draw(next, drawn && (!plans || plan >= plans->size() ||
                                 (*plans)[plan].fate != DrawFate::LeaveOut));
            ++plan;
            stop = ++draws == MostDraws;
            break;
        }
        default:
            break;
        }
    };
    const auto read = [&] {
        for (u32 commands = 0; commands < MostCommands && !stop; ++commands) {
            list.current_index += list.current_index % 2;
            if (list.current_index + 1 >= list.length) {
                break;
            }
            const u32 value = list.head[list.current_index++];
            const CommandHeader header{list.head[list.current_index++]};
            const u32 write_mask = ExpandBitsToBytes[header.parameter_mask];
            const u32 count =
                std::min<u32>(header.extra_data_length, list.length - list.current_index);
            const u32* extra = &list.head[list.current_index];
            list.current_index += count;
            write(header.cmd_id, value, write_mask);
            for (u32 i = 0; i < count && !stop; ++i) {
                write(header.cmd_id + (header.group_commands ? i + 1 : 0), extra[i], write_mask);
            }
        }
    };
    read();

    ReadAhead out;
    WaitingLists waiting;
    out.complete = waiting_lists && waiting_lists(waiting);
    for (const auto& later : waiting) {
        if (draws == MostDraws) {
            out.complete = false;
            break;
        }
        copies = later->copies;
        plans = later->plans;
        plan = 0;
        drawn = later->allowed && !(later->dropped && *later->dropped);
        stop = false;
        begin(later->addr, later->size);
        read();
        ++out.waiting;
    }
    return out;
}

void PicaCore::DrawArrays(bool is_indexed) {
    ++draw_number;
    if (eye_watch) {
        eye_watch->CountDraw();
    }
    if (dry_run) {
        if (region_sink) {
            PredictDrawRegions(true, is_indexed);
        }
        if (reports_textures) {
            ReportTextures();
        }
        delay_generator.AddVertices(regs.internal.pipeline.num_vertices,
                                    regs.internal.pipeline.triangle_topology);
        if (regs.internal.pipeline.use_gs == PipelineRegs::UseGS::Yes) {
            gs_setup.uniforms.b[15] = true; // Like after every run, see below.
        }
        return;
    }
    // The vertex and index data this draw reads, as it was when the draw was sent.
    if (draw_copies_in && draw_copy_next < draw_copies_in->size()) {
        Memory::MemorySystem::SetGpuReadOverlay(&(*draw_copies_in)[draw_copy_next++]);
    }
    SCOPE_EXIT({ Memory::MemorySystem::SetGpuReadOverlay(nullptr); });
    const auto [fate, arrays, first_row, last_row, stretches] = NextPlan();
    if (fate == DrawFate::LeaveOut) {
        VideoCore::Bump(VideoCore::g_perf_counters.eye_draws);
        delay_generator.AddVertices(regs.internal.pipeline.num_vertices,
                                    regs.internal.pipeline.triangle_topology);
        if (regs.internal.pipeline.use_gs == PipelineRegs::UseGS::Yes) {
            gs_setup.uniforms.b[15] = true; // Like after every run, see below.
        }
        return;
    }
    MICROPROFILE_SCOPE(GPU_Drawing);
    VideoCore::Bump(VideoCore::g_perf_counters.pica_draws);
    if (first_row != 0 || last_row != ~0u) {
        VideoCore::Bump(VideoCore::g_perf_counters.eye_narrowed);
    }
    rasterizer->LimitRows(first_row, last_row);
    for (const auto& stretch : stretches) {
        rasterizer->StretchTextureRow(stretch.unit, stretch.row, stretch.to);
    }
    rasterizer->ReadsInPlace(fate == DrawFate::Draw && ReadsInPlace(is_indexed));
    ReportTextures();

    std::optional<VideoCore::ScopedPerfTimer> gs_timer;
    if (regs.internal.pipeline.use_gs == PipelineRegs::UseGS::Yes) {
        VideoCore::Bump(VideoCore::g_perf_counters.gs_draws);
        VideoCore::Bump(VideoCore::g_perf_counters.gs_vertices,
                        regs.internal.pipeline.num_vertices);
        gs_timer.emplace(VideoCore::g_perf_counters.gs_draw_us);
    }

    // Track vertex in the debug recorder.
    if (debug_context) {
        debug_context->OnEvent(DebugContext::Event::IncomingPrimitiveBatch, nullptr);
    }

    const bool accelerate_draw = [this] {
        // Geometry shaders cannot be accelerated due to register preservation.
        if (regs.internal.pipeline.use_gs == PipelineRegs::UseGS::Yes) {
            return false;
        }

        // TODO (wwylele): for Strip/Fan topology, if the primitive assember is not restarted
        // after this draw call, the buffered vertex from this draw should "leak" to the next
        // draw, in which case we should buffer the vertex into the software primitive assember,
        // or disable accelerate draw completely. However, there is not game found yet that does
        // this, so this is left unimplemented for now. Revisit this when an issue is found in
        // games.

        bool accelerate_draw = Settings::values.use_hw_shader && primitive_assembler.IsEmpty();
        const auto topology = primitive_assembler.GetTopology();
        if (topology == PipelineRegs::TriangleTopology::Shader ||
            topology == PipelineRegs::TriangleTopology::List) {
            accelerate_draw = accelerate_draw && (regs.internal.pipeline.num_vertices % 3) == 0;
        }
        return accelerate_draw;
    }();

    if (element_finder.IsActive()) {
        element_finder.OnDraw(*shader_engine, is_indexed);
    }

    // Add vertices to the delay generator.
    delay_generator.AddVertices(regs.internal.pipeline.num_vertices,
                                regs.internal.pipeline.triangle_topology);

    // Geometry shaders can run on the GPU when their runs don't depend on each other.
    if (regs.internal.pipeline.use_gs == PipelineRegs::UseGS::Yes &&
        Settings::values.use_hw_shader && !debug_context && primitive_assembler.IsEmpty() &&
        rasterizer->AccelerateGeometryDraw(is_indexed)) {
        VideoCore::Bump(VideoCore::g_perf_counters.gs_gpu_draws);
        gs_setup.uniforms.b[15] = true; // Like after every run, see GeometryPipeline::SubmitVertex.
        return;
    }

    if (fate == DrawFate::FillEdges && accelerate_draw) {
        // At higher resolutions it ends a bit before the edge, where what was left out would show.
        // A slightly bigger one below it fills that.
        auto& viewport = regs.internal.rasterizer;
        const auto size_x = viewport.viewport_size_x.Value();
        const auto size_y = viewport.viewport_size_y.Value();
        const auto corner = viewport.viewport_corner;
        const auto bigger = [](u32 size) {
            // Back to a float24, with a shorter exponent and mantissa
            const auto bits = std::bit_cast<u32>(f24::FromRaw(size).ToFloat32() + 1.0f);
            return ((bits >> 23) - 64) << 16 | (bits >> 7 & 0xFFFF);
        };
        const auto changed = [this] {
            dirty_regs.Set(PICA_REG_INDEX(rasterizer.viewport_size_x));
            dirty_regs.Set(PICA_REG_INDEX(rasterizer.viewport_size_y));
            dirty_regs.Set(PICA_REG_INDEX(rasterizer.viewport_corner));
        };
        viewport.viewport_size_x.Assign(bigger(size_x));
        viewport.viewport_size_y.Assign(bigger(size_y));
        viewport.viewport_corner.x.Assign(corner.x - 1);
        viewport.viewport_corner.y.Assign(corner.y - 1);
        changed();
        rasterizer->AccelerateDrawBatch(is_indexed);
        viewport.viewport_size_x.Assign(size_x);
        viewport.viewport_size_y.Assign(size_y);
        viewport.viewport_corner = corner;
        changed();
    }

    // Attempt to use hardware vertex shaders if possible.
    if (accelerate_draw && rasterizer->AccelerateDrawBatch(is_indexed)) {
        return;
    }

    // We cannot accelerate the draw, so load and execute the vertex shader for each vertex.
    LoadVertices(is_indexed);

    // Draw emitted triangles.
    rasterizer->DrawTriangles();

    if (debug_context) {
        debug_context->OnEvent(DebugContext::Event::FinishedPrimitiveBatch, nullptr);
    }
}

void PicaCore::LoadVertices(bool is_indexed) {
    // Read and validate vertex information from the loaders
    const auto& pipeline = regs.internal.pipeline;
    const PAddr base_address = pipeline.vertex_attributes.GetPhysicalBaseAddress();
    const auto loader = VertexLoader(memory, pipeline);
    regs.internal.rasterizer.ValidateSemantics();

    // Locate index buffer.
    const auto& index_info = pipeline.index_array;
    const u8* index_address_8 = memory.GetPhysicalPointer(base_address + index_info.offset);
    if (index_address_8 == nullptr) {
        // Mario & Luigi: Superstar Saga sets an invalid base address
        // for the vertex attributes. Return early if that is the case.
        return;
    }
    const u16* index_address_16 = reinterpret_cast<const u16*>(index_address_8);
    const bool index_u16 = index_info.format != 0;

    // Simple circular-replacement vertex cache
    const std::size_t VERTEX_CACHE_SIZE = 64;
    std::array<bool, VERTEX_CACHE_SIZE> vertex_cache_valid{};
    std::array<u16, VERTEX_CACHE_SIZE> vertex_cache_ids;
    std::array<AttributeBuffer, VERTEX_CACHE_SIZE> vertex_cache;
    u32 vertex_cache_pos = 0;

    // Compile the vertex shader for this batch.
    ShaderUnit shader_unit;
    AttributeBuffer vs_output;
    shader_engine->SetupBatch(vs_setup, regs.internal.vs.main_offset);

    // Setup geometry pipeline in case we are using a geometry shader.
    geometry_pipeline.Reconfigure();
    geometry_pipeline.Setup(shader_engine.get());
    ASSERT(!geometry_pipeline.NeedIndexInput() || is_indexed);

    if (vs_workers && !debug_context && !geometry_pipeline.NeedIndexInput() &&
        pipeline.num_vertices >= MinParallelVertices) {
        LoadVerticesParallel(loader, base_address, is_indexed, index_address_8, index_u16);
        return;
    }

    for (u32 index = 0; index < pipeline.num_vertices; ++index) {
        // Indexed rendering doesn't use the start offset
        const u32 vertex = is_indexed
                               ? (index_u16 ? index_address_16[index] : index_address_8[index])
                               : (index + pipeline.vertex_offset);

        bool vertex_cache_hit = false;
        if (is_indexed) {
            if (geometry_pipeline.NeedIndexInput()) {
                geometry_pipeline.SubmitIndex(vertex);
                continue;
            }

            for (u32 i = 0; i < VERTEX_CACHE_SIZE; ++i) {
                if (vertex_cache_valid[i] && vertex == vertex_cache_ids[i]) {
                    vs_output = vertex_cache[i];
                    vertex_cache_hit = true;
                    break;
                }
            }
        }

        if (!vertex_cache_hit) {
            // Initialize data for the current vertex
            AttributeBuffer input;
            loader.LoadVertex(base_address, index, vertex, input, input_default_attributes);

            // Record vertex processing to the debugger.
            if (debug_context) {
                debug_context->OnEvent(DebugContext::Event::VertexShaderInvocation,
                                       std::addressof(input));
            }

            // Invoke the vertex shader for this vertex.
            shader_unit.LoadInput(regs.internal.vs, input);
            shader_engine->Run(vs_setup, shader_unit);
            shader_unit.WriteOutput(regs.internal.vs, vs_output);

            // Cache the vertex when doing indexed rendering.
            if (is_indexed) {
                vertex_cache[vertex_cache_pos] = vs_output;
                vertex_cache_valid[vertex_cache_pos] = true;
                vertex_cache_ids[vertex_cache_pos] = vertex;
                vertex_cache_pos = (vertex_cache_pos + 1) % VERTEX_CACHE_SIZE;
            }
        }

        // Send to geometry pipeline
        geometry_pipeline.SubmitVertex(vs_output);
    }
}

void PicaCore::LoadVerticesParallel(const VertexLoader& loader, PAddr base_address, bool is_indexed,
                                    const u8* index_address_8, bool index_u16) {
    const auto& pipeline = regs.internal.pipeline;
    const u32 count = pipeline.num_vertices;

    // Collect the unique vertices of the batch. The serial path's vertex cache only avoids
    // re-running the (side-effect free) shader, so running each unique vertex once is equivalent.
    vs_batch_slots.resize(count);
    vs_batch_vertices.clear();
    if (is_indexed) {
        if (vs_slot_of_vertex.empty()) {
            vs_slot_of_vertex.resize(0x10000);
            vs_slot_stamp.resize(0x10000);
        }
        if (++vs_stamp == 0) {
            std::fill(vs_slot_stamp.begin(), vs_slot_stamp.end(), 0);
            vs_stamp = 1;
        }
        const u16* index_address_16 = reinterpret_cast<const u16*>(index_address_8);
        for (u32 index = 0; index < count; ++index) {
            const u32 vertex = index_u16 ? index_address_16[index] : index_address_8[index];
            if (vs_slot_stamp[vertex] != vs_stamp) {
                vs_slot_stamp[vertex] = vs_stamp;
                vs_slot_of_vertex[vertex] = static_cast<u32>(vs_batch_vertices.size());
                vs_batch_vertices.push_back(vertex);
            }
            vs_batch_slots[index] = vs_slot_of_vertex[vertex];
        }
    } else {
        vs_batch_vertices.resize(count);
        for (u32 index = 0; index < count; ++index) {
            vs_batch_vertices[index] = index + pipeline.vertex_offset;
            vs_batch_slots[index] = index;
        }
    }

    const u32 num_unique = static_cast<u32>(vs_batch_vertices.size());
    vs_batch_outputs.resize(num_unique);
    const u32 chunk_size = std::max(32U, num_unique / (vs_workers->Concurrency() * 4));
    vs_workers->ParallelFor(num_unique, chunk_size, [&](u32 begin, u32 end) {
        ShaderUnit shader_unit;
        AttributeBuffer input;
        for (u32 i = begin; i < end; ++i) {
            loader.LoadVertex(base_address, i, vs_batch_vertices[i], input,
                              input_default_attributes);
            shader_unit.LoadInput(regs.internal.vs, input);
            shader_engine->Run(vs_setup, shader_unit);
            shader_unit.WriteOutput(regs.internal.vs, vs_batch_outputs[i]);
        }
    });

    for (u32 index = 0; index < count; ++index) {
        geometry_pipeline.SubmitVertex(vs_batch_outputs[vs_batch_slots[index]]);
    }
}

PicaCore::RenderPropertiesGuess PicaCore::GuessCmdRenderProperties(PAddr list, u32 size) {
    // Initialize command list tracking.
    const u8* head = memory.GetPhysicalPointer(list);
    cmd_list.Reset(list, head, size);

    constexpr size_t max_iterations = 0x100;

    RenderPropertiesGuess find_info{};

    find_info.vp_height = regs.internal.rasterizer.viewport_size_y.Value();
    find_info.paddr = regs.internal.framebuffer.framebuffer.color_buffer_address.Value() * 8;

    auto process_write = [this, &find_info](u32 cmd_id, u32 value) {
        switch (cmd_id) {
        case PICA_REG_INDEX(rasterizer.viewport_size_y):
            find_info.vp_height = value;
            find_info.vp_heigh_found = true;
            break;
        case PICA_REG_INDEX(framebuffer.framebuffer.color_buffer_address):
            find_info.paddr = value * 8;
            find_info.paddr_found = true;
            break;
        [[unlikely]] case PICA_REG_INDEX(pipeline.command_buffer.trigger[0]):
        [[unlikely]] case PICA_REG_INDEX(pipeline.command_buffer.trigger[1]): {
            const u32 index =
                static_cast<u32>(cmd_id - PICA_REG_INDEX(pipeline.command_buffer.trigger[0]));
            const PAddr addr = regs.internal.pipeline.command_buffer.GetPhysicalAddress(index);
            const u32 size = regs.internal.pipeline.command_buffer.GetSize(index);
            const u8* head = memory.GetPhysicalPointer(addr);
            cmd_list.Reset(addr, head, size);
            break;
        }
        default:
            break;
        }
        return find_info.vp_heigh_found && find_info.paddr_found;
    };

    size_t iterations = 0;
    while (cmd_list.current_index < cmd_list.length && iterations < max_iterations) {
        // Align read pointer to 8 bytes
        if (cmd_list.current_index % 2 != 0) {
            cmd_list.current_index++;
        }

        // Read the header and the value to write.
        const u32 value = cmd_list.head[cmd_list.current_index++];
        const CommandHeader header{cmd_list.head[cmd_list.current_index++]};

        // Write to the requested PICA register.
        if (process_write(header.cmd_id, value))
            break;

        // Write any extra paramters as well.
        for (u32 i = 0; i < header.extra_data_length; ++i) {
            const u32 cmd = header.cmd_id + (header.group_commands ? i + 1 : 0);
            const u32 extra_value = cmd_list.head[cmd_list.current_index++];
            if (process_write(cmd, extra_value))
                break;
        }

        iterations++;
    }

    return find_info;
}

template <class Archive>
void PicaCore::CommandList::serialize(Archive& ar, const u32 file_version) {
    ar & addr;
    ar & length;
    ar & current_index;
    if (Archive::is_loading::value) {
        const u8* ptr = Core::System::GetInstance().Memory().GetPhysicalPointer(addr);
        head = reinterpret_cast<const u32*>(ptr);
    }
}

SERIALIZE_IMPL(PicaCore::CommandList)

} // namespace Pica
