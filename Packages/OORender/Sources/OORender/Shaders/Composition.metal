float4 over(float4 top, float4 bottom) {
    float alpha = top.a + bottom.a * (1 - top.a);
    float3 rgb = top.rgb * top.a + bottom.rgb * bottom.a * (1 - top.a);
    return float4(alpha > 0 ? rgb / alpha : float3(0), alpha);
}

// float4(amount, layerOpacity, aspect, frame seed), uint2(blend, transition + 1)
kernel void oo_compose(texture2d<float> aImage [[texture(0)]], texture2d<float> bImage [[texture(1)]],
                       texture2d<float, access::write> output [[texture(2)]],
                       constant float4 &values [[buffer(0)]], constant uint2 &modes [[buffer(1)]],
                       uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= output.get_width() || gid.y >= output.get_height()) return;
    float2 uv = xy(gid, output.get_width(), output.get_height());
    float t = values.x;
    // A zero-opacity layer is a bypass. Settle both mix endpoints before taking extra samples.
    if (t <= 0 || values.y <= 0) {
        output.write(aImage.sample(linearSampler, uv), gid);
        return;
    }
    if (t >= 1 && values.y >= 1) {
        output.write(bImage.sample(linearSampler, uv), gid);
        return;
    }
    float4 a = aImage.sample(linearSampler, uv);
    float4 b = bImage.sample(linearSampler, uv);
    float2 center = uv - 0.5;
    if (modes.y != 0) {
        float weight = t;
        switch (modes.y - 1) {
            case 2: weight = 1 - smoothstep(t - 0.017, t + 0.017, uv.x); break;
            case 3: weight = smoothstep(1 - t - 0.035, 1 - t + 0.035, luminance(b.rgb)); break;
            case 4:
                a = aImage.sample(linearSampler, center / (1 + 1.5 * t) + 0.5);
                b = bImage.sample(linearSampler, center * (1 + (1 - t) * 1.2) + 0.5);
                weight = smoothstep(0.2, 0.8, t);
                break;
            case 5: {
                float band = floor(uv.y * 28);
                weight = step(noise(float2(band, values.w)), t);
                uv.x += (noise(float2(band, values.w + 13)) - 0.5) * sin(t * pi) * 0.14;
                a = aImage.sample(linearSampler, uv);
                b = bImage.sample(linearSampler, uv);
                break;
            }
            case 6: {
                float aspect = values.z;
                float radius = length(center * float2(aspect, 1)) / (0.5 * length(float2(aspect, 1)));
                weight = 1 - smoothstep(t - 0.025, t + 0.025, radius);
                break;
            }
        }
        output.write(mix(a, b, weight * values.y), gid);
        return;
    }

    float4 mixed = mix(a, b, t);
    float4 blend = mixed;
    switch (modes.x) {
        case 1: blend.rgb = a.rgb + b.rgb - saturate(a.rgb) * saturate(b.rgb); break;
        case 2: blend.rgb = a.rgb + b.rgb; break;
        case 3: blend.rgb = a.rgb * b.rgb; break;
        case 4: blend = over(a, b); break;
        case 5: blend = over(b, a); break;
        case 6: blend = float4(b.rgb * saturate(luminance(a.rgb)) * a.a, b.a); break;
        case 7: blend = over(float4(a.rgb, a.a * smoothstep(0.25f, 0.55f, luminance(a.rgb))), b); break;
        case 8: blend.rgb = abs(a.rgb - b.rgb); break;
    }
    output.write(mix(a, mix(mixed, blend, 1 - abs(t * 2 - 1)), values.y), gid);
}

kernel void oo_overlay(texture2d<float> background [[texture(0)]], texture2d<float> image [[texture(1)]],
                        texture2d<float, access::write> output [[texture(2)]],
                        constant float4 &rect [[buffer(0)]], constant float4 &style [[buffer(1)]],
                        uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= output.get_width() || gid.y >= output.get_height()) return;
    float2 uv = xy(gid, output.get_width(), output.get_height());
    float2 aspect = float2(float(output.get_width()) / output.get_height(), 1);
    float2 p = rotate((uv - rect.xy) * aspect, -style.x) / aspect / rect.zw + 0.5;
    float4 base = background.sample(nearestSampler, uv);
    if (all(p >= 0) && all(p <= 1)) {
        float4 top = image.sample(linearSampler, p);
        if (style.z > 0) {
            // Premultiplied: scale colour and coverage together, then composite.
            top *= style.y;
            float alpha = top.a + base.a * (1 - top.a);
            float3 rgb = top.rgb + base.rgb * base.a * (1 - top.a);
            base = float4(alpha > 0 ? rgb / alpha : float3(0), alpha);
        } else {
            top.a *= style.y;
            base = over(top, base);
        }
    }
    output.write(base, gid);
}
