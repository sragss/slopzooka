#include <metal_stdlib>
using namespace metal;

namespace Flow {
struct Vertex {
    float4 position;
    float2 uv;
    float2 pad;
};

float hash(uint x) {
    x ^= x >> 16;
    x *= 0x7feb352du;
    x ^= x >> 15;
    x *= 0x846ca68bu;
    x ^= x >> 16;
    return float(x >> 8) * (1.0f / 16777216.0f);
}

// ABC flow. Each component depends only on the other two coordinates.
// Two octaves warp nearby particles together without a 3D noise texture.
float3 current(float3 p, float t) {
    float3 q = p + t * float3(0.71f, -0.32f, 0.52f);
    return sin(q.zxy) + cos(q.yzx);
}

float4 sampleWake(constant float4 *path, float t) {
    float f = saturate(t) * 15;
    int k = min(int(f), 14);
    return mix(path[k], path[k + 1], f - k);
}

// Five bundles of field lines leave the gas, split around a moving crest,
// then dive back in. The same curves carry the individual drifting sparks.
constant uint bundles = 5;
constant uint strands = 3;
constant uint segments = 96;

float3 corona(float u, uint branch, float t, float power) {
    float seed = float(branch / strands) * 2.39996f;
    float split = float(int(branch % strands) - 1);
    float phase = seed + t * (0.78f + 0.19f * sin(seed));
    float rise = sin(u * M_PI_F);
    float wind = 9*u - 1.5f*t + seed;
    float angle = phase + (u - 0.5f)*(3.3f + 1.2f*sin(seed + t*0.38f));
    float tilt = 0.98f * sin(seed * 1.9f + 0.32f * t);
    float3 equator = float3(cos(angle), sin(angle) * cos(tilt), sin(angle) * sin(tilt));
    float3 pole = float3(0, -sin(tilt), cos(tilt));
    float lift = 0.38f*sin(phase + 4*u) + 0.14f*sin(wind);
    float radius = 0.22f + rise*(0.57f + 0.12f*power + 0.15f*sin(phase + 0.4f*wind));
    float fork = split * rise * (0.045f + 0.052f*sin(wind));
    float3 p = (radius + fork*cos(2*wind)) * normalize(equator + (lift + fork*sin(2*wind))*pole);
    p += 0.053f*current(4*p, 0.63f*t) + 0.012f*current(13*p, t);
    return p + 0.0032f*current(32*p, 1.2f*t);
}

// Trace toward the head center through the same density that lit the gas.
// A strand behind a dense fold fades even when both meshes overlap on screen.
float visibility(texture3d<half, access::sample> source, float3 p, float3x3 rotation, float perspective) {
    constexpr sampler s(coord::normalized, address::clamp_to_zero, filter::linear);
    float3 start = transpose(rotation) * p;
    float3 ray = float3(-perspective*p.xy / max(0.25f, 1 - p.z*perspective), 1);
    float3 step = transpose(rotation) * ray * (max(0.0f, 1 - p.z) / 16);
    float tau = 0;
    for (int k = 0; k < 16; ++k) {
        float3 q = start + step*(float(k) + 0.5f);
        tau += float(source.sample(s, 0.5f*q + 0.5f, level(0)).a);
    }
    return exp(-length(step)*tau);
}

// Invert the field's small displacement to first order at each filament.
float disturb(thread float3 &p, float3 waves, float3 lag, float progress) {
    float r = length(p);
    float3 delta = r - (1.33f*waves - 0.17f);
    float3 strength = smoothstep(0.0f, 0.16f, waves) * (1 - smoothstep(0.78f, 1.0f, waves));
    float wave = dot(strength, exp2(-85*delta*delta));
    float interior = 1 - smoothstep(0.48f, 0.94f, r);
    float a = 1.04f*progress*interior - 0.15f*wave;
    p.xy = p.xy*cos(a) + float2(-p.y,p.x)*sin(a);
    p += (0.071f*wave*p - lag*(0.34f + 0.66f*r))*interior;
    return wave;
}

// Three samples give a shared tangent and a continuous ribbon in stereo.
// The side faces the observer, but the center line has real, varying depth.
void strand(device Vertex *mesh, uint id, float3x3 rotation, float4 clock, float arrival,
            texture3d<half, access::sample> source, float4 pulse, float3 lag) {
    uint branch = id / segments;
    float t = clock.x;
    bool mainLine = branch % strands == 1;
    for (uint end = 0; end < 2; ++end) {
        float u = float(id % segments + end) / segments;
        float3 q = corona(u, branch, t, clock.w);
        float3 before = corona(u - 0.005f, branch, t, clock.w);
        float3 after = corona(u + 0.005f, branch, t, clock.w);
        float wave = disturb(q, pulse.xyz, lag, clock.y);
        disturb(before, pulse.xyz, lag, clock.y);
        disturb(after, pulse.xyz, lag, clock.y);
        float3 p = rotation * q;
        float3 tangent = rotation * (after - before);
        // Differentiate the projected curve. Collapse the side smoothly as the
        // tangent turns end-on instead of normalizing a nearly zero vector.
        float depth = max(0.25f, 1 - p.z*pulse.w);
        float2 screen = tangent.xy + p.xy * (pulse.w*tangent.z/depth);
        float2 side = float2(-screen.y, screen.x) * rsqrt(dot(screen,screen) + 0.018f*dot(tangent,tangent) + 1e-10f);
        float phase = 11*u - 4.1f*t + float(branch / strands)*2.4f;
        float flash = exp2(13*(cos(phase) - 1));
        float glow = 0.5f + 0.5f*sin(phase + sin(21*u + branch - t));
        float fade = smoothstep(0.0f, 0.32f, min(u, 1-u));
        float through = visibility(source, p, rotation, pulse.w);
        float charge = saturate(0.44f*flash + glow*glow*(0.33f + 0.5f*wave) + 0.23f*wave);
        float raw = (0.008f + 0.019f*charge) * fade * (mainLine ? 1 : 0.61f);
        raw *= sqrt(through);
        // Inverse projected radius estimates the angular footprint. Broaden
        // subpixel strands while moving UV toward the translucent cell edge.
        float footprint = clamp(0.0021f * depth / max(pulse.w, 0.05f), 0.009f, 0.034f);
        float width = length(float2(raw, footprint)) * smoothstep(0.0f,0.03f,fade*through);
        float attenuation = 0.29f - 0.24f*charge + 0.25f*(1-through) + (mainLine ? 0 : 0.063f);
        attenuation = sqrt(attenuation*attenuation + 0.040f*log(max(1.0f, width / max(raw, 1e-7f))));
        float atlasX = (branch % strands == 0 ? 0.5f : 2.5f) + min(0.46f, attenuation);
        for (uint j = 0; j < 2; ++j) {
            float sign = j == 0 ? -1 : 1;
            uint index = 4*id + end + 2*j;
            float3 edge = p + float3(side * width * sign, 0);
            mesh[index].position = float4(edge * clock.z * (1 - arrival), 1);
            mesh[index].uv = float2(atlasX / 5, 0.5f + 0.48f*sign);
            mesh[index].pad = 0;
        }
    }
}

// Trace points in the curtain and brush coordinate systems, then undo the
// large rotations of the volume to put them in the same moving currents.
float2 turn(float2 p, float a) {
    return cos(a)*p + sin(a)*float2(-p.y,p.x);
}

float3 tracer(float age, float3 seed, float t, bool ink) {
    float a = 2*M_PI_F*seed.y;
    if (!ink) {
        // Rise from the moving hem along a pleat of the three-lobed curtain.
        a += 0.22f*age - 0.08f*t;
        float wave = 3*a - 0.74f*t + 0.62f*sin(2*a + 0.72f*t);
        float wisp = sin(5*a + 1.1f*t + 0.36f*sin(7*a - 0.88f*t));
        float h = 0.88f*age - 0.32f - 0.265f*sin(2*a + t) - 0.11f*cos(wave) - 0.044f*wisp;
        float rho = 0.56f + 0.12f*sin(wave) + 0.062f*wisp + 0.03f*h
                  + 0.045f*sin(2*a - 1.3f*t) + 0.18f*(seed.x - 0.5f);
        a -= 0.65f*t - 1.02f*h + 0.19f*sin(3.8f*h + 0.84f*t);
        float3 q = float3(rho*cos(a), h, rho*sin(a));
        q.yz = turn(q.yz, -0.27f + 0.29f*cos(0.57f*t));
        q.xy = turn(q.xy, -0.24f - 0.46f*sin(0.66f*t));
        return q;
    }

    // Trace a bristle through both rolls, then unfold the mirrored plumes.
    float side = seed.x < 0.5f ? -1 : 1;
    a += side*(0.94f*age + 0.17f*t);
    float2 dir = float2(cos(a),sin(a));
    float crest = 0.64f*sin(3.2f*dir.x + 1.03f*t) + 0.56f*dir.y;
    float2 tip = float2(-0.18f,0.09f);
    float2 strand = float2(0.48f*age - 0.24f, 0.16f*(seed.z - 0.5f)) - tip;
    float2 uv = turn(strand, 2.7f*exp2(-48*dot(strand,strand))) + tip;
    uv = turn(uv, -0.43f*crest - (5.19f + 0.84f*sin(t))*exp2(-17*dot(uv,uv)));
    float h = 0.428f - 0.097f*crest + uv.y;
    float2 ring = (0.31f + uv.x)*dir;
    float z = ring.y - 0.11f*sin(5*h + 3*ring.x - 0.69f*t);
    float x = side*(ring.x - 0.155f + 0.59f*h);
    float3 q = float3(x, side*h - 0.28f*x - 0.067f*sin(7*x + 0.61f*t), z);
    q -= 0.057f*sin(5*q.yzx + float3(-0.84f,0.77f,1.13f)*t);
    float r = length(q);
    q.xz = turn(q.xz, -0.58f*t - 1.18f*q.y - 0.62f*r - 0.3f*sin(3.2f*q.y - 0.77f*t));
    q.xy = turn(q.xy, 0.68f - 1.43f*r - 0.42f*sin(0.58f*t));
    return q;
}
void quad(device Vertex *mesh, uint id, float3 p, float size, float stretch, float2 axis, uint tile) {
    float2 side = float2(-axis.y, axis.x);
    for (uint i=0; i<4; ++i) {
        float2 corner = float2((i & 1) ? 1 : -1, (i & 2) ? 1 : -1);
        float2 delta = size * (axis*corner.x*stretch + side*corner.y);
        uint index = 4*id + i;
        mesh[index].position = float4(p.xy + delta, p.z, 1);
        mesh[index].uv = (float2(float(tile)+0.5f,0.5f) + corner*0.48f) / float2(5,1);
        mesh[index].pad = 0;
    }
}
} // namespace Flow

