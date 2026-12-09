// A 64 x 36 stratified histogram is enough for slow auto-exposure. Ignore zero
// luminance so a letterboxed or deliberately dark background does not drive the gain.
kernel void oo_histogram(texture2d<float> image [[texture(0)]],
                         device atomic_uint *bins [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    float value = luminance(image.sample(nearestSampler, xy(gid, 64, 36)).rgb);
    if (isfinite(value) && value > 0.005) {
        uint bin = uint(saturate(value) * 31);
        atomic_fetch_add_explicit(&bins[bin], 1, memory_order_relaxed);
    }
}

kernel void oo_exposure(device atomic_uint *bins [[buffer(0)]], device float *gain [[buffer(1)]],
                        constant float2 &settings [[buffer(2)]]) {
    uint count = 0;
    for (uint i = 0; i < 32; ++i) count += atomic_load_explicit(&bins[i], memory_order_relaxed);
    float target = 1;
    if (settings.x > 0 && count > 0) {
        uint cumulative = 0;
        for (uint i = 0; i < 32; ++i) {
            cumulative += atomic_load_explicit(&bins[i], memory_order_relaxed);
            if (cumulative * 10 >= count * 8) {
                target = clamp(0.64 / ((float(i) + 0.5) / 32), 0.55, 2.5);
                break;
            }
        }
    }
    gain[0] = settings.x > 0 ? mix(gain[0], mix(1.0f, target, settings.x), settings.y) : 1;
}

struct FlashTile {
    float2 candidate;
    float2 previous;
    float2 anchor;
    uint invalid;
    uint padding;
};

float redFlash(float3 rgb) {
    float total = rgb.r + rgb.g + rgb.b;
    return total > 0 && rgb.r / total >= 0.8 ? max(0.0f, rgb.r - rgb.g - rgb.b) : 0;
}

kernel void oo_flashMeasure(texture2d<float> image [[texture(0)]],
                            device FlashTile *tiles [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    float2 summary = 0;
    uint invalid = 0;
    for (uint y = 0; y < 4; ++y) {
        for (uint x = 0; x < 4; ++x) {
            float3 raw = image.sample(nearestSampler, xy(gid * 4 + uint2(x, y), 128, 72)).rgb;
            invalid |= !all(isfinite(raw));
            float3 rgb = saturate(raw);
            summary += float2(luminance(rgb), redFlash(rgb));
        }
    }
    uint index = gid.y * 32 + gid.x;
    tiles[index].candidate = summary / 16;
    tiles[index].invalid = invalid;
}

// state: last accepted large transition, intervention flag, consecutive invalid frames,
// outcome (0 = hold, 1 = use candidate, 2 = safe scene), initialized flag.
kernel void oo_flashDecide(device FlashTile *tiles [[buffer(0)]], device float *state [[buffer(1)]],
                           constant float2 &settings [[buffer(2)]]) {
    bool initialized = state[4] != 0;
    bool strict = settings.y == 0;
    uint changed = 0, invalid = 0;
    for (uint i = 0; i < 32 * 18; ++i) {
        invalid |= tiles[i].invalid;
        if (initialized) {
            float2 delta = max(abs(tiles[i].candidate - tiles[i].previous), abs(tiles[i].candidate - tiles[i].anchor));
            changed += delta.x >= (strict ? 0.045 : 0.10) || delta.y >= (strict ? 0.04 : 0.08);
        }
    }
    bool largeChange = changed >= (strict ? 24u : 64u);
    bool blocked = settings.y < 2 && largeChange && settings.x - state[0] <= 0.334f;
    state[1] = blocked ? 1 : 0;
    state[2] = invalid != 0 ? state[2] + 1 : 0;
    if (invalid != 0) {
        state[3] = initialized && state[2] <= 1 ? 0 : 2;
        if (state[3] == 2) state[4] = 0;
        return;
    }
    state[3] = blocked ? 0 : 1;
    if (blocked) return;
    for (uint i = 0; i < 32 * 18; ++i) {
        tiles[i].previous = tiles[i].candidate;
        if (!initialized || largeChange) tiles[i].anchor = tiles[i].candidate;
    }
    if (largeChange) state[0] = settings.x;
    state[4] = 1;
}

kernel void oo_flashApply(texture2d<float> image [[texture(0)]], texture2d<float> previous [[texture(1)]],
                          texture2d<float, access::write> output [[texture(2)]],
                          device const float *state [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= output.get_width() || gid.y >= output.get_height()) return;
    float2 uv = xy(gid, output.get_width(), output.get_height());
    if (state[3] == 2) {
        float gradient = saturate(1 - length(uv - 0.5) * 1.4);
        output.write(float4(float3(0.035, 0.055, 0.095) + gradient * float3(0.045, 0.07, 0.09), 1), gid);
        return;
    }
    float3 color = state[3] == 0 ? previous.sample(linearSampler, uv).rgb : image.sample(nearestSampler, uv).rgb;
    output.write(float4(all(isfinite(color)) ? saturate(color) : float3(0.06, 0.09, 0.14), 1), gid);
}
