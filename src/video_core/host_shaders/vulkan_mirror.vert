// Copyright 2026 perogee
// Licensed under GPLv2 or any later version
// Refer to the license.txt file included.

#version 450 core
#extension GL_ARB_separate_shader_objects : enable

// A mirror with soft edges or a mask: one rectangle, its four corners in the order
// top left, top right, bottom left, bottom right.

layout (location = 0) in vec2 vert_position;
layout (location = 1) in vec2 vert_tex_coord;
layout (location = 0) out vec2 frag_tex_coord;
layout (location = 1) out vec2 frag_place; ///< In the mirror's box, in pixels

layout (push_constant, std140) uniform DrawInfo {
    mat4 modelview_matrix;
    vec4 i_resolution; ///< Width, height, radius, fade
    vec4 o_resolution; ///< Opacity
    int screen_id_l;
    int screen_id_r; ///< 1 if it's round
    int layer;       ///< Of its mask, or -1
};

void main() {
    vec4 position = vec4(vert_position, 0.0, 1.0) * modelview_matrix;
    gl_Position = vec4(position.x, position.y, 0.0, 1.0);
    frag_tex_coord = vert_tex_coord;
    frag_place = vec2(float(gl_VertexIndex & 1), float(gl_VertexIndex >> 1)) * i_resolution.xy;
}