// One thread writes a soft quad, including its orientation and atlas footprint.
// Seeds are stable across frames. The parameterized orbits need no simulation
// readback or integration from a previous frame.
kernel void slzVoiceFlow(device Flow::Vertex *mesh [[buffer(0)]],
                         constant float4 *path [[buffer(1)]],
                         constant float4 &clock [[buffer(2)]],
                         constant float3x3 &rotation [[buffer(3)]],
                         uint id [[thread_position_in_grid]]) {
    using namespace Flow;
    const float time = clock.x;
    const float arrival = smoothstep(0.76f, 1.0f, clock.y);
    const float power = path[0].w;
    const float3 random = float3(hash(4*id+1), hash(4*id+2), hash(4*id+3));
    const float spread = hash(4*id+4);
    float3 p = 0;
    float2 axis = float2(1, 0);
    float size;
    float stretch = 1;
    uint tile;
    if (id < 2048) {
        bool spray = id < 512;
        bool wake = id >= 1408;
        float branch = float(id % 3) * (2*M_PI_F/3);
        float age = fract(random.x + time * (wake ? 0.49f : 0.24f));
        float fade = smoothstep(0.0f, 0.14f, age) * (1-smoothstep(0.69f, 1.0f, age));
        float delay = wake ? age : age * age * (spray ? 0.42f : 0.14f);
        float4 history = sampleWake(path, delay);
        float3 offset = history.xyz - path[0].xyz;
        float angle = branch + 1.75f*time - age*5.6f + (random.y-0.5f) * (spray ? 4.5f : 0.26f);
        float radius = (0.013f + 0.061f * age) * (0.81f + history.w * 0.53f);
        if (spray) radius *= 0.9f + 0.62f*spread;
        if (wake) {
            radius *= 0.55f;
            angle = branch + 2.2f*time - 13*age + random.y;
        }
        float2 circle = float2(cos(angle), sin(angle));
        float3 base = float3(circle, 0.48f*sin(angle*2+time) + (random.z-0.5f) * 0.54f);
        float3 q = base * (1 + 2*age);
        float3 curl = current(q, time);
        float3 folds = current(q*2.45f + curl*0.8f, -time*1.6f);
        float width = spray ? 0.24f : 0.115f;
        p = base + width*(curl + 0.34f*folds);
        p.y = p.y*0.74f + 0.24f*p.x*cos(0.63f*time);
        // Rotate the circulating material, leaving the historical path in place.
        p = (offset + (rotation * p)*radius) * (1 - arrival);
        float2 tangent = (rotation * float3(float2(-circle.y, circle.x) + 0.24f * curl.xy, 0)).xy;
        if (wake) tangent += (sampleWake(path, delay+0.04f).xy - history.xy) * 155;
        axis = tangent * rsqrt(max(dot(tangent,tangent), 0.0001f));
        float flare = pow(0.5f+0.5f*cos(random.z*28 + time*4), 6.0f);
        size = (0.00145f + 0.00225f*spread*spread) * (0.72f + history.w*0.5f + 0.4f*flare);
        size *= fade * (1 - arrival);
        stretch = 1 + spread*(wake ? 3.1f : 1.65f);
        tile = random.z < 0.45f ? 0 : 1;
        if (spread > 0.93f) tile = 2;
        if (spread > 0.98f && spray) {
            size *= 1.75f + 1.6f*flare;
            stretch = 1;
            tile = 3;
        }
    } else {
        // Concentrated starlight and a much larger low-opacity scattering lobe.
        size = (id == 2048 ? 0.084f : 0.032f) * (0.75f + 0.5f*power) * (1-0.73f*arrival);
        tile = id == 2048 ? 4 : 3;
        if (tile == 3) axis = float2(cos(time*0.36f), sin(time*0.36f));
    }
    Flow::quad(mesh, id, p, size, stretch, axis, tile);
}

