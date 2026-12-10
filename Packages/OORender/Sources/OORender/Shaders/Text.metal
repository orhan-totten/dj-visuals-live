#include <metal_stdlib>
using namespace metal;

// Must match TextGlyphGPU in TextOverlayRenderer.swift.
struct TextGlyph {
    float2 center;     // frame UV, y down
    float2 halfSize;   // frame UV
    float4 atlas;      // atlas UV origin and size
    float4 colour;     // straight rgb, alpha
    float angle;
    float3 padding;
};

struct TextVertex {
    float4 position [[position]];
    float2 uv;
    float4 colour;
};

vertex TextVertex oo_textVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                const device TextGlyph *glyphs [[buffer(0)]],
                                constant float &aspect [[buffer(1)]]) {
    TextGlyph glyph = glyphs[iid];
    float2 corner = float2(vid & 1, vid >> 1);            // 0,0 1,0 0,1 1,1
    float2 local = (corner * 2 - 1) * glyph.halfSize;
    // Rotate in square screen units so letters keep their shape at any aspect.
    float2 square = local * float2(aspect, 1);
    float s = sin(glyph.angle), c = cos(glyph.angle);
    square = float2(square.x * c - square.y * s, square.x * s + square.y * c);
    float2 uv = glyph.center + square / float2(aspect, 1);
    TextVertex out;
    out.position = float4(uv.x * 2 - 1, 1 - uv.y * 2, 0, 1);
    out.uv = glyph.atlas.xy + corner * glyph.atlas.zw;
    out.colour = glyph.colour;
    return out;
}

fragment float4 oo_textFragment(TextVertex in [[stage_in]], texture2d<float> atlas [[texture(0)]]) {
    constexpr sampler linear(coord::normalized, filter::linear, address::clamp_to_zero);
    float coverage = atlas.sample(linear, in.uv).r;
    float a = in.colour.a * coverage;
    // Premultiplied so overlapping letters and shadows blend correctly.
    return float4(in.colour.rgb * a, a);
}
