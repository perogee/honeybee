// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#version 450 core
#extension GL_ARB_separate_shader_objects : enable

// The same as Honeybee::MirrorEdge, times the mask.

layout (location = 0) in vec2 frag_tex_coord;
layout (location = 1) in vec2 frag_place;
layout (location = 0) out vec4 color;

layout (push_constant, std140) uniform DrawInfo {
    mat4 modelview_matrix;
    vec4 i_resolution; ///< Width, height, radius, fade
    vec4 o_resolution; ///< Opacity
    int screen_id_l;
    int screen_id_r; ///< 1 if it's round
    int layer;       ///< Of its mask, or -1
    int reverse_interlaced;
};

layout (set = 0, binding = 0) uniform sampler2D screen_textures[3];
layout (set = 0, binding = 1) uniform sampler2DArray masks;

void main() {
    vec2 size = i_resolution.xy;
    vec2 half_size = size * 0.5;
    vec2 p = frag_place - half_size;
    float shorter = min(half_size.x, half_size.y);
    float radius = clamp(i_resolution.z, 0.0, shorter);
    float dist; // From the edge, below 0 inside
    if (screen_id_r != 0) {
        dist = (length(p / max(half_size, vec2(1e-4))) - 1.0) * shorter;
    } else {
        vec2 q = abs(p) - half_size + radius;
        dist = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
    }
    float edge = clamp(0.5 - dist, 0.0, 1.0);
    float soft = 1.0;
    if (radius > 0.0) {
        float t = clamp(-dist / radius, 0.0, 1.0);
        soft = t * t * (3.0 - 2.0 * t);
    }
    float alpha = edge * mix(1.0, soft, clamp(i_resolution.w, 0.0, 1.0));
    if (layer >= 0) {
        alpha *= texture(masks, vec3(frag_place / size, float(layer))).r;
    }
    vec3 shown = screen_id_l == 0 ? texture(screen_textures[0], frag_tex_coord).rgb
                                  : texture(screen_textures[2], frag_tex_coord).rgb;
    color = vec4(shown, alpha * o_resolution.x);
}
