extension W4bShaders {
    static let procedural = #"""
    fragment float4 w4b_present(W4bVertex in [[stage_in]], texture2d<float> image [[texture(0)]]) {
        return image.sample(w4b_linear, in.uv);
    }

    float w4b_noise(float2 p) {
        int2 cell = int2(floor(p));
        uint base = uint(cell.x) * 1973u + uint(cell.y) * 9277u;
        float2 w = fract(p);
        w = w * w * (3 - 2 * w);
        return mix(mix(w4b_rand(base), w4b_rand(base + 1973u), w.x),
                   mix(w4b_rand(base + 9277u), w4b_rand(base + 11250u), w.x), w.y);
    }

    float w4b_fbm(float2 p, int octaves) {
        float sum = 0, weight = 0.55f;
        for (int i = 0; i < octaves; ++i) {
            sum += weight * w4b_noise(p);
            p = float2(1.59f * p.x - 1.25f * p.y, 1.25f * p.x + 1.59f * p.y) + 13.7f;
            weight *= 0.49f;
        }
        return sum;
    }

    fragment float4 w4b_smoke(W4bVertex in [[stage_in]], constant W4bFrame& f [[buffer(0)]]) {
        float t = f.motion.x;
        float2 p = w4b_plane(in.uv, f);
        float2 v = p * (2.3f + 1.6f * f.knobs.y) + float2(0.07f * t, -0.14f * t);
        int octaves = 2 + int(round(3 * f.motion.w * f.knobs.y));
        float2 q = float2(w4b_fbm(v + float2(0, -0.24f * t), octaves),
                          w4b_fbm(v + float2(9.3f, 2.2f), octaves)) - 0.5f;
        float expansion = exp(-1.1f * dot(p, p)) * f.audio.x;
        float warp = 1.6f + 4 * f.knobs.x + 4.1f * f.audio.z;
        float cloud = w4b_fbm(v + warp * q + p * (expansion * 1.8f), octaves + 1);
        float density = smoothstep(0.20f, 0.77f, cloud + 0.30f * f.knobs.w);
        float filament = exp(-16 * abs(cloud - 0.53f)) * density;
        float3 color = mix(f.p0.rgb, w4b_palette(f, 0.18f + 0.79f * density), density * 0.86f);
        color += f.p4.rgb * filament * (0.09f + expansion * (0.18f + 0.72f * f.trim.x));
        return w4b_output(color * (0.7f + 0.3f * (1 - smoothstep(0.0f, 1.95f, length(p)))));
    }

    struct W4bDistance { float dist; float orbit; };

    W4bDistance w4b_bulb_distance(float3 p, float power, int iterations) {
        float3 z = p;
        float derivative = 1, r = 0, trap = 2;
        for (int j = 0; j < iterations; ++j) {
            r = max(length(z), 0.00012f);
            trap = min(trap, abs(z.z));
            if (r > 2.1f) break;
            float theta = acos(clamp(z.z / r, -1.0f, 1.0f)) * power;
            float phi = atan2(z.y, z.x) * power;
            float radius = powr(r, power - 1);
            derivative = radius * power * derivative + 1;
            float azimuth, polar;
            float sinPhi = sincos(phi, azimuth);
            float sinTheta = sincos(theta, polar);
            z = p + radius * r * float3(sinTheta * azimuth, sinTheta * sinPhi, polar);
        }
        return { 0.5f * log(r) * r / max(derivative, 1.0f), trap };
    }

    W4bDistance w4b_lattice_distance(float3 p, float fold, float scale, int iterations) {
        float3 z = p;
        float derivative = 1, trap = 3;
        for (int j = 0; j < iterations; ++j) {
            z = 2 * clamp(z, -fold, fold) - z;
            float r2 = dot(z, z);
            float sphere = clamp(0.88f / max(r2, 0.08f), 1.0f, 3.7f);
            z = scale * sphere * z + p;
            derivative = abs(scale) * sphere * derivative + 1;
            trap = min(trap, length(z.xy));
        }
        return { (length(z) - 0.68f) / derivative, trap };
    }

    float3 w4b_camera_ray(float2 uv, float3 camera) {
        float3 forward = normalize(-camera);
        float3 right = normalize(cross(float3(0, 1, 0), forward));
        float3 up = cross(forward, right);
        return normalize(forward + uv.x * right - uv.y * up);
    }

