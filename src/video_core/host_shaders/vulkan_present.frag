// Copyright 2022-2024 Citra Emulator Project / Azahar Emulator Project
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#version 450 core
#extension GL_ARB_separate_shader_objects : enable

layout (location = 0) in vec2 frag_tex_coord;
layout (location = 0) out vec4 color;

layout (push_constant, std140) uniform DrawInfo {
    mat4 modelview_matrix;
    vec4 i_resolution; ///< The screen in its texture: left, top, right, bottom
    vec4 o_resolution;
    int screen_id_l;
    int screen_id_r;
    int layer;
    int reverse_interlaced;
};

layout (set = 0, binding = 0) uniform sampler2D screen_textures[3];

// More may be stored next to the screen in its texture: its edges must not be mixed with that.
#define HALF_TEXEL(id) (0.5 / vec2(textureSize(screen_textures[id], 0)))
#define PLACE(id)                                                                                  \
    clamp(frag_tex_coord, i_resolution.xy + HALF_TEXEL(id), i_resolution.zw - HALF_TEXEL(id))
#define SAMPLE_SCREEN(id) texture(screen_textures[id], PLACE(id))

vec4 GetScreen(int screen_id) {
#ifdef ARRAY_DYNAMIC_INDEX
    return SAMPLE_SCREEN(screen_id);
#else
    switch (screen_id) {
    case 0:
        return SAMPLE_SCREEN(0);
    case 1:
        return SAMPLE_SCREEN(1);
    case 2:
        return SAMPLE_SCREEN(2);
    }
#endif
}

void main() {
    color = GetScreen(screen_id_l);
}
