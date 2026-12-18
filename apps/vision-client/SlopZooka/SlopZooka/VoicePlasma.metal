#include <metal_stdlib>
using namespace metal;

namespace Plasma {
inline float2 rotate(float2 v, float angle) {
    return v * cos(angle) + float2(-v.y, v.x) * sin(angle);
}

// In a cross section through a magnetic arch, shear a bundle of field lines
// around a common spine. The wide skirt carries the faint light between them.
inline float3 loop(float2 uv, float travel, float angle, float3 cool, float3 hot) {
    float d2 = dot(uv,uv);
    float2 q = rotate(uv, angle + 1.1f*exp2(-24*d2));
    float u = q.x + 0.019f*sin(16*q.y + 1.08f*travel);
    float v = q.y + 0.036f*sin(11*q.x + angle);
    float inner = u - 0.043f;
    float outer = u + 0.094f;
    float ribbon = exp2(-820*v*v - 34*u*u);
    float filament = exp2(-2900*inner*inner - 2400*v*v);
    float fringe = exp2(-1840*outer*outer - 1320*v*v);
    float flare = 0.5f + 0.5f*sin(travel);
    float rim = v - 0.063f - 0.03f*cos(12*q.x - travel);
    float veil = exp2(-890*rim*rim - 23*u*u);
    float lines = 0.5f + 0.5f*cos(87*q.x + 1.48f*sin(18*q.y) - travel);
    float falloff = 0.5f + 0.5f*sin(13*q.x - 0.7f*travel - 0.52f*angle);
    float current = 0.012f + 1.24f*flare*flare;
    float3 gold = float3(1,0.441f,0.092f);
    float3 color = mix(cool, hot, falloff);
    float3 light = color*(ribbon + 0.49f*veil)*(0.016f + 1.5f*lines*lines)*current;
    light += hot*(filament*17 + fringe*7)*(0.07f + current);
    light += gold*(filament*11 + fringe*7 + 1.4f*veil*lines)*(current*falloff);
    return light;
}

inline float4 stellarField(float3 p, float t, float energy, float3 cool, float3 hot) {
    float r = length(p);
    float3 q = p;
    q.xy = rotate(q.xy, 1.57f*r - t*0.93f + 0.26f*sin(3.9f*r - t));
    q.yz = rotate(q.yz, 0.73f + 0.58f*cos(0.91f*t));
    q.xz = rotate(q.xz, 0.46f*t + q.y*0.78f);
    float3 flow = sin(5.2f*q.yzx + float3(-t,0.62f*t,-0.52f*t));
    q += 0.061f*flow + 0.017f*sin(9*q.zxy + 1.19f*flow + t);
    float3 waves = sin(11*q.yzx + 1.4f*flow.zxy - 1.06f*t);
    q += 0.014f*waves;
    float3 light = 0;
    float2 a = float2(length(q.xy - float2(0.294f,0.16f)) - 0.416f, q.z + 0.091f*waves.x);
    float2 b = float2(length(q.xz + float2(0.305f,-0.04f)) - 0.456f, q.y + 0.133f*flow.y);
    float2 c = float2(length(q.yz + float2(0.24f,0.19f)) - 0.495f, q.x - 0.11f*flow.x);
    light += loop(a, 8*q.x - 5*q.y - 2.7f*t, 5*q.y + 1.3f*t, cool,hot);
    light += loop(b, 7*q.z + 3*q.x - 2.2f*t, 5*q.x - 1.04f*t, cool,hot);
    light += loop(c, 9*q.y + 4*q.z - 3.1f*t, 6*q.z + t, cool,hot);
    float skin = r - 0.69f + 0.064f*flow.z - 0.041f*waves.x;
    float3 cells = 11*q + 0.66f*flow.zxy + 0.42f*waves.yzx;
    float mottling = dot(sin(cells),cos(cells.zxy));
    float fold = exp2(-9*mottling*mottling);
    float trace = exp2(-1040*skin*skin)*fold;
    float pulse = 0.5f + 0.5f*cos(12*r - 3.8f*t + 1.4f*flow.x);
    float gas = exp2(-27*dot(a,a)) + exp2(-29*dot(b,b)) + exp2(-22*dot(c,c));
    light += cool*(0.037f*gas + 0.74f*trace + 0.34f*gas*fold);
    light += hot*(1.7f*trace + gas*fold*0.43f)*pulse;
    float twist = 0.42f + 0.093f*flow.y + 0.032f*waves.y;
    float stream = r - twist;
    float crests = dot(sin(8*q + 1.4f*waves.zxy),cos(7*q.yzx + flow));
    float splash = exp2(-710*stream*stream - 9*crests*crests);
    float fire = pulse*exp2(-5*mottling*mottling);
    light += (hot*0.66f + float3(1,0.42f,0.19f)*(1.2f + 8*fire))*splash;
    // Swept streamers live on a rippling magnetic surface around the star.
    float corona = r - 0.66f - 0.068f*flow.x - 0.04f*waves.z;
    float strand = q.z - 0.33f*flow.y + 0.08f*sin(q.x*7 + t);
    float line = strand + 0.033f*sin(9*q.z + t*1.44f) - 0.12f;
    float thin = exp2(-2420*corona*corona - 600*strand*strand);
    float lacework = exp2(-255*corona*corona - 990*line*line);
    float band = exp2(-47*corona*corona - 42*strand*strand);
    float veins = 0.5f + 0.5f*cos(74*corona + 2*waves.x + t);
    light += hot*(thin*11 + lacework*4.3f + band*veins*veins*1.7f)*(0.24f + 1.5f*fire + 0.5f*fold);
    light += cool*(2.8f*lacework + 0.87f*band*veins*veins)*(1 - fire);
    float density = 0.02f + 0.19f*gas + 1.05f*fold*gas;
    // Leave dark room between the luminous arches.
    light *= 0.21f + 0.19f*fire;
    // Cool gas absorbs some of the light from the far side. Let the
    // active regions illuminate just the boundary of this outflow.
    float wind = exp2(-32*skin*skin);
    density += wind*(0.17f + 0.51f*fold);
    light += wind*fold*pulse*(0.026f*hot + 0.014f*cool);
    // Hot convective cells roll across the optically thick photosphere.
    if (r < 0.57f) {
        float radius = 0.305f + 0.022f*energy;
        float h = r - radius;
        float3 star = p;
        star.xy = rotate(star.xy, 0.39f*sin(0.87f*t) + 0.38f);
        star.yz = rotate(star.yz, 0.58f*cos(0.81f*t));
        star.xz = rotate(star.xz, -0.51f*t + star.y*1.07f);
        float3 n = star*min(1.03f,radius/max(r,0.007f));
        float3 churn = sin(n.yzx*21 + float3(-0.83f,1.04f,0.59f)*t);
        // Co-moving granulation. The largest rotating cells drive smaller
        // plumes, with dark lanes where cool material falls back inward.
        float3 cell = 47*n + 0.91f*churn;
        float3 pores = 1.87f*cell.zxy + 0.48f*sin(cell + 0.76f*t);
        float3 edge = sin(pores.yzx + 0.41f*t);
        float plasma = dot(sin(cell),cos(cell.zxy));
        float grain = dot(edge,cos(pores.zxy));
        float lace = dot(sin(1.49f*pores + edge.zxy),cos(1.23f*pores.zxy - 0.92f*t));
        float wall = grain + 0.49f*plasma + 0.26f*lace;
        float cracks = exp2(-2.2f*wall*wall);
        float granule = (1 - 0.92f*cracks)*(0.64f + 0.33f*sin(1.5f*plasma + 0.78f*lace));
        float activity = smoothstep(-0.92f,0.96f,churn.x - 0.66f*churn.y + 0.43f*plasma);
        float spot = exp2(-3.5f*(churn.z + 0.81f)*(churn.z + 0.81f) - 2.7f*churn.x*churn.x);
        float glow = (0.031f + 1.11f*activity)*(1 - 0.96f*spot);
        float shell = h - 0.002f*plasma - 0.001f*grain;
        float limb = exp2(-9800*shell*shell);
        float core = 1 - smoothstep(-0.026f,0.004f,shell);
        float3 red = float3(1,0.024f,0.007f);
        float3 honey = float3(1,0.38f,0.038f);
        float3 white = float3(1,0.92f,0.81f);
        float eclipse = smoothstep(0.016f,0.244f,h);
        light *= eclipse;
        density = density*eclipse + 99*core;
        light += core*glow*(red*(29 + 56*granule) + honey*101*granule + white*393*granule*granule*granule*activity);
        light += limb*(red*(3.8f + 3*granule) + honey*(0.7f + 13*granule*glow) + white*5*glow*glow);
        float crown = h - 0.011f - 0.037f*glow;
        float spicule = exp2(-2900*crown*crown - 5*wall*wall)*activity;
        light += (red*8 + honey*21*granule)*spicule;
        // Lift each hot plume into a long, curling tongue.
        float spur = h - 0.046f - 0.026f*plasma;
        float roots = exp2(-367*spur*spur - 2.7f*wall*wall);
        float outflow = smoothstep(-0.01f,0.05f,h)*roots*glow;
        light += (red*2.7f + honey*1.45f + white*0.91f*granule)*outflow;
        // A cool equatorial sheet catches the flare light.
        float equator = star.y + 0.017f*sin(11*star.x - 2.7f*t) + 0.21f*star.x;
        float belt = exp2(-3200*equator*equator - 155*(h-0.065f)*(h-0.065f));
        float threadRadius = h - 0.058f + 0.023f*churn.z;
        float braid = exp2(-5300*threadRadius*threadRadius - 330*equator*equator);
        float wave = 0.5f + 0.5f*sin(68*h - 4*t + 1.5f*churn.x);
        light += smoothstep(-0.01f,0.033f,h)*(hot*(3*braid + 0.22f*belt) + cool*wave*1.4f*belt + honey*9*wave*wave*belt);
    }
    float feather = 1 - smoothstep(0.66f, 0.96f, r + 0.04f*flow.x);
    return float4(light*(0.81f + 0.73f*energy), density)*feather;
}

// Solar Star uses a larger disk than the other stars. Keep the corona
// sufficiently transparent to see both ends of the magnetic loops.
inline bool solarStar(constant float4 *params) {
    return params[6].x == 0 && params[1].w == 0 && params[2].w == 1;
}

inline float photosphere(float power) { return 0.38f + 0.022f*power; }

inline float4 solarField(float3 p, float t, float energy, float ignition, float4 returnHeat, float4 strain) {
    float r = length(p);
    float3 q = p;
    q.xy = rotate(q.xy, 1.39f*r - 0.69f*t);
    float3 wind = sin(q.zxy*7 + t*float3(0.48f,-0.69f,0.81f));
    float3 curls = q*13 + 1.09f*wind;
    float fold = dot(sin(curls),cos(curls.zxy));
    float radius = photosphere(energy);
    float h = r - radius;
    float haze = exp2(-20*h*h)*(0.15f + exp2(-5.6f*fold*fold));
    float density = 0.11f*haze;
    float3 light = float3(0.24f,0.13f,1)*0.089f*haze;
    float3 rays = 49*q/max(r,0.001f) + 0.56f*wind + 0.47f*sin(curls.yzx);
    float bundle = dot(sin(rays),cos(rays.yzx));
    float tenuous = exp2(-8*bundle*bundle - 15*fold*fold);
    light += float3(0.41f,0.19f,1)*0.87f*tenuous*exp2(-19*h*h);
    // Rippling photosphere. A slow differential rotation carries the dark
    // lanes with the flow, while smaller eddies bubble through them.
    if (r < 0.625f) {
        float3 n = p*min(1.01f,radius/max(r,0.007f));
        n.xy = rotate(n.xy, 0.31f*sin(0.76f*t) + 0.43f);
        n.yz = rotate(n.yz, 0.46f*cos(0.61f*t));
        n.xz = rotate(n.xz, -0.36f*t + n.y*(1.31f + 0.74f*sin(0.58f*t)));
        // Fold two small flux concentrations back into the surrounding gas.
        float3 parcel = n;
        float2 pole = float2(0.11f + 0.062f*cos(t), 0.087f*sin(0.74f*t));
        float2 eddy = n.xy - pole;
        n.xy = pole + rotate(eddy,(1.23f + 0.42f*sin(1.29f*t))*exp2(-78*dot(eddy,eddy)));
        float2 trough = n.yz + float2(0.13f,0.07f*cos(t));
        n.yz += rotate(trough,-1.14f*exp2(-92*dot(trough,trough))) - trough;
        float3 boil = sin(14*n.zxy + float3(0.81f,-0.93f,0.69f)*t);
        float3 plume = 22*n + 0.73f*boil;
        float field = dot(sin(plume),cos(plume.zxy));
        float3 current = sin(plume + 0.6f*t)*cos(plume.yzx);
        float3 cell = 53*n + 0.61f*current + 0.68f*boil;
        float3 tuft = sin(cell + 0.88f*t)*cos(cell.zxy + 0.41f*t);
        float3 grain = 1.78f*cell + 0.32f*tuft.yzx - 0.52f*t;
        float bubble = dot(sin(grain),cos(grain.zxy));
        float lace = dot(sin(136*parcel + tuft), cos(114*parcel.yzx + 0.76f*t));
        float nest = tuft.x + tuft.y + tuft.z;
        float wall = bubble + 0.52f*nest + 0.39f*lace + 0.34f*current.x;
        float pore = exp2(-2.1f*wall*wall);
        float granule = (1 - 0.91f*pore)*(0.64f + 0.36f*cos(1.72f*nest + 0.61f*lace));
        float spot = exp2(-4.8f*(field+0.63f)*(field+0.63f) - 8*current.y*current.y);
        float glow = (0.27f + 0.79f*smoothstep(-1.2f,0.96f,field + 0.45f*nest))*(1 - 0.92f*spot);
        float heat = glow*(0.16f + 0.98f*granule);
        float shell = h - 0.0023f*nest - 0.0014f*bubble;
        float limb = exp2(-8600*shell*shell);
        float core = 1 - smoothstep(-0.024f,0.006f,shell);
        float3 red = float3(1,0.031f,0.003f);
        float3 honey = float3(1,0.38f,0.037f);
        float3 white = float3(1,0.88f,0.52f);
        float eclipse = smoothstep(0.016f,0.244f,h);
        light *= eclipse;
        density = density*eclipse + 99*core;
        light += core*heat*(red*53 + honey*108*granule + white*181*heat*heat);
        light += limb*(honey*(4 + 6*heat) + white*13*heat*heat);
        // Spicules rake back in the direction of rotation.
        float bend = max(0.0f,h);
        float3 hair = grain + bend*(16*boil + 9*current + float3(-6,0,5));
        float ridge = dot(sin(hair),cos(hair.zxy)) + 0.47f*nest + 0.19f*lace;
        float coronaHeight = h - 0.021f - 0.04f*field;
        float flare = exp2(-540*coronaHeight*coronaHeight - 6*ridge*ridge);
        float lift = smoothstep(-0.007f,0.024f,h)*flare*glow;
        float lip = shell - 0.011f;
        float seam = exp2(-9800*lip*lip - 2.8f*nest*nest);
        light += seam*(honey*2 + white*8*glow);
        light += (red*4.5f + honey*2.7f + white*1.17f*granule)*lift;
    }

    // Differential rotation strips incandescent sheets from the limb.
    // Let cooler channels open between them as they run downwind.
    if (strain.w > 0 && h > -0.07f) {
        float a = dot(p,strain.xyz);
        float3 v = p - a*strain.xyz;
        float washed = 1 - smoothstep(-0.32f,0.27f,a);
        float3 ribbons = 21*v + 1.24f*sin(11*v.zxy + 4*a + 2.3f*t);
        float3 vortices = sin(ribbons.yzx + 6*a + 3.5f*t);
        float3 sheet = 1.29f*ribbons + vortices + 0.39f*cos(2.9f*ribbons.zxy - t);
        float ridge = dot(sin(sheet),cos(sheet.zxy));
        float vein = exp2(-19*ridge*ridge);
        float lump = 0.5f + 0.5f*sin(38*a + 13*t + 2.3f*vortices.y);
        float fleece = exp2(-47*h*h)*smoothstep(-0.025f,0.02f,h);
        float strand = exp2(-7*ridge*ridge - 85*(h-0.07f)*(h-0.07f));
        float gap = strain.w*washed;
        float leak = smoothstep(-0.05f,0.0f,h);
        density *= 1 - 0.66f*gap*leak;
        light *= 1 - 0.48f*gap*leak;
        float breakUp = sin(3.7f*ridge + 31*a + 9*t + 1.1f*vortices.z);
        float3 fire = float3(1,0.18f,0.017f)*(2.4f*strand + 0.15f);
        fire += float3(1,0.75f,0.34f)*vein*(1 + 22*lump*lump)*smoothstep(-0.9f,0.4f,breakUp);
        light += gap*fire*fleece;
        // A narrow compression front turns over around the leading limb.
        float front = smoothstep(0.14f,0.43f,a)*strain.w;
        float bow = h - 0.029f - 0.011f*ridge;
        light += float3(1,0.49f,0.12f)*front*(1.4f+5*vein)*exp2(-2100*bow*bow);
    }
    if (returnHeat.w > 0) {
        // The last threads heat a patch of the limb they came from.
        float3 gap = p - returnHeat.xyz*radius;
        float patch = exp2(-18*dot(gap,gap));
        float skin = exp2(-225*h*h);
        light += float3(1,0.51f,0.12f)*returnHeat.w*patch*skin*(9 + 43*haze);
    }
    if (ignition < 1) {
        // Heat the same folds that form the outer atmosphere. As the last
        // streams fall in, their light catches the ridges above the limb.
        float flash = exp2(-95*(ignition-0.60f)*(ignition-0.60f));
        float glow = (0.16f + 1.36f*flash)*(1-smoothstep(0.7f,1.0f,ignition));
        float fringe = smoothstep(-0.04f,0.02f,h)*(1-smoothstep(0.22f,0.48f,h));
        light += float3(1,0.39f,0.024f)*glow*fringe*(haze + 0.41f*tenuous);
    }
    return float4(light*(0.842f + 0.18f*energy),density)*(1-smoothstep(0.78f,0.955f,r));
}

// SolarLook 1...3 share the deformation, depth integration and flare events.
// All small structures are anchored to the rotating gas, including the shadow
// lanes. Sampling them in screen coordinates would swim during a head turn.
inline float band(float d) { return exp2(-d*d); }

inline float weave(float3 q) { return dot(sin(q), cos(q.zxy)); }

// A tilted differentially rotating surface. A pair of cooler pores interrupts
// the convection. Flow stretches the hot walls into fibers around each pore.
inline float4 convection(float3 n, float h, float t, float energy, float cell, float3 wind) {
    float3 p = n;
    p.xz = rotate(p.xz, -0.19f*t + 0.62f*p.y + 0.17f*sin(t + 2*p.y));
    float3 d = p - float3(-0.31f,0.26f,0.91f);
    float3 b = p - float3(0.19f,0.07f,0.98f);
    float r = min(length(d),1.6f*length(b));
    p.xy += rotate(d.xy,0.92f*band(2.5f*length(d))) - d.xy;
    p.xy += rotate(b.xy,-1.16f*band(4*length(b))) - b.xy;
    float3 flow = sin(p.zxy*5.7f + t*float3(-0.7f,0.41f,0.33f));
    float3 parcel = 11*p + 1.12f*flow;
    float fold = weave(parcel);
    float3 convect = sin(parcel + 0.62f*t)*cos(parcel.yzx);
    float3 lane = p*32 + 0.84f*convect + 0.76f*wind;
    float3 fiber = sin(lane + 0.44f*t)*cos(lane.zxy);
    float wall = weave(1.81f*lane + 0.69f*fiber - 0.41f*t);
    float narrow = weave(2.49f*lane + 0.52f*convect.yzx + 0.61f*t);
    float granule = smoothstep(0.06f,1.18f,abs(wall + 0.43f*narrow));
    float mottling = smoothstep(-1.15f,1.21f,fold + 0.54f*cell);
    float pore = r + 0.029f*wall + 0.013f*narrow;
    float pores = smoothstep(0.098f,0.215f,pore);
    float penumbra = band((r-0.23f)*7);
    float stripes = sin(91*p.x + 40*p.y + 2*fold + 0.7f*t);
    float heat = (0.49f + 0.61f*mottling)*(0.28f + 0.82f*granule + 0.11f*narrow);
    heat *= (1 - 0.35f*penumbra*(1 + stripes))*(0.02f + 0.98f*pores);
    float height = h - 0.005f*wall - 0.002f*fold + 0.021f*(1 - pores);
    // A short mean free path below the surface and cooler gas above it.
    // At grazing angles we see through more of the absorbing upper layer.
    float dense = 111*(1 - smoothstep(-0.025f,0.008f,height));
    float shade = smoothstep(-0.017f,0.008f,-height);
    float3 amber = float3(1,0.049f,0.004f);
    float3 pearl = float3(1,0.82f,0.46f);
    float3 hot = mix(amber,pearl,smoothstep(0.53f,1.79f,heat));
    float3 light = dense*hot*(0.006f + heat*heat*(0.69f + 0.92f*shade + 0.35f*energy));
    float facula = band(3.6f*(wall-0.62f))*band(2.3f*narrow);
    light += float3(1,0.68f,0.24f)*(4 + 140*facula)*band(63*height)*mottling*pores;
    // Cool fibrils crossing a brighter background can silhouette against it.
    float ridge = weave(lane + 19*max(0.0f,h)*wind + convect.yzx);
    float brush = band(3.4f*ridge)*band(17*(height-0.026f));
    float ash = brush*smoothstep(-0.02f,0.03f,h);
    light += amber*(4.4f + 18*granule)*ash*mottling;
    return float4(light,dense + ash*16 + 3.3f*band(32*(h-0.01f)));
}

// An oblique magnetic axis precesses inside the rotating equatorial sheet.
// Outgoing packets preserve the pole direction at their time of ejection.
inline float3 pulsar(float3 p, float t, float energy, float r, float wave) {
    p.xy = rotate(p.xy,0.47f+0.12f*sin(t*0.64f));
    p.yz = rotate(p.yz,-0.38f+0.23f*cos(t*0.7f));
    float3 light = 0;
    float radius = length(p.xz);
    if (abs(p.y) < 0.245f && radius > 0.34f) {
        float2 q = p.xz/max(radius,0.01f);
        q = rotate(q,1.92f*t - 9.1f*radius + 0.69f*sin(3.8f*radius - 1.8f*t));
        float spiral = 2*q.x*q.y;
        float plane = p.y + 0.035f*spiral + 0.009f*sin(38*radius - 7*t + 5*q.y);
        float sheet = radius - 0.598f - 0.062f*q.x - 0.031f*spiral;
        float clumps = weave(float3(12*q,32*radius + 2.1f*t));
        float ridges = sin(93*sheet + 2*q.y + 0.36f*clumps);
        float knots = band(2*(clumps-0.68f))*band(2*ridges);
        float lace = band(39*plane + 0.52f*ridges)*(0.64f+0.36f*ridges);
        float disk = (0.034f*band(24*plane) + lace)*band(10*sheet);
        float fire = 0.18f + 0.68f*band(2.8f*spiral) + 2.5f*knots;
        light += disk*fire*(float3(2.35f,0.064f,6.1f) + float3(4,7,10)*knots);
        light += float3(0.34f,2.1f,4.6f)*band(18*sheet + 2)*band(46*plane);
    }
    float z = abs(p.y);
    if (z > 0.27f && radius < 0.46f) {
        float dt = 0.61f*t - 0.39f*(z - 0.36f);
        float2 q = rotate(p.xz,-2.36f*dt) - p.y*float2(0.26f,0.05f);
        float width = 0.021f + 0.10f*(z - 0.51f)*(z - 0.51f);
        float pulse = band(3.7f*sin(14*z - 12*t));
        float core = band(length(q)/width);
        float helix = band(51*length(rotate(q,29*z-7*t) - float2(0.055f,0)));
        float3 beam = float3(0.025f,0.19f,1)*(1.68f*band(17*length(q)) + helix*8);
        beam += float3(0.34f,0.84f,1)*core*(19 + 74*pulse);
        light += beam*(0.47f + 0.74f*energy + 2.4f*wave)*smoothstep(0.29f,0.44f,z);
    }
    return light*(1 - smoothstep(0.73f,0.95f,r));
}

// All three stages follow the reversible pull, including a delayed flick.
// The gas goes through its smallest volume before the energy escapes.
struct EclipseRelease {
    float squeeze, rebound, discharge;
};

inline EclipseRelease eclipseRelease(float look, float pull) {
    if (look != 2 || pull <= 0 || pull >= 0.22f) return {0,0,0};
    float open = smoothstep(0.075f,0.123f,pull);
    float squeeze = smoothstep(0.0f,0.075f,pull)*(1-open);
    float rebound = open*(1-smoothstep(0.123f,0.22f,pull));
    float flash = smoothstep(0.065f,0.10f,pull)*(1-smoothstep(0.10f,0.17f,pull));
    return {squeeze,rebound,flash};
}

// Keep the bright edge tangent to the silhouette as features wind around
// the axis. Rotate the texture and its flares without tipping the rim.
inline float crownFacing(float3 n, float3 position, float3 eye, EclipseRelease coil) {
    float facing = dot(n,eye);
    float amount = coil.squeeze + coil.rebound;
    if (amount <= 0) return facing;
    float rim = dot(position,eye)/max(length(position),0.001f);
    return mix(facing,rim,amount);
}

// Linear radiance for cool gas, the rim, hot knots and the outer corona.
// Keep these separate through extinction and scattering. Mixing the final
// image would also color the dark disk and wash out overlapping filaments.
struct EclipseLight {
    float3 gas, rim, knot, rays;
};

inline EclipseLight eclipseLight(float palette) {
    if (palette == 1) return {float3(0.018f,0.072f,1), float3(0.016f,1,0.66f),
                              float3(0.61f,1,0.93f), float3(0.018f,0.42f,1)};
    if (palette == 2) return {float3(0.96f,0.003f,0.043f), float3(1,0.105f,0.008f),
                              float3(1,0.66f,0.29f), float3(1,0.024f,0.022f)};
    if (palette == 3) return {float3(0.21f,0.024f,1), float3(1,0.17f,0.64f),
                              float3(0.52f,1,1), float3(0.46f,0.14f,1)};
    return {float3(1,0.093f,0.018f), float3(1,0.46f,0.12f),
            float3(1,0.92f,0.74f), float3(1,0.8234f,0.6098f)};
}

inline float4 atmosphere(float3 p, constant float4 *params, float wave, float3 position) {
    float look = params[15].x;
    float t = params[0].x, power = params[0].y;
    float r = length(p);
    float h = r - photosphere(power);
    if (h < -0.075f) return float4(0,0,0,115);
    float3 n = p/max(r,0.001f);
    float3 q = n;
    q.xy = rotate(q.xy,0.76f*h - 0.26f*t);
    float3 wind = sin(4*q.zxy + t*float3(-0.51f,0.39f,0.33f));
    float cell = weave(7*q + 1.04f*wind);
    float3 field = q*21 + 1.56f*wind + 0.7f*sin(10*q.zxy - t);
    float curl = weave(field);
    float a = max(0.0f,h);
    float hair = weave(2.47f*field + sin(field.yzx + t) + a*6*wind);
    float jet = band(3.4f*hair)*band(1.76f*curl);
    float mist = band(2.1f*cell)*(0.14f + 0.86f*band(3*curl));
    float rise = smoothstep(-0.01f,0.025f,h);
    float density = 113*(1-smoothstep(-0.016f,0.006f,h));
    float3 light = 0;
    if (look == 1) {
        if (h < 0.165f) {
            float4 surface = convection(n,h,t,power,cell,wind);
            light = surface.rgb;
            density = surface.a;
        }
        float brush = jet*band(10*(h-0.034f*cell));
        float stream = mist*exp2(-11*a);
        light += float3(1,0.089f,0.007f)*rise*(4.7f*brush + 1.25f*stream);
        light += float3(1,0.44f,0.079f)*band(78*h)*(1.86f + 7.1f*jet);
    } else if (look == 2) {
        // The opaque sphere hides the far arches. Long paths through the
        // grazing edge of its thin ionized shell form the crown at totality.
        float pull = params[11].w;
        EclipseRelease coil = eclipseRelease(look,pull);
        float grazing = band(3.3f*crownFacing(n,position,params[5].xyz,coil));
        // A thin absorbing layer keeps subpixel variations in opacity
        // across the dark disk from exposing bright rings between slabs.
        density += 2.5f*(1-grazing)*band(7.8f*h);
        float seam = band(92*(h-0.003f-0.002f*curl));
        float glints = band(3.4f*cell)*band(2.2f*curl);
        EclipseLight c = eclipseLight(params[15].y);
        if (params[15].y == 3) {
            // The pearly band rolls along the tilted surface as either the
            // viewer or the star turns. Anchor its small variations to the gas.
            float phase = dot(n,float3(2.8f,-1.9f,2.1f)) + 4*dot(n,params[5].xyz) + 0.39f*cell;
            float sheen = smoothstep(-0.62f,0.82f,sin(phase));
            c.rim = mix(c.rim,float3(0.072f,0.87f,1),sheen);
            c.rays = mix(c.rays,float3(0.15f,0.56f,0.98f),sheen);
        }
        light = (c.rim*17 + c.knot*(5 + 54*glints))*seam*grazing;
        float rays = (0.025f + 0.37f*jet + 3.8f*mist + 0.11f*band(3*hair))*exp2(-13.8f*a);
        light += c.rays*rise*rays*(0.002f+0.96f*grazing);
        light += c.gas*rise*(12*jet+3*mist)*band(15*h)*(0.005f+grazing);
        // A broken, slowly advecting belt peeks over the *near* limb.
        // Each outward pressure wave briefly lights the folds from within.
        float belt = dot(n,float3(0.29f,0.87f,-0.39f)) + 0.12f*wind.x;
        float active = band(5.1f*belt)*band(1.7f*cell);
        float folds = band(2.3f*(curl+0.47f*hair));
        float veil = band(25*(h-0.024f-0.016f*cell))*band(4.3f*(dot(n,params[5].xyz)-0.47f));
        light += (c.gas + c.rim*(0.2f+0.69f*wave))*veil*active*(1.6f+8*folds);
        if (coil.discharge > 0) {
            // A broken wave sweeps from the back pole to the mouth. The
            // fastest jets surge out ahead of the expanding white-hot shell.
            float u = smoothstep(0.065f,0.153f,pull);
            float cap = dot(n,params[11].xyz);
            float crest = band(5.4f*(cap+0.89f-1.86f*u) + 0.35f*curl);
            float shell = band(33*(h-0.014f-0.12f*u) + 0.66f*cell);
            float spray = band(11*(h-0.045f-0.2f*u))*(4*jet+2.6f*mist);
            light += coil.discharge*(c.knot*seam*grazing*41 +
                (c.rim*spray + c.knot*shell*(1.6f+5*glints))*rise*(0.71f*grazing + 3.6f*crest));
        }
    } else {
        float vortices = weave(1.24f*field + sin(7*q.zxy + t));
        float fractures = band(2.2f*hair)*band(1.46f*curl);
        float filament = band(2.62f*(vortices+0.18f*hair));
        float patches = band(1.25f*(cell-0.32f*curl));
        float3 blue = float3(0.029f,0.14f,1);
        float3 ice = float3(0.17f,0.78f,1);
        light = density*(blue*0.077f + patches*(0.12f*blue + ice*filament*1.94f) + float3(0.55f,0.78f,1)*fractures*0.63f);
        light += ice*band(78*h)*(2.1f+13*patches);
        light += blue*rise*(2.9f*jet + 2.4f*mist)*exp2(-12*a);
        light += pulsar(p,t,power,r,wave);
    }
    // A localized return flash follows the most recent hand stroke.
    float4 trail = params[13];
    if (trail.w > 0) {
        float3 gap = p - trail.xyz*photosphere(power);
        float3 flash = look == 2 ? eclipseLight(params[15].y).knot : float3(1,0.83f,0.56f);
        light += flash*trail.w*exp2(-29*dot(gap,gap) - 187*h*h)*(6 + jet*58);
    }
    float ignite = band(10*(params[12].y-0.6f));
    float3 seed = look == 3 ? float3(0.06f,0.46f,1) : float3(1,0.38f,0.07f);
    if (look == 2) seed = eclipseLight(params[15].y).rim;
    light += seed*mist*rise*ignite*4;
    return float4(light*(0.86f+0.32f*power),density)*(1-smoothstep(0.62f,0.954f,r));
}

// Share the moving spine between the density field and its particle paths.
struct Ring {
    float ripple, crest, radius, height, twist;
};
inline Ring ringFrame(float a, float t) {
    float ripple = 0.7f*sin(3*a + t) + 0.32f*cos(5*a - 0.91f*t);
    float crest = sin(2*a + 0.61f*t + 0.39f*ripple);
    float radius = 0.628f + 0.029f*ripple + 0.037f*crest;
    float h = 0.059f*sin(2*a - 0.62f*t) + 0.025f*ripple;
    float twist = 2*a + 0.84f*t + 0.59f*sin(3*a - 0.77f*t);
    return {ripple, crest, radius, h, twist};
}

// Roll a single filament sheet into a freely precessing magnetic ring.
inline float4 vortex(float3 p, float t, float energy) {
    float3 q = p;
    q.xz = rotate(q.xz, 0.18f*cos(0.71f*t));
    q.yz = rotate(q.yz, 0.13f + 0.22f*sin(0.87f*t));
    float rho = length(q.xy);
    if (rho < 0.207f || abs(q.z) > 0.44f) return 0;
    float a = atan2(q.y,q.x) - 0.68f*t;
    Ring ring = ringFrame(a,t);
    float ripple = ring.ripple, crest = ring.crest;
    float2 uv = float2(rho - ring.radius, q.z - ring.height);
    float s = dot(uv,uv);
    if (s > 0.123f) return 0;
    // Wind and peel the leading edge of the sheet into two narrow crests.
    float2 v = rotate(uv, ring.twist + 2.1f*exp2(-30*s));
    float3 w = float3(13*v, 8*a - t);
    float3 curl = sin(w.yzx + sin(w.zxy + 0.75f*t));
    float2 b = v + 0.022f*curl.xy + 0.005f*sin(2*w.zx + curl.yz);
    float fold = b.y + 0.056f*sin(15*b.x + 2*crest + 0.91f*t);
    float flank = fold - 0.085f - 0.014f*curl.z;
    float hem = b.x - 0.133f - 0.039f*crest;
    float edge = b.x + 0.158f - 0.034f*ripple;
    float sheet = exp2(-3400*fold*fold - 34*b.x*b.x);
    float slip = exp2(-2560*flank*flank - 37*b.x*b.x);
    float seam = exp2(-7100*hem*hem - 4900*fold*fold);
    float blade = exp2(-6720*edge*edge - 4700*flank*flank);
    float grain = 0.5f + 0.5f*sin(81*b.x + 0.88f*curl.y + 3*crest);
    float frill = 0.5f + 0.5f*cos(35*a + 11*fold + 3*ripple + t);
    float pulse = 0.5f + 0.5f*sin(3*a - 2.1f*t + 1.61f*ripple);
    float surge = 0.5f + 0.5f*sin(5*a - t - 1.3f*crest);
    float active = smoothstep(-0.78f,0.74f,0.82f*crest + 0.97f*ripple);
    float3 ice = float3(0.003f,0.44f,1);
    float3 dusk = float3(0.074f,0.005f,0.42f);
    float3 frost = float3(0.54f,0.96f,1);
    float3 ember = float3(1,0.17f,0.009f);
    float3 tint = mix(dusk,ice,active);
    float fog = exp2(-16*s);
    float gleam = (0.06f + 4.5f*grain*grain*grain)*(0.12f + 0.98f*pulse);
    float3 light = tint*(sheet*gleam + 0.008f*fog + 0.81f*slip*frill*frill);
    light += ice*seam*(1.3f + 26*pulse*pulse) + ember*blade*(0.61f + (27 + 36*energy)*surge*surge*surge);
    light += frost*(24*seam*surge*surge + 0.8f*blade*grain)*active;
    // A torn, luminous cuff rides the outside of the torus. Ripples
    // travel with the field while folds roll out of the interior.
    float2 e = rotate(uv, 0.56f*sin(4*a - 1.2f*t));
    float x = e.x + 0.046f*ripple;
    float y = e.y - 0.08f*crest;
    float crestLine = x - 0.147f - 0.035f*cos(5*a - 1.3f*t + 12*y);
    float rip = y - 0.096f*sin(4*a + 1.1f*t - 4*x);
    float lace = exp2(-3190*crestLine*crestLine - 85*rip*rip);
    float wake = exp2(-4100*rip*rip - 86*crestLine*crestLine);
    float trace = 0.5f + 0.5f*cos(97*rip + 3*crest + 2*ripple);
    float flare = 0.5f + 0.5f*cos(4*a - 1.1f*t + 1.65f*ripple);
    light += (1.6f*lace*trace*trace + 1.47f*wake)*mix(ice,dusk,active)*(0.022f + 0.94f*flare*flare);
    light += frost*(17*lace*wake*surge*surge + 0.16f*lace*frill*frill);
    // Filament knots brighten where the two sheets touch.
    float3 fibers = float3(12*uv,6*a - t) + 0.72f*curl + 0.78f*sin(w.yzx + t);
    float channel = dot(sin(fibers),cos(fibers.zxy));
    float3 fray = 2*fibers + 0.69f*cos(fibers.yzx + 1.29f*t);
    float fuzz = dot(sin(fray),cos(fray.yzx));
    float furrow = channel + 0.12f*fuzz;
    float strand = exp2(-29*furrow*furrow);
    float weave = exp2(-11*fuzz*fuzz);
    float knit = strand*weave;
    float swell = s - 0.037f - 0.011f*crest;
    float arch = exp2(-5900*swell*swell);
    float torn = smoothstep(-0.72f,0.97f,ripple + 0.84f*curl.y);
    light += tint*arch*(0.009f + 0.61f*strand + 4.1f*knit)*torn;
    light += ice*(1.04f*strand + 8.4f*knit)*(sheet + 0.3f*slip)*pulse;
    light += ember*strand*(4*lace*flare + 19*blade*surge);
    // Tangled threads fray into a brightly swept inside edge.
    float d = uv.x + 0.125f - 0.022f*sin(4*a - t + 13*uv.y);
    float line = uv.y + 0.047f*sin(4*a + t + 11*d) - 0.063f*ripple;
    float fringe = d + 0.055f + 0.026f*cos(6*a - 1.1f*t + 16*uv.y);
    float wall = exp2(-4980*d*d - 123*line*line);
    float rim = exp2(-3980*fringe*fringe - 134*line*line);
    float cut = exp2(-1760*line*line - 100*d*d);
    float hop = 0.5f + 0.5f*sin(67*line + 2.2f*crest - 3.1f*t + 1.9f*curl.x);
    float beam = (0.05f + 0.92f*active)*(0.23f + 0.77f*flare);
    light += (ice*wall + dusk*rim)*(0.06f + 3.4f*hop*hop)*beam;
    light += frost*wall*cut*(0.16f + 11*beam)*surge;
    light += ember*(8*rim*cut + 2.1f*wall*strand)*pulse*pulse;
    // Parallel strands pulled taut by a travelling pinch.
    float pinch = 0.5f + 0.5f*cos(4*a + 0.71f*t - 1.67f*crest);
    float u = uv.x + 0.041f*sin(6*a - 0.8f*t + 21*uv.y) + 0.015f*curl.x + 0.007f*channel;
    float z = uv.y + 0.067f*cos(3*a - 0.83f*t + 10*uv.x) + 0.014f*curl.z;
    float filament = u + 0.039f*pinch + 0.013f*sin(9*a + t + 9*z);
    float fine = 0.5f + 0.5f*sin(112*filament + 1.63f*sin(31*u + 4*a) + 1.2f*curl.z);
    float relief = exp2(-1280*z*z - 42*u*u);
    float silky = exp2(-7980*filament*filament - 4130*z*z);
    float blaze = 0.5f + 0.5f*cos(3*a - 2.7f*t + 1.5f*ripple);
    light += relief*mix(dusk,ice,blaze)*(0.04f + 11*fine*fine*fine*fine)*(0.07f + pinch*pinch);
    light += ((55 + 85*energy)*frost*blaze + 14*ice)*silky*(0.07f + pinch*pinch);
    // Fine glints ripple along the frayed edges as the wave passes.
    float fret = uv.x - 0.09f - 0.067f*sin(5*a - t + 19*uv.y);
    float trail = z + 0.054f + 0.017f*channel;
    float fleck = exp2(-1200*trail*trail - 190*fret*fret);
    float fringeLight = exp2(-1900*fret*fret - 126*trail*trail);
    float shiver = 0.5f + 0.5f*cos(23*a + 4.1f*curl.z - 2.4f*t + 28*trail + 0.98f*channel);
    float twinkle = shiver*shiver*shiver*shiver;
    light += (ice*2*fleck + frost*16*fringeLight*fleck)*twinkle*surge*surge;
    light += (ember*9*fleck*strand + frost*21*knit*fringeLight)*energy*blaze;
    float density = 1.18f*sheet + 0.028f*fog + 0.54f*slip;
    float fade = (1-smoothstep(0.082f,0.123f,s))*(1-smoothstep(0.77f,0.963f,length(p)));
    return float4(light*(0.76f + 0.95f*energy),density)*fade;
}

// The gas and the emission paths use the same petal frames. Mirror the
// lateral petals so the volume needs just one evaluation for each pair.
struct Petal {
    float3 frame;
    float tilt, roll, tint, phase;
};

inline Petal petal(uint row, float side, float t, float energy) {
    float spread = 0.87f*(1-energy) + 0.064f*sin(1.51f*t);
    switch (row) {
        case 0: return {float3(1.57f,0.82f,0.173f), spread-0.19f, 0.08f, 0.24f, t};
        case 1: return {float3(0.21f,0.86f,0.231f), spread+0.06f, -0.17f+side*0.08f, 0.5f, t+1.6f*side};
        case 2: return {float3(-0.72f,0.785f,0.142f), spread-0.27f, 0.30f, 0.1f, t+side};
        case 3: return {float3(-1.57f,0.67f,0.169f), 0.52f+0.28f*spread, -0.12f, 1, t};
        default: return {float3(0.82f,0.47f,0.061f), 0.44f+0.54f*spread, 0.22f, 0.21f, t+side*1.4f};
    }
}

// Height above the petal's local tangent plane and the two folds that
// shape both its outline and the veins on its surface.
inline float3 petalSurface(Petal f, float s, float y, float arc) {
    float flounce = sin(12*y + 3*s + 0.42f*f.phase + f.roll);
    float k = sin(34*y + 9*s + 1.1f*flounce - 0.51f*f.phase);
    float z = (0.134f + 0.071f*f.tint)*arc - y*(f.roll + 0.17f*flounce);
    z += (1.5f + f.tint)*y*y + (0.044f*flounce + 0.015f*k)*s;
    return float3(z,flounce,k);
}

inline float4 orchidPetal(float3 q, Petal f) {
    float3 frame = f.frame;
    float t = f.phase;
    q.xy = rotate(q.xy,-frame.x);
    q.xz = rotate(q.xz,-f.tilt);
    float s = q.x / frame.y;
    if (s < 0.04f || s > 1.36f) return 0;
    float arc = sin(M_PI_F*s);
    float y = q.y - f.roll*arc*(0.25f - 0.76f*s);
    float w = frame.z*(0.29f+1.01f*s);
    float3 surface = petalSurface(f,s,y,arc);
    float z = q.z - surface.x, flounce = surface.y, k = surface.z;
    if (abs(z) > 0.17f || abs(y) > w+0.14f) return 0;
    float edge = (length(float2(2*s-1,y/w))-1)*frame.z - 0.009f*k - 0.012f*flounce;
    if (edge > 0.115f) return 0;
    float base = smoothstep(0.08f,0.31f,s);
    float mask = (1-smoothstep(-0.009f,0.024f,edge))*base;
    float veil = exp2(-1150*z*z)*mask;
    float rim = exp2(-2750*z*z - 3050*edge*edge)*base;
    float v = y/(0.22f + s) + 0.024f*flounce + 0.009f*k;
    float ribs = cos(87*v + 0.74f*sin(13*s - 0.69f*t) + 1.5f*flounce);
    float filigree = exp2(-13*(ribs+1)*(ribs+1));
    float branches = sin(97*v + 27*s + k + 0.39f*t);
    float fleck = exp2(-22*branches*branches)*exp2(-8*k*k);
    float lane = exp2(-3500*y*y - 12*(s-0.37f)*(s-0.37f));
    float pulse = 0.5f+0.5f*sin(10*s-2.1f*t + flounce);
    float glint = 0.5f + 0.5f*cos(19*s + 4*k + 3*v - 2.2f*t);
    float3 pink = float3(1,0.003f,0.315f);
    float3 rose = float3(1,0.001f,0.012f);
    float3 amber = float3(1,0.22f,0.091f);
    float3 c = mix(rose,pink, smoothstep(0.25f,0.8f,s));
    float3 light = c * veil * (0.43f + 1.16f*pulse + (1.1f+12*pulse)*filigree);
    light += pink * rim * (3.7f + 11.0f*glint);
    light += amber * veil * (4*lane + 12*fleck*(0.12f+glint));
    light += float3(1,0.53f,0.258f)*rim*(2*glint + 12*fleck);
    float2 cells = float2(75*s,146*y) + float2(1.5f*flounce + 1.1f*k,2*flounce);
    float spangle = exp2(-5.5f*(2+sin(cells.x)+cos(cells.y)) - 2.2f*k*k);
    light += float3(1,0.64f,0.454f)*(veil*spangle*22*glint);
    // A thin skirt fans out just beyond the luminous cuticle.
    float wisp = edge - (0.027f+0.016f*flounce + 0.009f*k);
    float along = z - 0.026f*k;
    float filament = exp2(-6200*wisp*wisp - 3600*along*along);
    float2 uv = float2(y/(0.4f + s),s);
    float web = dot(sin(uv.xyy*float3(142,47,64) + flounce),cos(uv.yxx*float3(28,54,48) - k));
    float white = exp2(-6*web*web);
    float lattice = exp2(-620*edge*edge-2620*along*along)*base;
    light += (float3(1,0.006f,0.45f)*8.9f*filament + float3(1,0.12f,0.21f)*1.52f*lattice*white)*base*pulse;
    light += float3(1,0.44f,0.29f)*lattice*white*filigree*4.5f*glint;
    light += float3(1,0.08f,0.31f)*veil*white*1.3f*glint;
    float gas = exp2(-260*z*z - 95*edge*edge)*base;
    return float4(light + c*0.022f*gas, 4*veil + 0.29f*gas);
}

inline float4 bloomField(float3 p, float t, float energy) {
    float3 q = p;
    q.xy = rotate(q.xy, 0.14f*sin(0.55f*t) - 0.09f);
    q.xz = rotate(q.xz, 0.23f*sin(0.75f*t));
    q.yz = rotate(q.yz, 0.12f*cos(0.59f*t) + 0.05f);
    q.z += 0.205f;
    float3 wing = float3(abs(q.x),q.yz);
    float side = sign(q.x);
    float4 bloom = orchidPetal(q, petal(0,side,t,energy));
    bloom += orchidPetal(wing, petal(1,side,t,energy));
    bloom += orchidPetal(wing, petal(2,side,t,energy));
    bloom += orchidPetal(q, petal(3,side,t,energy));
    // Two small swept sepals give the collar a third tier of depth.
    bloom += orchidPetal(wing, petal(4,side,t,energy))*0.36f;
    float3 c = q-float3(0,-0.015f,0.23f);
    float3 gold = float3(1,0.46f,0.078f);
    float3 peach = float3(1,0.88f,0.59f);
    float dust = exp2(-80*dot(c,c));
    bloom.rgb += float3(1,0.012f,0.031f)*1.7f*dust;
    if (length(c) < 0.48f) {
        float3 pollen = c - float3(0,0.011f,0.111f);
        bloom.rgb += peach*50*exp2(-850*dot(pollen,pollen));
        float stroke = c.z + 0.02f;
        float2 twig = c.xy - float2(0.049f*sin(6*stroke + t),0.03f+0.40f*stroke);
        float2 v = rotate(twig, 0.42f*t + 0.7f*stroke);
        float twist = 0.036f + 0.29f*stroke;
        float2 axis = float2(abs(v.x)-twist, v.y-0.044f*cos(15*stroke));
        float end = 0.226f + 0.046f*sign(v.x);
        float cap = exp2(-2300*dot(axis,axis)-1500*(stroke-end)*(stroke-end));
        float stamen = exp2(-5300*dot(axis,axis)-28*stroke*stroke);
        float2 single = float2(v.x,v.y+0.075f+0.045f*sin(9*stroke));
        float bulb = exp2(-1600*dot(single,single)-1720*(stroke-0.161f)*(stroke-0.161f));
        float stalk = exp2(-3700*dot(single,single)-33*stroke*stroke);
        bloom.rgb += gold*(6*stalk+11*stamen+14*bulb) + peach*(29*cap+10*bulb);
        bloom.w += 2*stalk;
    }
    return bloom*((0.80f+0.66f*energy)*(1-smoothstep(0.91f,0.979f,length(p))));
}

// Aurora. Fold a thin luminous curtain around the vertical axis. The
// pleats travel sideways, the ray bundles travel upward along each pleat.
inline float4 aurora(float3 p, float t, float energy) {
    float r = length(p);
    float3 q = p;
    q.xy = rotate(q.xy, 0.46f*sin(0.66f*t) + 0.24f);
    q.yz = rotate(q.yz, 0.27f - 0.29f*cos(t*0.57f));
    float h = q.y;
    q.xz = rotate(q.xz, 0.65f*t - 1.02f*h + 0.19f*sin(3.8f*h + 0.84f*t));
    float rho = length(q.xz);
    float a = rho > 0.001f ? atan2(q.z, q.x) : 0;

    // Fold a cylinder into three drifting lobes. All angular frequencies
    // are integers so each filament continues across the seam.
    float wave = 3*a - 0.74f*t + 0.62f*sin(2*a + t*0.72f);
    float wisp = sin(5*a + 1.1f*t + 0.36f*sin(7*a - 0.88f*t));
    float sweep = sin(2*a - 1.3f*t);
    float z = h + 0.225f + 0.265f*sin(2*a + t) + 0.11f*cos(wave) + 0.044f*wisp;
    float width = 0.56f + 0.12f*sin(wave) + 0.062f*wisp;
    float d = rho - width - 0.03f*h - 0.045f*sweep - 0.01f*sin(a*10 + 1.7f*t + 2*h);
    float edge = d - 0.098f - 0.056f*wisp + 0.024f*sin(5*h + t);
    float beam = d + 0.056f + 0.045f*sweep;
    float field = exp2(-2500*d*d);
    float fine = exp2(-3400*edge*edge) + 0.46f*exp2(-3300*beam*beam);
    float hem = exp2(-2900*z*z);
    float trim = z + 0.057f + 0.028f*wisp;

    // Bundles of rays split as they rise. Fade the tightest fibers in
    // narrow folds where adjacent rays approach the slab sample spacing.
    float ray = 41*a + 1.8f*sin(wave) + 1.57f*wisp + t*3.3f + 1.21f*sin(3*h + 2*a - 1.5f*t);
    float silk = 0.5f + 0.5f*cos(ray + 1.3f*sin(8*a - t*0.73f));
    float hair = 0.5f + 0.5f*sin(69*a - 1.48f*wisp + 1.5f*sin(9*a - 0.95f*t) + 1.7f*sin(2*a + h*4 - 1.7f*t));
    hair = mix(0.44f, hair, smoothstep(0.27f,0.48f,rho));
    float plume = 0.5f + 0.5f*cos(13*a + 2.7f*sin(4*a - t) - 1.35f*t);
    float tuft = silk*silk*(0.12f + 1.2f*plume) + 0.7f*hair*hair;
    float pulse = 0.5f + 0.5f*cos(7*z - 4*t + 1.4f*wisp);
    float height = z - 0.04f*wisp - 0.12f*sweep - 0.13f*tuft;
    float shape = smoothstep(-0.037f,0.045f,z) * (1 - smoothstep(0.37f,0.72f,height));
    float active = 0.5f + 0.5f*sin(3*a + 3.3f*q.x - t*1.66f);
    float flicker = 0.095f + 1.56f*active*active;
    float3 jade = float3(0.001f,1,0.42f);
    float3 ice = float3(0.04f,1.0f,0.83f);
    float3 tint = mix(jade, float3(0.017f,0.41f,1.0f), smoothstep(0.14f,0.31f,z));
    tint = mix(tint, float3(0.48f,0.14f,1), smoothstep(0.34f,0.58f,z));
    tint = mix(tint, float3(0.94f,0.13f,0.55f), smoothstep(0.54f,0.79f,z));
    float3 light = tint*(field + 0.17f*fine)*shape*(0.10f + 10.9f*tuft*tuft)*(0.29f + 1.5f*pulse);
    light += ice*((field*32 + fine*9)*hem + 16*field*exp2(-4200*trim*trim))*(0.5f + 0.64f*tuft);
    light += jade*exp2(-80*z*z - 155*d*d)*0.61f;

    // Flecks of warm light trace a second, trailing hem.
    float tuck = z + 0.13f + 0.046f*sin(5*a - 2*t);
    float fray = sin(15*a - 1.2f*t + 3*wisp);
    float w = d + 0.14f*cos(wave) + 0.08f*sin(6*h - t);
    float3 gold = float3(1,0.77f,0.24f);
    light += mix(ice,gold,smoothstep(0.46f,0.88f,sweep))*exp2(-3700*w*w - 2800*tuck*tuck)*(5 + 29*fray*fray);
    light += float3(0.02f,0.31f,0.67f) * (0.21f + 1.7f*tuft) * exp2(-2100*w*w - 35*tuck*tuck);

    // Sparse windward filaments pull light away from the hem.
    float flare = z + 0.086f*sin(4*a + 1.4f*t) + 0.038f*sin(6*a - 1.8f*t) + 0.04f;
    float shear = d - 0.048f*cos(6*a - 2.1f*t + 2*h) - 0.16f;
    float spark = exp2(-3400*flare*flare - 3200*shear*shear);
    light += (float3(0.26f,0.75f,1) + 0.74f*ice*plume) * spark * (12 + 46*plume);
    float top = z - 0.46f + 0.11f*sweep + 0.041f*wisp;
    float line = d - 0.029f*cos(5*a + 0.98f*t) + 0.16f;
    float lip = exp2(-2100*top*top - 2400*line*line);
    light += float3(0.43f,0.23f,1)*lip*(0.6f + 19*plume*plume);
    float fall = z + 0.18f - 0.07f*sweep;
    float trail = d - 0.09f - 0.12f*cos(wave + 3.3f*h + 0.7f*t);
    float flake = exp2(-2100*trail*trail - 47*fall*fall);
    light += mix(float3(0.16f,0.12f,1),ice, smoothstep(-0.38f,0.03f,z))*flake*(0.55f + 6.4f*hair*hair*tuft);
    light *= flicker;

    // Small luminous pearl at the pinch.
    float heart = r - 0.08f + 0.009f*sin(t*2 + q.z*17 + q.x*11);
    float lens = r - 0.128f;
    light += float3(1,0.98f,0.89f)*(168*exp2(-1070*r*r) + 6*exp2(-7600*heart*heart));
    light += ice*(2*exp2(-90*r*r) + 6*exp2(-4500*lens*lens - 270*(h-0.025f)*(h-0.025f)));
    float density = 0.14f*exp2(-35*d*d) + (3.9f*field + fine) * shape;
    return float4(light*(0.88f + 0.8f*energy),density)*(1 - smoothstep(0.76f,0.977f,r));
}

// Two strokes suspended in water. Turn the brush as it rises and fold
// the outer edge back into the ink, like a vortex rolling up a plume.
inline float4 brush(float3 p, float t, float energy) {
    float r = length(p);
    float3 q = p;
    q.xy = rotate(q.xy, 0.42f*sin(0.58f*t) + 1.43f*r - 0.68f);
    q.xz = rotate(q.xz, 0.58f*t + 1.18f*q.y + 0.62f*r + 0.3f*sin(3.2f*q.y - 0.77f*t));
    float3 flow = sin(5*q.yzx + float3(-0.84f,0.77f,1.13f)*t);
    q += 0.057f*flow;
    float side = q.y + 0.28f*q.x + 0.067f*sin(7*q.x + 0.61f*t);
    q.y = abs(side);
    q.x *= sign(side);
    q.x += 0.155f - 0.59f*q.y;
    q.z += 0.11f*sin(5*q.y + 3*q.x - 0.69f*t);
    // The front of each plume curls back over its own tail. Current
    // on the outer edge turns the thin layers back around one another.
    float rho = length(q.xz);
    float2 pos = q.xz/max(0.16f,rho);
    float phase = 3.2f*pos.x + 1.03f*t;
    float crest = 0.64f*sin(phase) + 0.56f*pos.y;
    float2 uv = float2(rho - 0.31f - 0.065f*flow.z, q.y - 0.428f + 0.097f*crest);
    float lobes = 0.5f + 0.5f*sin(3.1f*pos.y - 0.73f*t + 1.3f*pos.x);
    float tube = dot(uv,uv);
    float2 curl = rotate(uv, 0.43f*crest + (5.19f + 0.84f*sin(t))*exp2(-17*tube));
    float2 fade = curl - float2(-0.18f,0.09f);
    curl += rotate(fade, -2.7f*exp2(-48*dot(fade,fade))) - fade;
    float3 eddy = 11*q + 1.5f*flow.zxy;
    float3 band = sin(eddy.yzx)*cos(eddy+0.44f*t);
    float3 tip = 2.2f*eddy + 1.3f*band;
    float grain = dot(sin(tip),cos(tip.yzx - 0.57f*t));
    curl += 0.017f*band.xy + 0.005f*grain;
    float x = curl.x;
    float d = curl.y - 0.032f*sin(11*x + 1.3f*flow.z - t) + 0.031f;
    float s = d - 0.075f - 0.03f*flow.y;
    float k = d + 0.095f + 0.029f*sin(12*x + t);
    float pigment = exp2(-1400*d*d) + 0.18f*exp2(-1140*s*s) + 0.29f*exp2(-1700*k*k);
    float body = exp2(-21*tube);
    float enamel = 0.5f + 0.5f*sin(53*x + 2.3f*flow.y + 5*d);
    float trace = x - 0.12f + 0.036f*flow.x;
    float blade = exp2(-1300*trace*trace - 1700*d*d);
    float seed = x + 0.126f - 0.033f*flow.y;
    float filament = exp2(-1400*seed*seed - 720*k*k);
    float splash = dot(sin(eddy),cos(eddy.yzx)) + 0.13f*grain;
    float vein = exp2(-29*splash*splash);
    float minerals = vein*exp2(-33*band.x*band.x);
    float dust = minerals*body;
    float tide = 0.5f + 0.5f*cos(6*pos.x - 1.64f*t + sin(4*pos.y + t));
    float3 ink = float3(0.002f,0.004f,0.009f);
    float3 red = float3(1,0.003f,0.009f);
    float3 amber = float3(1,0.46f,0.063f);
    float3 pearl = float3(1,0.89f,0.69f);
    float wet = pigment*body;
    float density = body*(2.4f + 31*pigment + 8*vein)*(0.32f + 0.87f*lobes);
    float fire = (side > 0 ? 1.0f : 0.16f)*(0.27f + 49*lobes*lobes)*wet*(0.028f + 1.4f*enamel*enamel*enamel);
    float dustLight = (0.046f + tide*tide)*(5*dust + 1.7f*vein*wet);
    float gold = (29*blade + 28*filament)*(0.007f + 1.08f*tide*tide);
    float3 emission = ink*density + red*fire + amber*(gold + dustLight);
    emission += pearl*(78*blade*vein + 61*filament*minerals)*tide;
    // Keep the gaps dark. A mist of gold traces the disturbed surface.
    float shadow = smoothstep(-0.71f,0.4f,flow.y - 0.3f*flow.z + 0.58f*band.z);
    emission *= 0.067f + 0.93f*shadow;
    density *= 0.46f + 0.54f*shadow;
    float peel = uv.x + 0.16f + 0.05f*sin(12*uv.y - t + flow.z);
    float fold = exp2(-1290*peel*peel - 74*uv.y*uv.y);
    float silk = exp2(-2860*(peel - 0.061f)*(peel - 0.061f) - 39*uv.y*uv.y);
    emission += (red*9*fold + amber*2*silk)*(0.025f + lobes*tide);
    emission += pearl*(12*fold*vein + 28*silk*minerals)*(0.018f + tide*tide);
    float glaze = uv.y - 0.05f + 0.075f*flow.y - 0.026f*grain;
    float ridge = exp2(-55*uv.x*uv.x - 1100*glaze*glaze);
    float dusting = exp2(-28*uv.x*uv.x - 280*glaze*glaze);
    float droplets = exp2(-32*splash*splash - 12*band.y*band.y);
    float drift = 0.5f + 0.5f*cos(t*1.42f + flow.x + 4*pos.y);
    emission += (red*11*ridge + amber*2*dusting*vein)*drift*(0.015f+lobes*lobes);
    emission += pearl*28*droplets*dusting*drift;
    // The winding stream feeding each bloom.
    float stem = q.x + 0.25f - q.y*q.y - 0.059f*flow.z;
    float along = q.z + 0.03f*grain - 0.1f*flow.x;
    float stream = exp2(-99*stem*stem - 118*along*along - 14*uv.y*uv.y);
    float lip = exp2(-1340*(stem+0.081f)*(stem+0.081f) - 307*along*along - 8*uv.y*uv.y);
    float dye = smoothstep(0.015f,0.185f,abs(side));
    emission += (red*4*stream + amber*lip*7)*(0.17f + drift);
    emission *= dye;
    float needle = q.z + 0.034f*grain + 0.29f*q.x - 0.11f*flow.x;
    float quill = exp2(-1250*needle*needle - 11*uv.y*uv.y - 19*uv.x*uv.x);
    float flick = exp2(-670*(uv.x-0.117f)*(uv.x-0.117f));
    emission += (red*4 + amber*9*flick + pearl*12*vein)*quill*dye*drift;
    density = (density + 4*stream + 6*quill)*dye;
    // A tiny suspended bead catches the light at its moving lip.
    float3 core = p + 0.032f*flow + 0.018f*sin(19*p.zxy + t*1.1f);
    float seedLight = dot(core,core);
    float bead = length(core) - 0.089f - 0.011f*energy;
    float lipLight = exp2(-1720*bead*bead) * smoothstep(-0.016f,0.09f,core.y - 0.32f*core.z);
    float pearlLight = exp2(-2070*seedLight);
    emission += red*(1.4f*exp2(-88*r*r) + 4*lipLight) + pearl*(135*pearlLight + 5*lipLight) + amber*(9*exp2(-322*seedLight));
    // A torn outer ribbon trails the rim.
    float halo = r - 0.74f - 0.035f*flow.y - 0.017f*band.z;
    float fluke = exp2(-790*halo*halo);
    float veil = exp2(-14*(d+0.21f)*(d+0.21f))*exp2(-8*x*x);
    float flare = dye*veil*fluke*smoothstep(-0.46f,0.73f,flow.z);
    emission += red*(0.31f + 4*enamel*enamel)*flare;
    emission += amber*(4*pigment + 9*vein)*flare + pearl*21*minerals*flare;
    float edge = 1 - smoothstep(0.72f,0.96f,r);
    return float4(emission*(0.82f + 0.89f*energy),density)*edge;
}

// Wave ages are normalized to an 820 ms crossing. The leading edge
// displaces the dye and leaves an illuminated wake on the same streamlines.
inline float wavefront(float r, float3 age) {
    float3 delta = r - (1.33f*age - 0.17f);
    float3 strength = smoothstep(0.0f, 0.16f, age) * (1 - smoothstep(0.78f, 1.0f, age));
    return dot(strength, exp2(-85*delta*delta));
}

// Stretch a cap of the photosphere down the suction axis while the far
// hemisphere holds its shape. The map is monotone along the axis, so we
// can push particles through it and sample the gas with its exact inverse.
inline float3 drawOut(float3 p, float4 pull, float look, bool inverse) {
    if (pull.w <= 0) return p;
    float3 n = pull.xyz;
    float a = dot(p,n);
    float3 v = p - a*n;
    EclipseRelease coil = eclipseRelease(look,pull.w);
    float rise = smoothstep(0.0f,0.38f,pull.w)*(1 - coil.squeeze);
    float drain = smoothstep(0.36f,0.87f,pull.w);
    float lengthScale = 1 - 0.71f*drain - 0.23f*coil.squeeze + 0.085f*coil.rebound;
    float stretch = 1.49f*rise*(1 - 0.46f*drain);
    float cap = max(0.0f,a + 0.19f);
    float z = inverse ? a : lengthScale*a + stretch*cap*cap;
    float width = (1 - 0.81f*smoothstep(0.13f,0.80f,pull.w)) /
                  (1 + 1.41f*rise*smoothstep(-0.08f,0.82f,z));
    float twist = rise*(0.8f + 4.4f*z + 1.54f*drain);
    // Wind each cross section at a different rate. Using the displaced
    // axis coordinate preserves the exact inverse for every gas sample.
    width *= 1 - 0.18f*coil.squeeze + 0.06f*coil.rebound;
    twist += (1.04f - 1.37f*z)*(coil.squeeze - 0.18f*coil.rebound);
    if (inverse) {
        float d = z + 0.19f*lengthScale;
        a = d > 0 ? 2*d/(lengthScale + sqrt(lengthScale*lengthScale + 4*stretch*d)) - 0.19f
                  : z/lengthScale;
        twist = -twist;
        width = 1/width;
    }
    return n*(inverse ? a : z) + width*(v*cos(twist) + cross(n,v)*sin(twist));
}

// Shear neighboring columns at different speeds. Use transverse rest
// coordinates so the same hot lane carries its surface, arch and wisps.
inline float drag(float3 v, float t) {
    float3 flow = sin(11*v.yzx + float3(0.77f,-0.64f,0.34f)*t);
    float3 w = 18*v + 1.44f*flow;
    float billow = dot(sin(w),cos(w.yzx + 1.35f*t));
    float curl = dot(cos(2.41f*w + flow.zxy),sin(1.7f*w.zxy - 1.3f*t));
    float edge = billow + 0.38f*curl;
    return 0.14f + 0.51f*smoothstep(-0.8f,1.4f,edge) + 2.26f*exp2(-4.6f*(edge-1.03f)*(edge-1.03f));
}

// The dense nose moves nearly as one. Behind it the atmosphere spills
// into twisting fingers. The axial map is monotone for each strand, with
// an analytic inverse for density, lighting and occlusion.
inline float3 stretchStar(float3 p, float4 strain, float t, bool inverse) {
    if (strain.w <= 0) return p;
    float3 axis = strain.xyz;
    float amount = strain.w;
    float a = dot(p,axis);
    float3 v = p - a*axis;
    float k = !inverse && a < 0 ? amount*drag(v,t) : 0.12f*amount;
    float z = inverse ? a : a*(1+k)/(1+k*abs(a));
    float behind = smoothstep(0.0f,0.81f,-z);
    float shear = behind*amount;
    float width = 1 - 0.072f*amount - 0.21f*shear;
    float3 wind = sin(9*z + t*float3(3.1f,2.3f,-2.7f));
    float3 shift = 0.081f*shear*cross(axis,wind);
    float twist = shear*(1.08f + 0.47f*wind.x);
    if (inverse) {
        v = (v - shift)/width;
        v = v*cos(twist) - cross(axis,v)*sin(twist);
        k = z < 0 ? amount*drag(v,t) : 0.12f*amount;
        return v + axis*(z/(1 + k*saturate(1-abs(z))));
    }
    return axis*z + shift + width*(v*cos(twist) + cross(axis,v)*sin(twist));
}

// Once captured, peel gas from the terminal-facing side into the neck
// of the stream. Reverse this same deformation when the star is caught.
inline float4 strainOf(constant float4 *params) {
    float4 pull = params[11];
    if (pull.w <= 0.05f) return params[14];
    float opening = params[15].x == 2 ? 0.09f : 0.05f;
    float funnel = smoothstep(opening,0.29f,pull.w)*(1 - smoothstep(0.39f,0.74f,pull.w));
    return float4(-pull.xyz,0.42f*funnel);
}

// Apply the same inverse deformation to gas and to the light it receives.
inline float3 restPosition(float3 p, constant float4 *params, float wave) {
    if (solarStar(params)) {
        p = drawOut(p,params[11],params[15].x,true);
        p /= params[12].w;
        p = stretchStar(p,strainOf(params),params[0].x,true);
    }
    float3 lag = float3(params[3].w, params[4].w, params[5].w);
    float r = length(p);
    float interior = 1 - smoothstep(0.48f, 0.94f, r);
    p += lag * interior * (0.34f + 0.66f*r);
    p *= 1 - 0.071f*wave*interior;
    p.xy = rotate(p.xy, 0.15f*wave - 1.04f*params[0].z*interior);
    return p;
}

inline float4 volume(float3 p, constant float4 *params) {
    float4 clock = params[0];
    float style = params[6].x;
    float wave = wavefront(length(p), params[6].yzw);
    float3 position = p;
    p = restPosition(p,params,wave);
    float4 gas;
    if (style == 0) {
        float shape = params[1].w;
        if (shape == 1) gas = vortex(p, clock.x, clock.y);
        else if (shape == 2) gas = bloomField(p, clock.x, clock.y);
        else if (params[2].w == 1) {
            // Preserve optical depth as the seed grows inside a wider field.
            if (dot(p,p) > 1) return 0;
            gas = params[15].x == 0 ? solarField(p, clock.x, clock.y, params[12].y, params[13], strainOf(params))
                                    : atmosphere(p,params,wave,position);
            gas /= params[12].w;
        } else gas = stellarField(p, clock.x, clock.y, params[1].rgb, params[2].rgb);
    } else if (style == 1) {
        gas = aurora(p, clock.x, clock.y);
    } else {
        gas = brush(p, clock.x, clock.y);
    }
    float gain = solarStar(params) ? 0.34f : 1.2f;
    gas.rgb *= 1 + gain*wave;
    return gas;
}
} // namespace Plasma

