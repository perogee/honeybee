// start: start0
#undef LAYER_SHAPE
#undef SHAPE_TEXTURE1
#undef SHAPE_TEXTURE2
#undef SHAPE_TEXTURE3
#undef SHAPE_LIGHT
#undef SHAPE_FIRST_BUFFER
#define SHAPE_TEXTURE1
#define SHAPE_LIGHT
#define LAYER_SHAPE { const vec4 s0 = texel1; vec4 color = WithX(s0, uber_draw.stages[0]); previous = Finished(color, uber_draw.stages[0]); if ((uber_draw.stages[0].how.x & 16384u) != 0u) { buffer_color.rgb = previous.rgb; } if ((uber_draw.stages[0].how.x & 32768u) != 0u) { buffer_color.a = previous.a; } } { const vec4 s0 = vertex_color; const vec4 s1 = diffuse_light; const vec4 s2 = specular_light; const vec4 s3 = previous; const vec4 a = AnyInput(extract_bits(uber_draw.stages[1].how.y, 0, 4) == 3u ? s3 : (extract_bits(uber_draw.stages[1].how.y, 0, 4) == 2u ? s2 : (extract_bits(uber_draw.stages[1].how.y, 0, 4) == 1u ? s1 : (s0))), extract_bits(uber_draw.stages[1].how.y, 10, 4) == 3u ? s3 : (extract_bits(uber_draw.stages[1].how.y, 10, 4) == 2u ? s2 : (extract_bits(uber_draw.stages[1].how.y, 10, 4) == 1u ? s1 : (s0))), uber_draw.stages[1].how.y, uber_draw.stages[1].x, uber_draw.stages[1].start); const vec4 b = AnyInput(extract_bits(uber_draw.stages[1].how.z, 0, 4) == 3u ? s3 : (extract_bits(uber_draw.stages[1].how.z, 0, 4) == 2u ? s2 : (extract_bits(uber_draw.stages[1].how.z, 0, 4) == 1u ? s1 : (s0))), extract_bits(uber_draw.stages[1].how.z, 10, 4) == 3u ? s3 : (extract_bits(uber_draw.stages[1].how.z, 10, 4) == 2u ? s2 : (extract_bits(uber_draw.stages[1].how.z, 10, 4) == 1u ? s1 : (s0))), uber_draw.stages[1].how.z, uber_draw.stages[1].z, uber_draw.stages[1].y); const vec4 c = AnyInput(extract_bits(uber_draw.stages[1].how.w, 0, 4) == 3u ? s3 : (extract_bits(uber_draw.stages[1].how.w, 0, 4) == 2u ? s2 : (extract_bits(uber_draw.stages[1].how.w, 0, 4) == 1u ? s1 : (s0))), extract_bits(uber_draw.stages[1].how.w, 10, 4) == 3u ? s3 : (extract_bits(uber_draw.stages[1].how.w, 10, 4) == 2u ? s2 : (extract_bits(uber_draw.stages[1].how.w, 10, 4) == 1u ? s1 : (s0))), uber_draw.stages[1].how.w, uber_draw.stages[1].xy, uber_draw.stages[1].w); const vec4 color = AnyCombine(a, b, c, uber_draw.stages[1]); previous = Finished(color, uber_draw.stages[1]); if ((uber_draw.stages[1].how.x & 16384u) != 0u) { buffer_color.rgb = previous.rgb; } if ((uber_draw.stages[1].how.x & 32768u) != 0u) { buffer_color.a = previous.a; } } { const vec4 s0 = diffuse_light; const vec4 s1 = buffer_color; const vec4 s2 = previous; const vec4 a = AnyInput(extract_bits(uber_draw.stages[2].how.y, 0, 4) == 2u ? s2 : (extract_bits(uber_draw.stages[2].how.y, 0, 4) == 1u ? s1 : (s0)), extract_bits(uber_draw.stages[2].how.y, 10, 4) == 2u ? s2 : (extract_bits(uber_draw.stages[2].how.y, 10, 4) == 1u ? s1 : (s0)), uber_draw.stages[2].how.y, uber_draw.stages[2].x, uber_draw.stages[2].start); const vec4 b = AnyInput(extract_bits(uber_draw.stages[2].how.z, 0, 4) == 2u ? s2 : (extract_bits(uber_draw.stages[2].how.z, 0, 4) == 1u ? s1 : (s0)), extract_bits(uber_draw.stages[2].how.z, 10, 4) == 2u ? s2 : (extract_bits(uber_draw.stages[2].how.z, 10, 4) == 1u ? s1 : (s0)), uber_draw.stages[2].how.z, uber_draw.stages[2].z, uber_draw.stages[2].y); const vec4 c = AnyInput(extract_bits(uber_draw.stages[2].how.w, 0, 4) == 2u ? s2 : (extract_bits(uber_draw.stages[2].how.w, 0, 4) == 1u ? s1 : (s0)), extract_bits(uber_draw.stages[2].how.w, 10, 4) == 2u ? s2 : (extract_bits(uber_draw.stages[2].how.w, 10, 4) == 1u ? s1 : (s0)), uber_draw.stages[2].how.w, uber_draw.stages[2].xy, uber_draw.stages[2].w); const vec4 color = AnyCombine(a, b, c, uber_draw.stages[2]); previous = Finished(color, uber_draw.stages[2]); } { const vec4 s0 = previous; vec4 color = WithX(s0, uber_draw.stages[3]); previous = Finished(color, uber_draw.stages[3]); } { const vec4 s0 = specular_light; const vec4 s1 = previous; vec4 color = WithX(s0, uber_draw.stages[4]); color = WithY(color, s0, s1, uber_draw.stages[4]); previous = Finished(color, uber_draw.stages[4]); }
// Shadow rendering writes the shadow map in raster order instead of a color.
#ifdef SHADOW_RENDERING
#define RETURN_OUT return
fragment void pollen_1_VDSPx_DBPx_P_SP(FragIn in [[stage_in]]
#else
#define RETURN_OUT return frag_out
fragment FragOut pollen_1_VDSPx_DBPx_P_SP(FragIn in [[stage_in]]
#endif
#ifndef UNLIT
    , float3 bary [[barycentric_coord]]
#endif
    , constant FSData& fs_data [[buffer(BINDING_FS_UNIFORMS)]]
    , const device float2* lut_lf [[buffer(BINDING_LUT_LF)]]
    , const device float2* lut_rg [[buffer(BINDING_LUT_RG)]]
    , const device float4* lut_rgba [[buffer(BINDING_LUT_RGBA)]]
#if !defined(USE_CONSTANTS) || defined(MATERIAL_ONLY)
    , constant UberCfg& uber_cfg [[buffer(BINDING_UBER_CONFIG)]]
    , constant UberDraw& uber_draw [[buffer(BINDING_UBER_DRAW)]]
#endif
#if defined(LIGHT_BLOCKS) && !defined(LIGHT_ONLY)
    , visible_function_table<LightBlock> light_blocks [[buffer(BINDING_LIGHT_BLOCKS)]]
#endif
    , texture2d<float> tex0 [[texture(0)]], sampler tex0_s [[sampler(0)]]
    , texture2d<float> tex1 [[texture(1)]], sampler tex1_s [[sampler(1)]]
    , texture2d<float> tex2 [[texture(2)]], sampler tex2_s [[sampler(2)]]
    , texturecube<float> tex0_cube [[texture(BINDING_TEXTURE_CUBE)]]
    , texture2d<uint> shadow_texture_px [[texture(BINDING_SHADOW_TEXTURE)]]
#ifndef LEAN
    , texture2d<uint> face0 [[texture(BINDING_SHADOW_CUBE_FACES + 0)]]
    , texture2d<uint> face1 [[texture(BINDING_SHADOW_CUBE_FACES + 1)]]
    , texture2d<uint> face2 [[texture(BINDING_SHADOW_CUBE_FACES + 2)]]
    , texture2d<uint> face3 [[texture(BINDING_SHADOW_CUBE_FACES + 3)]]
    , texture2d<uint> face4 [[texture(BINDING_SHADOW_CUBE_FACES + 4)]]
    , texture2d<uint> face5 [[texture(BINDING_SHADOW_CUBE_FACES + 5)]]
#endif
#ifdef SELF_BLEND
    , float4 dest_color_in [[color(0)]]
#endif
#ifdef SHADOW_RENDERING
    , texture2d<uint, access::read_write> shadow_buffer
          [[texture(BINDING_SHADOW_BUFFER), raster_order_group(0)]]
#endif
    ) {
    Ctx c;
    c.fs = &fs_data;
#if !defined(USE_CONSTANTS) || defined(MATERIAL_ONLY)
    c.u = &uber_cfg;
    c.lights = uber_draw.lights;
    c.stages = uber_draw.stages;
    c.tables = uber_draw.tables;
#endif
    c.lut_lf = lut_lf;
    c.lut_rg = lut_rg;
    c.lut_rgba = lut_rgba;
    c.m_frag_coord = in.i_position;
    c.m_primary_color = in.i_primary_color;
    c.m_texcoord0 = in.i_texcoord0;
    c.m_texcoord1 = in.i_texcoord1;
    c.m_texcoord2 = in.i_texcoord2;
    c.m_texcoord0_w = in.i_texcoord0_w;
    c.m_normquat = in.i_normquat;
    c.m_first_quat = float4(in.i_first_quat);
    c.m_view = in.i_view;
#ifndef UNLIT
    c.m_bary = bary;
#else
    c.m_bary = float3(0.0);
#endif
    FragOut frag_out;

    St s;
    s.primary = byteround(primary_color);
    s.primary_fragment_color = vec4(0.0);
    s.secondary_fragment_color = vec4(0.0);
    s.combiner_buffer = vec4(0.0);
    s.combiner_output = vec4(0.0);

#ifndef OPAQUE
    int alpha_test_func = u_fb.x;
    if (alpha_test_func == 0) {
        discard_fragment();
    }

    int scissor_mode = u_fb.y & 3;
    if (scissor_mode != 0) {
        bool inside = gl_FragCoord.x >= float(scissor_x1) && gl_FragCoord.y >= float(scissor_y1) &&
                      gl_FragCoord.x < float(scissor_x2) && gl_FragCoord.y < float(scissor_y2);
        if (scissor_mode == 3 ? !inside : inside) {
            discard_fragment();
        }
    }
    int pixel_mask = u_fb.y >> 2;
    if (pixel_mask != 0) {
        ivec2 pixel = ivec2(gl_FragCoord.xy) / framebuffer_scale;
        if ((pixel.x & 1) != 0 || (pixel_mask == 2 && (pixel.y & 1) == 0)) {
            discard_fragment();
        }
    }
#endif

#ifdef VERTEX_DEPTH_RANGE
    float depth = gl_FragCoord.z;
#else
    float depth = -gl_FragCoord.z * depth_scale + depth_offset;
#endif
#ifndef PLAIN_LAYER
    if (u_fb.z != 0) { // W-buffer (fog reads the depth too)
        depth = (-gl_FragCoord.z * depth_scale + depth_offset) / gl_FragCoord.w;
    }
#endif

    // Every texture unit the configuration uses, in uniform control flow.
    int texel_mask = u_tex2.w;
#ifdef LEAN
#define SAMPLE_UNIT0 SampleTexUnit0(c, tex0, tex0_s, tex0_cube, shadow_texture_px)
#define SAMPLE_UNIT3 vec4(0.0)
#else
#define SAMPLE_UNIT0 SampleTexUnit0(c, tex0, tex0_s, tex0_cube, shadow_texture_px, \
                                    face0, face1, face2, face3, face4, face5)
#define SAMPLE_UNIT3 (u_tex2.z != 0 ? ProcTex(c) : vec4(0.0))
#endif
#define SAMPLE_UNIT(unit) \
    ((unit) == 0 ? ((texel_mask & 1) != 0 ? SAMPLE_UNIT0 : vec4(0.0)) : \
     (unit) == 1 ? ((texel_mask & 2) != 0 ? SampleTexUnit1(c, tex1, tex1_s) : vec4(0.0)) : \
     (unit) == 2 ? ((texel_mask & 4) != 0 ? SampleTexUnit2(c, tex2, tex2_s) : vec4(0.0)) : \
                   ((texel_mask & 8) != 0 ? SAMPLE_UNIT3 : vec4(0.0)))

    // Lighting first, with only the bump map's and shadow's texels: texture colors held through
    // the light loop left the GPU fewer pixels in flight (a fifth of a lit draw's time).
#ifndef UNLIT
    if (u_light[0].x != 0) {
        vec4 bump_texel = vec4(0.0);
        vec4 shadow_texel = vec4(0.0);
#ifndef LIGHT_NO_BUMP
        if (u_light[0].z != 0) {
            const int unit = u_light[0].w & 3;
            bump_texel = SAMPLE_UNIT(unit);
        }
#endif
#ifndef LIGHT_NO_SHADOW
        if (u_light[2].y != 0) {
            const int unit = u_light[3].z & 3;
            shadow_texel = SAMPLE_UNIT(unit);
        }
#endif
        ComputeLighting(c, s, bump_texel, shadow_texel PASS_LIGHT_TABLE);
    }
#endif

#ifdef SIMPLE_LAYER
    s.texel0 = vec4(0.0);
    if ((texel_mask & 1) != 0) {
        const ivec2 size = ivec2(tex0.get_width(), tex0.get_height());
        s.texel0 = tex0.sample(tex0_s, texcoord0, level(SizeStep(c, 0, texcoord0, size)));
    }
#else
    s.texel0 = SAMPLE_UNIT(0);
#endif
#ifdef LAYER_SHAPE
#ifdef SHAPE_TEXTURE1
    const vec4 texel1 = SAMPLE_UNIT(1);
#endif
#ifdef SHAPE_TEXTURE2
    const vec4 texel2 = SAMPLE_UNIT(2);
#endif
#ifdef SHAPE_TEXTURE3
    const vec4 texel3 = clamp(SAMPLE_UNIT(3), vec4(0.0), vec4(1.0));
#endif
#ifdef SHAPE_LIGHT
    const vec4 diffuse_light = s.primary_fragment_color;
    const vec4 specular_light = s.secondary_fragment_color;
#endif
    const vec4 texel0 = s.texel0;
    const vec4 vertex_color = s.primary;
    vec4 previous = vec4(0.0);
#ifdef SHAPE_FIRST_BUFFER
    vec4 buffer_color = byteround(tev_combiner_buffer_color);
#else
    vec4 buffer_color = vec4(0.0); // (Its first color is a number to the stages.)
#endif
    LAYER_SHAPE
    s.combiner_output = previous;
#else
    s.texel1 = SAMPLE_UNIT(1);
    s.texel2 = SAMPLE_UNIT(2);
    s.texel3 = clamp(SAMPLE_UNIT(3), vec4(0.0), vec4(1.0));

    s.next_combiner_buffer = byteround(tev_combiner_buffer_color);
    int num_stages = min(u_fb2.w, NUM_TEV_STAGES);
#ifdef USE_CONSTANTS
    for (int i = 0; i < num_stages; ++i) {
        RunTevStage(c, s, i);
    }
#else
    // Each known by number: more of what its settings choose is worked out once per draw. One in the
    // other, so that draws with few stages don't ask about the rest.
    if (num_stages > 0) {
        RunTevStage(c, s, 0);
        if (num_stages > 1) {
            RunTevStage(c, s, 1);
            if (num_stages > 2) {
                RunTevStage(c, s, 2);
                if (num_stages > 3) {
                    RunTevStage(c, s, 3);
                    if (num_stages > 4) {
                        RunTevStage(c, s, 4);
                        if (num_stages > 5) {
                            RunTevStage(c, s, 5);
                        }
                    }
                }
            }
        }
    }
#endif
#endif // LAYER_SHAPE

#ifndef OPAQUE
    if (AlphaTestFails(c, s, alpha_test_func)) {
        discard_fragment();
    }
#endif

#ifndef SIMPLE_LAYER
    int fog_mode = u_tex.w;
    if (fog_mode == FOG_FOG) {
        float fog_index = u_tex2.x != 0 ? (1.0 - float(depth)) * 128.0 : depth * 128.0;
        int fog_i = int(min(uint(max(fog_index, 0.0)), 127u));
        float fog_f = fog_index - float(fog_i);
        vec2 fog_lut_entry = texelFetch(texture_buffer_lut_lf, fog_i + fog_lut_offset).rg;
        float fog_factor = clamp(fma(fog_lut_entry.g, fog_f, fog_lut_entry.r), 0.0, 1.0);
        vec3 fog = fog_color.rgb;
        s.combiner_output.rgb = byteround(fma(s.combiner_output.rgb - fog, vec3(fog_factor), fog));
    }
#endif
#ifndef LEAN
    else if (fog_mode == FOG_GAS) {
        // Unimplemented gas mode: transparent pixel, fixed-function depth.
#ifdef DEPTH_OUTPUT
        frag_out.depth = gl_FragCoord.z;
#endif
        frag_out.color = vec4(0.0);
        RETURN_OUT;
    }

#ifdef SHADOW_RENDERING
    {
        uint d = uint(clamp(depth, 0.0, 1.0) * float(0xFFFFFF));
        uint sv = uint(s.combiner_output.g * float(0xFF) + 0.5);
        uint2 image_coord = uint2(gl_FragCoord.xy);
        uint old_shadow = shadow_buffer.read(image_coord).x;
        shadow_buffer.write(uint4(UpdateShadow(c, old_shadow, d, sv)), image_coord);
        return;
    }
#endif
#ifdef DEPTH_OUTPUT
    frag_out.depth = depth;
#endif
#elif defined(DEPTH_OUTPUT)
    frag_out.depth = depth; // A lean one for the W-buffer
#endif
    vec4 color = s.combiner_output;

#ifdef SELF_BLEND
    color = ApplyBlendState(c, color, dest_color_in);
#else
    int logic_op = u_fb.w;
    if (logic_op == 0) {
        color = vec4(0);
    } else if (logic_op == 4) {
        color = vec4(1);
    }
#endif
    frag_out.color = color;
    RETURN_OUT;
}
