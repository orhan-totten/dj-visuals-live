let mediaSceneMSL = """
struct OOMedia {
    float4 palette[5];
    float2 size;
    float sourceAspect, secondaryAspect;
    float time, speed, kick, amount;
    float fit, wet, swipe, deckMix;
    uint mode, hasSource, hasSecondary, hasSorted;
    uint historyCount, historyHead, historyCapacity, padding;
};

float2 ooFittedUV(float2 uv, float imageAspect, constant OOMedia &u) {
    float ratio = (u.size.x / u.size.y) / imageAspect;
    float2 cover = float2(min(ratio, 1.0), min(1.0 / ratio, 1.0));
    float2 contain = float2(max(ratio, 1.0), max(1.0 / ratio, 1.0));
    return (uv - 0.5) * mix(cover, contain, u.fit) + 0.5;
}

float4 ooImage(float2 uv, texture2d<float> image, constant OOMedia &u, bool secondary = false) {
    float t = u.time * u.speed;
    if ((secondary ? u.hasSecondary : u.hasSource) == 0) {
        return ooField(uv, t, u.kick, u.palette, secondary ? 2.7 : 0);
    }
    float2 p = ooFittedUV(uv, secondary ? u.secondaryAspect : u.sourceAspect, u);
    if (any(p < 0) || any(p > 1)) return float4(0);
    return image.sample(ooSampler, p);
}

float4 ooHistory(float2 uv, uint age, texture2d_array<float> frames, texture2d<float> image,
                 constant OOMedia &u) {
    if (u.historyCount <= 1 || age == 0) return ooImage(uv, image, u);
    float2 p = ooFittedUV(uv, u.sourceAspect, u);
    if (any(p < 0) || any(p > 1)) return float4(0);
    uint slice = (u.historyHead + u.historyCapacity - min(age, u.historyCount - 1)) % u.historyCapacity;
    return frames.sample(ooSampler, p, slice);
}

fragment float4 ooCanvasCapture(OOAssetRaster in [[stage_in]], texture2d<float> image [[texture(0)]]) {
    return image.sample(ooSampler, in.uv);
}

kernel void ooCanvasSort(texture2d<float> image [[texture(0)]], texture2d<half, access::write> result [[texture(1)]],
                         constant OOMedia &u [[buffer(0)]], uint2 id [[thread_position_in_grid]]) {
    uint x = id.x * 8;
    float2 size = float2(result.get_width(), result.get_height());
    half4 pixels[8];
    float luminance[8];
    for (uint i = 0; i < 8; ++i) {
        float2 uv = (float2(x + i, id.y) + 0.5) / size;
        pixels[i] = half4(ooImage(uv, image, u));
        luminance[i] = ooLuma(float3(pixels[i].rgb));
    }
    // Sort contiguous runs between dark edges, preserving each input pixel's full colour and alpha.
    float threshold = 0.17 - 0.14 * u.amount - 0.025 * u.kick;
    uint runStart = 0;
    for (uint i = 1; i < 8; ++i) {
        if (luminance[i] <= threshold || luminance[i - 1] <= threshold) {
            runStart = i;
            continue;
        }
        half4 pixel = pixels[i];
        float luma = luminance[i];
        uint j = i;
        while (j > runStart && luminance[j - 1] > luma) {
            pixels[j] = pixels[j - 1];
            luminance[j] = luminance[j - 1];
            --j;
        }
        pixels[j] = pixel;
        luminance[j] = luma;
    }
    for (uint i = 0; i < 8; ++i) result.write(pixels[i], uint2(x + i, id.y));
}

float4 ooCorridor(float2 p, float t, float kick, texture2d<float> image, constant OOMedia &u, bool rooms) {
    float2 ray = p * float2(u.size.x / u.size.y, 1);
    float2 origin = rooms ? float2(0.21 * sin(t * 0.55), 0.1 * cos(t * 0.37)) : float2(0);
    float2 sides = float2(0.56, 0.35);
    float2 wallDepth = (sides - select(-origin, origin, ray >= 0)) / max(abs(ray), float2(0.001));
    bool xWall = wallDepth.x < wallDepth.y;
    float z = min(wallDepth.x, wallDepth.y);
    float travel = t * (rooms ? 0.72 : 0.47) + kick * 0.23;
    if (rooms) {
        float end = 1.1 - fract(travel * 0.68) * 0.82;
        float2 endUV = (origin + ray * end) / sides * 0.5 + 0.5;
        if (z > end && (abs(endUV.x - 0.5) > 0.18 || endUV.y < 0.28)) {
            return ooImage(endUV, image, u) * float4(0.83, 0.88, 0.98, 1);
        }
    }
    float2 wall = origin + ray * z;
    float2 uv = float2(fract(z * 0.47 + travel), (xWall ? wall.y / sides.y : wall.x / sides.x) * 0.5 + 0.5);
    float4 color = ooImage(uv, image, u);
    color.rgb *= (xWall ? 0.9 : 0.69) * (0.34 + 0.66 / (1 + z * 0.37));
    return color + float4(u.palette[0].rgb * (0.2 / (1 + z)), 0);
}

float4 ooTerrain(float2 uv, float t, float kick, texture2d<float> image, constant OOMedia &u) {
    float horizon = 0.28 - 0.045 * kick;
    if (uv.y < horizon) {
        return float4(ooRamp(u.palette, 0.12 + uv.y * 0.9) * (0.7 + 0.2 * kick), 1);
    }
    float depth = 0.24 / max(0.045, uv.y - horizon);
    float2 plane = float2((uv.x - 0.5) * depth, depth - t * 0.42);
    float height = ooLuma(ooImage(fract(plane), image, u).rgb);
    plane.y += (height - 0.45) * (0.35 + kick * 0.25) * u.amount * depth;
    float4 surface = ooImage(fract(plane), image, u);
    float slope = ooLuma(ooImage(fract(plane + float2(0.025, 0.04)), image, u).rgb) - height;
    float fog = clamp(depth * 0.085, 0.0, 0.88);
    surface.rgb = mix(surface.rgb * clamp(0.85 + height * 0.57 + slope, 0.4, 1.45),
                      u.palette[1].rgb, fog);
    return surface;
}

float4 ooMosh(float2 uv, float t, texture2d_array<float> history, texture2d<float> image,
               constant OOMedia &u) {
    float2 blocks = float2(38, 22);
    float2 cell = floor(uv * blocks);
    float2 anchor = (cell + 0.5) / blocks;
    uint age = uint(2 + u.kick * 5 + u.amount * 3);
    if (u.historyCount > 1) {
        float current = ooLuma(ooImage(anchor, image, u).rgb);
        float2 vector = 0;
        float error = abs(current - ooLuma(ooHistory(anchor, age, history, image, u).rgb));
        const float2 offsets[] = { float2(-1, 0), float2(1, 0), float2(0, -1), float2(0, 1) };
        for (uint i = 0; i < 4; ++i) {
            float2 offset = offsets[i] / blocks;
            float candidate = abs(current - ooLuma(ooHistory(anchor + offset, age, history, image, u).rgb));
            if (candidate + 0.012 < error) { error = candidate; vector = offset; }
        }
        float dropout = step(0.55 - u.kick * 0.28, ooHash(cell + floor(t * 5)));
        return mix(ooImage(uv, image, u), ooHistory(uv + vector * (1 + 4 * u.kick), age, history, image, u),
                   dropout * (0.68 + 0.3 * u.kick));
    }
    float shift = (ooHash(cell + floor(t * 6)) - 0.5) * (0.05 + u.kick * 0.1);
    return ooImage(clamp(uv + float2(shift, 0), 0.0, 1.0), image, u);
}

float4 ooCanvasEffect(float2 uv, float4 dry, texture2d<float> image, texture2d_array<float> history,
                      texture2d<float> sorted, constant OOMedia &u) {
    float2 p = uv - 0.5;
    float aspect = u.size.x / u.size.y;
    float2 q = p * float2(aspect, 1);
    float t = u.time * u.speed, kick = u.kick, amount = u.amount;
    float drive = (0.15 + 0.85 * amount) * (1 + 0.55 * kick);
    switch (u.mode) {
        case 1: {
            float2 flow = float2(ooNoise(uv * 6 + float2(t * 0.45, 5)),
                                 ooNoise(uv * 6 + float2(8, -t * 0.38))) - 0.5;
            flow += sin(p.yx * 13 + flow * 5 + t) * 0.2;
            return ooImage(clamp(uv + flow * drive * 0.32, 0.0, 1.0), image, u);
        }
        case 2: {
            float radius = max(length(q), 0.002);
            float a = atan2(q.y, q.x) / (2 * ooPi);
            float winding = log2(radius) * 0.82 + a + t * 0.14 + kick * 0.18;
            float zoom = exp2(fract(winding) - 1);
            return ooImage(0.5 + ooRotate(q / radius, -winding * 1.6) * zoom * 0.47, image, u);
        }
        case 3: {
            float r = max(max(abs(p.x), abs(p.y)) * 2, 0.0001);
            float depth = -log2(r) / (0.36 + amount * 0.28) + t * 0.82 + kick * 0.44;
            float frame = fract(depth);
            float2 inside = ooRotate(p / r, 0.08 * floor(depth)) * mix(0.34, 1.0, frame) + 0.5;
            float4 color = ooImage(inside, image, u);
            color.rgb = mix(color.rgb, u.palette[2].rgb, smoothstep(0.89, 1.0, frame) * 0.78);
            return color;
        }
        case 4: return ooCorridor(p, t, kick, image, u, false);
        case 5: return ooCorridor(p, t, kick, image, u, true);
        case 6: {
            float radius = 0.36 + 0.06 * kick;
            float2 n = q / radius;
            float r = dot(n, n);
            if (r > 1) return float4(ooField(uv, t * 0.3, kick, u.palette).rgb * 0.24, 1);
            float z = sqrt(max(0.0, 1 - r));
            float2 map = float2(fract(0.5 + atan2(n.x, z) / (2 * ooPi) + t * 0.042),
                                0.5 + asin(clamp(n.y, -1.0, 1.0)) / ooPi);
            float4 color = ooImage(map, image, u);
            color.rgb *= 0.32 + 0.76 * max(0.0, dot(float3(n, z), normalize(float3(-0.5 + kick, -0.47, 1))));
            return color;
        }
        case 7: {
            float2 grid = float2(6, 4);
            float2 tiled = uv * grid;
            float2 cell = floor(tiled);
            float2 panel = fract(tiled);
            uint age = uint(cell.x + 2 * cell.y + kick * 4);
            float4 color = ooHistory((panel - 0.5) * (1 - kick * 0.09) + 0.5, age, history, image, u);
            float border = min(min(panel.x, panel.y), min(1 - panel.x, 1 - panel.y));
            return mix(float4(u.palette[0].rgb * 0.35, 1), color, smoothstep(0.015, 0.037, border));
        }
        case 8: {
            float2 flow = uv;
            for (uint i = 0; i < 3; ++i) {
                float viscosity = sin(flow.x * 15 + sin(flow.y * 9 + t * 0.65) * 1.7);
                flow -= float2(0.011 * sin(flow.y * 12 - t), 0.036 + 0.027 * viscosity) * drive;
            }
            flow = clamp(flow, 0.0, 1.0);
            return mix(ooImage(flow, image, u), ooHistory(flow, uint(2 + kick * 3), history, image, u),
                       0.27 + kick * 0.2);
        }
        case 9: {
            float2 grid = q * (7 + amount * 10);
            float2 cell = floor(grid);
            float2 position = fract(grid);
            float best = 10, second = 10;
            float2 shard = 0;
            for (int y = -1; y <= 1; ++y) {
                for (int x = -1; x <= 1; ++x) {
                    float2 offset = float2(x, y);
                    float2 seed = cell + offset;
                    float2 center = offset + float2(ooHash(seed), ooHash(seed + 9.2)) * 0.74 + 0.13;
                    float2 delta = center - position;
                    float d = dot(delta, delta);
                    if (d < best) { second = best; best = d; shard = center + cell; }
                    else { second = min(second, d); }
                }
            }
            float2 shift = float2(ooHash(shard), ooHash(shard + 3.8)) - 0.5;
            float4 color = ooImage(clamp(uv + shift * (0.08 + kick * 0.14) * amount, 0.0, 1.0), image, u);
            color.rgb *= mix(0.36, 1.0, smoothstep(0.01, 0.075 + kick * 0.09, second - best));
            return color;
        }
        case 10: {
            float line = floor(uv.y * 39);
            float tear = (ooHash(float2(line, floor(t * 11))) - 0.5) * drive * 0.24;
            float4 middle = ooImage(uv + float2(tear * 0.28, 0), image, u);
            middle.r = ooImage(clamp(uv + float2(tear, 0), 0.0, 1.0), image, u).r;
            middle.b = ooImage(clamp(uv - float2(tear, 0), 0.0, 1.0), image, u).b;
            return middle;
        }
        case 11: return ooTerrain(uv, t, kick, image, u);
        case 12: {
            float2 delta = 3.0 / u.size;
            float center = ooLuma(dry.rgb);
            float2 gradient = float2(ooLuma(ooImage(uv + float2(delta.x, 0), image, u).rgb) - center,
                                     ooLuma(ooImage(uv + float2(0, delta.y), image, u).rgb) - center);
            float contour = cos(center * 60 - t * 2 - kick * 2);
            float4 color = ooImage(uv + gradient.yx * float2(-1, 1) * drive * 0.062, image, u);
            color.rgb += u.palette[3].rgb * smoothstep(0.6, 1.0, contour) * (0.08 + min(length(gradient) * 4, 0.33));
            return color;
        }
        case 13: return ooMosh(uv, t, history, image, u);
        case 14: {
            float4 color = u.hasSorted != 0 ? sorted.sample(ooSampler, uv) : dry;
            float band = step(0.18, sin(uv.y * 82 - t * 0.8) + kick * 0.64);
            return mix(dry, color, 0.35 + 0.65 * band);
        }
        case 15: {
            float slit = floor(uv.x * 46) / 46;
            uint age = uint((0.5 + 0.5 * sin(slit * 3.8 - t * 0.7 + kick * 2)) * 11);
            float2 sampleUV = float2(slit + 0.012 * kick, uv.y);
            return ooHistory(sampleUV, age, history, image, u);
        }
        case 16: {
            float levels = 8 - amount * 4 - kick * 1.5;
            float2 d = (1 + kick * 2) / u.size;
            float edge = abs(ooLuma(ooImage(uv + float2(d.x, 0), image, u).rgb) - ooLuma(dry.rgb))
                       + abs(ooLuma(ooImage(uv + float2(0, d.y), image, u).rgb) - ooLuma(dry.rgb));
            return float4(floor(dry.rgb * levels + 0.35) / levels * (1 - smoothstep(0.06, 0.26, edge)), dry.a);
        }
        case 17: {
            float pivot = 0.72 - amount * 0.27 - kick * 0.13;
            return float4(select(dry.rgb, 1.0 - dry.rgb, dry.rgb > pivot), dry.a);
        }
        case 18: {
            float2 cells = ooRotate(q, 0.31 + kick * 0.16) * (63 - amount * 28 - kick * 7);
            float dotRadius = sqrt(max(0.0, ooLuma(dry.rgb))) * 0.6;
            float ink = 1 - smoothstep(dotRadius - 0.03, dotRadius + 0.045, length(fract(cells) - 0.5));
            return float4(mix(u.palette[0].rgb * 0.24, dry.rgb * 1.19, ink), dry.a);
        }
        case 19: {
            float row = floor(uv.y * 25);
            float tear = ooHash(float2(row, floor(t * 9)));
            float2 shift = float2(step(0.82 - kick * 0.18, tear) * (tear - 0.75) * drive, 0);
            float4 color = ooImage(clamp(uv + shift, 0.0, 1.0), image, u);
            color.b = ooImage(clamp(uv + shift - float2(0.007, 0), 0.0, 1.0), image, u).b;
            float noise = ooHash(floor(uv * u.size) + floor(t * 30)) - 0.5;
            color.rgb = color.rgb * (0.88 + 0.12 * sin(uv.y * u.size.y * 1.7)) + (0.1 + kick * 0.11) * noise;
            return color;
        }
        case 20: {
            float segments = 3 + floor(amount * 8);
            float wedge = 2 * ooPi / segments;
            float a = abs(fract((atan2(q.y, q.x) + t * 0.13 + kick * 0.26) / wedge + 0.5) - 0.5) * wedge;
            float2 reflected = float2(cos(a) / aspect, sin(a)) * length(q);
            return ooImage(clamp(0.5 + reflected, 0.0, 1.0), image, u);
        }
        default: return dry;
    }
}

fragment float4 ooCanvas(OOAssetRaster in [[stage_in]], constant OOMedia &u [[buffer(0)]],
                         texture2d<float> image [[texture(0)]], texture2d_array<float> history [[texture(1)]],
                         texture2d<float> sorted [[texture(2)]]) {
    float2 uv = (in.uv - 0.5) * (1 - u.kick * 0.105) + 0.5;
    float4 dry = ooImage(uv, image, u);
    dry.rgb *= 1 + u.kick * 0.085;
    if (u.mode == 0 || u.wet == 0 || u.swipe == 1 || u.amount == 0 || in.uv.x < u.swipe) return dry;
    float4 wet = ooCanvasEffect(uv, dry, image, history, sorted, u);
    return mix(dry, wet, u.wet * min(1.0, u.amount * 1.55));
}
"""