// The cache stays in object space as the viewer moves. Its RGB carries
// radiant sources, A the absorption coefficient per unit of distance.
kernel void slzVoiceSources(texture3d<half, access::write> source [[texture(0)]],
                            constant float4 *params [[buffer(0)]],
                            uint3 index [[thread_position_in_grid]]) {
    float3 p = (float3(index) + 0.5f) * (2.0f/source.get_width()) - 1;
    float4 gas = 0;
    if (dot(p,p) < 1) {
        gas = Plasma::volume(p, params);
        // Bound the influence of an unresolved spark on adjacent voxels.
        gas.rgb = gas.rgb / (1 + 0.12f*gas.rgb);
    }
    source.write(half4(gas), index);
}

namespace Stream {
inline float hash(uint n) {
    n ^= n >> 16;
    n *= 0x7feb352du;
    n ^= n >> 15;
    n *= 0x846ca68bu;
    n ^= n >> 16;
    return float(n >> 8) * (1.0f / 16777216.0f);
}

inline float3 current(float3 p, float t) {
    float3 q = p + t * float3(0.81f, -0.49f, 0.63f);
    return sin(q.zxy) + cos(q.yzx);
}

inline float3 velocity(float3 p, float t) {
    float3 v = current(5*p, t);
    return v + 0.24f*current(14*p + 1.2f*v, -1.35f*t);
}

inline float3 star(float u, float3 seed, float t, float power) {
    float a = 2*M_PI_F*seed.x + 0.65f*t;
    float rise = sin(M_PI_F*u);
    float arc = (u - 0.5f)*(1.35f + 1.62f*seed.y);
    float radius = 0.313f + rise*(0.074f + 0.41f*seed.z + 0.09f*power);
    // Adjacent magnetic lines separate at the apex and converge at their feet.
    float twist = 9*u + seed.x*5 + 0.7f*t;
    radius += rise*(0.033f*sin(twist) + 0.016f*sin(2*twist + 1.4f*seed.z));
    float3 p = radius*float3(cos(arc),sin(arc),0);
    p.yz = Plasma::rotate(p.yz, seed.y*5 + 0.37f*cos(t));
    p.xy = Plasma::rotate(p.xy, a);
    p.xz = Plasma::rotate(p.xz, 0.43f*t + 2.15f*seed.z);
    return p;
}

inline float3 vortex(float u, float3 seed, float t, float power) {
    float a = seed.x*2*M_PI_F + 3.41f*(u-0.5f) + 0.44f*t;
    float d = (seed.y < 0.48f ? -0.158f : 0.133f) + (seed.z-0.5f)*(0.03f+0.074f*power);
    float lift = (seed.y-0.5f)*0.175f + 0.11f*sin(M_PI_F*u)*sin(3*a + t);
    Plasma::Ring ring = Plasma::ringFrame(a,t);
    float ripple = ring.ripple, crest = ring.crest;
    float x = d + (d < 0 ? 0.034f*ripple : 0.039f*crest);
    float y = lift + (d < 0 ? 0.085f : 0.0f) - 0.056f*sin(15*x + 2*crest + 0.91f*t);
    float2 v = float2(x,y);
    float3 w = float3(13*v, 8*a - t);
    float3 curl = sin(w.yzx + sin(w.zxy + 0.75f*t));
    v -= 0.022f*curl.xy + 0.005f*sin(2*w.zx + curl.yz);
    float2 uv = Plasma::rotate(v, -ring.twist - 2.1f*exp2(-30*dot(v,v)));
    float theta = a + 0.68f*t;
    float3 p = float3((ring.radius + uv.x)*float2(cos(theta),sin(theta)), ring.height + uv.y);
    p.yz = Plasma::rotate(p.yz, -0.13f - 0.22f*sin(0.87f*t));
    p.xz = Plasma::rotate(p.xz, -0.18f*cos(0.71f*t));
    return p;
}

// Release pollen just above the petal into the same volume.
inline float3 pollen(float u, float3 seed, float t, float energy) {
    uint id = min(5u, uint(saturate(seed.x)*6));
    float lane = (seed.y-0.5f)*2.15f;
    float lift = 0.016f + (0.039f + 0.244f*pow(saturate(seed.z),3.0f))*sin(M_PI_F*u);
    float s = 0.16f + 0.84f*u;
    float side = id == 2 || id == 4 ? -1.0f : 1.0f;
    Plasma::Petal f = Plasma::petal((id+1)/2,side,t,energy);
    float arc = sin(M_PI_F*s);
    float y = lane*f.frame.z*(0.29f+1.01f*s)*sqrt(max(0.0f,4*s*(1-s)));
    float z = Plasma::petalSurface(f,s,y,arc).x;
    float3 p = float3(s*f.frame.y, y+f.roll*arc*(0.25f-0.76f*s), z+lift);
    p.xz = Plasma::rotate(p.xz, f.tilt);
    p.xy = Plasma::rotate(p.xy, f.frame.x);
    p.x *= side;
    p.z -= 0.205f;
    p.yz = Plasma::rotate(p.yz, -0.12f*cos(0.59f*t)-0.05f);
    p.xz = Plasma::rotate(p.xz, -0.23f*sin(0.75f*t));
    p.xy = Plasma::rotate(p.xy, 0.09f-0.14f*sin(0.55f*t));
    return p;
}

// Two feet embedded just below the photosphere. Fan the field lines apart
// as they rise, twist the sheet, and pinch them together again as they drain.
struct Prominence {
    float progress, longitude;
    float lift, span, turn;
    float3 normal, across, pole;
};

inline Prominence prominence(float4 event, float t, bool active) {
    float age = event.x;
    float seed = event.z;
    float a = seed + (active ? 0.13f*age : 0.22f*t);
    float slant = 0.49f*sin(seed*5.7f + 0.62f*age);
    float3 n = float3(cos(a)*cos(event.w),sin(a)*cos(event.w),sin(event.w));
    float3 tangent = float3(-sin(a),cos(a),0);
    float3 across = tangent*cos(slant) + cross(n,tangent)*sin(slant);
    float life = smoothstep(0.0f,0.36f,age)*(1-smoothstep(0.59f,0.98f,age));
    float h = active ? 0.175f + 0.29f*event.y : 0.084f + 0.14f*event.y;
    float span = active ? 0.105f+0.045f*event.y : 0.048f + 0.047f*event.y;
    float turn = sin(seed*7.42f + 0.5f);
    return {age, seed, 0.052f+h*life, span, turn, n, across, cross(n,across)};
}

inline float3 arc(Prominence f, float u, float3 strand, float t, float power) {
    float r = Plasma::photosphere(power) - 0.01f;
    float angle = M_PI_F*u;
    float rise = sin(angle);
    float x = -cos(angle);
    float phase = f.longitude*6 + 1.6f*t;
    float twist = 10*u + phase + 1.1f*sin(7*u - 9*f.progress);
    float2 curl = Plasma::rotate(strand.xy,twist);
    float width = f.span*(0.10f + 0.90f*rise);
    float across = f.span*x*(1 + 0.58f*rise) + width*(0.42f*curl.x + 0.66f*f.turn*rise);
    float along = sqrt(r*r - f.span*f.span) + f.lift*rise*(0.92f + 0.31f*strand.z);
    along += width*(0.19f*sin(7*u-phase) + 0.19f*curl.y);
    float z = width*(0.44f*curl.y + 0.39f*sin(6*u+phase) + 0.75f*f.turn*rise);
    float3 p = along*f.normal + across*f.across + z*f.pole;
    float3 v = current(8*p,0.87f*t);
    return p + rise*(0.015f*v + 0.007f*current(23*p + v,t));
}

// A loose fan of threads winds into the nascent star. Each current has its
// own latitude and pitch. Keep the orbits in object space as the head moves.
inline float3 inlet(float u, float4 birth, float k, float3 seed, float3 strand) {
    float t = birth.x;
    float close = smoothstep(0.06f + 0.13f*seed.x,0.88f,birth.y);
    float end = 0.32f*birth.w;
    float start = 0.58f + 0.25f*seed.z;
    float d = 1 - u*(0.64f + 0.36f*u);
    float r = end + (start-end)*d*(1 - 0.97f*close);
    float drift = 3.8f*u - 2.3f*t + 6.28f*seed.x;
    float theta = k*2.39996f + 0.39f*t + 0.31f*sin(drift)
                + (1.01f + seed.y*2.5f)*u*u + 1.7f*close;
    float latitude = 0.77f*sin(4.3f*k + 0.76f) + 0.30f*cos(drift*0.73f + k);
    float3 n = float3(cos(theta)*cos(latitude),sin(theta)*cos(latitude),sin(latitude));
    float3 east = float3(-sin(theta),cos(theta),0);
    float3 up = cross(n,east);
    // A curling sheet splits and rejoins. Smaller folds travel inward with
    // the grains, instead of boiling in place.
    float roll = 8*u - 5.1f*t + 5*seed.z;
    float2 sheet = Plasma::rotate(float2(strand.x,0.18f*strand.y + 0.15f*sin(6*strand.x+roll)),roll);
    float3 p = r*n + (0.021f+0.21f*r)*(east*sheet.x + up*sheet.y + 0.18f*n*strand.z);
    float3 bend = sin(8*p.yzx + drift + 0.7f*cos(6*p.zxy - t));
    float3 curl = sin(21*p.zxy + 1.7f*bend.yzx - 2.2f*t);
    p += r*(0.086f*bend + 0.025f*curl + 0.009f*sin(71*p.yzx + 2*curl + roll));
    return p;
}

// The second half of the dispatch is present only while the star forms.
// Eight currents each carry 32 strands of 256 depth-filtered grains.
inline float gather(constant float4 *params, uint id, float3 branch, float salt,
                    thread float3 &p, thread float3 &line, thread bool &warm,
                    thread float &dust) {
    float4 birth = params[12];
    uint group = id/256;
    uint lane = group/32;
    float3 seed = float3(hash(27+lane),hash(36+lane),hash(704+lane));
    float t = birth.x;
    float delay = 0.16f*seed.x + 0.044f*branch.z;
    float age = t - delay;
    float speed = 0.67f + 0.25f*seed.y;
    float travel = age*speed + 0.42f*birth.y*birth.y;
    float u = fract((float(id%256)+0.36f*salt)/256 + travel + branch.z);
    float arrival = 0.5f + 0.5f*sin(5.1f*(travel-u) + 1.8f*lane);
    float plume = 0.18f + 0.91f*arrival*arrival;
    // Let a bright head fall from each outer pocket, followed by a moving wake.
    float head = 0.18f + 1.78f*travel + 0.18f*birth.y;
    float front = head-u;
    float fade = smoothstep(0.0f,0.16f,age)*smoothstep(-0.12f,0.045f,front);
    fade *= smoothstep(0.0f,0.17f,u)*(1 - smoothstep(0.89f,1.0f,u));
    fade *= 1 - smoothstep(0.47f,0.88f,birth.y);
    if (fade <= 0) return 0;
    float grain = hash(group+457);
    dust = smoothstep(0.64f,0.99f,grain);
    float3 strand = branch-0.5f;
    strand.x += 0.19f*strand.z + 0.58f*dust*strand.y;
    p = inlet(u,birth,float(lane),seed,strand);
    line = inlet(u+1.0f/256,birth,float(lane),seed,strand)-p;
    float r = length(p);
    float3 scatter = float3(salt,hash(id+216),hash(id+234))-0.5f;
    float3 lag = float3(params[3].w,params[4].w,params[5].w);
    p += r*((0.002f+0.26f*dust)*scatter - 0.84f*lag);
    float knot = exp2(4.6f*(cos(11*(u-travel) + 6.28f*seed.z + 1.8f*strand.x)-1));
    float wave = 0.5f + 0.5f*cos(29*u-23*t + 6*grain + 1.17f*sin(15*u-11*t));
    float spark = smoothstep(0.94f,1.0f,salt);
    float crest = exp2(-148*front*front);
    float light = (0.003f + 0.017f*wave*wave + 0.078f*knot)*plume + 0.046f*crest;
    bool spine = group%9 == 0;
    warm = spine || grain < 0.31f;
    light *= (spine ? 1.73f : 0.58f)*(0.41f + 0.91f*seed.y)*(0.7f + 3.8f*spark);
    light += dust*spark*(0.013f + 0.17f*knot);
    return light*fade*(0.27f + 1.52f*r)*(1-smoothstep(0.81f,0.96f,r));
}

inline float solar(constant float4 *params, uint id, float3 branch, float salt,
                   thread float3 &p, thread float3 &line, thread bool &warm) {
    // Reuse the existing 256 stream groups. Four speech events get 32
    // strands each, and eight small quiet arches get 16 strands each.
    uint group = id / 256;
    bool active = group < 128;
    uint lane = active ? group / 32 : (group-128) / 16;
    float t = params[0].x;
    float power = params[0].y;
    // Each Swift matrix column stores age, strength, longitude and latitude.
    float4 event;
    if (active) {
        event = params[7+lane];
        if (event.y <= 0) return 0;
    } else {
        // Quiet convection drives smaller, staggered arches. Their outer
        // envelopes vanish before the next active region appears.
        float phase = t*(0.27f + 0.16f*hash(lane+12)) + hash(lane+121);
        float key = float(lane)*2.39996f + 1.37f*floor(phase);
        event = float4(fract(phase),0.57f+0.41f*cos(7*key),key,0.76f*sin(key*5.1f));
    }
    float age = event.x;
    float live = smoothstep(0.0f,0.095f,age)*(1-smoothstep(0.85f,1.0f,age));
    if (live <= 0) return 0;
    Prominence f = prominence(event,t,active);
    // Fan the curtain into a hot inner arch and wispy, cooler sheaths.
    float3 strand = branch-0.5f;
    strand.z += 0.087f*cos(11*branch.y);
    float grain = hash(4607+group);
    float dust = smoothstep(0.63f, 1.0f, grain);
    float u = fract((float(id % 256)+salt*0.3f)/256 + age*(1.31f + 0.28f*branch.x) + grain);
    float3 center = arc(f,u,strand,t,power);
    line = arc(f,u+1.0f/256,strand,t,power) - center;
    float3 scatter = float3(salt,hash(id+915),hash(id+917))-0.5f;
    p = center + scatter*(0.001f+0.088f*dust*sin(M_PI_F*u));
    // Successive knots run from one foot to the other, leaving a cooling wake.
    float head = age*1.38f - 0.15f*branch.z;
    float front = head - u;
    float wake = smoothstep(-0.06f,0.025f,front)*(1-smoothstep(0.28f,0.93f,front));
    float hot = exp2(-212*front*front);
    float streak = 0.5f + 0.5f*cos(37*u - 69*age + 11*grain + 1.8f*sin(14*u + grain*8));
    float fire = 0.017f*wake + hot*0.065f + 0.061f*wake*streak*streak;
    // The discharge runs along a few white-hot threads inside the cooling spray.
    float sparkle = smoothstep(0.91f,1.0f,salt);
    bool spine = group % 6 == 1;
    warm = spine || branch.x < 0.38f;
    if (spine) fire *= 1.62f + 1.83f*streak;
    float settle = smoothstep(0.74f,0.97f,u)*exp2(-174*(age-0.83f)*(age-0.83f));
    fire += 0.042f*settle;
    if (active) {
        float drain = exp2(-185*(front-0.12f)*(front-0.12f))*smoothstep(0.47f,0.92f,u);
        fire += (0.085f + 0.29f*sparkle)*drain;
    }
    fire *= 0.32f + 0.7f*grain + 2.91f*dust*sparkle;
    // A small fraction of the wind escapes from just above each crest.
    // Fade it before the age wraps so individual sparks never teleport.
    if (grain > 0.80f) {
        float lift = sin(M_PI_F*u);
        p += lift*lift*(0.24f*scatter + 0.17f*salt*f.normal);
        fire *= 0.04f + 1.17f*sparkle;
        warm = true;
    }
    float fade = smoothstep(0.0f,0.025f,min(u,1-u));
    return fire*live*fade*(active ? 1.03f*event.y : 0.34f);
}

// Fine emitters in the same 3D coordinates as the continuous gas. The
// equatorial sheet carries a few hot striations and a circulating wave of
// bright knots. On the two suns the same budget lights 512 fine spicules.
inline float3 orbit(float angle, float3 seed, float t) {
    float2 q = float2(cos(angle),sin(angle));
    float r = 0.463f + 0.23f*seed.x + 0.048f*q.x + 0.021f*q.x*q.y;
    float y = (seed.y-0.5f)*0.048f - 0.07f*q.x*q.y;
    y -= 0.009f*sin(38*r - 7*t + 5*q.y);
    q = Plasma::rotate(q,-1.92f*t + 9.1f*r - 0.69f*sin(3.8f*r - 1.8f*t));
    float3 p = float3(q.x*r,y,q.y*r);
    p.yz = Plasma::rotate(p.yz,0.38f-0.23f*cos(t*0.7f));
    p.xy = Plasma::rotate(p.xy,-0.47f-0.12f*sin(t*0.64f));
    return p;
}

inline float windLight(uint id, float t, float power, float look, float salt,
                       thread float3 &p, thread float3 &line, thread bool &warm) {
    if (look == 3) {
        uint k = id / 256;
        float3 seed = float3(hash(k+45),hash(k+89),hash(k+71));
        float u = (float(id%256) + salt*0.44f)/256;
        float angle = 6.2831853f*(u + seed.z) + (seed.y-0.5f)*t;
        p = orbit(angle,seed,t);
        line = orbit(angle + 0.02454f,seed,t) - p;
        float crest = Plasma::band(3*sin(angle + 4*t + 7*seed.x));
        warm = seed.y < 0.43f;
        return (0.004f + 0.055f*crest)*(0.16f+power+seed.z)*smoothstep(0.15f,1.0f,salt);
    }
    uint k = id / 64;
    float3 seed = float3(hash(k+100),hash(k+221),hash(k+844));
    float u = (float(id%64) + salt*0.35f)/64;
    float cycle = fract(t*(0.45f+0.43f*seed.x)+seed.y);
    float z = 2*seed.z-1;
    float azimuth = 2.39996f*float(k) + 0.26f*t;
    float3 n = float3(sqrt(1-z*z)*float2(cos(azimuth),sin(azimuth)),z);
    float pulse = sin(M_PI_F*cycle);
    float reach = (look == 2 ? 0.33f : 0.18f)*(0.41f+seed.y)*pulse;
    float h = u*reach;
    float3 tangent = float3(-n.y,n.x,0);
    float3 sway = 0.21f*current(5*n,0.7f*t);
    p = (Plasma::photosphere(power) + h)*n + h*(sway-0.52f*u*tangent);
    line = (n+sway-1.04f*u*tangent)*(reach/64);
    float flash = Plasma::band(14*(u-cycle));
    warm = seed.x < 0.38f;
    return (0.021f+0.12f*flash)*(0.18f+seed.x+power)*pulse*pulse*(1-u);
}

// Integrate the glow around the same spine in the low-frequency light
// volume. Cooling arches still illuminate the gas after the head passes.
inline float4 spill(float3 p, constant float4 *params) {
    float3 glow = 0;
    float rain = 0;
    for (uint i=0; i<4; ++i) {
        float4 event = params[7+i];
        if (event.y <= 0) continue;
        float t = params[0].x;
        float power = params[0].y;
        Prominence f = prominence(event,t,true);
        if (dot(f.normal,p) < 0.07f || event.x >= 1) continue;
        float age = event.x;
        float live = smoothstep(0.0f,0.084f,age)*(1-smoothstep(0.80f,1.0f,age));
        float front = 1.38f*age - 0.075f;
        float3 from = arc(f,0,0,t,power);
        float3 foot = from;
        float light = 0;
        for (uint j=1; j<=12; ++j) {
            float u = float(j)/12;
            float3 to = arc(f,u,0,t,power);
            float3 segment = to-from;
            float k = saturate(dot(p-from,segment)/max(0.00001f,dot(segment,segment)));
            float3 v = from + k*segment - p;
            float d = front - (u+(k-1)/12);
            float wake = smoothstep(-0.112f,0.0f,d)*(1-smoothstep(0.09f,0.74f,d));
            float radiance = 0.28f*wake + exp2(-56*d*d);
            light = max(light,radiance*exp2(-158*dot(v,v)));
            if (params[15].x > 0) {
                // The material following the bright knot cools and falls
                // down the far side of the same arch. It can absorb light.
                float tail = d-0.18f;
                rain = max(rain,live*event.y*smoothstep(0.38f,0.84f,u)*
                           exp2(-642*dot(v,v) - 49*tail*tail));
            }
            from = to;
        }
        float3 a = p-foot, b = p-from;
        float eruption = exp2(-422*dot(a,a) - 145*(age-0.11f)*(age-0.11f));
        float returnGlow = exp2(-350*dot(b,b) - 117*(age-0.812f)*(age-0.812f));
        // The descending knot heats a widening patch on the chromosphere.
        float spread = max(0.0f, age-0.74f);
        float dist = length(b) - 0.91f*spread;
        float altitude = length(p) - Plasma::photosphere(power) - 0.014f;
        float impact = smoothstep(0.0f,0.067f,spread)*exp2(-750*dist*dist - 620*altitude*altitude);
        if (params[15].x == 2) {
            // A bright bead moves along the limb from the first footpoint
            // to the second while the flare rises and falls above it.
            float3 point = normalize(mix(foot,from,smoothstep(0.07f,0.8f,age)));
            float3 gap = p - point*(Plasma::photosphere(power) + 0.017f);
            float envelope = Plasma::band((age-0.29f)*4.7f) + 0.65f*Plasma::band((age-0.8f)*7.5f);
            float bead = exp2(-1260*dot(gap,gap)) + 0.058f*exp2(-151*dot(gap,gap));
            bead *= Plasma::band(3.4f*dot(point,params[5].xyz));
            glow += float3(1,0.83f,0.35f)*live*event.y*envelope*bead*94;
        }
        glow += live*event.y*(float3(0.58f,0.12f,1)*light*2.44f +
            float3(1,0.74f,0.33f)*(eruption*41 + returnGlow*57 + impact*8));
    }
    return float4(glow,rain);
}

} // namespace Stream

