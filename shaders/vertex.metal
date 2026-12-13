#include <metal_stdlib>
using namespace metal;
struct Out {
    float4 position [[position]];
    float4 a [[user(locn1)]];
    float2 b [[user(locn2)]];
    float2 c [[user(locn3)]];
    float2 d [[user(locn4)]];
    float e [[user(locn5)]];
    float4 f [[user(locn6)]];
    float3 g [[user(locn7)]];
};
vertex Out vs(uint i [[vertex_id]]) {
    Out o;
    const float x = float(i);
    o.position = float4(x - 1.0, x * 2.0 - 1.0, 0.5, 1.0);
    o.a = float4(x); o.b = float2(x); o.c = o.b; o.d = o.b; o.e = x; o.f = float4(x); o.g = float3(x);
    return o;
}