let mediaFilterMSL = """
float ooBayer(uint2 p) {
    uint x = p.x & 3, y = p.y & 3;
    uint a = ((x ^ y) & 1) * 2 + (y & 1);
    uint b = (((x ^ y) >> 1) & 1) * 2 + ((y >> 1) & 1);
    return (float(4 * a + b) + 0.5) / 16;
}

float ooGlyph(float2 cell, uint mask) {
    uint2 bit = uint2(clamp(floor(cell * float2(3, 5)), 0.0, float2(2, 4)));
    return float((mask >> (bit.x + bit.y * 3)) & 1);
}

float4 ooFilter(float2 uv, float4 dry, texture2d<float> image, constant OOMedia &u) {
    float amount = u.amount, kick = u.kick, t = u.time * u.speed;
    float luma = max(0.0, ooLuma(dry.rgb));
    float2 pixel = uv * u.size;
    float2 stepUV = (1.1 + 1.6 * kick) / u.size;
    float2 cell = float2(1);
    float2 cellUV = uv;
    float2 local = 0;
    if (u.mode == 0 || u.mode == 3 || (u.mode >= 11 && u.mode <= 15)) {
        float pitch = (4 + amount * 20) * (1 + kick * 0.31) * (u.size.y / 720) + 1;
        float2 dimensions = u.mode == 0 || u.mode == 15 ? float2(pitch * 0.7, pitch) : float2(pitch);
        cell = floor(pixel / dimensions);
        cellUV = (cell + 0.5) * dimensions / u.size;
        local = fract(pixel / dimensions);
    }
    switch (u.mode) {
        case 0: {
            const uint glyphs[] = { 0u, 8192u, 8336u, 10400u, 10922u, 14830u, 24573u, 32767u };
            float4 tile = ooImage(cellUV, image, u);
            uint level = uint(clamp(floor(ooLuma(tile.rgb) * 8.0 + kick), 0.0, 7.0));
            float ink = ooGlyph(local, glyphs[level]);
            return float4(mix(u.palette[0].rgb * 0.19, mix(tile.rgb, u.palette[4].rgb, 0.45), ink), tile.a);
        }
        case 1: {
            float threshold = ooBayer(uint2(pixel / (1 + amount * 3 + kick * 2)));
            float levels = 5 - amount * 2;
            return float4(floor(max(0.0, dry.rgb) * levels + threshold) / levels, dry.a);
        }
        case 2: {
            float value = step(0.44 + amount * 0.18 - kick * 0.18, luma);
            return float4(mix(float3(0.022), float3(0.93), value), dry.a);
        }
        case 3: {
            float4 tile = ooImage(cellUV, image, u);
            float index = min(2.0, floor(local.x * 3));
            float glow = 1 - smoothstep(0.25, 0.51, length(float2(fract(local.x * 3), local.y) - 0.5));
            float3 mask = 1 - step(0.5, abs(float3(0, 1, 2) - index));
            return float4(tile.rgb * (0.19 + glow * (0.76 + mask * 1.35)), tile.a);
        }
        case 4: {
            float2 p = uv - 0.5;
            float2 curve = p * (1 + dot(p, p) * (0.12 + amount * 0.36 + kick * 0.46)) + 0.5;
            float4 tube = ooImage(curve, image, u);
            float line = 0.81 + 0.19 * sin(pixel.y * (1.9 - kick * 0.4));
            float scan = 0.9 + 0.1 * sin(uv.y * 24 - t * 4);
            tube.rgb *= line * scan * clamp(1.13 - dot(p, p) * 1.6, 0.25, 1.0);
            return tube;
        }
        case 5: {
            float heat = saturate(luma * (0.83 + amount * 0.53) + kick * 0.16);
            float3 cold = mix(float3(0.06, 0.03, 0.22), float3(0.83, 0.02, 0.42), smoothstep(0.0, 0.45, heat));
            float3 warm = mix(float3(0.89, 0.1, 0.14), float3(1, 0.94, 0.35), smoothstep(0.4, 0.94, heat));
            return float4(mix(cold, warm, smoothstep(0.3, 0.65, heat)), dry.a);
        }
        case 6: {
            float2 p = (uv - 0.5) * float2(1.36, 1);
            float vignette = 1 - smoothstep(0.24, 0.74, length(p));
            float grain = ooHash(floor(pixel * 0.56) + floor(t * 24)) - 0.5;
            float value = sqrt(luma) * (0.76 + kick * 0.35) + grain * (0.1 + amount * 0.12);
            return float4(float3(0.10, 0.91, 0.38) * max(0.024, value) * (0.29 + 0.71 * vignette), dry.a);
        }
        case 7:
        case 9:
        case 10: {
            float dx = ooLuma(ooImage(uv + float2(stepUV.x, 0), image, u).rgb)
                     - ooLuma(ooImage(uv - float2(stepUV.x, 0), image, u).rgb);
            float dy = ooLuma(ooImage(uv + float2(0, stepUV.y), image, u).rgb)
                     - ooLuma(ooImage(uv - float2(0, stepUV.y), image, u).rgb);
            float edge = length(float2(dx, dy));
            if (u.mode == 7) return float4(u.palette[0].rgb * 0.27 + u.palette[4].rgb * saturate(edge * (2 + 6 * amount)), dry.a);
            if (u.mode == 9) {
                float mirror = 0.5 + 0.5 * cos(luma * 14 + (dx - dy) * 6 + uv.y * 5 + kick * 1.3);
                return float4(mix(float3(0.11, 0.16, 0.24), float3(0.98, 0.92, 0.85), mirror)
                              * (0.62 + 0.4 * luma), dry.a);
            }
            float hue = 0.5 + 0.5 * sin(luma * 9 + uv.y * 8 + uv.x * 5 + t + kick * 2);
            float line = 0.8 + 0.2 * cos(pixel.y * 1.7 - t);
            return float4(ooRamp(u.palette, hue) * (0.21 + 0.56 * luma + saturate(edge * 4) * 0.48) * line, dry.a);
        }
        case 8: {
            float tone = smoothstep(0.04, 0.93 - amount * 0.1, luma * (1 + 0.34 * kick));
            return float4(mix(u.palette[0].rgb * 0.68, u.palette[4].rgb, tone), dry.a);
        }
        case 11: return ooImage(cellUV, image, u);
        case 12: {
            float2 prism = (local - 0.5) * (0.009 + amount * 0.015 + kick * 0.023);
            float4 color = ooImage(uv + prism, image, u);
            color.r = ooImage(uv + prism * 1.45, image, u).r;
            color.b = ooImage(uv + prism * 0.46, image, u).b;
            float rim = smoothstep(0.36, 0.5, max(abs(local.x - 0.5), abs(local.y - 0.5)));
            color.rgb += rim * 0.13 * u.palette[4].rgb;
            return color;
        }
        case 13: {
            float4 tile = ooImage(cellUV, image, u);
            float height = 0.34 + saturate(ooLuma(tile.rgb)) * (0.48 + kick * 0.15);
            float2 p = abs(local - 0.5);
            float top = 1 - smoothstep(0.0, 0.05, p.x + p.y * 1.24 - height * 0.61);
            float side = (1 - smoothstep(height * 0.37, height * 0.43, p.x)) * step(0.25, local.y);
            float light = mix(0.39 + 0.24 * step(0.5, local.x), 1.16, top);
            return float4(mix(u.palette[0].rgb * 0.21, tile.rgb * light, max(top, side)), tile.a);
        }
        case 14: {
            float4 tile = ooImage(cellUV, image, u);
            float radius = 0.24 + sqrt(max(0.0, ooLuma(tile.rgb))) * (0.31 + 0.12 * kick);
            float disc = 1 - smoothstep(radius - 0.11, radius + 0.06, length(local - 0.5));
            return float4(mix(dry.rgb * 0.29, tile.rgb * 1.22, disc), mix(dry.a, tile.a, disc));
        }
        case 15: {
            float column = ooHash(float2(cell.x, 7));
            float falling = cell.y - floor(t * (6 + column * 12) + kick * 5 + column * 31);
            float trail = pow(1 - fract(falling / (9 + column * 9)), 2.2);
            uint mask = uint(ooHash(float2(cell.x + falling, cell.y)) * 32768);
            float ink = ooGlyph(local, mask);
            float4 tile = ooImage(cellUV, image, u);
            return float4(dry.rgb * 0.22 + float3(0.17, 0.95, 0.44) * ink * trail
                          * (0.3 + ooLuma(tile.rgb) * 0.82), dry.a);
        }
        case 16: {
            float2 q = uv * 5 + float2(t * 0.17, -t * 0.38);
            float billow = ooNoise(q + ooNoise(q * 0.71) * 2) * 0.68 + ooNoise(q * 2.16) * 0.32;
            float plume = smoothstep(0.22, 0.78, billow + kick * 0.12) * amount;
            float4 behind = ooImage(uv + (billow - 0.5) * (0.032 + kick * 0.04), image, u);
            return float4(mix(behind.rgb, ooRamp(u.palette, 0.2 + billow * 0.62), plume * 0.81), behind.a);
        }
        default: return dry;
    }
}

fragment float4 ooCanvasFilter(OOAssetRaster in [[stage_in]], constant OOMedia &u [[buffer(0)]],
                               texture2d<float> image [[texture(0)]]) {
    float2 uv = (in.uv - 0.5) * (1 - u.kick * 0.07) + 0.5;
    float4 dry = ooImage(uv, image, u);
    if (u.wet == 0) return dry;
    float4 effect = ooFilter(uv, dry, image, u);
    effect.rgb *= 1 + u.kick * 0.07;
    return mix(dry, effect, u.wet);
}

fragment float4 ooDeckSplit(OOAssetRaster in [[stage_in]], constant OOMedia &u [[buffer(0)]],
                            texture2d<float> deckA [[texture(0)]], texture2d<float> deckB [[texture(1)]]) {
    float kick = u.kick * u.amount;
    float2 uv = (in.uv - 0.5) * (1 - kick * 0.16) + 0.5;
    // A single loaded deck holds the screen as the empty side becomes audible.
    float punch = 1 + kick * 0.18;
    if (u.hasSecondary == 0 && u.hasSource != 0) { float4 c = ooImage(uv, deckA, u); return float4(c.rgb * punch, c.a); }
    if (u.hasSource == 0 && u.hasSecondary != 0) { float4 c = ooImage(uv, deckB, u, true); return float4(c.rgb * punch, c.a); }
    float4 mixed = mix(ooImage(uv, deckA, u), ooImage(uv, deckB, u, true), u.deckMix);
    // Kick punch: brightness lift as well as zoom, so flat media still visibly hits.
    return float4(mixed.rgb * (1 + kick * 0.18), mixed.a);
}
"""

let canvasFXMixMSL = """
fragment float4 ooCanvasFXMix(OOAssetRaster in [[stage_in]], constant float &wet [[buffer(0)]],
                              texture2d<float> dryFrame [[texture(0)]], texture2d<float> wetFrame [[texture(1)]]) {
    return mix(dryFrame.sample(ooSampler, in.uv), wetFrame.sample(ooSampler, in.uv), wet);
}
"""