// Approximate soft shadows from an internal emitter by widening the cone
// toward it. Mip levels also give us two scales of diffuse local bounce.
kernel void slzVoiceLighting(texture3d<half, access::sample> source [[texture(0)]],
                             texture3d<half, access::write> lighting [[texture(1)]],
                             constant float4 *params [[buffer(0)]],
                             uint3 index [[thread_position_in_grid]]) {
    constexpr sampler s(coord::normalized, address::clamp_to_zero, filter::linear, mip_filter::nearest);
    float3 uv = (float3(index) + 0.5f) / float(lighting.get_width());
    float3 p = 2*uv - 1;
    float r2 = dot(p,p);
    if (r2 > 1) {
        lighting.write(half4(0), index);
        return;
    }
    float style = params[6].x;
    float3 lag = float3(params[3].w,params[4].w,params[5].w);
    if (Plasma::solarStar(params)) {
        float wave = Plasma::wavefront(sqrt(r2),params[6].yzw);
        p = Plasma::restPosition(p,params,wave);
        float3 bounce = float3(source.sample(s, uv, level(2)).rgb);
        float4 spill = Stream::spill(p,params)/params[12].w;
        if (params[15].x == 0) {
            lighting.write(half4(float4(spill.rgb + bounce*0.071f,0.79f)),index);
            return;
        }
        // Filter nearby emission at two scales. Integrate extinction toward
        // the surface to keep shadowed folds distinct from lit streamers.
        float3 ray = (uv - 0.5f)*min(0.36f,max(0.0f,1 - Plasma::photosphere(params[0].y)/max(length(p),0.001f)));
        float4 local = float4(source.sample(s,uv-ray*0.25f,level(1)));
        float4 far = float4(source.sample(s,uv-ray*0.69f,level(2)));
        float through = exp2(-length(ray)*(local.w+far.w)*0.75f);
        float falloff = 1 - smoothstep(0.49f,0.94f,sqrt(r2));
        float3 halo = (0.065f*bounce + 0.077f*local.rgb + 0.041f*far.rgb)*through*falloff*falloff;
        if (params[15].x == 2) {
            Plasma::EclipseRelease coil = Plasma::eclipseRelease(params[15].x,params[11].w);
            float3 n = p/max(length(p),0.001f);
            halo *= Plasma::band(2.1f*Plasma::crownFacing(n,2*uv-1,params[5].xyz,coil));
        }
        float3 arc = params[15].x == 3 ? float3(0.18f,0.62f,1) : float3(1,0.31f,0.058f);
        float3 illumination = arc*spill.b + float3(1,0.91f,0.68f)*spill.g;
        if (params[15].x == 2 && params[15].y != 0) {
            Plasma::EclipseLight c = Plasma::eclipseLight(params[15].y);
            illumination = mix(c.gas,c.rim,0.56f)*spill.b + c.knot*spill.g;
        }
        lighting.write(half4(float4(halo + illumination*0.71f*(1-smoothstep(0.85f,0.984f,sqrt(r2))),spill.w*19)),index);
        return;
    }
    float3 toLight = -p - 0.37f*lag;
    // Plasma emits from the rim. Stop before entering the opaque core.
    if (style == 0 && params[1].w == 0) toLight *= saturate(1 - 0.313f*rsqrt(max(dot(toLight,toLight), 0.0001f)));
    float tau = 0;
    for (uint i=0; i<6; ++i) {
        float f = (float(i) + 0.5f)/6;
        tau += float(source.sample(s, uv + toLight*(0.5f*f), level(i/2)).w);
    }
    tau *= length(toLight)/6;
    float4 inner = float4(source.sample(s, uv, level(1)));
    float4 outer = float4(source.sample(s, uv, level(3)));
    float transmission = exp2(-2.8f*tau);
    float3 color = style == 0 ? mix(params[2].rgb, float3(1,0.79f,0.53f), 0.26f)
                 : style == 1 ? float3(0.32f,1,0.74f) : float3(1,0.44f,0.073f);
    float strength = (0.048f + 0.041f*params[0].y) / (0.028f + dot(toLight,toLight));
    float3 direct = color * strength * transmission;
    if (style == 0 && params[1].w == 0) direct *= smoothstep(0.29f,0.36f,length(p + 0.37f*lag));
    float3 bounce = (0.24f*inner.rgb + 0.38f*outer.rgb) / (1 + 0.13f*outer.w);
    lighting.write(half4(float4(direct + bounce, transmission)), index);
}