    float2 w4b_sphere_bounds(float3 camera, float3 ray, float radius) {
        float b = dot(camera, ray);
        float root = b * b - dot(camera, camera) + radius * radius;
        if (root <= 0) return float2(1, 0);
        float distance = sqrt(root);
        return float2(max(0.0f, -b - distance), -b + distance);
    }

    W4bDistance w4b_fractal_distance(float3 p, bool bulb, float shape, float scale, int iterations) {
        return bulb ? w4b_bulb_distance(p, shape, iterations)
                    : w4b_lattice_distance(p, shape, scale, iterations);
    }

    float4 w4b_ray_fractal(float2 uv, constant W4bFrame& f, bool bulb) {
        float2 p = w4b_plane(uv, f) * (bulb ? 0.49f : 0.61f);
        float angle = f.motion.x * (bulb ? 0.23f : 0.31f) + 0.55f;
        float tilt = bulb ? (f.trim.y - 0.5f) * 1.2f : 0.29f;
        float3 camera = float3(sin(angle) * cos(tilt), sin(tilt), cos(angle) * cos(tilt))
                      * (bulb ? 3.55f : 4.05f);
        float3 ray = w4b_camera_ray(p, camera);
        float2 bounds = w4b_sphere_bounds(camera, ray, bulb ? 1.48f : 2.30f);
        float shape = bulb ? clamp(3.1f + 6.2f * f.knobs.x + 2.0f * f.detail.w, 2.3f, 11.6f)
                           : 0.75f + 0.45f * f.knobs.x + 0.15f * f.audio.x;
        float scale = -(1.65f + 0.42f * f.knobs.w + 0.28f * f.detail.w);
        int iterations = 3 + int(round(3 * f.knobs.y * f.motion.w));
        int steps = 24 + int(round(19 * f.motion.w));
        float travel = bounds.x, closest = 4;
        float3 color = f.p0.rgb * (0.8f + 0.5f * exp(-2.2f * dot(p, p)));
        for (int i = 0; i < steps && travel < bounds.y; ++i) {
            float3 point = camera + ray * travel;
            W4bDistance estimate = w4b_fractal_distance(point, bulb, shape, scale, iterations);
            float epsilon = (0.0011f + 0.0012f * (1 - f.motion.w)) * travel;
            closest = min(closest, estimate.dist);
            if (estimate.dist < epsilon) {
                float3 normal = float3(
                    w4b_fractal_distance(point + float3(epsilon, 0, 0), bulb, shape, scale, iterations).dist,
                    w4b_fractal_distance(point + float3(0, epsilon, 0), bulb, shape, scale, iterations).dist,
                    w4b_fractal_distance(point + float3(0, 0, epsilon), bulb, shape, scale, iterations).dist
                ) - estimate.dist;
                normal /= max(length(normal), 0.00001f);
                float light = saturate(dot(normal, normalize(float3(-0.7f, 1, 0.8f))));
                float rim = 1 - abs(dot(normal, ray));
                float pigment = bulb ? saturate(1.3f * estimate.orbit) :
                                       fract(1.6f * estimate.orbit + 0.37f * f.detail.w);
                color = w4b_palette(f, 0.29f + 0.59f * pigment) * (0.33f + 0.67f * light);
                color += f.p4.rgb * rim * rim * f.trim.z * (0.18f + 0.36f * light);
                return w4b_output(color);
            }
            travel += clamp(estimate.dist * (bulb ? 0.84f : 0.95f), 0.0007f, 0.30f);
        }
        color += f.p1.rgb * exp(-27 * closest) * (0.18f + 0.22f * f.audio.x);
        return w4b_output(color);
    }

    fragment float4 w4b_bulb(W4bVertex in [[stage_in]], constant W4bFrame& f [[buffer(0)]]) {
        return w4b_ray_fractal(in.uv, f, true);
    }

    fragment float4 w4b_lattice(W4bVertex in [[stage_in]], constant W4bFrame& f [[buffer(0)]]) {
        return w4b_ray_fractal(in.uv, f, false);
    }

