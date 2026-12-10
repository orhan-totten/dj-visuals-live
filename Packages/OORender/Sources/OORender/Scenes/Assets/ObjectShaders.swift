let objectSceneMSL = """
struct OOObject {
    float4 palette[5];
    float2 size;
    float time, speed;
    float scale, tilt, amount, light;
    float kick;
    uint mode;
    float yaw, pitch;
};

struct OOObjectVertex {
    float4 position, normal, center;
};

struct OOObjectRaster {
    float4 position [[position]];
    float3 normal;
    float3 localPosition;
    float3 viewPosition;
};

struct OOObjectDot {
    float4 position [[position]];
    float pointSize [[point_size]];
    float3 color;
};

float3 ooObjectTurn(float3 p, constant OOObject &u) {
    p.xz = ooRotate(p.xz, u.yaw + u.time * u.speed + u.kick * 0.58);
    p.yz = ooRotate(p.yz, u.pitch + u.tilt + 0.16 * sin(u.time * 0.4 * u.speed) - u.kick * 0.27);
    return p;
}

float4 ooObjectProject(float3 p, constant OOObject &u) {
    float distance = 3.35 - p.z;
    float zoom = 2.04 * u.scale * (1 + 0.08 * u.kick);
    float aspect = u.size.x / u.size.y;
    return float4(p.x * zoom / max(1.0, aspect), p.y * zoom * min(1.0, aspect),
                  (distance - 0.5) * 0.99, distance);
}

float3 ooObjectLight(float3 p, float3 n, constant OOObject &u) {
    float3 key = normalize(float3(-0.6 + 1.3 * u.kick, 0.43 + u.kick * 0.28, 0.9));
    float3 view = normalize(float3(0, 0, 3.35) - p);
    float diffuse = saturate(dot(n, key));
    float specular = pow(saturate(dot(n, normalize(key + view))), 18);
    float rim = pow(1 - saturate(dot(n, view)), 2.6);
    return mix(u.palette[1].rgb, u.palette[3].rgb, diffuse) * (0.42 + 0.75 * diffuse * u.light)
           + u.palette[4].rgb * specular * (0.1 + u.light * 0.44)
           + u.palette[2].rgb * rim * 0.22;
}

OOObjectRaster ooObjectGeometry(float3 p, float3 n, float3 local, constant OOObject &u) {
    float3 turned = ooObjectTurn(p, u);
    return { ooObjectProject(turned, u), ooObjectTurn(n, u), local, turned };
}

fragment float4 ooObjectBackdrop(OOAssetRaster in [[stage_in]], constant OOObject &u [[buffer(0)]]) {
    float2 p = (in.uv - 0.5) * float2(u.size.x / u.size.y, 1);
    float halo = exp(-dot(p, p) * (8.5 - u.kick * 2.3));
    float3 backdrop = float3(0.012, 0.018, 0.029) + u.palette[0].rgb * 0.17
                      + u.palette[1].rgb * halo * (0.16 + u.kick * 0.085);
    return float4(backdrop, 1);
}

vertex OOObjectRaster ooObjectVertex(uint id [[vertex_id]], constant OOObject &u [[buffer(0)]],
                                     const device OOObjectVertex *vertices [[buffer(1)]]) {
    OOObjectVertex sample = vertices[id];
    float3 p = sample.position.xyz;
    if (u.mode == 1) {
        float3 center = sample.center.xyz;
        float seed = ooHash(center.xy + center.z * 7.1);
        float explode = (0.07 + 0.29 * u.kick) * u.amount * (0.52 + seed);
        float3 point = p - center;
        point.xz = ooRotate(point.xz, (seed - 0.5) * (0.34 + u.kick) * u.amount);
        p = center * (1 + explode) + point * (1 - 0.24 * u.amount);
    }
    return ooObjectGeometry(p, sample.normal.xyz, sample.position.xyz, u);
}

vertex OOObjectDot ooObjectDust(uint id [[vertex_id]], constant OOObject &u [[buffer(0)]],
                                const device OOObjectVertex *points [[buffer(1)]]) {
    OOObjectVertex point = points[id];
    float seed = ooHash(float2(id, id * 0.12));
    float billow = (0.05 + seed * 0.12) * u.amount + seed * u.kick * 0.4;
    float3 p = point.position.xyz * (1 + billow);
    p += point.normal.xyz * sin(u.time * 1.3 + seed * 24) * billow * 0.6;
    OOObjectRaster geom = ooObjectGeometry(p, point.normal.xyz, point.position.xyz, u);
    float size = (2.2 + seed * 3.2 + u.kick * 3.4) * u.size.y / 1080;
    float3 light = ooObjectLight(geom.viewPosition, geom.normal, u);
    return { geom.position, clamp(size, 1.0, 24.0), light * (0.9 + seed * 0.6) };
}

fragment float4 ooObjectPoint(OOObjectDot in [[stage_in]], float2 uv [[point_coord]]) {
    float r = length(uv - 0.5);
    if (r > 0.5) discard_fragment();
    return float4(in.color * (0.6 + 0.55 * (1 - 2 * r)), 1);
}

vertex OOObjectRaster ooObjectVoxel(uint id [[vertex_id]], uint instance [[instance_id]],
                                    constant OOObject &u [[buffer(0)]],
                                    const device float4 *voxels [[buffer(1)]]) {
    const float2 corners[] = { float2(-1, -1), float2(1, -1), float2(-1, 1),
                              float2(-1, 1), float2(1, -1), float2(1, 1) };
    uint face = id / 6;
    uint axis = face / 2;
    float3 normal = 0, offset = 0;
    normal[axis] = (face & 1) != 0 ? -1 : 1;
    offset[axis] = normal[axis];
    offset[(axis + 1) % 3] = corners[id % 6].x;
    offset[(axis + 2) % 3] = corners[id % 6].y;
    float3 center = voxels[instance].xyz;
    float width = (0.052 - u.amount * 0.011) * (1 + u.kick * 0.1);
    float3 p = center * (1 + u.kick * u.amount * 0.16) + offset * width;
    return ooObjectGeometry(p, normal, center, u);
}

fragment float4 ooObjectSurface(OOObjectRaster in [[stage_in]], constant OOObject &u [[buffer(0)]],
                                bool front [[front_facing]]) {
    float3 n = in.normal * rsqrt(max(0.00001, dot(in.normal, in.normal)));
    float3 lit = ooObjectLight(in.viewPosition, n, u);
    if (u.mode == 3) {
        float3 view = normalize(float3(0, 0, 3.35) - in.viewPosition);
        float rim = pow(1 - abs(dot(n, view)), 2.1);
        float scan = smoothstep(0.12, 0.68, fract(in.position.y * 0.15 - u.time * 2.5 + u.kick * 0.7));
        float surface = (front ? 0.29 : 0.19) + rim * 0.66 + scan * (0.31 + u.kick * 0.16);
        return float4(mix(u.palette[1].rgb, u.palette[2].rgb, rim) * surface
                      + u.palette[4].rgb * pow(rim, 5) * 0.4, 1);
    }
    if (u.mode == 4) {
        float slab = fract((in.localPosition.y + 1) * (6 + u.amount * 9) - u.kick * 0.36);
        if (slab > 0.87 - u.amount * 0.32 - u.kick * 0.12) discard_fragment();
        lit += u.palette[4].rgb * (1 - smoothstep(0.0, 0.075, slab)) * 0.28;
    }
    return float4(lit, 1);
}

struct OOObjectLayer {
    float4 rect;     // centre x, y and size w, h, in top-left UV
    float opacity;
};

struct OOObjectLayerRaster {
    float4 position [[position]];
    float2 uv;
};

vertex OOObjectLayerRaster ooObjectLayerVertex(uint id [[vertex_id]], constant OOObjectLayer &layer [[buffer(0)]]) {
    float2 corner = float2(id & 1, id >> 1);
    float2 uv = layer.rect.xy + (corner - 0.5) * layer.rect.zw;
    return { float4(uv.x * 2 - 1, 1 - uv.y * 2, 0.999, 1), corner };
}

fragment float4 ooObjectLayerFragment(OOObjectLayerRaster in [[stage_in]], texture2d<float> image [[texture(0)]],
                                      constant OOObjectLayer &layer [[buffer(0)]]) {
    return image.sample(ooSampler, in.uv) * layer.opacity;
}
"""