// Inverse of the mesh's piecewise linear UV mapping in PlasmaAtlas.
// Spend half the samples on the middle 35% of each dimension.
inline float2 stellarPosition(float2 grid) {
    float2 x = abs(grid)*4;
    float2 p = 0.16f*min(x,1.0f) + 0.19f*saturate(x-1)
             + 0.27f*saturate(x-2) + 0.38f*saturate(x-3);
    return sign(grid)*p;
}

// Short pathlines seeded in object space. Reintegrating from the emitter at
// the sampled age makes a pause, a dropped frame and a replay agree.
namespace Stream {
// The physical intervals in PlasmaAtlas have unequal widths. Convert both
// the center and its screen footprint into tile coordinates.
inline float2 grid(float2 p) {
    float2 x = abs(p);
    float2 a = saturate(x/0.16f) + saturate((x-0.16f)/0.19f);
    float2 b = saturate((x-0.35f)/0.27f) + saturate((x-0.62f)/0.38f);
    return sign(p)*0.25f*(a+b);
}

// Two positive light channels per texel, fixed point so the accumulation
// is independent of the scheduling of GPU threads. Saturate before carry.
inline void deposit(device atomic_uint *cell, uint amount, bool warm) {
    uint shift = warm ? 16 : 0;
    uint old = atomic_load_explicit(cell, memory_order_relaxed);
    do {
        uint room = 65535u - ((old >> shift) & 65535u);
        if (room == 0) return;
        uint sum = old + (min(room,amount) << shift);
        if (atomic_compare_exchange_weak_explicit(cell, &old, sum, memory_order_relaxed, memory_order_relaxed)) return;
    } while (true);
}

// Split each filtered footprint over two layers along the viewing ray.
// The solar core uses a denser center. The long stream uses uniform tiles.
inline void splat(device atomic_uint *flux, uint2 atlas, uint2 tile, float3 eye,
                  float3 size, float2 slope, float2 pitch, float3 line,
                  float sigma, float energy, float dust, bool warm, bool dense) {
    int layers = int(atlas.y/tile.y)*8;
    float layer = (eye.z/size.z + 0.5f)*layers - 0.5f;
    int lo = int(floor(layer));
    float2 variance = pitch*pitch*(sigma*sigma) + 0.239f;
    float2 axis = (line.xy + slope*line.z)*pitch*(0.83f-0.49f*dust);
    axis *= rsqrt(1 + 1.69f*dot(axis,axis));
    // Invert the 2x2 covariance (diagonal footprint plus tangent outer
    // product). Its determinant also normalizes the integrated energy.
    float2 diagonal = variance + axis*axis;
    float crossTerm = axis.x*axis.y;
    float det = diagonal.x*diagonal.y - crossTerm*crossTerm;
    float3 weight = (-0.7213475f/det)*float3(diagonal.yx,-2*crossTerm);
    float peak = energy * pitch.x*pitch.y * 0.000044f * rsqrt(det);
    for (int k=0; k<2; ++k) {
        int j = lo+k;
        if (j<0 || j>=layers) continue;
        float depth = ((float(j)+0.5f)/layers - 0.5f)*size.z;
        float2 hit = eye.xy - slope*(depth-eye.z);
        float2 uv = dense ? grid(hit)*0.5f + 0.5f : hit/size.xy + 0.5f;
        float2 pixel = uv*float2(tile) - 0.5f;
        int2 corner = int2(floor(pixel + 0.5f));
        uint base = uint(j/8)*tile.y*atlas.x + uint(j%8)*tile.x;
        float intensity = peak * (1 - abs(layer-j)) * 2048;
        for (int y=-2;y<=2;y++) {
            for (int x=-2;x<=2;x++) {
                int2 sample = corner+int2(x,y);
                if (any(uint2(sample)>=tile)) continue;
                float2 d = float2(sample)-pixel;
                uint amount = uint(intensity * exp2(dot(weight,float3(d*d,d.x*d.y))) + 0.5f);
                if (amount>0) deposit(flux + base + sample.y*atlas.x + sample.x,amount,warm);
            }
        }
    }
}
} // namespace Stream

