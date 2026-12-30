// Copyright 2023-2026 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#include "video_core/shader/generator/pica_fs_config.h"

namespace Pica::Shader {

FramebufferConfig::FramebufferConfig(const Pica::RegsInternal& regs) {
    const auto& output_merger = regs.framebuffer.output_merger;
    scissor_test_mode.Assign(regs.rasterizer.scissor_test.mode);
    depthmap_enable.Assign(regs.rasterizer.depthmap_enable);
    if (regs.rasterizer.pixel_mask != Pica::RasterizerRegs::PixelMask::AllToo) {
        pixel_mask.Assign(regs.rasterizer.pixel_mask);
    }
    shadow_rendering.Assign(regs.framebuffer.IsShadowRendering());
    alpha_test_func.Assign(output_merger.alpha_test.enable
                               ? output_merger.alpha_test.func.Value()
                               : Pica::FramebufferRegs::CompareFunc::Always);

    alphablend_enable.Assign(output_merger.alphablend_enable);
    requested_logic_op = output_merger.logic_op;

    logic_op.Assign(Pica::FramebufferRegs::LogicOp::Copy);

    if (alphablend_enable) {
        requested_rgb_blend.eq = output_merger.alpha_blending.blend_equation_rgb.Value();
        requested_rgb_blend.src_factor = output_merger.alpha_blending.factor_source_rgb;
        requested_rgb_blend.dst_factor = output_merger.alpha_blending.factor_dest_rgb;

        requested_alpha_blend.eq = output_merger.alpha_blending.blend_equation_a.Value();
        requested_alpha_blend.src_factor = output_merger.alpha_blending.factor_source_a;
        requested_alpha_blend.dst_factor = output_merger.alpha_blending.factor_dest_a;
    }
}

void FramebufferConfig::ApplyProfile(const Profile& profile) {
    // Emulate logic op in the shader if needed and not supported.
    if (!profile.has_logic_op && !alphablend_enable) {
        logic_op.Assign(requested_logic_op);
    }

    if (profile.has_hardware_scissor &&
        scissor_test_mode == Pica::RasterizerRegs::ScissorMode::Include) {
        scissor_test_mode.Assign(Pica::RasterizerRegs::ScissorMode::Disabled);
    }

    // Check if we don't need blend min/max emulation.
    if ((profile.has_blend_minmax_factor || profile.is_vulkan) && alphablend_enable) {
        requested_rgb_blend.SetMinMaxEmulationDisabled();
        requested_alpha_blend.SetMinMaxEmulationDisabled();
    }
}

void TextureConfig::FindOneSizeUnits(const Pica::RegsInternal& regs) {
    const auto units = regs.texturing.GetTextures();
    const bool levels = regs.rasterizer.texture_levels_enable != 0;
    u32 found = 0;
    for (u32 unit = 0; unit < units.size(); unit++) {
        const auto& config = units[unit].config;
        if (units[unit].enabled && config.lod.min_level == 0 &&
            (!levels ||
             (config.lod.max_level == 0 && config.min_filter == config.mag_filter))) {
            found |= 1 << unit;
        }
    }
    one_size_units.Assign(found);
}

TextureConfig::TextureConfig(const Pica::TexturingRegs& regs) {
    texture0_type.Assign(regs.texture0.type);
    texture2_use_coord1.Assign(regs.main_config.texture2_use_coord1 != 0);
    combiner_buffer_input.Assign(regs.tev_combiner_buffer_input.update_mask_rgb.Value() |
                                 regs.tev_combiner_buffer_input.update_mask_a.Value() << 4);
    // Linear fog has a table too, see RasterizerAccelerated::FillFogTable.
    using FogMode = Pica::TexturingRegs::FogMode;
    fog_mode.Assign(regs.fog_mode == FogMode::Linear ? FogMode::Fog : regs.fog_mode.Value());
    fog_flip.Assign(regs.fog_flip != 0);
    shadow_texture_orthographic.Assign(regs.shadow.orthographic != 0);

    const auto pica_textures = regs.GetTextures();
    for (u32 tex_index = 0; tex_index < 3; tex_index++) {
        requested_wrap[tex_index].s = pica_textures[tex_index].config.wrap_s;
        requested_wrap[tex_index].t = pica_textures[tex_index].config.wrap_t;

        texture_border_color[tex_index].enable_s.Assign(false);
        texture_border_color[tex_index].enable_t.Assign(false);
    }

    const auto& stages = regs.GetTevStages();
    for (std::size_t i = 0; i < tev_stages.size(); i++) {
        const auto& tev_stage = stages[i];
        tev_stages[i].sources_raw = tev_stage.sources_raw;
        tev_stages[i].modifiers_raw = tev_stage.modifiers_raw;
        tev_stages[i].ops_raw = tev_stage.ops_raw;
        tev_stages[i].scales_raw = tev_stage.scales_raw;
        if (tev_stage.color_op == Pica::TexturingRegs::TevStageConfig::Operation::Dot3_RGBA) {
            tev_stages[i].sources_raw &= 0xFFF;
            tev_stages[i].modifiers_raw &= 0xFFF;
            tev_stages[i].ops_raw &= 0xF;
        }
    }
}

void TextureConfig::ApplyProfile(const Profile& profile) {
    // Emulate custom border color if needed and not supported.
    if (profile.has_custom_border_color) {
        return;
    }

    for (u32 i = 0; i < 3; i++) {
        texture_border_color[i].enable_s.Assign(
            requested_wrap[i].s == Pica::TexturingRegs::TextureConfig::WrapMode::ClampToBorder);

        texture_border_color[i].enable_t.Assign(
            requested_wrap[i].t == Pica::TexturingRegs::TextureConfig::WrapMode::ClampToBorder);
    }
}

void LightConfig::LeaveOutUnused(const Pica::LightingRegs& regs) {
    if (!enable) {
        return;
    }
    bool uses_specular_0 = false;
    bool uses_specular_1 = false;
    for (u32 i = 0; i < src_num; ++i) {
        const auto& light = regs.light[lights[i].num];
        const auto has_color = [](const auto& color) {
            return color.r != 0 || color.g != 0 || color.b != 0;
        };
        uses_specular_0 |= has_color(light.specular_0);
        uses_specular_1 |= has_color(light.specular_1);
    }
    for (u32 i = 0; i < src_num; ++i) {
        if (!uses_specular_0) {
            lights[i].geometric_factor_0.Assign(0);
        }
        if (!uses_specular_1) {
            lights[i].geometric_factor_1.Assign(0);
        }
    }
    if (!uses_specular_0) {
        lut_d0 = {};
    }
    if (!uses_specular_1) {
        lut_d1 = lut_rr = lut_rg = lut_rb = {};
    }
    if (!uses_specular_0 && !uses_specular_1) {
        clamp_highlights.Assign(0);
    }
}

void LightConfig::LeaveOutUnread(bool reads_diffuse, bool reads_specular) {
    if (!reads_diffuse) {
        enable_primary_alpha.Assign(0);
        shadow_primary.Assign(0);
    }
    if (!reads_specular) {
        enable_secondary_alpha.Assign(0);
        shadow_secondary.Assign(0);
        clamp_highlights.Assign(0);
        lut_d0 = lut_d1 = lut_rr = lut_rg = lut_rb = {};
        for (auto& light : lights) {
            light.geometric_factor_0.Assign(0);
            light.geometric_factor_1.Assign(0);
        }
    }
    if (!enable_primary_alpha && !enable_secondary_alpha) {
        lut_fr = {};
        shadow_alpha.Assign(0);
    }
    if (!shadow_primary && !shadow_secondary && !shadow_alpha) {
        enable_shadow.Assign(0);
        shadow_invert.Assign(0);
        shadow_selector.Assign(0);
        for (auto& light : lights) {
            light.shadow_enable.Assign(0);
        }
    }
}

LightConfig::LightConfig(const Pica::LightingRegs& regs) {
    if (regs.disable) {
        return;
    }

    enable.Assign(1);
    src_num.Assign(regs.max_light_index + 1);
    config.Assign(regs.config0.config);
    enable_primary_alpha.Assign(regs.config0.enable_primary_alpha);
    enable_secondary_alpha.Assign(regs.config0.enable_secondary_alpha);
    bump_mode.Assign(regs.config0.bump_mode);
    bump_selector.Assign(regs.config0.bump_selector);
    bump_renorm.Assign(regs.config0.disable_bump_renorm == 0);
    clamp_highlights.Assign(regs.config0.clamp_highlights != 0);

    enable_shadow.Assign(regs.config0.enable_shadow != 0);
    if (enable_shadow) {
        shadow_primary.Assign(regs.config0.shadow_primary != 0);
        shadow_secondary.Assign(regs.config0.shadow_secondary != 0);
        shadow_invert.Assign(regs.config0.shadow_invert != 0);
        shadow_alpha.Assign(regs.config0.shadow_alpha != 0);
        shadow_selector.Assign(regs.config0.shadow_selector);
    }

    for (u32 light_index = 0; light_index <= regs.max_light_index; ++light_index) {
        const u32 num = regs.light_enable.GetNum(light_index);
        const auto& light = regs.light[num];
        lights[light_index].num.Assign(num);
        lights[light_index].directional.Assign(light.config.directional != 0);
        lights[light_index].two_sided_diffuse.Assign(light.config.two_sided_diffuse != 0);
        lights[light_index].geometric_factor_0.Assign(light.config.geometric_factor_0 != 0);
        lights[light_index].geometric_factor_1.Assign(light.config.geometric_factor_1 != 0);
        lights[light_index].dist_atten_enable.Assign(!regs.IsDistAttenDisabled(num));
        lights[light_index].spot_atten_enable.Assign(!regs.IsSpotAttenDisabled(num));
        lights[light_index].shadow_enable.Assign(!regs.IsShadowDisabled(num));
    }

    lut_d0.enable.Assign(regs.config1.disable_lut_d0 == 0);
    if (lut_d0.enable) {
        lut_d0.abs_input.Assign(regs.abs_lut_input.disable_d0 == 0);
        lut_d0.type.Assign(regs.lut_input.d0.Value());
        lut_d0.SetScale(regs.lut_scale.GetScale(regs.lut_scale.d0));
    }

    lut_d1.enable.Assign(regs.config1.disable_lut_d1 == 0);
    if (lut_d1.enable) {
        lut_d1.abs_input.Assign(regs.abs_lut_input.disable_d1 == 0);
        lut_d1.type.Assign(regs.lut_input.d1.Value());
        lut_d1.SetScale(regs.lut_scale.GetScale(regs.lut_scale.d1));
    }

    // This is a dummy field due to lack of the corresponding register
    lut_sp.enable.Assign(1);
    lut_sp.abs_input.Assign(regs.abs_lut_input.disable_sp == 0);
    lut_sp.type.Assign(regs.lut_input.sp.Value());
    lut_sp.SetScale(regs.lut_scale.GetScale(regs.lut_scale.sp));

    lut_fr.enable.Assign(regs.config1.disable_lut_fr == 0);
    if (lut_fr.enable) {
        lut_fr.abs_input.Assign(regs.abs_lut_input.disable_fr == 0);
        lut_fr.type.Assign(regs.lut_input.fr.Value());
        lut_fr.SetScale(regs.lut_scale.GetScale(regs.lut_scale.fr));
    }

    lut_rr.enable.Assign(regs.config1.disable_lut_rr == 0);
    if (lut_rr.enable) {
        lut_rr.abs_input.Assign(regs.abs_lut_input.disable_rr == 0);
        lut_rr.type.Assign(regs.lut_input.rr.Value());
        lut_rr.SetScale(regs.lut_scale.GetScale(regs.lut_scale.rr));
    }

    lut_rg.enable.Assign(regs.config1.disable_lut_rg == 0);
    if (lut_rg.enable) {
        lut_rg.abs_input.Assign(regs.abs_lut_input.disable_rg == 0);
        lut_rg.type.Assign(regs.lut_input.rg.Value());
        lut_rg.SetScale(regs.lut_scale.GetScale(regs.lut_scale.rg));
    }

    lut_rb.enable.Assign(regs.config1.disable_lut_rb == 0);
    if (lut_rb.enable) {
        lut_rb.abs_input.Assign(regs.abs_lut_input.disable_rb == 0);
        lut_rb.type.Assign(regs.lut_input.rb.Value());
        lut_rb.SetScale(regs.lut_scale.GetScale(regs.lut_scale.rb));
    }
}

ProcTexConfig::ProcTexConfig(const Pica::TexturingRegs& regs) {
    if (!regs.main_config.texture3_enable) {
        return;
    }

    enable.Assign(1);
    coord.Assign(regs.main_config.texture3_coordinates);
    u_clamp.Assign(regs.proctex.u_clamp);
    v_clamp.Assign(regs.proctex.v_clamp);
    color_combiner.Assign(regs.proctex.color_combiner);
    alpha_combiner.Assign(regs.proctex.alpha_combiner);
    separate_alpha.Assign(regs.proctex.separate_alpha);
    noise_enable.Assign(regs.proctex.noise_enable);
    u_shift.Assign(regs.proctex.u_shift);
    v_shift.Assign(regs.proctex.v_shift);
    lut_width = regs.proctex_lut.width;
    lut_offset0 = regs.proctex_lut_offset.level0;
    lut_offset1 = regs.proctex_lut_offset.level1;
    lut_offset2 = regs.proctex_lut_offset.level2;
    lut_offset3 = regs.proctex_lut_offset.level3;
    lod_min = regs.proctex_lut.lod_min;
    lod_max = regs.proctex_lut.lod_max;
    lut_filter.Assign(regs.proctex_lut.filter);
}

FSConfig::FSConfig(const Pica::RegsInternal& regs)
    : framebuffer{regs}, texture{regs.texturing}, lighting{regs.lighting}, proctex{regs.texturing} {
}

namespace {
using TevStageConfig = Pica::TexturingRegs::TevStageConfig;

/// Which of its three sources an operation uses, a bit each.
u32 UsedSources(TevStageConfig::Operation operation) {
    using Operation = TevStageConfig::Operation;
    switch (operation) {
    case Operation::Replace:
        return 0b001;
    case Operation::Modulate:
    case Operation::Add:
    case Operation::AddSigned:
    case Operation::Subtract:
    case Operation::Dot3_RGB:
    case Operation::Dot3_RGBA:
        return 0b011;
    default:
        return 0b111;
    }
}

/// Clears what a stage doesn't use.
/// @return The sources it reads, a bit each.
u32 LeaveOutUnused(TevStageConfigRaw& raw, bool first) {
    constexpr u32 Previous = static_cast<u32>(TevStageConfig::Source::Previous);
    raw.sources_raw &= 0x0FFF0FFF;
    raw.modifiers_raw &= 0x00777FFF;
    raw.ops_raw &= 0x000F000F;
    raw.scales_raw &= 0x00030003;
    for (const u32 offset : {0u, 16u}) {
        if (((raw.scales_raw >> offset) & 3) == 3) {
            raw.scales_raw &= ~(3u << offset); // Both mean 1.
        }
    }
    const TevStageConfig stage = raw;
    if (stage.color_op == TevStageConfig::Operation::Replace &&
        stage.alpha_op == TevStageConfig::Operation::Replace &&
        stage.color_source1 == TevStageConfig::Source::Previous &&
        stage.alpha_source1 == TevStageConfig::Source::Previous &&
        stage.color_modifier1 == TevStageConfig::ColorModifier::SourceColor &&
        stage.alpha_modifier1 == TevStageConfig::AlphaModifier::SourceAlpha &&
        raw.scales_raw == 0) {
        raw = {.sources_raw = Previous | Previous << 16};
        return 0; // It passes on what it gets.
    }
    u32 read = 0;
    const auto leave_out = [&](u32 used, u32 first_source, u32 first_modifier, u32 modifier) {
        const auto source = [&](u32 index) {
            return (raw.sources_raw >> (first_source + index * 4)) & 0xF;
        };
        // The first stage takes its third source for the previous one.
        const bool stands_in = first && (((used & 1) != 0 && source(0) == Previous) ||
                                         ((used & 2) != 0 && source(1) == Previous));
        for (u32 index = 0; index < 3; ++index) {
            const bool is_used = (used & (1 << index)) != 0;
            if (!is_used) {
                raw.modifiers_raw &= ~(modifier << (first_modifier + index * 4));
            }
            if (is_used || (index == 2 && stands_in)) {
                read |= 1 << source(index);
            } else {
                raw.sources_raw &= ~(0xFu << (first_source + index * 4));
            }
        }
    };
    leave_out(UsedSources(stage.color_op), 0, 0, 0xF);
    // The dot product gives the alpha too.
    const bool has_alpha = stage.color_op != TevStageConfig::Operation::Dot3_RGBA;
    leave_out(has_alpha ? UsedSources(stage.alpha_op) : 0, 16, 12, 0x7);
    return read;
}
} // Anonymous namespace

void FSConfig::LeaveOutUnused(const Profile& profile) {
    using DepthBuffering = Pica::RasterizerRegs::DepthBuffering;
    using FogMode = Pica::TexturingRegs::FogMode;
    using Source = TevStageConfig::Source;
    using TextureType = Pica::TexturingRegs::TextureConfig::TextureType;
    using WrapMode = Pica::TexturingRegs::TextureConfig::WrapMode;

    ApplyProfile(profile);

    // The pipeline does everything else about blending.
    if (!framebuffer.requested_rgb_blend.RequiresMinMaxEmulation() &&
        !framebuffer.requested_alpha_blend.RequiresMinMaxEmulation()) {
        framebuffer.alphablend_enable.Assign(0);
        framebuffer.requested_rgb_blend = {};
        framebuffer.requested_alpha_blend = {};
        framebuffer.requested_logic_op = framebuffer.logic_op;
    }

    u32 read = 0;
    for (u32 index = 0; index < texture.tev_stages.size(); ++index) {
        read |= Shader::LeaveOutUnused(texture.tev_stages[index], index == 0);
    }
    const auto reads = [&read](Source source) {
        return (read & (1 << static_cast<u32>(source))) != 0;
    };
    if (!reads(Source::PreviousBuffer)) {
        texture.combiner_buffer_input.Assign(0);
    }
    if (!reads(Source::PrimaryFragmentColor) && !reads(Source::SecondaryFragmentColor)) {
        static const LightConfig unlit = [] {
            Pica::LightingRegs regs{};
            regs.disable.Assign(1);
            return LightConfig{regs};
        }();
        lighting = unlit;
        texture.always_corrects_corners.Assign(0);
    }
    if (lighting.enable) {
        lighting.LeaveOutUnread(reads(Source::PrimaryFragmentColor),
                                reads(Source::SecondaryFragmentColor));
    }
    if (!reads(Source::Texture3)) {
        static const ProcTexConfig unused{Pica::TexturingRegs{}};
        proctex = unused;
    }

    u32 units = (read >> static_cast<u32>(Source::Texture0)) & 7;
    if (lighting.enable && lighting.bump_mode != Pica::LightingRegs::LightingBumpMode::None) {
        units |= 1 << lighting.bump_selector;
    }
    if (lighting.enable && lighting.enable_shadow) {
        units |= 1 << lighting.shadow_selector;
    }
    for (u32 unit = 0; unit < 3; ++unit) {
        const bool is_used = (units & (1 << unit)) != 0;
        auto& wrap = texture.requested_wrap[unit];
        // The sampler does the other modes.
        if (!is_used || wrap.s != WrapMode::ClampToBorder) {
            wrap.s = {};
        }
        if (!is_used || wrap.t != WrapMode::ClampToBorder) {
            wrap.t = {};
        }
        if (!is_used) {
            texture.texture_border_color[unit].enable_s.Assign(false);
            texture.texture_border_color[unit].enable_t.Assign(false);
            texture.one_size_units.Assign(texture.one_size_units & ~(1 << unit));
        }
    }
    if ((units & 1) == 0) {
        texture.texture0_type.Assign(TextureType::Texture2D);
    }
    if ((units & 4) == 0) {
        texture.texture2_use_coord1.Assign(0);
    }
    if (texture.texture0_type != TextureType::Shadow2D &&
        texture.texture0_type != TextureType::ShadowCube) {
        texture.shadow_texture_orthographic.Assign(0);
    }

    const bool fog = texture.fog_mode != FogMode::None;
    if (!fog) {
        texture.fog_flip.Assign(0);
    }
    if (framebuffer.no_depth_output && !fog && !framebuffer.shadow_rendering &&
        profile.has_vertex_depth_range) {
        // Nothing needs the depth, which is the case with a Z-buffer and no fog anyway.
        framebuffer.depthmap_enable.Assign(DepthBuffering::ZBuffering);
    }
    if (framebuffer.depthmap_enable == DepthBuffering::ZBuffering &&
        texture.fog_mode != FogMode::Gas && !framebuffer.shadow_rendering &&
        profile.has_vertex_depth_range) {
        framebuffer.no_depth_output.Assign(0); // The depth is the triangle's own.
    }
}

} // namespace Pica::Shader
