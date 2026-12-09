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
    float2 candidate;   // mean luminance, mean saturated-red amount
    float2 control;     // x: luminance gain while limiting, y: 1 = hold this tile (red flash)
    float2 anchor;      // the accepted reference the next transition is measured against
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

// state: [0] unused, [1] intervention flag, [2] consecutive invalid frames, [3] outcome
// (0 = limit, 1 = pass, 2 = safe scene), [4] initialized, [5] previous frame time,
// [6..11] ring of recent accepted luminance transitions, [12] ring cursor, [13] last red transition.
//
// A luminance transition is a same-direction change of at least 10% (Strict) or 20% (Standard) of
// relative luminance averaged over 10% / 25% of the frame, measured against an anchor that follows gradual
// change, so ordinary motion passes untouched. WCAG 2.3.1 allows 3 flashes (6 transitions) in any
// second: Strict allows 5, Standard 6. Saturated-red transitions are held to 3 / 4 per second.
// A transition over the budget is limited per tile by a luminance gain so motion keeps going;
// only red-flash tiles are held on the previous output.
kernel void oo_flashDecide(device FlashTile *tiles [[buffer(0)]], device float *state [[buffer(1)]],
                           constant float2 &settings [[buffer(2)]]) {
    bool initialized = state[4] != 0;
    bool strict = settings.y == 0;
    float now = settings.x;
    if (!initialized) {
        for (uint i = 6; i <= 13; ++i) state[i] = -10;
        state[12] = 0;
    }
    float dt = initialized ? clamp(now - state[5], 0.0f, 0.25f) : 0;
    state[5] = now;
    float lumaStep = strict ? 0.10 : 0.20;
    float redStep = strict ? 0.08 : 0.16;
    uint lumaArea = strict ? 5u : 12u;      // 10% / 25% of 8 x 6 regions
    uint redArea = strict ? 24u : 64u;
    uint lumaBudget = strict ? 5u : 6u;
    float redInterval = strict ? 0.334 : 0.25;

    uint brighter = 0, darker = 0, red = 0, invalid = 0;
    for (uint i = 0; i < 32 * 18; ++i) {
        invalid |= tiles[i].invalid;
        if (initialized) red += abs(tiles[i].candidate.y - tiles[i].anchor.y) >= redStep;
    }
    // Luminance flashes are judged on 8 x 6 regions (4 x 3 tiles each), like broadcast flash
    // analysers: a high-contrast pattern moving through a region averages out, a flash does not.
    if (initialized) {
        for (uint ry = 0; ry < 6; ++ry) {
            for (uint rx = 0; rx < 8; ++rx) {
                float delta = 0;
                for (uint ty = 0; ty < 3; ++ty) {
                    for (uint tx = 0; tx < 4; ++tx) {
                        uint i = (ry * 3 + ty) * 32 + rx * 4 + tx;
                        delta += tiles[i].candidate.x - tiles[i].anchor.x;
                    }
                }
                delta /= 12;
                brighter += delta >= lumaStep;
                darker += delta <= -lumaStep;
            }
        }
    }
    bool lumaChange = brighter >= lumaArea || darker >= lumaArea;
    bool redChange = red >= redArea;
    uint recent = 0;
    for (uint i = 6; i < 12; ++i) recent += now - state[i] < 1.0f;
    bool limiting = settings.y < 2;
    bool blocked = limiting && ((lumaChange && recent >= lumaBudget) || (redChange && now - state[13] < redInterval));
    state[1] = blocked ? 1 : 0;
    state[2] = invalid != 0 ? state[2] + 1 : 0;
    if (invalid != 0) {
        state[3] = initialized && state[2] <= 1 ? 0 : 2;
        if (state[3] == 2) state[4] = 0;
        for (uint i = 0; i < 32 * 18; ++i) tiles[i].control = float2(1, 1);
        return;
    }
    state[3] = blocked ? 0 : 1;
    float follow = 1 - exp(-dt / 0.2);
    bool accepted = !blocked && (lumaChange || redChange);
    for (uint i = 0; i < 32 * 18; ++i) {
        float2 candidate = tiles[i].candidate;
        float2 anchor = tiles[i].anchor;
        if (blocked) {
            float limit = lumaStep * 0.8;
            float target = clamp(candidate.x, anchor.x - limit, anchor.x + limit);
            bool cannotLift = candidate.x < 0.002 && target > 0.002;
            float gain = candidate.x > 0.002 ? clamp(target / candidate.x, 0.0f, 8.0f) : 1;
            bool hold = abs(candidate.y - anchor.y) >= redStep * 0.8 || cannotLift;
            tiles[i].control = float2(gain, hold ? 1 : 0);
        } else {
            tiles[i].control = float2(1, 0);
            tiles[i].anchor = !initialized || accepted ? candidate : mix(anchor, candidate, follow);
        }
    }
    if (accepted && lumaChange) {
        uint cursor = uint(state[12]) % 6;
        state[6 + cursor] = now;
        state[12] = float((cursor + 1) % 6);
    }
    if (accepted && redChange) state[13] = now;
    state[4] = 1;
}

float flashGain(device const FlashTile *tiles, float2 uv) {
    float2 p = clamp(uv * float2(32, 18) - 0.5, float2(0), float2(31, 17));
    uint2 a = uint2(floor(p));
    uint2 b = min(a + 1, uint2(31, 17));
    float2 f = p - float2(a);
    float top = mix(tiles[a.y * 32 + a.x].control.x, tiles[a.y * 32 + b.x].control.x, f.x);
    float bottom = mix(tiles[b.y * 32 + a.x].control.x, tiles[b.y * 32 + b.x].control.x, f.x);
    return mix(top, bottom, f.y);
}

kernel void oo_flashApply(texture2d<float> image [[texture(0)]], texture2d<float> previous [[texture(1)]],
                          texture2d<float, access::write> output [[texture(2)]],
                          device const float *state [[buffer(0)]], device const FlashTile *tiles [[buffer(1)]],
                          uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= output.get_width() || gid.y >= output.get_height()) return;
    float2 uv = xy(gid, output.get_width(), output.get_height());
    if (state[3] == 2) {
        float gradient = saturate(1 - length(uv - 0.5) * 1.4);
        output.write(float4(float3(0.035, 0.055, 0.095) + gradient * float3(0.045, 0.07, 0.09), 1), gid);
        return;
    }
    float3 color = image.sample(nearestSampler, uv).rgb;
    if (state[3] == 0) {
        uint2 tile = min(uint2(uv * float2(32, 18)), uint2(31, 17));
        color = tiles[tile.y * 32 + tile.x].control.y > 0.5 ? previous.sample(linearSampler, uv).rgb
                                                             : color * flashGain(tiles, uv);
    }
    output.write(float4(all(isfinite(color)) ? saturate(color) : float3(0.06, 0.09, 0.14), 1), gid);
}