kernel void slzVoiceStreams(constant float4 *params [[buffer(0)]],
                            device atomic_uint *flux [[buffer(1)]],
                            constant uint2 &atlas [[buffer(2)]],
                            texture3d<half,access::sample> source [[texture(0)]],
                            uint id [[thread_position_in_grid]]) {
    using namespace Stream;
    // The optional 32K wind block follows the arches. Keep the original
    // IDs for gathering wisps so the same pinch launches the same strands.
    bool isSun = Plasma::solarStar(params);
    bool wind = isSun && params[15].x > 0 && id >= 65536;
    bool infall = isSun && id >= (wind ? 98304u : 65536u);
    if (wind && infall) id -= 32768;
    // Each branch carries 256 samples. The other styles share 64 emitters.
    const uint group = id / 256;
    const uint root = group / 4;
    float3 seed = float3(hash(root*3+1),hash(root*3+2),hash(root*3+3));
    float3 branch = float3(hash(900+group),hash(1700+group),hash(2500+group));
    float t = params[0].x;
    float power = params[0].y;
    float shape = params[1].w;
    float salt = hash(id+2319);
    float speed = 0.11f + 0.15f*seed.z;
    float age = fract((float(id % 256) + 0.4f*salt)/256 + t*speed + branch.z);
    float phase = 2*M_PI_F*(age - 0.23f*t - seed.y);
    float sun = 0.5f + 0.5f*cos(phase + 1.9f*sin(2*phase + seed.z*6));
    float3 p, line;
    float energy = 0;
    bool warm = seed.y < 0.48f;
    float spread = sin(M_PI_F*age);
    float dust = smoothstep(0.69f, 0.985f, branch.z);
    if (infall) {
        energy = gather(params,id-65536,branch,salt,p,line,warm,dust);
        if (energy <= 0) return;
    } else if (wind) {
        energy = windLight(id-65536,t,power,params[15].x,salt,p,line,warm);
        if (energy <= 0.0003f) return;
        dust = 0;
    } else if (isSun) {
        energy = solar(params,id,branch,salt,p,line,warm);
        if (energy <= 0) return;
    } else {
        float3 launch = seed + 0.017f*(branch-0.5f);
        if (shape == 2) launch.x = seed.x;
        if (shape == 1) launch.y = seed.y;
        float3 next;
        // Project the local tangent for an elliptical reconstruction along each
        // filament. Its transverse width still has to cover a fraction of a texel.
        float ahead = age + 1.0f/256;
        if (shape == 0) {
            p = star(age,launch,t,power);
            next = star(ahead,launch,t,power);
        } else if (shape == 1) {
            p = vortex(age,launch,t,power);
            next = vortex(ahead,launch,t,power);
        } else {
            p = pollen(age,launch,t,power);
            next = pollen(ahead,launch,t,power);
        }
        line = next - p;
        p += (float3(salt,hash(id+128),hash(id+512))-0.5f)*(0.0013f + 0.094f*dust);
        // Midpoint integration through two scales of the shared curl field.
        float step = (0.011f + 0.016f*dust)*spread;
        if (shape == 2) step *= 0.35f;
        if (shape == 1) step *= 0.65f;
        for (int k=0;k<4;k++) {
            float time = t - float(4-k)*step;
            float3 v = velocity(p,time);
            p += step*velocity(p + 0.5f*step*v, time + 0.5f*step);
        }
    }
    float3 rest = p;
    float r = length(p);
    float wave = infall ? 0 : Plasma::wavefront(r,params[6].yzw);
    float interior = 1 - smoothstep(0.48f,0.94f,r);
    float3 lag = float3(params[3].w,params[4].w,params[5].w);
    float twist = 1.04f*params[0].z*interior - 0.15f*wave;
    p.xy = Plasma::rotate(p.xy, twist);
    line.xy = Plasma::rotate(line.xy, twist);
    if (!infall) p += interior*(0.071f*wave*p - lag*(0.34f + 0.66f*r));
    float sigma;
    if (infall) {
        sigma = 0.0022f + 0.0031f*dust;
    } else if (isSun) {
        float scale = params[12].w;
        float4 strain = Plasma::strainOf(params);
        if (strain.w > 0) {
            float3 next = Plasma::stretchStar(p+line,strain,t,false);
            p = Plasma::stretchStar(p,strain,t,false);
            line = next-p;
        }
        p *= scale;
        line *= scale;
        float look = params[15].x;
        Plasma::EclipseRelease coil = Plasma::eclipseRelease(look,params[11].w);
        if (params[11].w > 0) {
            float3 next = Plasma::drawOut(p+line,params[11],look,false);
            p = Plasma::drawOut(p,params[11],look,false);
            line = next-p;
        }
        if (wind && look == 2) {
            float facing = Plasma::crownFacing(rest/max(r,0.001f),p,params[5].xyz,coil);
            energy *= 0.48f*Plasma::band(4.6f*facing);
            if (energy <= 0.0003f) return;
        }
        energy *= scale*scale;
        energy *= 1 - 0.21f*coil.squeeze + 1.39f*coil.discharge;
        energy *= 1 - smoothstep(0.29f,0.87f,params[11].w);
        energy *= (1 + 0.21f*wave)*(1 - smoothstep(0.84f,0.96f,length(p)));
        sigma = 0.0019f + 0.0028f*dust;
    } else {
        constexpr sampler s(coord::normalized, address::clamp_to_zero, filter::linear);
        float4 gas = float4(source.sample(s,p*0.5f + 0.5f));
        float excitation = 0.31f + 0.13f*min(5.0f,max(gas.r,max(gas.g,gas.b)));
        float flare = exp2(11*(sun-1));
        float glint = exp2(10*(sin(4*t + 7*salt + 8*age)-1));
        // A pulse travels down the bundle. A few bright grains ride its leading edge.
        float crest = exp2(29*(cos(phase + 0.4f*branch.y)-1));
        float spark = smoothstep(0.92f,0.999f,salt);
        energy = 0.009f + 0.129f*flare*flare + 0.17f*dust*glint*glint;
        energy += (0.157f + 2.84f*spark)*crest + 0.42f*spark*glint;
        energy *= excitation;
        energy *= (0.65f + 0.65f*power + 2.1f*wave) * spread * (1 - smoothstep(0.81f,0.965f,length(p)));
        if (shape == 0) energy *= 0.12f + 1.35f*smoothstep(0.39f,0.65f,r);
        if (shape == 1) energy *= 0.92f;
        if (shape == 2) energy *= 0.41f*smoothstep(0.13f,0.48f,r);
        if (energy < 0.00045f) return;
        sigma = 0.002f + 0.0011f*flare + 0.0014f*dust*glint;
    }
    float3 eye = float3(dot(p,params[3].xyz),dot(p,params[4].xyz),dot(p,params[5].xyz));
    uint tile = atlas.x/8;
    float perspective = params[0].w;
    float2 slope = eye.xy * perspective / max(0.45f,1 - eye.z*perspective);
    float2 pitch = (grid(eye.xy+0.005f) - grid(eye.xy-0.005f))*50*tile;
    float3 tangent = float3(dot(line,params[3].xyz),dot(line,params[4].xyz),dot(line,params[5].xyz));
    splat(flux,atlas,uint2(tile),eye,float3(2),slope,pitch,tangent,sigma,energy,dust,warm,true);
}