    fragment float4 w4b_kaleid(W4bVertex in [[stage_in]], constant W4bFrame& f [[buffer(0)]]) {
        float2 p = w4b_plane(in.uv, f);
        float radius = length(p);
        float petals = 5.0f + round(13 * f.knobs.x);
        float sector = w4b_tau / petals;
        float angle = atan2(p.y, p.x) + f.motion.x * 0.14f + 0.32f * f.audio.x * radius;
        angle = abs(fract(angle / sector + 0.5f) - 0.5f) * sector;
        float scale = mix(0.8f, 2.9f, f.trim.x) / (1 + 0.75f * f.audio.y + 0.26f * f.audio.x);
        float2 z = radius * float2(cos(angle), sin(angle)) * scale + float2(0.09f, 0.04f);
        float trap = 3, band = 0;
        int folds = 3 + int(round(5 * f.knobs.y * f.motion.w));
        for (int i = 0; i < folds; ++i) {
            z = abs(z) / clamp(dot(z, z), 0.14f, 5.0f) - float2(0.86f, 0.62f);
            trap = min(trap, abs(z.y + 0.32f * z.x));
            band += exp(-1.7f * abs(length(z) - 0.83f));
        }
        float ink = exp(-trap * mix(9.0f, 36.0f, f.trim.w));
        float glaze = saturate(band / float(folds));
        float3 color = f.p0.rgb + w4b_palette(f, 0.22f + 0.65f * glaze) * (0.16f + 0.76f * ink);
        color += f.p4.rgb * ink * ink * 0.29f * exp(-0.65f * radius);
        return w4b_output(color);
    }

    fragment float4 w4b_dive(W4bVertex in [[stage_in]], constant W4bFrame& f [[buffer(0)]]) {
        float2 p = w4b_plane(in.uv, f);
        float lens = max(0.085f, length(p));
        float angle = atan2(p.y, p.x);
        float walls = 3 + round(7 * f.knobs.x);
        float depth = (2.3f + 0.9f * f.audio.x) / (lens * (0.91f + 0.09f * cos(walls * angle)));
        // Absolute beat integrates tempo changes supplied by the clock.
        float travel = f.tempo.z / 24.0f * (4.0f + round(24.0f * f.knobs.z));
        float spiral = angle / w4b_tau + f.trim.y * 0.18f * depth;
        float z = depth * mix(0.44f, 1.4f, f.knobs.w) + travel;
        float facet = spiral * (walls * 2);
        float ribs = 0, weight = 1;
        int levels = 2 + int(round(4 * f.knobs.y * f.motion.w));
        float distanceAA = min(0.45f, max(fwidth(z), 0.005f));
        for (int i = 0; i < levels; ++i) {
            float edge = abs(fract(z + 0.18f * cos(w4b_tau * facet)) - 0.5f);
            ribs += weight * (1 - smoothstep(0.04f, 0.04f + distanceAA, edge));
            facet *= 2;
            z *= 2;
            distanceAA = min(0.47f, distanceAA * 2);
            weight *= 0.47f;
        }
        float tracks = powr(0.5f + 0.5f * cos(w4b_tau * spiral * walls * 2), 9.0f);
        float fade = smoothstep(0.08f, 0.52f, lens);
        float3 color = f.p0.rgb + fade * (w4b_palette(f, 0.31f + 0.51f * fract(depth * 0.31f))
                     * (0.16f + 0.59f * ribs) + f.p3.rgb * tracks * 0.32f);
        return w4b_output(color);
    }

    float w4b_polygon(float angle, float sides) {
        float stride = w4b_tau / sides;
        return cos((fract(angle / stride + 0.5f) - 0.5f) * stride) / cos(stride * 0.5f);
    }

