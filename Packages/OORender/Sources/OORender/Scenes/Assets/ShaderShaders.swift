let shaderInterfaceMSL = """
struct OOShaderRaster {
    float4 position [[position]];
    float2 uv;
};

struct OOShaderUniforms {
    float4 palette[5];
    float2 renderSize;
    float time, timeDelta;
    float audioLevel, bass, mid, high;
    float kick, snare, hat, beatPhase;
    float barPhase, bpm, build, reaction;
    float amount, detail;
    uint frameIndex, hasInputImage;
};
"""

let shaderSceneMSL = """
vertex OOShaderRaster ooShaderVertex(uint id [[vertex_id]], constant OOShaderUniforms &u [[buffer(0)]]) {
    OOAssetRaster full = ooAssetTriangle(id);
    float2 uv = (full.uv - 0.5) * (1 - 0.15 * u.amount * u.reaction) + 0.5;
    return { full.position, uv };
}

fragment float4 ooShaderFallback(OOShaderRaster in [[stage_in]],
                                 constant OOShaderUniforms &u [[buffer(0)]],
                                 texture2d<float> inputImage [[texture(0)]],
                                 texture2d<float> spectrum [[texture(1)]],
                                 texture2d<float> prevFrame [[texture(2)]]) {
    float2 p = in.uv - 0.5;
    float radius = length(p * float2(u.renderSize.x / u.renderSize.y, 1));
    float angle = atan2(p.y, p.x);
    float audio = spectrum.sample(ooSampler, float2(saturate(radius), 0.5)).r;
    float phrase = u.beatPhase * 0.18 + u.barPhase * 0.19;
    float wave = 0.5 + 0.5 * sin(radius * (18 + 27 * u.detail) - u.time * 2.1
                                 + u.reaction * 3.5 + phrase + 0.7 * sin(angle * 5 + u.time));
    float energy = 0.25 + wave * 0.47 + u.bass * 0.1 + audio * 0.11 + u.build * 0.06;
    float3 ink = ooRamp(u.palette, energy) * (1.06 - 0.53 * smoothstep(0.18, 1.0, radius));
    if (u.hasInputImage != 0) {
        float2 uv = in.uv + p * (wave - 0.5) * (0.06 + u.reaction * 0.1);
        ink = mix(ink, inputImage.sample(ooSampler, uv).rgb, 0.62);
    }
    ink += prevFrame.sample(ooSampler, in.uv).rgb * 0.075;
    return float4(ink, 1);
}
"""