inline float3 solarSpectrum(float3 rgb) {
    float peak = max(rgb.r, max(rgb.g,rgb.b));
    float heat = saturate((rgb.r + 0.37f*rgb.g)/(peak+0.0001f));
    float burn = saturate(0.43f*heat + 0.57f*peak/(peak+0.68f));
    float3 hue = mix(float3(1,0.01f,0.006f),float3(1,0.26f,0.009f),smoothstep(0.14f,0.74f,burn));
    return peak*mix(hue,float3(1,0.94f,0.37f),smoothstep(0.63f,0.97f,burn));
}

// Apply the same spectral response to the fine particles, the transfer, the
// moving wake and the waves on the terminal. The volume has its own spectrum.
inline float3 solarFire(float3 light, float look, float palette) {
    if (look == 3) return float3(0.10f*light.r + 0.78f*light.b, 0.21f*light.r + 0.87f*light.g, 1.14f*light.r);
    if (look == 2 && palette != 0) {
        // Recover the three nonnegative energy bands. Cool dust carries
        // mostly red, the winding spine adds green, white sparks add blue.
        Plasma::EclipseLight c = Plasma::eclipseLight(palette);
        float warm = min(light.r,1.62f*light.g);
        float hot = min(warm,1.35f*light.b);
        return c.gas*(light.r-warm) + c.rim*(warm-hot) + c.knot*hot;
    }
    if (look == 2) return float3(light.r,0.22f*light.r + 0.84f*light.g,0.47f*light.g + 0.54f*light.b);
    if (look == 1) return light*float3(1.22f,0.94f,0.76f);
    return light;
}

// Preserve peak radiance when remapping the two spectral bands. The
// native palette retains the artist colors of the selected field.
inline float3 spectrum(float3 rgb, float palette) {
    if (palette == 0) return rgb;
    float peak = max(rgb.r, max(rgb.g,rgb.b));
    float heat = saturate((rgb.r + 0.37f*rgb.g)/(peak+0.0001f));
    float3 shadow, flame, spark;
    if (palette == 1) {
        shadow = float3(0.92f,0.006f,0.026f);
        flame = float3(1,0.32f,0.024f);
        spark = float3(1,0.86f,0.36f);
    } else if (palette == 2) {
        shadow = float3(0.043f,0.045f,1);
        flame = float3(0.015f,0.75f,1);
        spark = float3(0.65f,1,1);
    } else if (palette == 3) {
        shadow = float3(0.31f,0.003f,1);
        flame = float3(1,0.018f,0.28f);
        spark = float3(1,0.72f,0.36f);
    } else {
        shadow = float3(0.001f,0.31f,0.35f);
        flame = float3(0.03f,1,0.48f);
        spark = float3(0.91f,1,0.46f);
    }
    float excitation = saturate(0.66f*heat + 0.47f*smoothstep(0.009f,0.29f,peak) - 0.19f);
    float3 c = mix(shadow,flame,smoothstep(0.0f,0.68f,excitation));
    c = mix(c,spark,smoothstep(0.60f,1.0f,excitation));
    return c * peak;
}

// Each tile represents a thin physical slab. Pre-integrate absorption inside it,
// leaving the final view-dependent projection and blending to each eye.
kernel void slzVoicePlasma(texture2d<half, access::write> image [[texture(0)]],
                          constant float4 *params [[buffer(0)]],
                          texture3d<half, access::sample> lighting [[texture(1)]],
                          device const uint *flux [[buffer(1)]],
                          uint2 pixel [[thread_position_in_grid]]) {
    uint resolution = image.get_width() / 8;
    uint2 tile = pixel / resolution;
    float2 xy = (float2(pixel % resolution) + 0.5f) * (2.0f / resolution) - 1;
    uint count = 8 * image.get_height() / resolution;
    if (count == 48) xy = stellarPosition(xy);
    float slab = 2.0f / float(count);
    float back = float(tile.x + tile.y*8) * slab - 1;
    float front = back + slab;
    float nearest = clamp(0.0f, back, front);
    float r2 = dot(xy, xy);
    if (r2 + nearest*nearest >= 0.985f * 0.985f) {
        image.write(half4(0), pixel);
        return;
    }
    // The denser stack shortens the step even with four taps per slab.
    const int taps = count == 48 ? 4 : 5;
    const float dz = slab / taps;
    float3 origin = xy.x * params[3].xyz + xy.y * params[4].xyz;
    // Within each interval, follow the ray from the tracked head center.
    // RealityKit handles the residual eye offset at each depth.
    float center = 0.5f * (front + back);
    float inverseDistance = params[0].w;
    float slope = inverseDistance / (1 - center * inverseDistance);
    float3 ray = params[5].xyz - slope * origin;
    origin += center * params[5].xyz;
    // Symmetric spacing matches the mean and variance of the depth interval.
    const float spacing = dz * rsqrt(1.0f - 1.0f / (taps*taps));
    float step = dz * sqrt(1 + r2 * slope * slope);
    // Lighting varies more slowly than density. Reuse it within the slab.
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float4 incident = float4(lighting.sample(s, origin*0.5f + 0.5f, level(0)));
    bool sun = Plasma::solarStar(params);
    float3 light = 0;
    float through = 1;
    for (int i=0; i<taps; ++i) {
        float z = (0.5f * (taps - 1) - float(i)) * spacing;
        float3 p = origin + ray * z;
        float4 gas = Plasma::volume(p, params);
        float density = gas.w / (1 + gas.w * 0.36f);
        if (sun && params[15].x > 0) {
            gas.w += incident.w;
            gas.rgb += incident.rgb;
        } else {
            gas.rgb = gas.rgb * (0.49f + 1.02f*incident.w) + incident.rgb * (sun ? 1 : 0.14f*density);
        }
        float opacity = 1 - exp(-gas.w * step);
        light += through * gas.rgb * (gas.w < 0.0001f ? step : opacity / gas.w);
        through *= 1 - opacity;
    }
    // Deposit at mid-slab. The square root accounts for a half interval
    // of attenuation here. Nearer layers attenuate the result in stereo.
    if (params[6].x == 0) {
        uint packed = flux[pixel.y*image.get_width()+pixel.x];
        float2 intensity = float2(packed&65535u,packed>>16)/2048;
        if (sun) {
            float3 arc = intensity.x * float3(1,0.077f,0.008f);
            arc += intensity.y * float3(1,0.45f,0.092f);
            float3 core = float3(1,0.94f,0.69f)*intensity.y;
            float look = params[15].x;
            if (look == 0) light = solarSpectrum(light);
            light += solarFire(arc + core*intensity.y*0.76f,look,params[15].y)*sqrt(through);
            float4 birth = params[12];
            if (birth.y < 1 && birth.x < 0.42f) {
                // Resolve the first spark directly in each slab. Its diameter
                // can be less than one cell in the indirect lighting grid.
                float d2 = dot(origin,origin);
                float seed = 1 - smoothstep(0.04f,0.42f,birth.x);
                float spark = 132*exp2(-1560*d2) + 4.3f*exp2(-159*d2);
                light += step*solarFire(float3(1,0.56f,0.14f),look,params[15].y)*spark*seed;
            }
        } else {
            float3 a = params[1].w == 2 ? float3(1,0.04f,0.26f) : float3(0.069f,0.83f,1);
            float3 motes = intensity.x*a + intensity.y*float3(1,0.49f,0.105f);
            light = spectrum(light + motes*sqrt(through),params[2].w);
        }
    }
    // Store straight alpha. Preserve bright knots without clipping their hue
    // or depending on an HDR compositor in a mixed immersive space.
    if (sun && params[11].w > 0) {
        float edge = 1 - smoothstep(0.80f,0.966f,length(origin));
        float fade = edge*(1 - smoothstep(0.76f,0.955f,params[11].w));
        light *= fade;
        through = mix(1.0f,through,fade);
    }
    float3 mapped = 1 - exp(-light);
    float alpha = max(1 - through, max(mapped.x, max(mapped.y, mapped.z)));
    image.write(half4(float4(mapped / max(alpha, 0.00001f), alpha)), pixel);
}

// Minification must average radiance, not the colors of transparent texels.
// Filter in premultiplied space, then restore the straight alpha expected
// by RealityKit. Each 320px tile divides exactly into 160 and 80px tiles.
kernel void slzVoiceFilter(texture2d<half, access::read_write> image [[texture(0)]],
                          constant uint &mip [[buffer(0)]],
                          uint2 pixel [[thread_position_in_grid]]) {
    float4 sum = 0;
    for (uint i = 0; i < 4; ++i) {
        float4 tap = float4(image.read(2*pixel + uint2(i%2,i/2),mip-1));
        sum += float4(tap.rgb*tap.a,tap.a);
    }
    image.write(half4(float4(sum.rgb/max(1e-7f,sum.a),sum.a*0.25f)),pixel,mip);
}