    fragment float4 w4b_geometry(W4bVertex in [[stage_in]], constant W4bFrame& f [[buffer(0)]]) {
        float2 p = w4b_plane(in.uv, f);
        float rad = length(p);
        float angle = atan2(p.y, p.x);
        float cycle = f.tempo.z + 1.5f * (f.knobs.x - 0.4f);
        float stepIndex = floor(cycle);
        float tween = smoothstep(0.06f, 0.65f, fract(cycle));
        int count = 4 + int(round(f.knobs.w * 11 * (0.55f + 0.45f * f.motion.w)));
        float3 color = f.p0.rgb * (0.85f + 0.26f * exp(-dot(p, p)));
        for (int i = 0; i < count; ++i) {
            float order = float(i + 1) / float(count);
            float alternation = i % 2 == 0 ? 1.0f : -1.0f;
            float a = angle + alternation * (0.13f * f.motion.x + f.trim.y * order * 2)
                    + f.audio.x * order * 0.48f;
            float j = float(i % 3) + stepIndex;
            float k = j - 3 * floor(j / 3);
            float s0 = k < 1 ? w4b_polygon(a, 3) : (k < 2 ? w4b_polygon(a, 4) : 1.0f);
            float s1 = k < 1 ? w4b_polygon(a, 4) : (k < 2 ? 1.0f : w4b_polygon(a, 3));
            float distance = rad * mix(s0, s1, tween) - order * (0.95f + 0.21f * f.audio.x);
            float ink = w4b_line(distance, 0.0015f + 0.012f * f.trim.z, 2.3f * f.resolution.w);
            color += ink * w4b_palette(f, 0.32f + 0.59f * order) * 0.8f;
        }
        float center = exp(-98 * rad * rad);
        return w4b_output(color + f.p3.rgb * center * (0.08f + 0.28f * f.audio.x));
    }

    fragment float4 w4b_rig(W4bVertex in [[stage_in]], constant W4bFrame& f [[buffer(0)]]) {
        float2 p = w4b_plane(in.uv, f);
        float horizon = 0.43f;
        float stageWidth = min(f.resolution.z * 0.92f, 1.68f);
        float2 wall = (p - float2(-stageWidth, -0.41f)) / float2(2 * stageWidth, 0.80f);
        float phase = f.tempo.w;
        float3 color = f.p0.rgb * 0.62f;
        if (all(wall >= 0) && all(wall <= 1)) {
            float stripCount = 17 + round(35 * f.knobs.y);
            float strip = floor(wall.x * stripCount);
            float diode = abs(fract(wall.x * stripCount) - 0.5f);
            float segment = abs(fract(wall.y * 12) - 0.5f);
            float gate = (1 - smoothstep(0.12f, 0.24f, diode)) * (1 - smoothstep(0.34f, 0.49f, segment));
            float chase = 0.5f + 0.5f * sin(0.52f * strip + (phase + 1) * wall.y * 3 - f.motion.x * 2);
            color += w4b_palette(f, 0.31f + 0.56f * chase) * gate * (0.1f + 0.45f * chase);
        }
        if (p.y > horizon) {
            float floorY = p.y - horizon;
            float x = p.x / (0.20f + floorY);
            float seam = w4b_line(fract(x + 0.5f) - 0.5f, 0.009f, 0.028f);
            float panel = w4b_line(fract(1 / (0.16f + floorY)) - 0.5f, 0.02f, 0.045f);
            color += (seam + panel) * f.p1.rgb * 0.095f;
        }
        int fixtures = 4 + int(round(f.knobs.w * 6 * (0.6f + 0.4f * f.motion.w)));
        for (int i = 0; i < fixtures; ++i) {
            float ratio = float(i) / float(fixtures - 1);
            float origin = (2 * ratio - 1) * stageWidth;
            float offset = p.y + 0.72f;
            float pan = sin(f.motion.x * 0.54f + ratio * (4 + phase) + phase)
                      * (0.15f + 0.65f * f.knobs.x) * (1 + 0.45f * f.audio.x);
            float centerX = origin + pan * offset;
            float distance = abs(p.x - centerX);
            float strength = exp(-max(0.0f, offset) * 0.91f) * smoothstep(-0.01f, 0.08f, offset);
            float cone = exp(-distance * distance / max(0.0004f, 0.029f * offset * offset));
            float laser = w4b_line(distance, 0.001f, 3 * f.resolution.w);
            float head = exp(-5100 * dot(p - float2(origin, -0.72f), p - float2(origin, -0.72f)));
            color += w4b_palette(f, 0.32f + 0.56f * fract(ratio + phase * 0.17f))
                   * (head * 0.74f + strength * (cone * (0.08f + 0.42f * f.trim.x)
                   + laser * 0.31f * f.trim.z));
        }
        return w4b_output(color);
    }
    """#
}
