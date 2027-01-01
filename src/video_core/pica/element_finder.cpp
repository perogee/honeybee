// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include <algorithm>
#include <cmath>
#include <tuple>
#include <utility>
#include "common/hash.h"
#include "core/memory.h"
#include "video_core/pica/element_finder.h"
#include "video_core/pica/element_painter.h"
#include "video_core/pica/geometry_pipeline.h"
#include "video_core/pica/pica_core.h"
#include "video_core/pica/vertex_loader.h"
#include "video_core/shader/shader.h"
#include "video_core/texture/texture_decode.h"

namespace Pica {

namespace {

constexpr u32 MaxVertices = 4096; ///< Draws with more of them aren't made of elements.
constexpr std::size_t MaxSurfaces = 32;
constexpr std::size_t MaxElements = 1024; ///< On one picture
constexpr s32 MaxTexels = 512;            ///< On each side of an element
constexpr s32 MaxHashedTexels = 32;       ///< On each side. Of bigger ones, some are skipped.
constexpr u32 ManyVertices = 96;          ///< Mostly models in the 3D world
constexpr u64 PauseOfModels = 8;          ///< They're looked at again after this many VBlanks.
constexpr u32 MaxCoverVertices = 6;       ///< What covers the rest is just a rectangle.
constexpr u8 LeastAlpha = 13;             ///< Elements that are fainter can't be seen.
constexpr u8 CoveringAlpha = 240;         ///< What's below that can't be seen anymore.
constexpr float LeastVisible = 0.25f;     ///< How much of an element has to be on the screen

/// Whether alpha makes something see-through
bool UsesAlpha(const FramebufferRegs& regs) {
    const auto& merger = regs.output_merger;
    return merger.alphablend_enable != 0 &&
           merger.alpha_blending.factor_source_rgb == FramebufferRegs::BlendFactor::SourceAlpha;
}

/// How many of a stage's sources count
u32 GetNumSources(TexturingRegs::TevStageConfig::Operation operation) {
    using Operation = TexturingRegs::TevStageConfig::Operation;
    switch (operation) {
    case Operation::Replace:
        return 1;
    case Operation::Lerp:
    case Operation::MultiplyThenAdd:
    case Operation::AddThenMultiply:
        return 3;
    default:
        return 2;
    }
}

/// Whether the color comes only from the vertices and from constants
bool IsPlain(const TexturingRegs& regs) {
    using Stage = TexturingRegs::TevStageConfig;
    const auto needs_texture = [](u32 count, auto... sources) {
        u32 i = 0;
        return ((i++ < count && sources >= Stage::Source::Texture0 &&
                 sources <= Stage::Source::Texture3) ||
                ...);
    };
    return std::ranges::none_of(regs.GetTevStages(), [&](const Stage& stage) {
        return needs_texture(GetNumSources(stage.color_op), stage.color_source1.Value(),
                             stage.color_source2.Value(), stage.color_source3.Value()) ||
               needs_texture(GetNumSources(stage.alpha_op), stage.alpha_source1.Value(),
                             stage.alpha_source2.Value(), stage.alpha_source3.Value());
    });
}

/// Whether the first texture has no alpha, and nothing else makes a draw see-through
bool HasSolidTexture(const TexturingRegs& regs) {
    using Format = TexturingRegs::TextureFormat;
    using Stage = TexturingRegs::TevStageConfig;
    const Format format = regs.GetTextures()[0].format;
    if (format != Format::RGB8 && format != Format::RGB565 && format != Format::RG8 &&
        format != Format::I8 && format != Format::I4 && format != Format::ETC1) {
        return false;
    }
    const auto is_solid = [](Stage::Source source, Stage::AlphaModifier modifier) {
        // Alpha can come from another texture, or from a color.
        return source < Stage::Source::Texture0 || source > Stage::Source::Texture3 ||
               (source == Stage::Source::Texture0 && modifier == Stage::AlphaModifier::SourceAlpha);
    };
    return std::ranges::all_of(regs.GetTevStages(), [&](const Stage& stage) {
        const u32 count = GetNumSources(stage.alpha_op);
        return is_solid(stage.alpha_source1, stage.alpha_modifier1) &&
               (count < 2 || is_solid(stage.alpha_source2, stage.alpha_modifier2)) &&
               (count < 3 || is_solid(stage.alpha_source3, stage.alpha_modifier3));
    });
}

/// Whether all of another one is inside, except for tiny differences
bool Contains(const Common::Rectangle<float>& box, const Common::Rectangle<float>& other) {
    constexpr float more = 0.5f;
    return other.left > box.left - more && other.top > box.top - more &&
           other.right < box.right + more && other.bottom < box.bottom + more;
}

/// Whether nothing is left of what was there before, in the channels that are written
bool Overwrites(const RegsInternal& regs) {
    using Factor = FramebufferRegs::BlendFactor;
    const auto& merger = regs.framebuffer.output_merger;
    const auto& blending = merger.alpha_blending;
    if (merger.alpha_test.enable != 0 || merger.stencil_test.enable != 0) {
        return false;
    }
    if (merger.alphablend_enable == 0) {
        return merger.logic_op == FramebufferRegs::LogicOp::Copy;
    }
    return blending.blend_equation_rgb == FramebufferRegs::BlendEquation::Add &&
           blending.blend_equation_a == FramebufferRegs::BlendEquation::Add &&
           blending.factor_source_rgb == Factor::One && blending.factor_dest_rgb == Factor::Zero &&
           blending.factor_source_a == Factor::One && blending.factor_dest_a == Factor::Zero;
}

/// Whether nothing can be seen through a draw, if it's drawn with enough alpha
bool CanCover(const Pica::RegsInternal& regs) {
    using Factor = FramebufferRegs::BlendFactor;
    const auto& merger = regs.framebuffer.output_merger;
    const auto& blending = merger.alpha_blending;
    const bool is_plain = IsPlain(regs.texturing);
    if ((merger.alpha_test.enable != 0 && !is_plain) || merger.stencil_test.enable != 0 ||
        (merger.depth_test_enable != 0 &&
         merger.depth_test_func != FramebufferRegs::CompareFunc::Always) ||
        regs.rasterizer.scissor_test.mode == RasterizerRegs::ScissorMode::Exclude ||
        merger.red_enable == 0 || merger.green_enable == 0 || merger.blue_enable == 0) {
        return false;
    }
    if (merger.alphablend_enable == 0) {
        return merger.logic_op == FramebufferRegs::LogicOp::Copy;
    }
    if (blending.blend_equation_rgb != FramebufferRegs::BlendEquation::Add) {
        return false;
    }
    return (blending.factor_source_rgb == Factor::One &&
            blending.factor_dest_rgb == Factor::Zero) ||
           (blending.factor_source_rgb == Factor::SourceAlpha &&
            blending.factor_dest_rgb == Factor::OneMinusSourceAlpha &&
            (is_plain || HasSolidTexture(regs.texturing)));
}

/**
 * How many closed holes a letter has, like two in an 8. That's the same in all fonts.
 * @param ink How much there is at each place, row by row
 */
u32 CountHoles(const std::vector<u8>& ink, s32 width, s32 height) {
    const s32 most = ink.empty() ? 0 : *std::ranges::max_element(ink);
    // With empty places all around, everything outside is connected.
    const s32 wide = width + 2;
    const s32 high = height + 2;
    std::vector<bool> is_done(static_cast<std::size_t>(wide * high));
    for (s32 y = 0; y < height; ++y) {
        for (s32 x = 0; x < width; ++x) {
            is_done[static_cast<std::size_t>((y + 1) * wide + x + 1)] =
                2 * ink[static_cast<std::size_t>(y * width + x)] >= most;
        }
    }
    u32 areas = 0;
    std::vector<s32> next;
    for (s32 start = 0; start < wide * high; ++start) {
        if (is_done[static_cast<std::size_t>(start)]) {
            continue;
        }
        ++areas;
        is_done[static_cast<std::size_t>(start)] = true;
        next.assign(1, start);
        while (!next.empty()) {
            const s32 at = next.back();
            next.pop_back();
            const s32 x = at % wide;
            for (const auto [to, is_inside] :
                 {std::pair{at - 1, x > 0}, std::pair{at + 1, x < wide - 1},
                  std::pair{at - wide, at >= wide}, std::pair{at + wide, at < wide * (high - 1)}}) {
                if (is_inside && !is_done[static_cast<std::size_t>(to)]) {
                    is_done[static_cast<std::size_t>(to)] = true;
                    next.push_back(to);
                }
            }
        }
    }
    return areas - 1;
}

bool IsWanted(const WantedPiece& wanted, const TexturePiece& piece) {
    if (piece.texels == TexturePiece::Drawn && wanted.piece.format == piece.format &&
        wanted.piece.texture_width == piece.texture_width &&
        wanted.piece.texture_height == piece.texture_height &&
        // More or less can be in there every time, like in a text. Older honeycombs have a hash.
        (wanted.piece.texels == TexturePiece::Drawn ||
         (wanted.piece.width == piece.width && wanted.piece.height == piece.height))) {
        return true;
    }
    if (!wanted.any_length) {
        return wanted.piece == piece;
    }
    const u32 more = std::max(1U, wanted.piece.height / 5);
    return wanted.piece.format == piece.format &&
           wanted.piece.texture_width == piece.texture_width &&
           wanted.piece.texture_height == piece.texture_height &&
           (wanted.piece.width == piece.width ||
            std::max(wanted.piece.height, piece.height) -
                    std::min(wanted.piece.height, piece.height) <=
                more ||
            // Commas and the like are a part of a text.
            (wanted.with_look && piece.height < wanted.piece.height &&
             piece.width <= wanted.piece.height));
}

} // Anonymous namespace

ElementFinder::ElementFinder(PicaCore& pica_, Memory::MemorySystem& memory_)
    : pica{pica_}, memory{memory_} {}

ElementFinder::~ElementFinder() = default;

void ElementFinder::Watch(std::vector<WantedPiece> pieces) {
    Start(false, std::move(pieces));
}

void ElementFinder::WatchAll() {
    Start(true, {});
}

void ElementFinder::Start(bool all_, std::vector<WantedPiece> pieces) {
    std::scoped_lock lock{mutex};
    // If all of that was already looked for, it's still known.
    const bool is_known =
        active && !all_ && (next_all || std::ranges::all_of(pieces, [this](const auto& piece) {
                                return std::ranges::find(next_wanted, piece) != next_wanted.end();
                            }));
    active = all_ || !pieces.empty();
    next_all = all_;
    next_wanted = std::move(pieces);
    changed = true;
    if (!is_known) {
        restart = true;
        screens = {};
    }
}

/// Notes how something is drawn on a texture that a mirror can need.
void ElementFinder::Sketch(Surface& target, const std::array<const Vertex*, 4>& corners,
                           const Common::Rectangle<float>& box, bool is_straight) {
    const auto width = static_cast<float>(target.width);
    const auto height = static_cast<float>(target.height);
    ElementDrawing::Layer layer{{box.left, height - box.bottom, box.right, height - box.top},
                                {0, 0, width, height},
                                nullptr};
    const auto& scissor = pica.regs.internal.rasterizer.scissor_test;
    if (scissor.mode == RasterizerRegs::ScissorMode::Include) {
        layer.clip = {static_cast<float>(scissor.x1), height - static_cast<float>(scissor.y2 + 1),
                      static_cast<float>(scissor.x2 + 1), height - static_cast<float>(scissor.y1)};
    }
    const Common::Rectangle<float> seen{
        std::max(layer.box.left, layer.clip.left), std::max(layer.box.top, layer.clip.top),
        std::min(layer.box.right, layer.clip.right), std::min(layer.box.bottom, layer.clip.bottom)};
    if (is_straight && Overwrites(pica.regs.internal)) {
        // What it covers is gone.
        const u32 channels = GetChannels(pica.regs.internal.framebuffer);
        std::erase_if(target.layers, [&](const ElementDrawing::Layer& below) {
            return (GetChannels(below.recipe->framebuffer) & ~channels) == 0 &&
                   Contains(seen, below.box);
        });
        std::erase_if(target.known, [&](const KnownArea& area) {
            return (area.channels & ~channels) == 0 && Contains(seen, area.box);
        });
        constexpr std::size_t most_areas = 64;
        if (target.known.size() < most_areas) {
            target.known.push_back({seen, channels});
        }
    }
    if (std::ranges::none_of(target.known, [&seen](const KnownArea& area) {
            return seen.left < area.box.right && area.box.left < seen.right &&
                   seen.top < area.box.bottom && area.box.top < seen.bottom;
        })) {
        ++num_sketched; // Nothing there is known anyway.
        return;
    }
    constexpr std::size_t most = 1024;
    if (target.layers.size() == most) {
        return; // Then the number doesn't fit, so it isn't used.
    }
    layer.recipe = GetRecipe(corners, box, std::nullopt, target);
    if (layer.recipe) {
        target.layers.push_back(std::move(layer));
        ++num_sketched;
    }
}

std::array<ElementFinder::Screen, 2> ElementFinder::GetScreens() const {
    std::scoped_lock lock{mutex};
    return screens;
}

ElementFinder::Surface* ElementFinder::Find(PAddr address) {
    const auto it = std::ranges::find_if(surfaces, [address](const Surface& surface) {
        return address >= surface.address && address < surface.address + surface.size;
    });
    return it != surfaces.end() ? &*it : nullptr;
}

ElementFinder::Surface& ElementFinder::Use(PAddr address, u32 width, u32 height, u32 size) {
    ++version;
    const auto it = std::ranges::find(surfaces, address, &Surface::address);
    if (it != surfaces.end() && it->width == width && it->height == height) {
        it->last_use = version;
        return *it;
    }
    // Something else is there from now on.
    std::erase_if(surfaces, [address, size](const Surface& surface) {
        return address < surface.address + surface.size && surface.address < address + size;
    });
    if (surfaces.size() == MaxSurfaces) {
        surfaces.erase(std::ranges::min_element(surfaces, {}, &Surface::last_use));
    }
    surfaces.push_back({address, width, height, size, {}, picture != 0, picture, version, version});
    return surfaces.back();
}

void ElementFinder::Add(Surface& surface, const Element& element) {
    if (surface.elements.size() == MaxElements) {
        return;
    }
    // Some are drawn again, for an effect or with a shadow.
    const auto is_same = [&element](const Element& other) {
        const auto& [a, b] = std::tie(element.box, other.box);
        return element.piece == other.piece &&
               (element.texture != 0 || element.color == other.color) &&
               std::abs(a.left - b.left) < 2 && std::abs(a.top - b.top) < 2 &&
               std::abs(a.right - b.right) < 2 && std::abs(a.bottom - b.bottom) < 2;
    };
    std::erase_if(surface.elements, is_same);
    surface.elements.push_back(element);
}

void ElementFinder::OnDraw(ShaderEngine& shader_engine, bool is_indexed) {
    const auto& regs = pica.regs.internal;
    const auto& buffer = regs.framebuffer.framebuffer;
    const PAddr address = buffer.GetColorBufferPhysicalAddress();
    if (address == 0 || buffer.allow_color_write == 0) {
        return;
    }
    const u32 width = buffer.GetWidth();
    const u32 height = buffer.GetHeight();
    Surface& target =
        Use(address, width, height,
            width * height * FramebufferRegs::BytesPerColorPixel(buffer.color_format));
    // The formats for that have the same numbers as those of textures.
    target.format = static_cast<TexturingRegs::TextureFormat>(buffer.color_format.Value());
    if (target.picture != picture) {
        target.elements.clear();
        target.picture = picture;
        target.whole = true;
    }

    const auto texture = regs.texturing.GetTextures()[0];
    const u32 count = regs.pipeline.num_vertices;
    const bool is_drawn = GetChannels(regs.framebuffer) != 0;
    // It's only known what's on it from when all of it is drawn over.
    sketches = is_drawn &&
               (!target.known.empty() || (count <= MaxCoverVertices && Overwrites(regs))) &&
               (all || std::ranges::any_of(wanted, [&](const WantedPiece& one) {
                    return one.with_look && one.piece.texture_width == width &&
                           one.piece.texture_height == height &&
                           one.piece.format == static_cast<u32>(buffer.color_format.Value());
                }));
    if (is_drawn) {
        target.drawing.reset();
        if (!sketches || count > MaxVertices) {
            target.known.clear();
        }
    }
    num_sketched = 0;
    // With a geometry shader, one vertex can be enough.
    const u32 least = regs.pipeline.use_gs == PipelineRegs::UseGS::No ? 3 : 1;
    if (count < least || count > MaxVertices) {
        return;
    }
    covers = count <= MaxCoverVertices && !target.elements.empty() && CanCover(regs);
    is_plain = !texture.enabled || IsPlain(regs.texturing);
    const bool wants_plain = all || std::ranges::any_of(wanted, [](const WantedPiece& one) {
                                 return one.piece.format == TexturePiece::NoTexture;
                             });
    if (is_plain && !covers && !wants_plain && !sketches) {
        return;
    }
    const PAddr texture_address = texture.config.GetPhysicalAddress();
    const Surface* source = is_plain ? nullptr : Find(texture_address);
    if (source &&
        (source == &target || source->elements.empty() || source->address != texture_address)) {
        source = nullptr;
    }
    if (!source && !is_plain && !all && !covers && !sketches &&
        std::ranges::none_of(wanted, [&texture](const WantedPiece& wanted_piece) {
            const TexturePiece& piece = wanted_piece.piece;
            return piece.format == static_cast<u32>(texture.format) &&
                   piece.texture_width == texture.config.width &&
                   piece.texture_height == texture.config.height;
        })) {
        return;
    }

    // What had nothing that's wanted in it probably doesn't now either.
    const bool uses_gs = regs.pipeline.use_gs != PipelineRegs::UseGS::No;
    u64* looked_at = nullptr;
    if (!all && !source && !sketches && count * (uses_gs ? 4 : 1) > ManyVertices) {
        const u64 key = u64{texture_address} << 32 | count;
        if (useless_draws.size() > MaxElements) {
            useless_draws.clear();
        }
        looked_at = &useless_draws[key];
        // Not all of them in the same frame
        if (*looked_at != 0 && vblanks < *looked_at + PauseOfModels + key % 5) {
            return;
        }
    }

    const std::size_t num_before = num_found;
    Shade(shader_engine, is_indexed);

    // Two triangles with a common side are a rectangle.
    const auto is_same = [this](u32 a, u32 b) {
        return vertices[a].position == vertices[b].position &&
               vertices[a].texcoord == vertices[b].texcoord;
    };
    for (std::size_t i = 0; i + 1 < triangles.size(); ++i) {
        const auto& first = triangles[i];
        const auto& second = triangles[i + 1];
        u32 common = 0;
        u32 other = second[0];
        for (const u32 vertex : second) {
            if (std::ranges::any_of(first, [&](u32 v) { return is_same(v, vertex); })) {
                ++common;
            } else {
                other = vertex;
            }
        }
        if (common == 2) {
            AddQuad(
                target,
                {&vertices[first[0]], &vertices[first[1]], &vertices[first[2]], &vertices[other]},
                source);
            ++i;
        }
    }
    if (sketches && num_sketched * 2 != triangles.size()) {
        target.known.clear(); // There's more on it than what's in the layers.
    }
    if (looked_at) {
        *looked_at = num_found == num_before ? vblanks : 0;
    }
}

void ElementFinder::Shade(ShaderEngine& shader_engine, bool is_indexed) {
    const auto& regs = pica.regs.internal;
    const auto& pipeline = regs.pipeline;
    vertices.clear();
    triangles.clear();

    const bool use_gs = pipeline.use_gs == PipelineRegs::UseGS::Yes;
    if (use_gs && pipeline.gs_config.mode == PipelineRegs::GSMode::VariablePrimitive) {
        return;
    }
    const PAddr base = pipeline.vertex_attributes.GetPhysicalBaseAddress();
    const u8* const indices = memory.GetPhysicalPointer(base + pipeline.index_array.offset);
    if (!indices) {
        return;
    }

    const auto viewport = regs.rasterizer.GetViewportRect();
    const auto half_width = static_cast<float>(viewport.right - viewport.left) / 2;
    const auto half_height = static_cast<float>(viewport.top - viewport.bottom) / 2;
    const auto add_vertex = [&](const AttributeBuffer& output) {
        const OutputVertex vertex{regs.rasterizer, output};
        const float w = vertex.pos.w.ToFloat32();
        vertices.push_back({
            {static_cast<float>(viewport.left) + (vertex.pos.x.ToFloat32() / w + 1) * half_width,
             static_cast<float>(viewport.bottom) +
                 (vertex.pos.y.ToFloat32() / w + 1) * half_height},
            {vertex.tc0.x.ToFloat32(), vertex.tc0.y.ToFloat32()},
            {{{vertex.tc1.x.ToFloat32(), vertex.tc1.y.ToFloat32()},
              {vertex.tc2.x.ToFloat32(), vertex.tc2.y.ToFloat32()}}},
            w,
            {vertex.color.x.ToFloat32(), vertex.color.y.ToFloat32(), vertex.color.z.ToFloat32(),
             vertex.color.w.ToFloat32()},
        });
    };

    // The vertices after the vertex shader, each of them once
    const VertexLoader loader{memory, pipeline};
    shader_engine.SetupBatch(pica.vs_setup, regs.vs.main_offset);
    shaded.clear();
    shaded_ids.clear();
    std::vector<u16> order(pipeline.num_vertices);
    ShaderUnit unit;
    for (u32 i = 0; i < pipeline.num_vertices; ++i) {
        u32 id = i + pipeline.vertex_offset;
        if (is_indexed) {
            id = pipeline.index_array.format != 0 ? reinterpret_cast<const u16*>(indices)[i]
                                                  : indices[i];
            // They're usually close to each other.
            const std::size_t last = std::min<std::size_t>(shaded_ids.size(), 8);
            const auto found = std::find(shaded_ids.end() - last, shaded_ids.end(), id);
            if (found != shaded_ids.end()) {
                order[i] = static_cast<u16>(found - shaded_ids.begin());
                continue;
            }
        }
        AttributeBuffer input;
        loader.LoadVertex(base, i, id, input, pica.input_default_attributes);
        unit.LoadInput(regs.vs, input);
        shader_engine.Run(pica.vs_setup, unit);
        order[i] = static_cast<u16>(shaded.size());
        shaded_ids.push_back(static_cast<u16>(id));
        unit.WriteOutput(regs.vs, shaded.emplace_back());
    }

    auto topology = pipeline.triangle_topology.Value();
    if (use_gs) {
        // With its own unit, so the real draw doesn't notice.
        const auto uniforms = pica.gs_setup.uniforms;
        GeometryShaderUnit own_unit;
        own_unit.input = pica.gs_unit.input;
        own_unit.output = pica.gs_unit.output;
        own_unit.SetVertexHandlers(add_vertex, [] {});
        GeometryPipeline geometry{pica.regs.internal, own_unit, pica.gs_setup};
        geometry.Reconfigure();
        geometry.Setup(&shader_engine);
        for (const u16 index : order) {
            geometry.SubmitVertex(shaded[index]);
        }
        pica.gs_setup.uniforms = uniforms;
        topology = PipelineRegs::TriangleTopology::List;
    } else {
        for (const u16 index : order) {
            add_vertex(shaded[index]);
        }
    }

    const auto add_triangle = [this](u32 a, u32 b, u32 c) {
        const auto& first = vertices[a];
        if (vertices[a].w <= 0 || vertices[b].w <= 0 || vertices[c].w <= 0) {
            return;
        }
        const auto side = vertices[b].position - first.position;
        const auto other_side = vertices[c].position - first.position;
        if (std::abs(side.x * other_side.y - side.y * other_side.x) > 0.01f) {
            triangles.push_back({a, b, c});
        }
    };
    const u32 count = static_cast<u32>(vertices.size());
    switch (topology) {
    case PipelineRegs::TriangleTopology::Strip:
        for (u32 i = 0; i + 2 < count; ++i) {
            add_triangle(i, i + 1, i + 2);
        }
        break;
    case PipelineRegs::TriangleTopology::Fan:
        for (u32 i = 0; i + 2 < count; ++i) {
            add_triangle(0, i + 1, i + 2);
        }
        break;
    default:
        for (u32 i = 0; i + 2 < count; i += 3) {
            add_triangle(i, i + 1, i + 2);
        }
        break;
    }
}

void ElementFinder::AddQuad(Surface& target, const std::array<const Vertex*, 4>& corners,
                            const Surface* source) {
    Common::Rectangle<float> box{1e9f, 1e9f, -1e9f, -1e9f};
    Common::Rectangle<float> uv = box;
    Common::Vec4<float> vertex_color{};
    for (const Vertex* corner : corners) {
        if (std::abs(corner->w - corners[0]->w) > std::abs(corners[0]->w) * 0.001f) {
            return; // It isn't facing the screen.
        }
        box = {std::min(box.left, corner->position.x), std::min(box.top, corner->position.y),
               std::max(box.right, corner->position.x), std::max(box.bottom, corner->position.y)};
        uv = {std::min(uv.left, corner->texcoord.x), std::min(uv.top, corner->texcoord.y),
              std::max(uv.right, corner->texcoord.x), std::max(uv.bottom, corner->texcoord.y)};
        vertex_color += corner->color * 0.25f;
    }
    const auto color = GetColor(vertex_color);
    if (color.w < LeastAlpha && UsesAlpha(pica.regs.internal.framebuffer)) {
        return;
    }
    const auto height = static_cast<float>(target.height);

    const bool is_straight = std::ranges::all_of(corners, [&box](const Vertex* corner) {
        const auto [x, y] = corner->position;
        return std::min(x - box.left, box.right - x) < 0.5f &&
               std::min(y - box.top, box.bottom - y) < 0.5f;
    });
    if (sketches) {
        Sketch(target, corners, box, is_straight);
    }
    if (covers && is_straight &&
        (color.w >= CoveringAlpha || !UsesAlpha(pica.regs.internal.framebuffer))) {
        auto cover = box;
        const auto& scissor = pica.regs.internal.rasterizer.scissor_test;
        if (scissor.mode == RasterizerRegs::ScissorMode::Include) {
            cover = {std::max(cover.left, static_cast<float>(scissor.x1)),
                     std::max(cover.top, static_cast<float>(scissor.y1)),
                     std::min(cover.right, static_cast<float>(scissor.x2 + 1)),
                     std::min(cover.bottom, static_cast<float>(scissor.y2 + 1))};
        }
        const auto width = static_cast<float>(target.width);
        std::erase_if(target.elements, [&](const Element& element) {
            constexpr float more = 0.5f;
            // Only what's on the picture has to be covered.
            return std::max(element.box.left, 0.0f) > cover.left - more &&
                   std::min(element.box.right, width) < cover.right + more &&
                   std::max(element.box.top, 0.0f) > height - cover.bottom - more &&
                   std::min(element.box.bottom, height) < height - cover.top + more;
        });
    }
    const bool is_flat = std::abs(corners[0]->w - 1) < 0.001f;
    const auto get_look = [&](const TexturePiece& piece) -> ElementLook {
        const bool is_needed = all || std::ranges::any_of(wanted, [&](const WantedPiece& one) {
                                   return one.with_look && IsWanted(one, piece);
                               });
        const auto texels =
            piece.texels == TexturePiece::Drawn ? std::nullopt : std::optional{piece.texels};
        return {is_needed ? GetRecipe(corners, box, texels, target) : nullptr};
    };
    if (is_plain) {
        const TexturePiece piece{0, TexturePiece::NoTexture, 0, 0, 0, 0};
        if (is_flat && is_straight &&
            (all || std::ranges::find(wanted, piece, &WantedPiece::piece) != wanted.end())) {
            ++num_found;
            Add(target, {piece,
                         {box.left, height - box.bottom, box.right, height - box.top},
                         true,
                         color,
                         0,
                         0,
                         0,
                         get_look(piece)});
        }
        return;
    }

    if (source) {
        // What's on the picture that is drawn is on the new one too.
        const auto& origin = *corners[0];
        const auto uv_a = corners[1]->texcoord - origin.texcoord;
        const auto uv_b = corners[2]->texcoord - origin.texcoord;
        const auto side_a = corners[1]->position - origin.position;
        const auto side_b = corners[2]->position - origin.position;
        const float area = uv_a.x * uv_b.y - uv_a.y * uv_b.x;
        if (area == 0) {
            return;
        }
        const auto place = [&](float column, float row) {
            const float u = column / static_cast<float>(source->width) - origin.texcoord.x;
            const float v = 1 - row / static_cast<float>(source->height) - origin.texcoord.y;
            const float a = (u * uv_b.y - v * uv_b.x) / area;
            const float b = (v * uv_a.x - u * uv_a.y) / area;
            return origin.position + side_a * a + side_b * b;
        };
        for (const Element& element : source->elements) {
            const auto& from = element.box;
            const float u = (from.left + from.right) / 2 / static_cast<float>(source->width);
            const float v = 1 - (from.top + from.bottom) / 2 / static_cast<float>(source->height);
            if (u < uv.left || u > uv.right || v < uv.top || v > uv.bottom) {
                continue;
            }
            const auto a = place(from.left, from.top);
            const auto b = place(from.right, from.bottom);
            // Rows go down here, but up in these places.
            const auto across = place(from.right, from.top) - a;
            const auto down = place(from.left, from.bottom) - a;
            ElementLook look = element.look;
            if (std::abs(across.x) >= std::abs(across.y)) {
                look.Turn(false, across.x < 0, down.y > 0);
            } else {
                look.Turn(true, across.y > 0, down.x < 0);
            }
            ++num_found;
            Add(target, {element.piece,
                         {std::min(a.x, b.x), height - std::max(a.y, b.y), std::max(a.x, b.x),
                          height - std::min(a.y, b.y)},
                         element.is_flat,
                         element.color,
                         element.texture,
                         element.texture_x,
                         element.texture_y,
                         std::move(look)});
        }
        // Letters that were drawn on it can be wanted as well as all of it, as one picture.
        const auto& whole = pica.regs.internal.texturing.GetTextures()[0];
        if (all || std::ranges::none_of(wanted, [&whole](const WantedPiece& one) {
                return one.piece.texels == TexturePiece::Drawn &&
                       one.piece.format == static_cast<u32>(whole.format) &&
                       one.piece.texture_width == whole.config.width &&
                       one.piece.texture_height == whole.config.height;
            })) {
            return;
        }
    }

    const auto texture = pica.regs.internal.texturing.GetTextures()[0];
    const auto texture_width = static_cast<float>(texture.config.width);
    const auto texture_height = static_cast<float>(texture.config.height);
    if (!(std::abs(uv.left) < 8 && std::abs(uv.right) < 8 && std::abs(uv.top) < 8 &&
          std::abs(uv.bottom) < 8)) {
        return;
    }
    // The coordinates of the same piece aren't always exactly the same.
    const auto first = [](float value) { return static_cast<s32>(std::floor(value + 0.05f)); };
    const auto last = [](float value) { return static_cast<s32>(std::ceil(value - 0.05f)); };
    Common::Rectangle<s32> texels{first(uv.left * texture_width), first(uv.top * texture_height),
                                  last(uv.right * texture_width), last(uv.bottom * texture_height)};
    // Bars are often made of a single column or row.
    texels.right = std::max(texels.right, texels.left + 1);
    texels.bottom = std::max(texels.bottom, texels.top + 1);
    const s32 wide = texels.right - texels.left;
    const s32 high = texels.bottom - texels.top;
    if (wide > MaxTexels || high > MaxTexels) {
        return;
    }
    TexturePiece piece{0,
                       static_cast<u32>(texture.format),
                       texture.config.width,
                       texture.config.height,
                       static_cast<u32>(wide),
                       static_cast<u32>(high)};
    const auto could_be_wanted = [&piece](const WantedPiece& other) {
        piece.texels = other.piece.texels;
        return IsWanted(other, piece);
    };
    if (!all && std::ranges::none_of(wanted, could_be_wanted)) {
        return;
    }
    const Texels place{texture.config.GetPhysicalAddress(), piece.format, piece.texture_width,
                       piece.texture_height, texels};
    const auto [it, is_new] = hashes.try_emplace(Common::ComputeStructHash64(place));
    if (is_new) {
        // Letters have to be told apart, whatever made them.
        const bool can_be_letter = high <= 32 && wide * 10 <= high * 13;
        it->second = !can_be_letter && IsDrawn(place) ? TexturePiece::Drawn : HashTexels(place);
    }
    piece.texels = it->second;
    if (all || std::ranges::any_of(
                   wanted, [&piece](const WantedPiece& one) { return IsWanted(one, piece); })) {
        ++num_found;
        Add(target, {piece,
                     {box.left, height - box.bottom, box.right, height - box.top},
                     is_flat,
                     color,
                     texture.config.GetPhysicalAddress(),
                     texels.left,
                     texels.top,
                     get_look(piece)});
    }
}

/// Runs the game's color combiners on a white texel.
Common::Vec4<u8> ElementFinder::GetColor(const Common::Vec4<float>& vertex_color) const {
    const Common::Vec4<u8> white{255, 255, 255, 255};
    const auto to_byte = [](float value) {
        return static_cast<u8>(std::clamp(value, 0.0f, 1.0f) * 255 + 0.5f);
    };
    return CombineColors(pica.regs.internal.texturing,
                         {to_byte(vertex_color.x), to_byte(vertex_color.y), to_byte(vertex_color.z),
                          to_byte(vertex_color.w)},
                         {white, white, white, white});
}

/// @param texels Hash of what's drawn from the first texture, if it's known
std::shared_ptr<const ElementRecipe> ElementFinder::GetRecipe(
    const std::array<const Vertex*, 4>& corners, const Common::Rectangle<float>& box,
    std::optional<u64> texels, const Surface& target) {
    const auto& regs = pica.regs.internal;
    const float width = box.right - box.left;
    const float height = box.bottom - box.top;
    std::array<ElementRecipe::Corner, 4> own;
    for (std::size_t i = 0; i < own.size(); ++i) {
        const Vertex& vertex = *corners[i];
        const bool shared = regs.texturing.main_config.texture2_use_coord1 != 0;
        own[i] = {
            {(vertex.position.x - box.left) / width, (box.bottom - vertex.position.y) / height},
            {vertex.texcoord, vertex.other_texcoords[0],
             shared ? vertex.other_texcoords[0] : vertex.other_texcoords[1]},
            vertex.color};
    }
    auto recipe = StartRecipe(regs, own, width, height);
    if (!recipe) {
        return nullptr;
    }

    // What decides how it looks. Tiny differences between frames don't.
    std::vector<s32> key;
    const auto add = [&key](float value, float precision) {
        key.push_back(static_cast<s32>(std::lround(std::clamp(value, -1e4f, 1e4f) * precision)));
    };
    add(width, 16);
    add(height, 16);
    for (const ElementRecipe::Corner& corner : own) {
        add(corner.position.x, 256);
        add(corner.position.y, 256);
        for (const float part : {corner.color.x, corner.color.y, corner.color.z, corner.color.w}) {
            add(part, 255);
        }
    }
    u64 hash =
        Common::HashCombine(texels.value_or(0), Common::ComputeHash64(key.data(), key.size() * 4));
    const auto& merger = regs.framebuffer.output_merger;
    hash = Common::HashCombine(
        hash, Common::ComputeHash64(&merger.alpha_blending, sizeof(merger.alpha_blending)),
        u64{GetChannels(regs.framebuffer)});
    hash = Common::HashCombine(hash, static_cast<u64>(recipe->blending) << 32 |
                                         static_cast<u64>(recipe->alpha_test) << 8 |
                                         recipe->alpha_reference);
    for (const auto& stage : regs.texturing.GetTevStages()) {
        const std::array words{stage.sources_raw, stage.modifiers_raw, stage.ops_raw,
                               stage.const_color, stage.scales_raw};
        hash = Common::HashCombine(hash, Common::ComputeHash64(words.data(), sizeof(words)));
    }

    const auto& updates = regs.texturing.tev_combiner_buffer_input;
    hash = Common::HashCombine(hash, u64{updates.update_mask_rgb.Value()} << 36 |
                                         u64{updates.update_mask_a.Value()} << 32 |
                                         regs.texturing.tev_combiner_buffer_color.raw);

    const auto textures = regs.texturing.GetTextures();
    const auto used = GetUsedTextures(regs.texturing);
    const auto add_texture = [&](std::size_t i) {
        if (!used[i] || !textures[i].enabled) {
            return true;
        }
        const PAddr address = textures[i].config.GetPhysicalAddress();
        const u32 size = Texture::CalculateTileSize(textures[i].format) *
                         (textures[i].config.width / 8) * (textures[i].config.height / 8);
        Surface* const surface = Find(address);
        if (!surface) {
            // If the GPU has drawn it before anything was watched, it isn't in the memory yet.
            pica.FlushTexture(address, size);
            return AddTexture(*recipe, i, memory);
        }
        if (surface == &target || surface->address != address ||
            std::ranges::none_of(surface->known, [&](const KnownArea& area) {
                return Contains(area.box, GetUsedPart(*recipe, i)) &&
                       !NeedsChannels(*recipe, i, ~area.channels);
            })) {
            return false;
        }
        if (!surface->drawing) {
            surface->drawing = std::make_shared<const ElementDrawing>(
                ElementDrawing{surface->width, surface->height, surface->start, surface->layers});
        }
        return AddDrawing(*recipe, i, surface->drawing);
    };
    // The first one is usually known already.
    const Surface* const drawn =
        used[0] && textures[0].enabled ? Find(textures[0].config.GetPhysicalAddress()) : nullptr;
    const std::size_t first = texels && !drawn ? 1 : 0;
    for (std::size_t i = first; i < used.size(); ++i) {
        if (!add_texture(i)) {
            return nullptr;
        }
        if (const auto& texture = recipe->textures[i]) {
            const std::array places{own[0].texcoords[i], own[1].texcoords[i], own[2].texcoords[i]};
            if (texture->drawing) {
                const auto part = Common::Rectangle<s32>{texture->left, texture->top,
                                                         texture->left + texture->part_width,
                                                         texture->top + texture->part_height};
                for (const auto& [place, clip, layer] : texture->drawing->layers) {
                    if (place.left >= static_cast<float>(part.right) ||
                        place.right <= static_cast<float>(part.left) ||
                        place.top >= static_cast<float>(part.bottom) ||
                        place.bottom <= static_cast<float>(part.top)) {
                        continue;
                    }
                    const std::array sides{place.left, place.top, place.right, place.bottom,
                                           clip.left,  clip.top,  clip.right,  clip.bottom};
                    hash = Common::HashCombine(hash, layer->id,
                                               Common::ComputeHash64(sides.data(), sizeof(sides)));
                }
                hash = Common::HashCombine(
                    hash, Common::ComputeHash64(&texture->drawing->start, sizeof(u32)));
            } else {
                hash = Common::HashCombine(
                    hash, Common::ComputeHash64(texture->data.data(), texture->data.size()));
            }
            hash = Common::HashCombine(hash, Common::ComputeHash64(places.data(), sizeof(places)));
        }
    }
    if (const auto it = recipes.find(hash); it != recipes.end()) {
        it->second.last_use = vblanks;
        return it->second.recipe;
    }
    if (first == 1 && !add_texture(0)) {
        return nullptr;
    }
    recipe->id = hash;
    const auto result = std::make_shared<const ElementRecipe>(std::move(*recipe));
    recipes[hash] = {result, vblanks};
    return result;
}

Texture::TextureInfo ElementFinder::GetInfo(const Texels& texels) {
    Texture::TextureInfo info{};
    info.physical_address = texels.address;
    info.width = texels.texture_width;
    info.height = texels.texture_height;
    info.format = static_cast<TexturingRegs::TextureFormat>(texels.format);
    info.SetDefaultStride();
    return info;
}

std::optional<ElementFinder::OtherPiece> ElementFinder::LookAt(const TexturePiece& piece,
                                                               PAddr texture, s32 texture_x,
                                                               s32 texture_y) const {
    const s32 width = static_cast<s32>(piece.width);
    const s32 height = static_cast<s32>(piece.height);
    const Texels texels{texture,
                        piece.format,
                        piece.texture_width,
                        piece.texture_height,
                        {texture_x, texture_y, texture_x + width, texture_y + height}};
    const auto& place = texels.place;
    const u8* const data = memory.GetPhysicalPointer(texture);
    if (!data || place.left < 0 || place.top < 0 || width <= 0 || height <= 0 ||
        place.right > static_cast<s32>(piece.texture_width) ||
        place.bottom > static_cast<s32>(piece.texture_height)) {
        return std::nullopt;
    }
    const Texture::TextureInfo info = GetInfo(texels);
    const auto look = [&](s32 x, s32 y) {
        return Texture::LookupTexture(
            data, static_cast<u32>(place.left + x),
            static_cast<u32>(static_cast<s32>(piece.texture_height) - 1 - place.top - y), info);
    };
    // Dark outlines don't count, but some letters are only made of alpha.
    std::vector<u8> bright;
    std::vector<u8> alpha;
    for (s32 y = 0; y < height; ++y) {
        for (s32 x = 0; x < width; ++x) {
            const auto color = look(x, y);
            bright.push_back(
                static_cast<u8>(std::max({color.x, color.y, color.z}) * color.w / 255));
            alpha.push_back(color.w);
        }
    }
    const auto& ink = *std::ranges::max_element(bright) >= 64 ? bright : alpha;
    const auto [least, most] = std::ranges::minmax(ink);
    if (least == most) {
        return std::nullopt;
    }
    const auto count = [&](s32 x, s32 y) {
        return ink[static_cast<std::size_t>(y * width + x)] > 48 ? 1U : 0U;
    };
    OtherPiece result{HashTexels(texels), 0, 0, CountHoles(ink, width, height)};
    for (s32 y = 0; y < height; ++y) {
        result.across += count(0, y) + count(width - 1, y);
    }
    for (s32 x = 0; x < width; ++x) {
        result.down += count(x, 0) + count(x, height - 1);
    }
    return result;
}

/// Whether the game drew that texture itself
bool ElementFinder::IsDrawn(const Texels& texels) {
    if (const Surface* const surface = Find(texels.address)) {
        return surface->address == texels.address;
    }
    if (std::ranges::find(drawn_textures, texels.address) != drawn_textures.end()) {
        return true;
    }
    const u32 size =
        Texture::CalculateTileSize(static_cast<TexturingRegs::TextureFormat>(texels.format)) *
        (texels.texture_width / 8) * (texels.texture_height / 8);
    if (!pica.IsTextureDirty(texels.address, size)) {
        return false;
    }
    constexpr std::size_t most = 256;
    if (drawn_textures.size() == most) {
        drawn_textures.clear();
    }
    drawn_textures.push_back(texels.address); // It won't be dirty for ever.
    return true;
}

u64 ElementFinder::HashTexels(const Texels& texels) const {
    const u8* const data = memory.GetPhysicalPointer(texels.address);
    if (!data) {
        return 0;
    }
    const Texture::TextureInfo info = GetInfo(texels);
    const auto& place = texels.place;
    const s32 width = static_cast<s32>(texels.texture_width);
    const s32 height = static_cast<s32>(texels.texture_height);
    const auto wrap = [](s32 value, s32 size) { return ((value % size) + size) % size; };
    const s32 step_x = (place.right - place.left - 1) / MaxHashedTexels + 1;
    const s32 step_y = (place.bottom - place.top - 1) / MaxHashedTexels + 1;
    std::array<u32, MaxHashedTexels * MaxHashedTexels> colors;
    std::size_t count = 0;
    for (s32 y = place.top; y < place.bottom; y += step_y) {
        for (s32 x = place.left; x < place.right; x += step_x) {
            // Textures are stored from top to bottom.
            const auto color =
                Texture::LookupTexture(data, static_cast<u32>(wrap(x, width)),
                                       static_cast<u32>(height - 1 - wrap(y, height)), info);
            colors[count++] = color.w == 0 ? 0
                                           : color.x | color.y << 8 | color.z << 16 |
                                                 static_cast<u32>(color.w) << 24;
        }
    }
    return Common::ComputeHash64(colors.data(), count * sizeof(u32));
}

/// What a fill looks like on something the GPU draws on
Common::Vec4<u8> ElementFinder::GetFillColor(const MemoryFillConfig& config,
                                             const Surface& surface) {
    Texture::TextureInfo info{};
    info.width = 8;
    info.height = 8;
    const u32 pixel_size = surface.size / std::max(surface.width * surface.height, 1u);
    const u32 value = config.value_32bit;
    const u32 fill_size = config.fill_32bit ? 4 : config.fill_24bit ? 3 : 2;
    info.format = surface.format;
    info.SetDefaultStride();
    std::array<u8, 8 * 8 * 4> tile;
    for (u32 i = 0; i < pixel_size * 64; ++i) {
        tile[i] = static_cast<u8>(value >> i % fill_size * 8);
    }
    return Texture::LookupTexture(tile.data(), 0, 0, info);
}

void ElementFinder::OnFill(const MemoryFillConfig& config) {
    for (Surface& surface : surfaces) {
        if (surface.address >= config.GetStartAddress() &&
            surface.address < config.GetEndAddress()) {
            surface.elements.clear();
            surface.picture = picture;
            surface.whole = true;
            surface.version = ++version;
            surface.layers.clear();
            surface.drawing.reset();
            surface.known.clear();
            if (surface.address + surface.size <= config.GetEndAddress()) {
                surface.known.push_back(
                    {{0, 0, static_cast<float>(surface.width), static_cast<float>(surface.height)},
                     15});
            }
            surface.start = GetFillColor(config, surface);
        }
    }
}

void ElementFinder::OnTransfer(const DisplayTransferConfig& config) {
    const PAddr from = config.GetPhysicalInputAddress();
    const PAddr to = config.GetPhysicalOutputAddress();
    ++picture; // What's drawn from now on belongs to the next one.
    Surface* const source = Find(from);
    if (!source) {
        if (Surface* const target = Find(to)) {
            target->known.clear();
        }
        return;
    }
    // Adding the other one can move or remove it.
    const bool whole = source->whole;
    auto elements = source->elements;

    u32 width = source->width;
    u32 height = source->height;
    u32 size = source->size;
    if (!config.is_texture_copy) {
        const u32 pixel_size = source->size / std::max(source->width * source->height, 1u);
        const auto first_row = static_cast<float>((from - source->address) /
                                                  std::max(source->width * pixel_size, 1u));
        const u32 shift_x = config.scaling != DisplayTransferConfig::NoScale ? 1 : 0;
        const u32 shift_y = config.scaling == DisplayTransferConfig::ScaleXY ? 1 : 0;
        width = config.output_width >> shift_x;
        height = config.output_height >> shift_y;
        size = width * height * BytesPerPixel(config.output_format);
        for (Element& element : elements) {
            auto& box = element.box;
            box = {box.left / static_cast<float>(1 << shift_x),
                   (box.top - first_row) / static_cast<float>(1 << shift_y),
                   box.right / static_cast<float>(1 << shift_x),
                   (box.bottom - first_row) / static_cast<float>(1 << shift_y)};
            if (config.flip_vertically) {
                box = {box.left, static_cast<float>(height) - box.bottom, box.right,
                       static_cast<float>(height) - box.top};
                element.look.Turn(false, false, true);
            }
        }
    }
    if (width == 0 || height == 0) {
        return;
    }
    Surface& target = Use(to, width, height, size);
    target.elements = std::move(elements);
    target.whole = whole;
    target.version = version;
    target.known.clear();
    target.layers.clear();
    target.drawing.reset();
}

void ElementFinder::OnVBlank() {
    std::scoped_lock lock{mutex};
    hashes.clear();
    ++vblanks;
    constexpr u64 keep = 120;
    std::erase_if(recipes,
                  [this](const auto& one) { return one.second.last_use + keep < vblanks; });
    if (std::exchange(changed, false)) {
        all = next_all;
        useless_draws.clear();
        wanted = next_wanted;
    }
    if (std::exchange(restart, false)) {
        surfaces.clear();
        shown_versions = {};
        picture = 0;
        return;
    }
    for (std::size_t i = 0; i < screens.size(); ++i) {
        const auto& config = pica.regs.framebuffer_config[i];
        const Surface* const surface =
            Find(config.second_fb_active ? config.address_left2 : config.address_left1);
        if (!surface || !surface->whole || surface->version == shown_versions[i]) {
            continue;
        }
        shown_versions[i] = surface->version;
        Screen& screen = screens[i];
        ++screen.pictures;
        screen.elements.clear();
        // The screens are on their side, and start at the bottom left.
        const auto screen_width = static_cast<float>(config.height);
        const auto screen_height = static_cast<float>(config.width);
        for (const Element& element : surface->elements) {
            const auto& box = element.box;
            const Common::Rectangle<float> place{box.top, screen_height - box.right, box.bottom,
                                                 screen_height - box.left};
            const float visible_width =
                std::min(place.right, screen_width) - std::max(place.left, 0.0f);
            const float visible_height =
                std::min(place.bottom, screen_height) - std::max(place.top, 0.0f);
            if (visible_width > 0 && visible_height > 0 &&
                visible_width * visible_height >=
                    LeastVisible * (place.right - place.left) * (place.bottom - place.top)) {
                screen.elements.push_back(element);
                screen.elements.back().box = place;
                screen.elements.back().look.Turn(true, true, false);
            }
        }
    }
}

} // namespace Pica