// Local Y points at the projected terminal, with Z toward the observer.
// Sample a shrinking, wound sheet in a frame fixed to the terminal. The
// camera can look into the stream as well as across it.
namespace Transfer {
// Bow is perpendicular to the chord, so the axial projection gives the
// same u in either direction. Warp particles forward and unwarp every
// volume sample (including its depth) before evaluating the winding sheet.
inline float3 bend(float3 bow, float u) {
    return bow * (4*u*(1-u));
}

inline float life(float pull, float look) {
    // Only delay the stream, leaving the hand trail in the shared atlas.
    // The release catches up well before the first terminal contact.
    if (look == 2 && pull < 0.29f) {
        return smoothstep(0.09f,0.175f,pull)*(1.46f-0.46f*smoothstep(0.16f,0.29f,pull));
    }
    return smoothstep(0.05f,0.29f,pull)*(1-smoothstep(0.90f,1.0f,pull));
}

// The analytic sheet and the fine particles share the same spine and pitch.
// Work in units of the transverse margin so the flow scales with the star.
struct Current {
    float2 curve;
    float width, turn, flutter;
};
inline Current current(float u, float t, float pull) {
    float turn = 12*u - 4.7f*t;
    float flutter = sin(9*u - 3.4f*t + 0.77f*sin(turn));
    float2 curve = sin(M_PI_F*u)*float2(0.10f + 0.123f*flutter,0.16f*sin(6*u+2*t));
    float width = (0.177f*saturate(1-u) + 0.022f)*(1.03f + 0.23f*flutter - 0.18f*pull);
    // Peel off a narrow neck, then let the strands separate as they fall.
    width *= 0.63f + 0.48f*smoothstep(0.0f,0.42f,u);
    return {curve,width,turn + 0.65f*flutter,flutter};
}

inline float3 field(float3 p, float3 axis, float distance, float2 orientation, float3 bow,
                    float t, float pull, float head) {
    float y = dot(p,axis);
    float u = y / distance;
    if (u < -0.035f || u > head+0.055f) return 0;
    p -= bend(bow,u);
    float launch = smoothstep(-0.03f,0.26f,y);
    float mask = launch * (1-smoothstep(head-0.035f,head+0.047f,u)) * (1-smoothstep(0.99f,1.0f,u));
    float2 v = float2(p.x, p.z*axis.y - p.y*axis.z);
    v = float2(dot(v,orientation),dot(v,float2(-orientation.y,orientation.x)));
    Current flowLine = current(u,t,pull);
    v -= flowLine.curve;
    float width = flowLine.width;
    float flutter = flowLine.flutter;
    if (dot(v,v) > width*width*5) return 0;
    float2 q = v/width;
    float r2 = dot(q,q);
    float phase = flowLine.turn + 0.55f*exp2(-1.3f*r2);
    float2 sheet = Plasma::rotate(q,-phase);
    float3 helix = float3(sheet*4,28*u-9.8f*t);
    float3 flow = sin(helix.zxy + sin(helix.yzx + 0.53f*t));
    sheet += 0.113f*flow.xy + 0.033f*cos(2.6f*helix.zx+flow.yz);
    float l = sheet.x;
    float h = sheet.y + 0.18f*sin(4*l+1.72f*flow.y) + 0.27f*l*l;
    float channel = 0.5f + 0.5f*cos(21*l - 5*flutter + flow.z);
    float veil = exp2(-59*h*h - 1.7f*l*l);
    float edge = l - 0.69f - 0.12f*flutter;
    float wisp = h - 0.24f - 0.33f*sin(1.46f*l);
    float hot = exp2(-172*h*h - 99*edge*edge);
    float second = l + 0.67f - 0.10f*flow.y;
    float hem = exp2(-111*wisp*wisp - 110*second*second);
    float fork = exp2(-91*wisp*wisp - 1.91f*l*l);
    float pulse = 0.5f + 0.5f*cos(20*u - 13*t + 0.92f*flow.y);
    float knots = pulse*pulse*pulse;
    float3 red = float3(1,0.028f,0.003f);
    float3 fire = float3(1,0.264f,0.013f);
    float3 gold = float3(1,0.81f,0.37f);
    float3 light = red*(0.21f*exp2(-2.1f*r2) + veil*0.74f + fork*0.45f);
    light += fire*(veil + 0.49f*fork)*(0.43f+3.4f*channel*channel)*(0.51f + pulse);
    light += gold*(hot*(2.21f+8*knots) + hem*(0.81f+2.1f*channel));
    float packet = u - head + 0.042f;
    float headGlow = exp2(-144*packet*packet - 2.5f*r2);
    light += fire*headGlow*(1.04f + 2*knots);
    return light*mask*(0.29f + 0.67f*knots)/width;
}
// Each bundle starts on the star, follows the winding current and narrows
// into the same point. Resolve fine threads in both depth and screen space.
inline float3 filament(float u, float3 axis, float distance, float2 orientation, float3 bow, float peel,
                       float t, float pull, float3 seed, float3 branch) {
    Current flowLine = current(u,t,pull);
    float wind = 31*u - 10*t + 6.28f*seed.z;
    float theta = 6.28f*seed.x + flowLine.turn + 0.47f*sin(wind*0.39f+seed.y);
    float r = 0.29f + 1.23f*seed.y + 0.15f*sin(wind*0.58f + 5*seed.x);
    float2 strand = float2(r,0) + Plasma::rotate(branch.xy-0.5f,wind)*0.26f;
    float2 uv = Plasma::rotate(strand,theta);
    uv += 0.061f*sin(4*uv.yx + 30*u-8*t) + 0.024f*cos(11*uv + 69*u-13*t);
    float collapse = 1 - smoothstep(0.81f,1.0f,u);
    float2 v = flowLine.curve + flowLine.width*uv*collapse;
    // Some of the hot outer gas gets ahead of the dense sheet. Let it
    // escape the neck in longer loops and then wind back into the stream.
    float lift = peel*sin(M_PI_F*u);
    v += lift*Plasma::rotate(float2(0.28f+0.23f*seed.z,0),theta - 6.8f*u + 2*t);
    // Outer filaments overshoot into a small accretion spiral. Inner ones
    // plunge straight in. Both meet at the same point on the marker.
    float orbit = smoothstep(0.73f,0.98f,u);
    float skirt = orbit*(1-smoothstep(0.95f,1.0f,u));
    float radius = (0.06f+0.24f*seed.y)*skirt*smoothstep(0.26f,0.76f,seed.x);
    v += Plasma::rotate(float2(radius,0),theta+7.1f*orbit);

    float2 xy = v.x*orientation + v.y*float2(-orientation.y,orientation.x);
    return axis*(u*distance) + bend(bow,u) + float3(xy.x,-axis.z*xy.y,axis.y*xy.y);
}
} // namespace Transfer

kernel void slzVoiceSiphon(constant float4 *params [[buffer(0)]],
                           device atomic_uint *flux [[buffer(1)]],
                           constant uint2 &atlas [[buffer(2)]],
                           uint id [[thread_position_in_grid]]) {
    using namespace Stream;
    float pull = params[0].x;
    float t = params[0].y;
    float margin = params[1].z;
    if (pull <= 0 || pull >= 1 || margin <= 0) return;
    float3 delta = float3(0,params[1].xy)/margin;
    float dist = length(delta);
    if (dist < 0.001f) return;
    float3 axis = delta/dist;
    uint group = id/256, bundle = group/4;
    float3 seed = float3(hash(3*bundle+1),hash(3*bundle+2),hash(3*bundle+3));
    float3 branch = float3(hash(group+434),hash(group+720),hash(group+813));
    float salt = hash(id+871);
    float speed = 0.43f + 0.24f*seed.z;
    float age = fract((id%256 + 0.54f*salt)/256 + seed.y + branch.z + t*speed);
    // Accelerate toward the throat. Slow grains leave a distinct trailing edge.
    float u = age*(0.58f + 0.42f*age);
    float peel = params[3].w*smoothstep(0.58f,0.94f,seed.y);
    float head = smoothstep(0.035f,0.48f,pull + peel*(0.041f + 0.057f*seed.x));
    float front = head - u;
    float mask = smoothstep(-0.029f,0.06f,front)*smoothstep(0.04f,0.34f,u*dist);
    mask *= 1 - smoothstep(0.971f,1.0f,u);
    if (mask <= 0) return;
    float3 bow = params[3].xyz;
    float3 p = Transfer::filament(u,axis,dist,params[2].xy,bow,peel,t,pull,seed,branch);
    float3 next = Transfer::filament(u+0.004f,axis,dist,params[2].xy,bow,peel,t,pull,seed,branch);
    float3 line = next-p;
    float dust = smoothstep(0.58f,1.0f,branch.z);
    p += (float3(salt,hash(id+17),hash(id+31))-0.5f)*(0.001f+0.16f*dust)*(1-u);
    float knot = exp2(8*(cos(17*u - 11.4f*t + seed.x*7 + branch.x)-1));
    float scatter = smoothstep(0.935f,1.0f,salt);
    float pulse = 0.5f+0.5f*cos(33*u-19*t + 6*seed.y + sin(41*u-5*t));
    float energy = 0.0025f + (0.15f + 0.45f*pulse)*knot + 0.031f*pulse*pulse;
    energy *= mask*(0.46f + 0.84f*seed.z)*(0.55f + 4.3f*scatter);
    energy += mask*scatter*dust*1.75f;
    // The wake shares this buffer but has its own lifetime across the handoff.
    energy *= Transfer::life(pull,params[4].w)*(1 + peel*(0.62f + 2.1f*exp2(-192*front*front)));
    float3 size = params[4].xyz;
    uint2 tile = atlas/uint2(8,4);
    float2 pitch = float2(tile)/size.xy;
    float2 slope = params[1].w > 0 ? p.xy/max(1.0f,params[1].w/margin - p.z) : float2(0);
    float sigma = 0.005f + 0.005f*knot + 0.003f*dust;
    splat(flux,atlas,tile,p-params[5].xyz,size,slope,pitch,line,sigma,energy,dust,seed.x<0.42f,false);
}

kernel void slzVoiceTransfer(texture2d<half,access::write> image [[texture(0)]],
                             constant float4 *params [[buffer(0)]],
                             device const uint *flux [[buffer(1)]],
                             uint2 pixel [[thread_position_in_grid]]) {
    float pull = params[0].x;
    float2 path = params[1].xy;
    float margin = params[1].z;
    uint2 tile = uint2(image.get_width()/8,image.get_height()/4);
    uint2 xy = pixel%tile;
    if (pull <= 0.05f || pull >= 1 || margin <= 0 || length(path)<0.001f ||
        any(xy == 0) || any(xy+1 == tile)) {
        image.write(half4(0),pixel);
        return;
    }
    uint layer = pixel.x/tile.x + 8*(pixel.y/tile.y);
    float3 delta = float3(0,path)/margin;
    float dist = length(delta);
    float3 axis = delta/dist;
    float3 bow = params[3].xyz;
    float3 size = params[4].xyz;
    float3 point = (float3((float2(xy)+0.5f)/float2(tile),(layer+0.5f)/32)-0.5f)*size + params[5].xyz;
    float head = smoothstep(0.035f,0.48f,pull);
    float extent = size.z/32;
    float u = dot(point,axis)/dist;
    float3 transverse = point - axis*(u*dist) - Transfer::bend(bow,saturate(u));
    uint packed = flux[pixel.y*image.get_width()+pixel.x];
    bool sheet = u >= -0.04f-extent/dist && u <= head+0.06f+(extent+0.46f)/dist &&
                 length(transverse) <= 1.1f + 2*extent;
    if (!sheet && packed == 0) {
        image.write(half4(0),pixel);
        return;
    }
    float3 ray = float3(0,0,1);
    if (params[1].w > 0) ray.xy = -point.xy / max(1.0f,params[1].w/margin - point.z);
    float3 light = 0;
    float2 glow = 0;
    const int taps = 6;
    for (int i=0; sheet && i<taps; i++) {
        float3 p = point + ray*(extent*((i + 0.5f)/taps - 0.5f));
        light += Transfer::field(p,axis,dist,params[2].xy,bow,params[0].y,pull,head);
        // Integrate the hot spot along the same ray. Sampling only the
        // center of a layer misses the spot when looking down the stream.
        float3 gap = p-delta;
        glow += exp2(float2(-23,-298)*dot(gap,gap));
    }
    float2 grains = float2(packed & 65535u,packed>>16)/2048;
    float3 sparks = float3(1,0.118f,0.008f)*grains.x + float3(1,0.52f,0.12f)*grains.y;
    sparks += float3(1,0.97f,0.63f)*grains.y*grains.y;
    // A brief, warm pulse at first contact and a brighter one as the
    // core reaches the throat. Keep their size tied to the shrinking flow.
    float arrival = smoothstep(0.41f,0.48f,pull);
    float flash = exp2(-410*(pull-0.49f)*(pull-0.49f)) + 2*exp2(-144*(pull-0.88f)*(pull-0.88f));
    light += float3(1,0.16f,0.014f)*arrival*glow.x*(0.17f+0.85f*flash);
    light += float3(1,0.81f,0.39f)*arrival*glow.y*(1.5f+7*flash);
    float3 emitted = light*(extent/taps)*length(ray)*Transfer::life(pull,params[4].w) + sparks;
    float3 mapped = 1 - exp(-solarFire(emitted,params[4].w,params[5].w));
    float alpha = max(mapped.r,max(mapped.g,mapped.b));
    image.write(half4(float4(mapped/max(alpha,0.00001f),alpha)),pixel);
}

namespace Impact {
inline float bell(float d) { return exp2(-d*d); }

// Measure both halves from the bottom center. Across each corner use
// distance along the arc, so a packet keeps its speed as the window resizes.
inline float2 perimeter(float2 point, float2 halfSize, float r) {
    float2 flat = halfSize - r;
    float2 q = abs(point) - flat;
    float edge = r - (length(max(q,0.0f)) + min(max(q.x,q.y),0.0f));
    float quarter = flat.x + flat.y + M_PI_2_F*r;
    float s = q.x > q.y ? quarter - abs(point.y) : abs(point.x);
    if (min(q.x,q.y) > 0) s = flat.x + r*atan2(q.x,q.y);
    // The wake extends farther inward than the radius. Blend the two
    // projections there instead of cutting a diagonal through the glow.
    if (max(q.x,q.y) < 0) {
        float weight = smoothstep(0.1f,0.9f,q.y/(q.x+q.y));
        s = mix(abs(point.x),quarter-abs(point.y),weight);
    }
    return float2(edge, point.y >= 0 ? s : 2*quarter-s);
}

// A spreading wave with a hot, broken rim and a quieter returning fold.
// The much smaller second wave follows the last knot of the solar stream.
inline float3 wave(float2 p, float d, float age) {
    if (age <= 0 || age >= 0.27f) return 0;
    float front = 1590*age/(1 + 3.1f*age);
    float depth = front-d;
    if (depth < -40 || depth > 88) return 0;
    float2 n = p/max(1.0f,d);
    float curl = sin(11*n.x + 4*n.y - 18*age + sin(9*n.y + age*21));
    float stria = sin(27*n.y-16*n.x+3*curl + 32*age);
    float crest = depth + (2*curl + stria)*saturate(front/45);
    float life = smoothstep(0.0f,0.02f,age)*(1-smoothstep(0.045f,0.27f,age));
    float glint = bell((1-stria)*4);
    float3 light = float3(1,0.19f,0.014f)*(0.14f*bell(crest/10) + 0.037f*bell((crest-13)/23));
    light += float3(1,0.74f,0.37f)*bell(crest/1.65f)*(0.71f + 0.49f*curl + glint);
    light += float3(1,0.39f,0.045f)*bell((crest-14-5*stria)/1.8f)*(0.24f+0.18f*stria);
    light += float3(1,0.55f,0.12f)*glint*bell((crest+7+6*curl)/2.1f);
    return light*life;
}
} // namespace Impact

// SwiftUI supplies point coordinates on the terminal's own surface.
// Keep the text clear between the local splash and the two racing fronts.
[[ stitchable ]] half4 slzSolarImpact(float2 position, half4 color, float2 size,
                                      float2 origin, float radius, float pull, float look, float palette) {
    using namespace Impact;
    if (pull <= 0.44f || pull >= 1 || color.a == 0) return 0;
    float2 p = position-origin;
    float2 center = position - size*0.5f;
    float d = length(p);
    if (d > 290 && min(size.x*0.5f-abs(center.x),size.y*0.5f-abs(center.y)) > 36) return 0;

    float3 light = wave(p,d,pull-0.44f) + 0.55f*wave(p,d,pull-0.82f);
    float heat = bell((pull-0.49f)/0.047f) + 0.83f*bell((pull-0.88f)/0.065f);
    light += heat*float3(1,0.39f,0.052f)*(0.22f*bell(d/44) + 1.8f*bell(d/13));

    // The ripple reaches the lower edge at .50. Stretch out the wake
    // behind a small white-hot knot, then merge the two knots above.
    float2 path = perimeter(center,size*0.5f,radius);
    float run = size.x + size.y - (4-M_PI_F)*radius;
    float t = (pull - 0.50f)/0.435f;
    float behind = t*(0.83f + 0.17f*t)*run - path.y;
    if (path.x < 36 && behind > -132 && behind < 0.70f*run) {
        float wake = smoothstep(-48.0f,0.0f,behind)*exp2(-max(0.0f,behind)*8/run);
        float head = bell(behind/43);
        float x = path.y + 9*clamp(center.x/55,-1.0f,1.0f);
        float phase = 0.056f*x - 53*pull;
        float curl = sin(phase+1.3f*sin(0.029f*x-37*pull));
        float fine = sin(2.4f*phase + 2*curl + 25*pull);
        float fold = 3 + (1-head)*(3.7f + 2.7f*curl + 1.1f*fine);
        float skin = bell((path.x-2.4f)/1.9f);
        float strand = bell((path.x-fold)/1.35f);
        float veil = bell(path.x/(7 + 2*curl + 5*head));
        float fork = bell((path.x-9-4*curl-2*fine)/1.3f);
        float3 edge = float3(1,0.18f,0.009f)*wake*(0.92f*veil + 2.25f*skin);
        edge += float3(1,0.55f,0.09f)*wake*(1.86f*strand + 0.73f*fork + 0.46f*skin);
        edge += float3(1,0.88f,0.56f)*head*(5*skin + 0.5f*veil);
        // Leave a few drifting, short-lived embers on the inside of each turn.
        float cell = floor(x/24);
        float seed = fract(52.982f*fract(0.06711f*cell));
        float age = saturate(behind/(0.24f*run));
        float spark = bell((fract(x/24)-0.5f + (0.5f-seed)*age*0.6f)*13);
        spark *= bell((path.x - 5 - (13 + 12*seed)*sin(M_PI_F*age))/1.25f);
        edge += float3(1,0.73f,0.35f)*spark*sin(M_PI_F*age)*seed*2.7f;
        edge *= (1-smoothstep(19.0f,36.0f,path.x))*(1-smoothstep(0.4f,0.70f,behind/run));
        light += edge*smoothstep(0.48f,0.51f,pull);
    }
    light *= smoothstep(0.44f,0.461f,pull)*(1-smoothstep(0.94f,1.0f,pull));
    float3 mapped = 1-exp(-solarFire(light,look,palette));
    float opacity = max(mapped.r,max(mapped.g,mapped.b));
    return half4(half3(mapped),half(opacity))*color.a*half(smoothstep(0.0f,0.046f,opacity));
}

