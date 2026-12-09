float2 foldUV(float2 p, int mode) {
    if (mode == 0) return p;
    if (mode == 1) return float2(abs(p.x), p.y);
    if (mode == 2) return abs(p);
    float sector = 2 * pi / mode;
    float angle = atan2(p.y, p.x) / sector;
    angle = abs(fract(angle + 0.5) - 0.5) * sector;
    return length(p) * float2(cos(angle), sin(angle));
}

// geometry: symmetry, tiles, twist, slice; lens: spin turns, amount, time, aspect
kernel void oo_geometry(texture2d<float> image [[texture(0)]],
                        texture2d<float, access::write> output [[texture(1)]],
                        constant float4 &geometry [[buffer(0)]], constant float4 &lens [[buffer(1)]],
                        constant uint &material [[buffer(2)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= output.get_width() || gid.y >= output.get_height()) return;
    float2 aspect = float2(lens.w, 1);
    float2 uv = xy(gid, output.get_width(), output.get_height());
    // Inverse sampling applies the transform chain in reverse spatial order.
    float2 q = uv;
    if (lens.y > 0) {
        float2 distortion = q;
        float2 p = (q - 0.5) * aspect;
        switch (material) {
            case 0: distortion.y += sin(q.x * 82 + lens.z) * 0.045; break;
            case 1: distortion = rotate(p, sin(atan2(p.y, p.x) * 13) * 0.16) / aspect + 0.5; break;
            case 2: distortion.x += p.x * (p.y * p.y * 0.9 - 0.2); break;
            case 3: distortion += float2(sin(q.y * 16 + lens.z), cos(q.x * 11 - lens.z)) * 0.06; break;
            case 4: distortion.x += (noise(float2(floor(q.y * 24), floor(lens.z * 14))) - 0.5) * 0.3; break;
            case 5: distortion = (floor(q * float2(36, 24)) + 0.5) / float2(36, 24); break;
            case 6: {
                float2 cells = float2(12, 8);
                distortion = (floor(q * cells) + (fract(q * cells) - 0.5) * 0.38 + 0.5) / cells;
                break;
            }
        }
        q = mix(q, distortion, lens.y);
    }
    float2 p = rotate((q - 0.5) * aspect, lens.x * 2 * pi);
    p.x += geometry.w * sin(floor(q.y * 18) * 7 + lens.z * 3) * 0.18;
    p = rotate(p, geometry.z * dot(p, p) * 3);
    q = p / aspect + 0.5;
    if (geometry.y > 1) q = 1 - abs(fract((q - 0.5) * geometry.y * 0.5 + 0.25) * 2 - 1);
    p = (q - 0.5) * aspect;
    int folds = int(geometry.x);
    p = mix(foldUV(p, folds), foldUV(p, min(12, folds + 1)), smoothstep(0.0f, 1.0f, fract(geometry.x)));
    output.write(image.sample(linearSampler, p / aspect + 0.5), gid);
}

float3 shiftHue(float3 rgb, float turns) {
    float3 axis = float3(0.57735026919);
    float angle = turns * 2 * pi;
    return rgb * cos(angle) + cross(axis, rgb) * sin(angle) + axis * dot(axis, rgb) * (1 - cos(angle));
}

// persistence, zoom, rotation (turns), hue (turns)
kernel void oo_feedback(texture2d<float> image [[texture(0)]], texture2d<float> history [[texture(1)]],
                        texture2d<float, access::write> output [[texture(2)]],
                        constant float4 &trails [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= output.get_width() || gid.y >= output.get_height()) return;
    float2 uv = xy(gid, output.get_width(), output.get_height());
    float4 current = image.sample(nearestSampler, uv);
    if (trails.x > 0) {
        float2 aspect = float2(float(output.get_width()) / output.get_height(), 1);
        float2 p = rotate((uv - 0.5) * aspect, trails.z * 2 * pi) / aspect * exp2(-trails.y) + 0.5;
        if (all(p >= 0) && all(p <= 1)) {
            float3 prior = history.sample(linearSampler, p).rgb;
            if (all(isfinite(prior))) {
                if (trails.w != 0) prior = shiftHue(prior, trails.w);
                current.rgb = max(current.rgb, max(float3(0), prior) * trails.x);
            }
        }
    }
    output.write(current, gid);
}

struct ColourSettings {
    float4 heat;   // bloom, kick flash, chromatic fringe, manual exposure
    float4 colour; // palette mix, hue turns, saturation, contrast
    float4 final;  // vignette, strobe, white flash, invert
    float4 palette[5];
};

kernel void oo_colour(texture2d<float> image [[texture(0)]],
                      texture2d<float, access::write> output [[texture(1)]],
                      constant ColourSettings &fx [[buffer(0)]],
                      device const float *exposure [[buffer(1)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= output.get_width() || gid.y >= output.get_height()) return;
    float2 uv = xy(gid, output.get_width(), output.get_height());
    float4 sample = image.sample(nearestSampler, uv);
    if (!all(isfinite(sample))) {
        output.write(sample, gid);
        return;
    }
    float3 rgb = sample.rgb;
    if (fx.heat.z > 0) {
        float2 fringe = (uv - 0.5) * (0.035 * fx.heat.z);
        rgb.r = image.sample(linearSampler, uv + fringe).r;
        rgb.b = image.sample(linearSampler, uv - fringe).b;
    }
    if (fx.heat.x > 0) {
        float2 spread = 3.5 / float2(output.get_width(), output.get_height());
        float3 bloom = float3(0);
        bloom += max(float3(0), image.sample(linearSampler, uv + float2(spread.x, 0)).rgb - 0.42);
        bloom += max(float3(0), image.sample(linearSampler, uv - float2(spread.x, 0)).rgb - 0.42);
        bloom += max(float3(0), image.sample(linearSampler, uv + float2(0, spread.y)).rgb - 0.42);
        bloom += max(float3(0), image.sample(linearSampler, uv - float2(0, spread.y)).rgb - 0.42);
        rgb += bloom * (0.35 * fx.heat.x);
    }
    rgb *= exposure[0] * fx.heat.w;
    rgb += fx.heat.y * (0.18 + 0.35 * rgb);
    if (fx.colour.x > 0) {
        float p = saturate(luminance(rgb)) * 4;
        uint lower = min(uint(p), 3u);
        rgb = mix(rgb, mix(fx.palette[lower].rgb, fx.palette[lower + 1].rgb, p - lower), fx.colour.x);
    }
    if (fx.colour.y != 0) rgb = shiftHue(rgb, fx.colour.y);
    rgb = mix(float3(luminance(rgb)), rgb, fx.colour.z);
    rgb = (rgb - 0.5) * fx.colour.w + 0.5;
    if (fx.final.w > 0) rgb = 1 - saturate(rgb);
    float2 p = (uv - 0.5) * 2;
    rgb *= 1 - fx.final.x * smoothstep(0.25f, 1.6f, dot(p, p));
    rgb = mix(rgb, float3(1), max(fx.final.y, fx.final.z));
    output.write(float4(rgb, sample.a), gid);
}

kernel void oo_fade(texture2d<float> image [[texture(0)]],
                    texture2d<float, access::write> output [[texture(1)]],
                    constant float &amount [[buffer(0)]], constant uint &style [[buffer(1)]],
                    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= output.get_width() || gid.y >= output.get_height()) return;
    if (amount >= 1) {
        output.write(float4(0, 0, 0, 1), gid);
        return;
    }
    float2 uv = xy(gid, output.get_width(), output.get_height());
    float2 p = uv - 0.5;
    float edge = 1 - amount;
    float mask = edge;
    float4 rgba = image.sample(nearestSampler, uv);
    switch (style) {
        case 1: mask = 1 - smoothstep(edge - 0.025, edge + 0.025, length(p) / 0.7072); break;
        case 2: mask = step(amount, noise(floor(uv * float2(54, 30)))); break;
        case 3: {
            float ink = saturate(length(p) + 0.27 * noise(floor(uv * 15)) + 0.12 * noise(floor(uv * 44)));
            mask = smoothstep(amount - 0.04, amount + 0.04, ink);
            break;
        }
        case 4: mask = 1 - smoothstep(edge - 0.01, edge + 0.01, abs(p.y) * 2); break;
        case 5: mask = step(amount, noise(float2(gid))); break;
        case 6: {
            float2 d = float2(0.04, 0.025) * amount;
            rgba = (rgba + image.sample(linearSampler, uv + d) + image.sample(linearSampler, uv - d)
                         + image.sample(linearSampler, uv + d * float2(1, -1))
                         + image.sample(linearSampler, uv + d * float2(-1, 1))) * 0.2;
            break;
        }
        case 7: {
            float pixels = exp2(9 - 6 * amount);
            rgba = image.sample(linearSampler, (floor(uv * pixels) + 0.5) / pixels);
            break;
        }
    }
    output.write(float4(rgba.rgb * mask, 1), gid);
}
