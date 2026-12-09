#include <metal_stdlib>
using namespace metal;

constexpr sampler linearSampler(coord::normalized, filter::linear, address::clamp_to_edge);
constexpr sampler nearestSampler(coord::normalized, filter::nearest, address::clamp_to_edge);
constexpr float pi = 3.14159265359;

float luminance(float3 rgb) {
    return dot(rgb, float3(0.2126, 0.7152, 0.0722));
}

float2 xy(uint2 gid, uint width, uint height) {
    return (float2(gid) + 0.5) / float2(width, height);
}

float2 rotate(float2 v, float angle) {
    float s = sin(angle), c = cos(angle);
    return float2(c * v.x - s * v.y, s * v.x + c * v.y);
}

float noise(float2 p) {
    float3 q = fract(float3(p.xyx) * 0.1031);
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}

struct ScreenVertex {
    float4 position [[position]];
    float2 uv;
};

vertex ScreenVertex oo_screen(uint index [[vertex_id]]) {
    float2 uv = float2((index << 1) & 2, index & 2);
    return {float4(uv.x * 2 - 1, 1 - uv.y * 2, 0, 1), uv};
}

fragment float4 oo_present(ScreenVertex in [[stage_in]], texture2d<float> image [[texture(0)]]) {
    return float4(saturate(image.sample(linearSampler, in.uv).rgb), 1);
}