// Twenty evenly spaced samples of the recent pinch path, in core radii.
// Work in the atlas frame, but seed the curls in the room so looking around
// the star doesn't rotate the strands.
namespace Wake {
struct Spine {
    float3 p;
    float3 axis;
};

inline Spine samplePath(constant float4 *params, float u) {
    float x = saturate(u)*19;
    int i = min(18,int(x));
    float f = x-i;
    constant float4 *path = params+6;
    float3 b = path[i].xyz;
    float3 c = path[i+1].xyz;
    float3 a = i > 0 ? path[i-1].xyz : 2*b-c;
    float3 d = i < 18 ? path[i+2].xyz : 2*c-b;
    // Catmull-Rom position and derivative keep the roots smooth on bends.
    float3 v = 0.5f*(c-a);
    float3 h = 0.5f*(d-b) + v - 2*(c-b);
    float3 g = c-b-v-h;
    float3 p = b + f*(v + f*(g + f*h));
    float3 tangent = v + f*(2*g + 3*f*h);
    return {p,tangent*rsqrt(max(0.000001f,dot(tangent,tangent)))};
}

inline float3 threadPoint(constant float4 *params, float u, float3 pole, float3 seed,
                          float3 strand, float3x3 basis) {
    Spine path = samplePath(params,u);
    float t = params[0].x;
    float back = params[0].w;
    float span = params[2].w;
    float dist = u*span;
    float pull = params[3].w;
    float flow = smoothstep(0.06f,0.48f,pull);
    float capture = smoothstep(0.48f,0.89f,pull);
    float wind = 3.4f*dist - 6.1f*t + 6*seed.z + 5*back;
    float phase = 0.84f*t + 1.36f*dist + 0.44f*sin(wind*0.61f) + 2.75f*back;
    // Draw several off-center roots over the trailing limb. Projecting each
    // pole onto the local normal plane avoids a flip at vertical tangents.
    float3 axis = path.axis;
    float3 radial = pole - axis*dot(axis,pole);
    radial *= rsqrt(0.14f + dot(radial,radial));
    float3 crosswise = cross(axis,radial);
    float turn = phase + 0.17f*strand.y + 0.11f*sin(8*strand.x + wind)
                 + flow*(0.68f*dist + 3.75f*pull) + 4.7f*capture*(1-u);
    float3 across = radial*cos(turn) + crosswise*sin(turn);
    float3 side = cross(axis,across);
    float peel = smoothstep(0.0f,0.63f,dist);
    float curl = sin(M_PI_F*back);
    float radius = (0.215f + 0.184f*seed.x + 0.047f*strand.x)*(1-0.61f*u);
    radius += peel*(0.051f*sin(wind) + 0.12f*curl);
    radius += flow*(0.04f + 0.30f*seed.y)*sin(M_PI_F*u);
    radius *= smoothstep(0.06f,0.56f,span);
    float3 offset = radius*across + side*(0.017f*sin(3*wind+8*strand.x) + 0.021f*strand.z);
    float3 p = path.p + offset;
    float3 q = transpose(basis)*p;
    // Differential shear braids the finer edge threads into the wake.
    q.xy = Plasma::rotate(q.xy,0.21f*dist + 0.13f*t);
    float3 waves = sin(6*q.zxy + 0.7f*sin(9*q.yzx - t) + 0.38f*wind);
    float3 eddy = cos(14*q.yzx + 1.16f*waves + 0.82f*wind);
    float3 fold = sin(42*q.zxy + 1.5f*eddy - 2.3f*t);
    float3 eddies = peel*basis*(0.058f*waves + 0.021f*eddy + 0.008f*fold);
    // Each strand tightens from the front, leaving a broad sweeping tip
    // behind it. At the end every strand terminates at the same point.
    float funnel = 1 - capture*(1 - smoothstep(0.0f,1.6f,dist)*0.64f);
    return path.p + (offset + eddies)*funnel;
}
} // namespace Wake

kernel void slzVoicePeel(constant float4 *params [[buffer(0)]],
                         device atomic_uint *flux [[buffer(1)]],
                         constant uint2 &atlas [[buffer(2)]],
                         uint id [[thread_position_in_grid]]) {
    using namespace Stream;
    float t = params[0].x;
    float strength = params[0].z;
    float back = params[0].w;
    float span = params[2].w;
    if (strength <= 0 || span <= 0.12f) return;
    float pull = params[3].w;
    float flow = smoothstep(0.05f,0.32f,pull);
    float capture = smoothstep(0.56f,0.88f,pull);
    uint group = id/256, lane = group/24;
    float3 seed = float3(hash(lane+881),hash(lane+120),hash(lane+17));
    float3 branch = float3(hash(group+453),hash(group+716),hash(group+812));
    float salt = hash(id+666);
    float3x3 basis = float3x3(params[3].xyz,params[4].xyz,params[5].xyz);
    float lat = (float(lane)+0.5f)*0.25f-1;
    float az = 2.39996f*float(lane);
    float3 pole = basis*float3(sqrt(1-lat*lat)*float2(cos(az),sin(az)),lat);
    // Hot knots travel out along the shed plasma. As the hand stalls,
    // reverse the flow and carry a hotter front back to the photosphere.
    float travel = t*(0.94f + 0.42f*seed.y) - 1.22f*back*back;
    // Reverse the advection once the leading gas breaks away. Keep the
    // phases continuous and give each lane its own arrival time.
    travel -= (0.88f + 0.42f*seed.y)*(4.6f*pull + 1.85f*pull*pull);
    float u = fract((id%256 + 0.43f*salt)/256 + travel + branch.z);
    // Let neighboring plumes shed at different times and lengths.
    float reach = 0.64f + 0.34f*seed.z + 0.064f*sin(3*t + 17*seed.y);
    reach *= 1 - 0.67f*smoothstep(0.68f + 0.20f*seed.z,1.0f,pull);
    float3 p = Wake::threadPoint(params,u,pole,seed,branch-0.5f,basis);
    float3 next = Wake::threadPoint(params,u+1.0f/256,pole,seed,branch-0.5f,basis);
    float3 line = next-p;
    float dust = smoothstep(0.64f,1.0f,branch.z);
    float3 scatter = float3(salt,hash(id+181),hash(id+711))-0.5f;
    p += basis*scatter*(0.003f + dust*(0.082f+0.16f*u))*(1-capture*(1-u));
    float glow = exp2(4.1f*(cos(13*(u-travel)+6*seed.y+branch.x)-1));
    float wave = 0.5f + 0.5f*sin(31*u - 16*t + 6*branch.y + 13*back);
    float crest = u - reach*(0.91f - 0.48f*back) + 0.044f*branch.z;
    float returning = smoothstep(0.02f,0.22f,back)*exp2(-237*crest*crest);
    float spark = smoothstep(0.934f,1.0f,salt);
    bool hot = group%8 == 0;
    float light = 0.003f + 0.02f*wave*wave + 0.078f*glow + 0.39f*returning;
    float heave = u - reach*(1.16f - 1.46f*smoothstep(0.38f + 0.14f*seed.z,0.96f,pull));
    float crestLight = exp2(-127*heave*heave);
    light += flow*(0.014f + 0.082f*glow + 0.21f*crestLight);
    light *= (hot ? 2.24f : 0.62f)*(0.51f + seed.z)*(0.56f + 4.1f*spark);
    light += dust*spark*(0.031f + 0.38f*glow + 0.62f*returning);
    float fade = smoothstep(0.0f,0.24f-0.20f*capture,u*span)*(1 - smoothstep(reach-0.22f,reach,u));
    float4 strain = params[26];
    float3x3 room = transpose(basis);
    strain.xyz = room*strain.xyz;
    float3 rest = Plasma::stretchStar(room*p,strain,t,true);
    float disk = 1 - smoothstep(0.33f,0.74f,pull);
    Plasma::EclipseRelease coil = Plasma::eclipseRelease(params[4].w,pull);
    disk *= 1 - 0.18f*coil.squeeze + 0.06f*coil.rebound;
    fade *= smoothstep(0.31f*disk,0.435f*disk+0.001f,length(rest))*smoothstep(0.12f,0.62f,span);
    float3 size = params[1].xyz;
    float distance = params[1].w;
    float2 slope = distance > 0 ? p.xy/max(1.0f,distance-p.z) : float2(0);
    // A transparent layer behind the star must never shine through its disk.
    if (strain.w > 0) {
        // Find the closest approach to the stretched core along the eye
        // ray, then test the actual asymmetric surface at that point.
        float3 ray = float3(-slope,1);
        float3 metric = ray - 0.63f*strain.w*dot(ray,params[26].xyz)*params[26].xyz;
        float tNear = -dot(p,metric)/dot(ray,metric);
        if (tNear > 0) {
            float3 near = Plasma::stretchStar(room*(p + ray*tNear),strain,t,true);
            fade *= smoothstep(0.32f,0.42f,length(near));
        }
    } else if (p.z < 0 && disk > 0) fade *= smoothstep(0.32f*disk,0.42f*disk,length(p.xy + slope*p.z));
    float energy = strength*light*fade*min(1.5f,span*0.56f)/(1+capture*1.7f);
    if (energy < 0.00007f) return;
    uint2 tile = atlas/uint2(8,4);
    float sigma = 0.0031f + 0.002f*dust + 0.001f*glow;
    splat(flux,atlas,tile,p-params[2].xyz,size,slope,float2(tile)/size.xy,
          line,sigma,energy,dust,hot || branch.y < 0.39f,false);
}

kernel void slzVoiceWake(texture2d<half,access::write> image [[texture(0)]],
                         constant float4 *params [[buffer(0)]],
                         device const uint *flux [[buffer(1)]],
                         uint2 pixel [[thread_position_in_grid]]) {
    uint width = image.get_width();
    uint2 tile = uint2(width/8,image.get_height()/4);
    uint2 xy = pixel%tile;
    uint packed = flux[pixel.y*width+pixel.x];
    if (params[0].z <= 0 || packed == 0 || any(xy == 0) || any(xy+1 == tile)) {
        image.write(half4(0),pixel);
        return;
    }
    float2 grains = float2(packed & 65535u,packed>>16)/2048;
    float3 light = float3(1,0.047f,0.005f)*grains.x + float3(1,0.31f,0.036f)*grains.y;
    light += float3(1,0.94f,0.57f)*grains.y*grains.y*0.71f;
    float3 mapped = 1 - exp(-solarFire(light,params[4].w,params[5].w));
    float alpha = max(mapped.r,max(mapped.g,mapped.b));
    image.write(half4(float4(mapped/max(alpha,0.00001f),alpha)),pixel);
}

namespace Glass {
// Trace the reflected ray against the actual gas planes. The far side of the
// star is usually nearest to the glass. Reversing the depth test here lets
// the black disk hide the near-side prominences in the mirror.
inline float4 trace(texture2d<half> atlas, float3 origin, float3 ray, float3 size, bool stellar) {
    if (any(size <= 0)) return 0;
    // Intersect the whole box first. At glancing angles a reflected ray
    // may run almost parallel to the layers for its entire length.
    float3 inverse = select(float3(-1),float3(1),ray >= 0)/max(abs(ray),1e-7f);
    float3 mid = -origin*inverse, span = 0.5f*size*abs(inverse);
    float3 near = mid-span, far = mid+span;
    float start = max(0.0f,max(near.z,max(near.x,near.y)));
    float range = min(far.z,min(far.x,far.y)) - start;
    if (range <= 0) return 0;
    constexpr sampler glass(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
    int count = stellar ? 48 : 32;
    float3 path = ray*range/size;
    int steps = clamp(int(ceil(max(abs(path.z)*count,length(path.xy)*96))),1,128);
    float step = range/steps;
    float thickness = min(2.0f,step*count/size.z);
    float4 sum = 0;
    float2 tiles = float2(8,count/8);
    for (int i=0; i<steps; ++i) {
        float3 p = (origin + ray*(start + (i+0.5f)*step))*(2/size);
        if (stellar && dot(p,p) >= 1) continue;
        float2 uv = (stellar ? Stream::grid(p.xy) : p.xy)*0.5f+0.5f;
        uv = clamp(uv,0.007f,0.993f);
        // Interpolate premultiplied radiance in depth. Reading each
        // slab just once exposes the gaps as stripes across a turned rim.
        float layer = clamp((p.z+1)*(count*0.5f)-0.5f,0.0f,float(count-1));
        int a = int(layer), b = min(a+1,count-1);
        float mip = stellar ? 1.65f : 0.0f;
        float4 lo = float4(atlas.sample(glass,(float2(a%8,a/8)+uv)/tiles,level(mip)));
        float4 hi = float4(atlas.sample(glass,(float2(b%8,b/8)+uv)/tiles,level(mip)));
        lo.rgb *= lo.a;
        hi.rgb *= hi.a;
        float4 gas = mix(lo,hi,layer-a);
        if (gas.a <= 0) continue;
        float opacity = 1 - powr(max(1e-6f,1-gas.a),thickness);
        sum += gas*(opacity*(1-sum.a)/gas.a);
        if (sum.a > 0.997f) break;
    }
    return sum;
}
}

kernel void slzVoiceGlass(texture2d<half> core [[texture(0)]],
                          texture2d<half> trail [[texture(1)]],
                          texture2d<half,access::write> image [[texture(2)]],
                          constant float4 *params [[buffer(0)]],
                          uint2 pixel [[thread_position_in_grid]]) {
    float2 uv = (float2(pixel)+0.5f)/float2(image.get_width(),image.get_height());
    // RealityKit's generated window plane has its texture origin at top left.
    float2 point = (uv-0.5f)*float2(params[0].x,-params[0].y) + float2(0,params[0].z);
    float radius = params[0].w;
    float3 star = params[1].xyz, eye = params[2].xyz;
    float pull = params[1].w;
    float fade = (1-smoothstep(0.82f,1.0f,pull))*smoothstep(0.0f,0.07f,eye.z)
               * smoothstep(-0.03f,0.01f,star.z);
    if (fade <= 0 || radius <= 0) {
        image.write(half4(0),pixel);
        return;
    }
    float3x3 basis(params[3].xyz,params[4].xyz,params[5].xyz);
    float3 origin = basis*(float3(point,0)-star);
    float3 reflected = normalize(float3(point-eye.xy,eye.z));
    float3 ray = basis*reflected;
    float4 light = Glass::trace(core,origin,ray,float3(2*radius),true);
    if (params[7].z > 0) {
        float2x2 unroll = transpose(float2x2(params[8].xy,params[8].zw));
        float3 offset = origin-params[6].xyz;
        float4 wisps = Glass::trace(trail,float3(unroll*offset.xy,offset.z),
                                    float3(unroll*ray.xy,ray.z),params[7].xyz,false);
        light += wisps*(1-light.a);
    }
    // A broad pool of incident light moves with the source, while the
    // sharper image above has parallax. Keep the terminal text legible.
    Plasma::EclipseRelease coil = Plasma::eclipseRelease(2,pull);
    float gain = 1 - 0.28f*coil.squeeze + 0.64f*coil.discharge;
    float3 lamp = params[9].xyz;
    float height = max(0.045f,lamp.z);
    float2 r = (point-lamp.xy)/(0.036f+0.66f*height);
    float pool = params[3].w*(0.024f+0.048f*params[2].w+0.07f*coil.discharge)
               * (0.36f/(height+0.16f))*powr(1+dot(r,r),-1.5f);
    float sheen = (0.41f + 0.26f*powr(1-saturate(reflected.z),3.0f))*gain;
    float3 rgb = light.rgb*sheen + Plasma::eclipseLight(params[9].w).rim*pool;
    float alpha = min(0.54f,max(0.17f*light.a,max(rgb.r,max(rgb.g,rgb.b))));
    image.write(half4(float4(rgb/max(0.00001f,alpha),alpha*fade)),pixel);
}

// Angular variation in the light escaping the underside of the corona.
// Sample the emitter in object space so a head turn never sweeps the
// projected pattern across the desk. Defocus it well before the cone edge.
kernel void slzVoiceFootlight(texture3d<half> source [[texture(0)]],
                              texture2d<half,access::write> image [[texture(1)]],
                              constant float4x3 &projection [[buffer(0)]],
                              uint2 pixel [[thread_position_in_grid]]) {
    constexpr sampler s(coord::normalized, address::clamp_to_zero, filter::linear, mip_filter::linear);
    float2 uv = (float2(pixel)+0.5f)*(2.0f/image.get_width()) - 1;
    float r2 = dot(uv,uv);
    float3 down = projection * float4(normalize(float3(1.22f*uv.x,-1,1.22f*uv.y)),0);
    float3 flux = 0;
    for (int i=0; i<6; ++i) {
        float3 p = 0.5f + down*(0.145f + 0.027f*i);
        flux += float3(source.sample(s,p,level(0.82f + 0.85f*r2)).rgb);
    }
    float3 color = 0.17f*Plasma::eclipseLight(projection[3].x).rim + 0.79f*(1-exp2(-flux*0.23f));
    color *= (1-smoothstep(0.23f,0.94f,r2))/(1+1.3f*r2);
    image.write(half4(float4(color,1)),pixel);
}

// Two tapered shells follow the distal and middle bones. Their UVs read a
// one-dimensional light ramp. No camera image or skin color is sampled.
struct FingertipVertex {
    float3 position;
    float2 uv;
};

kernel void slzVoiceFingertips(device FingertipVertex *vertices [[buffer(0)]],
                                constant float4 *params [[buffer(1)]],
                                constant float3x3 &objectFromEye [[buffer(2)]],
                                texture3d<half> lighting [[texture(0)]],
                                uint id [[thread_position_in_grid]]) {
    constexpr uint sides = 24, rings = 22;
    uint row = (id / sides) % rings;
    constant float4 *finger = params + 1 + 3*(id / (sides*rings));
    float3 tip = finger[0].xyz, joint = finger[1].xyz, base = finger[2].xyz;
    float radius = finger[0].w;
    float3 along = normalize(joint-tip), next = normalize(base-joint);
    float3 pole = abs(along.z) < 0.90f ? float3(0,0,1) : float3(0,1,0);
    // Round off the pad, turn through the joint, feather out before the
    // second knuckle. The skeleton's tip joint sits at the end of the pad.
    float cap = min(float(row)/6,1.0f) * M_PI_2_F;
    float3 pad = tip + along*(0.78f*radius);
    float3 center = mix(pad,joint,saturate((float(row)-6)/7));
    center = mix(center,base,0.85f*saturate((float(row)-13)/8));
    float3 axis = normalize(mix(along,next,smoothstep(10.0f,16.0f,float(row))));
    // Parallel transport the cross-section around the bend.
    float3 x = normalize(cross(pole,along));
    x -= (along+axis)*(dot(x,axis)/(1+dot(along,axis)));
    float angle = float(id % sides)*(2*M_PI_F/sides);
    float3 radial = cos(angle)*x + sin(angle)*cross(axis,x);
    float3 normal = radial*sin(cap)-axis*cos(cap);
    float3 p = center + normal*radius;
    float distance2 = dot(p,p);
    float3 toStar = -p*rsqrt(max(1e-8f,distance2));
    float3 toEye = normalize(float3(0,0,params[0].x)-p);
    // Broad amber transmission and a tighter lit edge. The highlight
    // shifts as the star lags behind the pinch, even at a steady volume.
    float facing = 0.45f + 0.55f*smoothstep(-0.55f,0.8f,dot(normal,toStar));
    float falloff = 1/(1 + distance2/(0.036f*0.036f));
    float feather = smoothstep(0.04f,0.58f,dot(normal,toEye))
                  * (1-smoothstep(13.0f,21.0f,float(row)));
    float power = 0.32f + 0.68f*smoothstep(0.06f,0.82f,params[0].y) + 0.28f*params[0].z;
    // Gather a cone from the same light field the star uses. A passing
    // arch can now catch one pad before the other, even in a held vowel.
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float3 towardPad = objectFromEye*(p-0.003f*normal);
    float3 dir = towardPad*rsqrt(max(0.000016f,dot(towardPad,towardPad)));
    float3 flux = float3(lighting.sample(s,0.5f+0.211f*dir).rgb)
                + float3(lighting.sample(s,0.5f+0.262f*dir).rgb)
                + float3(lighting.sample(s,0.5f+0.315f*dir).rgb);
    float flare = 1-exp2(-1.8f*max(flux.r,max(flux.g,flux.b)));
    float heat = saturate((power+0.5f*flare)*params[0].w*facing*falloff*feather);
    vertices[id] = {p,float2(heat,0.5f)};
}