kernel void slzVoiceCorona(device Flow::Vertex *mesh [[buffer(0)]],
                         constant float4 *path [[buffer(1)]],
                         constant float4 &clock [[buffer(2)]],
                         constant float3x3 &rotation [[buffer(3)]],
                         constant uint &variant [[buffer(4)]],
                         constant float4 &pulse [[buffer(5)]],
                         constant float4 &drift [[buffer(6)]],
                         texture3d<half, access::sample> source [[texture(0)]],
                         uint id [[thread_position_in_grid]]) {
    using namespace Flow;
    const float time = clock.x;
    const float arrival = smoothstep(0.76f, 1.0f, clock.y);
    const float3 random = float3(hash(4*id+1), hash(4*id+2), hash(4*id+3));
    const float spread = hash(4*id+4);
    float3 p = 0;
    float2 axis = float2(1, 0);
    float size;
    float stretch = 1;
    uint tile;
    if (variant > 0) {
        bool ink = variant == 2;
        float age = fract(random.z + time * (0.24f + 0.28f*spread));
        float fade = smoothstep(0.0f, 0.18f, min(age, 1-age));
        float3 q = tracer(age, random, time, ink);
        float3 next = tracer(age+0.008f, random, time, ink);
        float wave = disturb(q, pulse.xyz, drift.xyz, clock.y);
        disturb(next, pulse.xyz, drift.xyz, clock.y);
        q = rotation * q;
        next = rotation * next;
        float3 offset = sampleWake(path, age*spread).xyz - path[0].xyz;
        p = (q * clock.z + offset) * (1 - arrival);
        float2 tangent = (next-q).xy;
        axis = tangent * rsqrt(max(dot(tangent, tangent), 1e-9f));
        float turn = 0.5f + 0.5f*cos(21*random.y + 3.2f*time + 9*age);
        float gleam = turn*turn*turn*turn;
        fade *= (1 - smoothstep(0.86f, 1.12f, length(q)));
        size = clock.z * fade * (0.82f + 0.44f*clock.w + 0.75f*wave) * (1 - arrival);
        if (ink) {
            // As a leaf turns it briefly catches the light.
            size *= (0.014f + 0.023f*spread + 0.024f*gleam);
            stretch = 1.1f + 1.7f*turn;
            tile = random.y < 0.24f ? 0 : 1;
            axis = Flow::turn(axis, 0.42f*sin(16*spread + 2*time));
        } else {
            size *= (0.009f + 0.009f*spread + 0.017f*gleam);
            stretch = 1.2f + 3.1f*spread;
            tile = random.x < 0.35f ? 0 : 2;
        }
        if (spread > 0.935f) {
            size *= 1.7f;
            stretch = 1;
            tile = 3;
        }
    } else {
        if (id < bundles * strands * segments) {
            strand(mesh, id, rotation, clock, arrival, source, pulse, drift.xyz);
            return;
        }
        float age = fract(time * (0.135f + 0.16f*spread) + random.x);
        float fade = smoothstep(0.0f, 0.2f, age) * (1 - smoothstep(0.66f, 1.0f, age));
        float3 q = corona(age, id % (bundles * strands), time, clock.w);
        q += (random - 0.5f) * (0.064f + 0.39f*spread);
        float wave = disturb(q, pulse.xyz, drift.xyz, clock.y);
        float3 offset = sampleWake(path, age * spread).xyz - path[0].xyz;
        p = (rotation * q * clock.z + offset) * (1 - arrival);
        float glint = pow(saturate(0.5f + 0.5f * cos(random.y*28 + time*4)), 5.0f);
        size = clock.z * (0.010f + 0.009f*spread + 0.023f*glint) * fade * (1 - arrival);
        size *= 0.75f + 0.94f*wave;
        // The wide soft cell resists scintillation. Favor brighter cores
        // only on the larger glints, keeping a few guide stars.
        tile = 4;
        size *= 1.09f;
        if (spread > 0.95f) {
            tile = 3;
            size *= 1.42f;
            axis = float2(cos(time*0.46f), sin(time*0.46f));
        } else {
            float3 next = corona(age+0.01f, id % (bundles * strands), time, clock.w);
            next += (random - 0.5f) * (0.064f + 0.39f*spread);
            disturb(next, pulse.xyz, drift.xyz, clock.y);
            float2 velocity = (rotation * (next - q)).xy;
            float speed = length(velocity);
            axis = speed > 1e-5f ? velocity / speed : float2(1,0);
            stretch = 1 + min(0.8f, 14*speed);
            size *= rsqrt(stretch);
        }
    }
    float through = visibility(source, p / clock.z, rotation, pulse.w);
    size *= sqrt(through);
    Flow::quad(mesh, id, p, size, stretch, axis, tile);
}
