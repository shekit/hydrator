#include <metal_stdlib>
using namespace metal;

struct WaterUniforms {
    float time;
    float fillLevel;
    float turbulence;
    float aspectRatio;
    float refractionStrength;
    uint hasBackdrop;
    float overlayOpacity;
    float rippleProgress;
    float4 shallowTint;
    float4 deepTint;
    float4 rippleParams; // xy = originUV in screen UV (may lie outside 0..1 on linked screens), z = strength, w = startRadius
    float4 rippleScale;  // xy = screenSizePts / globalMaxRadiusPts, z = primaryHeightPts / globalMaxRadiusPts, w = 0
};

struct WindowQuadUniforms {
    float2 frameOrigin;
    float2 frameSize;
    float2 offset;
    float sinAngle;
    float cosAngle;
    float aspectRatio;
    float alpha;
    float shadowStrength;
    float padding0;
};

struct FullscreenVertexOut {
    float4 position [[position]];
    float2 uv;
};

struct WindowVertexOut {
    float4 position [[position]];
    float2 uv;
};

vertex FullscreenVertexOut fullscreenVertex(uint vid [[vertex_id]]) {
    constexpr float2 positions[3] = {
        float2(-1.0, -1.0),
        float2( 3.0, -1.0),
        float2(-1.0,  3.0)
    };
    FullscreenVertexOut out;
    float2 pos = positions[vid];
    out.position = float4(pos, 0.0, 1.0);
    out.uv = float2((pos.x + 1.0) * 0.5, 1.0 - (pos.y + 1.0) * 0.5);
    return out;
}

fragment float4 copyBackdropFragment(
    FullscreenVertexOut in [[stage_in]],
    texture2d<float> backdropTex [[texture(0)]]
) {
    constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    return backdropTex.sample(s, in.uv);
}

vertex WindowVertexOut floatingWindowVertex(
    uint vid [[vertex_id]],
    constant WindowQuadUniforms &u [[buffer(0)]]
) {
    constexpr float2 corners[6] = {
        float2(0.0, 0.0),
        float2(1.0, 0.0),
        float2(0.0, 1.0),
        float2(1.0, 0.0),
        float2(1.0, 1.0),
        float2(0.0, 1.0)
    };

    float2 c = corners[vid];
    float2 center = u.frameOrigin + u.frameSize * 0.5 + u.offset;
    float2 local = (c - 0.5) * u.frameSize;

    // Aspect-corrected rotation so rotated windows keep exact rectangular proportions
    float2 metric = float2(local.x * u.aspectRatio, local.y);
    float2 rotatedMetric = float2(
        metric.x * u.cosAngle - metric.y * u.sinAngle,
        metric.x * u.sinAngle + metric.y * u.cosAngle
    );
    float2 rotated = float2(rotatedMetric.x / max(u.aspectRatio, 0.1), rotatedMetric.y);
    float2 world = center + rotated;

    WindowVertexOut out;
    out.position = float4(world.x * 2.0 - 1.0, world.y * 2.0 - 1.0, 0.0, 1.0);
    // Flip V: bottom-up world corner (c.y=0 bottom, c.y=1 top) -> texture (v=1 bottom, v=0 top)
    out.uv = float2(c.x, 1.0 - c.y);
    return out;
}

fragment float4 floatingWindowFragment(
    WindowVertexOut in [[stage_in]],
    texture2d<float> windowTex [[texture(0)]],
    constant WindowQuadUniforms &u [[buffer(0)]]
) {
    constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);
    float4 color = windowTex.sample(s, in.uv);
    float2 edgeDist = min(in.uv, 1.0 - in.uv);
    float borderAA = smoothstep(0.0, 0.006, min(edgeDist.x, edgeDist.y));
    color.a *= u.alpha * borderAA;
    return color;
}

static inline float waveBaseHeight(float fillLevel) {
    float clamped = clamp(fillLevel, 0.0, 1.0);
    if (clamped <= 0.0001) return -0.05;
    return -0.02 + clamped * 1.08;
}

static inline float waveAmp(float fillLevel, float turbulence) {
    float clamped = clamp(fillLevel, 0.0, 1.0);
    if (clamped <= 0.0001) return 0.0;
    float ramp = smoothstep(0.0, 0.08, clamped);
    float extra = clamp(turbulence, 0.0, 1.5);
    return (0.016 + 0.012 * extra) * ramp;
}

static inline float waveOffset(float x, float fillLevel, float t, float turbulence) {
    float amp = waveAmp(fillLevel, turbulence);
    float w1 = sin(x * 7.5 + t * 2.4) * 0.50;
    float w2 = sin(x * 14.2 - t * 3.1 + 1.3) * 0.28;
    float w3 = sin(x * 24.8 + t * 4.3 + 2.7) * 0.14;
    float w4 = sin(x * 41.0 - t * 5.6 + 0.6) * 0.08;
    return amp * (w1 + w2 + w3 + w4);
}

// Directional wave spectrum: xy = wave vector (rad per primary-display height), z = angular speed, w = amplitude
constant float4 kWaves[9] = {
    float4(   5.638,    3.457,  1.543, 0.022680),
    float4(  -9.949,    1.930,  1.910, 0.016775),
    float4(   8.500,  -11.475,  2.267, 0.011905),
    float4(   2.106,   20.159,  2.701, 0.007894),
    float4( -20.901,  -18.520,  3.171, 0.005371),
    float4(  38.075,   -0.631,  3.703, 0.003414),
    float4( -37.394,   35.413,  4.306, 0.002039),
    float4(   4.950,  -69.637,  5.013, 0.001146),
    float4(  59.168,   74.580,  5.854, 0.000578)
};
constant float kBurstSeconds = 1.35;
constant float3 kLightDir = float3(-0.38, 0.62, 0.686);

static inline uint mixBits(uint x) {
    x ^= x >> 16;
    x *= 0x7feb352du;
    x ^= x >> 15;
    x *= 0x846ca68bu;
    x ^= x >> 16;
    return x;
}

static inline float hashCell(float2 cell, uint salt) {
    int2 c = int2(cell);
    return float(mixBits(mixBits(uint(c.x) + salt * 0x9e3779b9u) ^ uint(c.y))) * 2.3283064e-10;
}

static inline float hashID(uint id, uint salt) {
    return float(mixBits(mixBits(id + 1u) ^ (salt * 0x9e3779b9u))) * 2.3283064e-10;
}

static inline float valueNoise(float2 p) {
    float2 c = floor(p);
    float2 f = fract(p);
    float2 w = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    float bottom = mix(hashCell(c, 1u), hashCell(c + float2(1, 0), 1u), w.x);
    float top = mix(hashCell(c + float2(0, 1), 1u), hashCell(c + float2(1, 1), 1u), w.x);
    return mix(bottom, top, w.y);
}

static inline float fbm(float2 p, int octaves) {
    float sum = 0.0;
    float amp = 0.5;
    for (int i = 0; i < octaves; i++) {
        sum += amp * valueNoise(p);
        p = float2(p.x * 1.62 - p.y * 1.21, p.x * 1.21 + p.y * 1.62) + 3.7;
        amp *= 0.5;
    }
    return sum;
}

// World space: primary-display heights, origin at the camera circle, y up, continuous across linked displays
static inline float2 worldScale(constant WaterUniforms &u) {
    return max(u.rippleScale.xy, float2(0.05)) / max(u.rippleScale.z, 0.15);
}

static inline float2 worldFromUV(float2 uv, constant WaterUniforms &u) {
    float2 d = (uv - u.rippleParams.xy) * worldScale(u);
    return float2(d.x, -d.y);
}

static inline float2 uvOffsetFromWorld(float2 d, constant WaterUniforms &u) {
    return float2(d.x, -d.y) / worldScale(u);
}

static inline float2 uvFromWorld(float2 w, constant WaterUniforms &u) {
    return u.rippleParams.xy + uvOffsetFromWorld(w, u);
}

static inline float2 ambientGradient(float2 w, float t, float turbulence) {
    float2 q = w + 0.032 * float2(sin(w.y * 4.7 + t * 0.61), sin(w.x * 4.1 - t * 0.53));
    float2 g = float2(0.0);
    for (int i = 0; i < 9; i++) {
        float4 k = kWaves[i];
        g += k.xy * (k.w * cos(dot(k.xy, q) - k.z * t + float(i) * 1.9));
    }
    return g * (1.0 + 0.45 * clamp(turbulence, 0.0, 1.5));
}

struct Ripple {
    float2 gradient;
    float2 refraction;
    float crest;
    float shock;
};

struct WavePacket {
    float front;
    float width;
    float wavelength;
    float slope;
};

static inline void addPacket(thread Ripple &ripple, WavePacket p, float r, float2 dir) {
    float s = (p.front - r) / p.width;
    if (s <= 0.0 || s >= 1.0) return;
    float env = 6.75 * s * (1.0 - s) * (1.0 - s);
    float dEnv = 6.75 * (1.0 - s) * (1.0 - 3.0 * s);
    float k = 6.2831853 / p.wavelength;
    float phase = k * p.width * s * (0.72 + 0.28 * s);
    float dPhase = k * p.width * (0.72 + 0.56 * s);
    float slope = -(dEnv * sin(phase) + env * cos(phase) * dPhase) / (k * p.width) * p.slope;
    ripple.gradient += dir * slope;
    ripple.refraction -= dir * slope * p.wavelength * 0.10;
    ripple.crest += env * max(sin(phase), 0.0) * p.slope;
}

static inline bool rippleActive(constant WaterUniforms &u) {
    return u.rippleProgress > 0.001 && u.rippleProgress < 1.0;
}

static inline float burstStartRadius(constant WaterUniforms &u) {
    return max(u.rippleParams.w, 0.05) / max(u.rippleScale.z, 0.15);
}

static inline Ripple rippleField(float2 w, constant WaterUniforms &u) {
    Ripple ripple = { float2(0.0), float2(0.0), 0.0, 0.0 };
    if (!rippleActive(u)) return ripple;

    float p = u.rippleProgress;
    float r = length(w);
    float2 dir = r > 1e-4 ? w / r : float2(0.0, 1.0);
    float startR = burstStartRadius(u);
    float reach = max(1.12 / max(u.rippleScale.z, 0.15), startR * 2.0);
    float q = clamp((p - 0.20) / 0.80, 0.0, 1.0);

    float swellFront = mix(startR * 0.80, reach, 1.0 - pow(1.0 - p, 1.45));
    float trainFront = startR * 0.85 + 1.20 * (1.0 - pow(1.0 - p, 1.7));
    float lateFront = startR * 0.85 + 0.86 * (1.0 - pow(1.0 - q, 1.6));

    float falloff = pow(startR / max(r, startR), 0.30);

    addPacket(ripple, { swellFront, 0.34 + 0.95 * p, 0.25, 0.90 * falloff }, r, dir);
    addPacket(ripple, { swellFront * 0.94, 0.20 + 0.70 * p, 0.105, 0.50 * falloff }, r, dir);
    addPacket(ripple, { trainFront, 0.16 + 0.62 * p, 0.084, 0.72 * falloff }, r, dir);
    if (q > 0.001) addPacket(ripple, { lateFront, 0.10 + 0.42 * q, 0.066, 0.56 * falloff }, r, dir);

    float shockWidth = 0.020 + 0.05 * p;
    float shockX = (r - swellFront - 0.03) / shockWidth;
    ripple.shock = exp(-shockX * shockX) * (1.0 - smoothstep(0.0, 0.62, p));
    ripple.refraction -= dir * ripple.shock * shockX * 0.016;

    float fade = smoothstep(0.0, 0.03, p) * (1.0 - smoothstep(0.74, 1.0, p)) * u.rippleParams.z;
    ripple.gradient *= fade;
    ripple.refraction *= fade;
    ripple.crest *= fade;
    ripple.shock *= fade;
    return ripple;
}

struct CausticVertexOut {
    float4 position [[position]];
    float2 source;
    float3 channel;
};

vertex CausticVertexOut causticVertex(
    uint vid [[vertex_id]],
    uint iid [[instance_id]],
    constant WaterUniforms &u [[buffer(0)]],
    constant uint2 &grid [[buffer(1)]]
) {
    float2 cell = float2(vid % (grid.x + 1), vid / (grid.x + 1)) / float2(grid);
    float2 w = worldFromUV(mix(float2(-0.12), float2(1.12), cell), u);
    float2 gradient = ambientGradient(w, u.time, u.turbulence);
    if (rippleActive(u)) gradient += rippleField(w, u).gradient * 0.30;

    float depth = 0.125 * (1.0 + 0.045 * (float(iid) - 1.0));
    float2 uv = uvFromWorld(w - gradient * depth, u);

    CausticVertexOut out;
    out.position = float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 0.0, 1.0);
    out.source = w;
    out.channel = float3(iid == 0, iid == 1, iid == 2);
    return out;
}

fragment float4 causticFragment(
    CausticVertexOut in [[stage_in]],
    constant WaterUniforms &u [[buffer(0)]],
    constant float2 &pixelUV [[buffer(1)]]
) {
    float2 dx = dfdx(in.source);
    float2 dy = dfdy(in.source);
    float2 pixelWorld = pixelUV * worldScale(u);
    float focus = abs(dx.x * dy.y - dx.y * dy.x) / max(pixelWorld.x * pixelWorld.y, 1e-9);
    return float4(in.channel * min(focus, 7.0), 1.0);
}

static inline float3 toLinear(float3 c) { return c * c; }

static inline float3 toDisplay(float3 c, float2 pixel) {
    float3 over = max(c - 0.72, 0.0);
    c = min(c, 0.72) + over / (1.0 + over / 0.28);
    float dither = fract(52.9829189 * fract(dot(pixel, float2(0.06711056, 0.00583715)))) - 0.5;
    return clamp(sqrt(max(c, 0.0)) + dither / 255.0, 0.0, 1.0);
}

static inline float3 sampleCaustics(texture2d<float> tex, sampler s, float2 uv) {
    float2 a = float2(0.9, 0.35) / float2(tex.get_width(), tex.get_height());
    float2 b = float2(-a.y, a.x);
    return 0.25 * (tex.sample(s, uv + a).rgb + tex.sample(s, uv - a).rgb
        + tex.sample(s, uv + b).rgb + tex.sample(s, uv - b).rgb);
}

struct BubbleShade {
    float2 lens;
    float light;
    float dark;
    float cover;
};

static inline BubbleShade shadeBubble(float2 d, float edge) {
    BubbleShade b = { float2(0.0), 0.0, 0.0, 0.0 };
    float r2 = dot(d, d);
    if (r2 >= 1.0) return b;
    float z = sqrt(1.0 - r2);
    float rim = pow(1.0 - z, 2.4);
    float up = 0.5 + 0.5 * d.y;
    float2 key = d - float2(-0.36, 0.42);
    float2 fill = d - float2(0.34, -0.48);
    b.cover = smoothstep(1.0, 1.0 - edge, sqrt(r2));
    b.lens = d * r2;
    b.light = (rim * (0.25 + 0.75 * up * up) + exp(-dot(key, key) * 34.0) * 1.25 + exp(-dot(fill, fill) * 16.0) * 0.20) * b.cover;
    b.dark = rim * (1.0 - up) * 0.55 * b.cover;
    return b;
}

static inline void addBubbleLayer(thread BubbleShade &acc, float2 w, float t, float scale, float speed, float density) {
    float column = floor(w.x * scale);
    float pace = hashCell(float2(column, 0.0), 21u);
    float2 p = float2(w.x * scale, w.y * scale - t * speed * (0.65 + 0.7 * pace) + pace * 23.0);
    float2 cell = floor(p);
    if (hashCell(cell, 22u) > density) return;

    float size = hashCell(cell, 23u);
    float radius = mix(0.035, 0.19, size * size * size);
    float2 jitter = (float2(hashCell(cell, 24u), hashCell(cell, 25u)) - 0.5) * (0.94 - 2.0 * radius - 0.12);
    jitter.x += sin(t * (2.2 + 2.6 * size) + size * 40.0) * 0.05;
    float2 d = (p - cell - 0.5 - jitter) / radius;
    d.y *= 1.0 + 0.16 * size * sin(t * 5.0 + size * 30.0);

    BubbleShade b = shadeBubble(d, 0.12);
    acc.lens += b.lens * radius / scale;
    acc.light += b.light;
    acc.dark += b.dark;
    acc.cover = max(acc.cover, b.cover);
}

static inline float burstLobe(float2 dir) {
    return 0.62 + 0.76 * fbm(dir * 2.6 + 11.3, 2);
}

// x = foam density, y = lit fraction from a light-offset density lookup
static inline float2 burstPlume(float2 w, constant WaterUniforms &u) {
    if (!rippleActive(u) || u.rippleProgress > 0.44) return float2(0.0);
    float tau = u.rippleProgress * kBurstSeconds;
    float startR = burstStartRadius(u);
    float growth = 1.0 - exp(-4.2 * tau);
    float2 c = w - float2(0.0, 0.16 * tau * tau);
    float r = length(c);
    float radius = startR + 0.34 * growth;
    if (r > radius * 1.75) return float2(0.0);

    float2 dir = r > 1e-4 ? c / r : float2(0.0, 1.0);
    float jets = fbm(dir * 5.5 + float2(r * 1.5 - tau * 1.4, 3.0), 3);
    float x = r / (radius * (0.62 + 1.05 * jets));
    float2 flow = c * (11.0 / (0.7 + 0.8 * growth)) - dir * tau * 2.6;
    float2 curl = float2(fbm(flow * 0.7 + 4.1, 3), fbm(flow * 0.7 + 19.4, 3)) - 0.45;
    float billow = fbm(flow + curl * 3.6, 5);
    float shadow = fbm(flow + curl * 3.6 + kLightDir.xy * 0.45, 4);
    float threshold = mix(0.30, 0.74, smoothstep(0.35, 1.25, x)) + 0.16 * smoothstep(0.25, 0.9, tau);
    float density = smoothstep(threshold, threshold + 0.20, billow);
    density *= smoothstep(1.35, 0.70, x) * smoothstep(0.0, 0.04, tau);
    density *= exp(-1.6 * tau) * (1.0 - smoothstep(0.12, 0.44, u.rippleProgress));
    return float2(clamp(density, 0.0, 0.86), clamp(0.55 + (billow - shadow) * 2.6, 0.0, 1.0));
}

static inline float foamPattern(float2 p, float t) {
    float2 q = p + 1.4 * (float2(fbm(p * 0.6 + t * 0.2, 2), fbm(p * 0.6 - t * 0.17 + 5.2, 2)) - 0.4);
    float patches = smoothstep(0.30, 0.60, fbm(q * 0.55 - t * 0.12, 3));
    float lace = 1.0 - abs(2.0 * fbm(q * 1.9 + t * 0.25, 4) - 0.94);
    return patches * smoothstep(0.62, 0.98, lace);
}

fragment float4 waterFragment(
    FullscreenVertexOut in [[stage_in]],
    texture2d<float> sceneTex [[texture(0)]],
    texture2d<float> causticTex [[texture(1)]],
    constant WaterUniforms &u [[buffer(0)]]
) {
    constexpr sampler s(mag_filter::linear, min_filter::linear, address::mirrored_repeat);

    if (u.fillLevel <= 0.0001) return float4(0.0);

    float2 uv = in.uv;
    float heightY = 1.0 - uv.y;
    float2 w = worldFromUV(uv, u);
    bool hasScene = u.hasBackdrop != 0;
    float energy = clamp(u.turbulence, 0.0, 1.5);
    float churn = smoothstep(0.3, 1.1, energy);

    float base = waveBaseHeight(u.fillLevel);
    float hFront = base + waveOffset(uv.x, u.fillLevel, u.time, u.turbulence);
    float stripHeight = (0.013 + 0.007 * energy) * smoothstep(0.0, 0.08, u.fillLevel);
    float hBack = base + waveOffset(uv.x * 1.04 + 0.17, u.fillLevel, u.time * 0.86 + 1.4, u.turbulence * 0.85) + stripHeight;
    float hTop = max(hFront, hBack);
    float px = fwidth(heightY);

    float4 dry = hasScene ? float4(sceneTex.sample(s, uv).rgb, 1.0) : float4(0.0);
    if (heightY > hTop + px) return dry;

    float aboveFront = smoothstep(-px, px, heightY - hFront);
    float4 color = dry;

    if (aboveFront > 0.0) {
        float span = clamp((heightY - hFront) / max(hTop - hFront, 0.002), 0.0, 1.0);
        float perspective = 1.0 / (0.22 + span);
        float2 plane = float2(w.x * (0.7 + 0.5 * perspective), perspective * 0.55);
        float2 g = ambientGradient(plane * 1.6, u.time * 1.25, u.turbulence);
        float fresnel = mix(0.30, 0.86, span * span);
        float glint = pow(clamp(1.0 - abs(g.x * 0.9 + g.y * 0.5 - 0.34), 0.0, 1.0), 14.0);
        float foam = foamPattern(float2(w.x * 26.0, perspective * 2.4), u.time) * churn * (1.0 - 0.5 * span);

        float3 body = toLinear(mix(float3(0.16, 0.66, 0.82), float3(0.62, 0.90, 0.97), span));
        float alpha = 0.66;
        if (hasScene) {
            float2 mirrored = float2(uv.x + g.x * 0.022, 1.0 - (hTop + (hTop - heightY) * 3.0 + 0.012) + g.y * 0.016);
            float3 sky = toLinear(sceneTex.sample(s, mirrored).rgb);
            float3 through = toLinear(sceneTex.sample(s, uv + g * 0.010).rgb);
            body = mix(through * float3(0.58, 0.86, 0.94) + body * 0.16, sky * 0.85 + body * 0.22, fresnel);
            alpha = 1.0;
        }
        body += glint * float3(0.80, 0.95, 1.0) * 0.55;
        body = mix(body, float3(0.86, 0.95, 0.98), foam * 0.75);
        float backLine = exp(-abs(heightY - hTop) / (px * 1.6));
        body += backLine * 0.30;
        alpha = max(alpha, foam * 0.85);

        float coverage = 1.0 - smoothstep(hTop - px, hTop + px, heightY);
        float4 strip = float4(toDisplay(body, in.position.xy), 1.0) * (hasScene ? 1.0 : alpha * u.overlayOpacity);
        color = mix(dry, strip, coverage);
    }
    if (aboveFront >= 1.0) return color;

    float depth = max(0.0, hFront - heightY);
    float nearSurface = exp(-depth * 4.5);
    float2 ambient = ambientGradient(w, u.time, u.turbulence);
    Ripple ripple = rippleField(w, u);
    float2 gradient = ambient * 0.42 + ripple.gradient;

    BubbleShade bubbles = { float2(0.0), 0.0, 0.0, 0.0 };
    addBubbleLayer(bubbles, w, u.time, 9.0, 0.95, 0.10 + 0.18 * churn);
    addBubbleLayer(bubbles, w + 3.7, u.time, 19.0, 1.55, 0.13 + 0.25 * churn);
    addBubbleLayer(bubbles, w - 8.1, u.time, 38.0, 2.40, 0.10 + 0.30 * churn);
    float bubbleMask = smoothstep(0.0, 0.03, depth);

    // Light: caustics focused through the same waves that refract the scene, plus slanted shafts
    float3 caustics = sampleCaustics(causticTex, s, uv + uvOffsetFromWorld(ambient * -0.006, u));
    float causticFade = exp(-depth * 1.15);
    float shaftAxis = (w.x + w.y * 0.36) / (1.0 + 0.35 * depth);
    float shafts = 0.5 + 0.22 * sin(shaftAxis * 9.0 + u.time * 0.34) + 0.17 * sin(shaftAxis * 17.3 - u.time * 0.51 + 1.7)
        + 0.11 * sin(shaftAxis * 31.0 + u.time * 0.73 + 4.1);
    shafts = smoothstep(0.42, 0.95, shafts) * exp(-depth * 1.5);

    float3 normal = normalize(float3(-gradient, 1.0));
    float relief = dot(normal.xy, kLightDir.xy);
    float spec = pow(clamp(dot(normal, normalize(kLightDir + float3(0.0, 0.0, 1.0))), 0.0, 1.0), 110.0);
    float rippleSlope = length(ripple.gradient);
    float rippleMask = smoothstep(0.02, 0.18, rippleSlope);
    float fresnel = smoothstep(0.03, 0.34, 1.0 - normal.z) * rippleMask;
    float crestLine = ripple.crest * ripple.crest;

    float2 plume = burstPlume(w + gradient * 0.012, u);
    float foam = exp(-depth * mix(60.0, 20.0, churn)) * (0.35 + 0.65 * churn);
    foam *= foam > 0.006 ? foamPattern(float2(w.x * 22.0, depth * 34.0 + w.x * 3.0), u.time) : 0.0;
    float aeration = exp(-depth * 9.0) * churn;
    aeration *= aeration > 0.006 ? smoothstep(0.30, 0.75, fbm(float2(w.x * 9.0, w.y * 11.0 - u.time * 1.3), 4)) : 0.0;
    float meniscus = exp(-depth / (px * 2.2));
    float underline = exp(-depth * 95.0);

    float3 shallow = toLinear(u.shallowTint.rgb);
    float3 deep = toLinear(u.deepTint.rgb);
    float3 waterTint = mix(shallow, deep, smoothstep(0.0, 0.85, depth));
    float3 causticLight = (caustics - 0.86) * causticFade;

    float3 lit;
    float alpha = 1.0;
    if (hasScene) {
        float bend = (0.017 + 0.012 * nearSurface) * u.refractionStrength;
        float2 offset = -ambient * bend + ripple.refraction - bubbles.lens * 1.6 * bubbleMask;
        float spread = 0.07 + 0.16 * clamp(ripple.shock + rippleSlope * 0.8, 0.0, 1.0);
        float3 refracted = toLinear(float3(
            sceneTex.sample(s, uv + uvOffsetFromWorld(offset * (1.0 + spread), u)).r,
            sceneTex.sample(s, uv + uvOffsetFromWorld(offset, u)).g,
            sceneTex.sample(s, uv + uvOffsetFromWorld(offset * (1.0 - spread), u)).b
        ));

        float path = 0.50 + depth * 0.82;
        float3 transmit = exp(-path * float3(1.85, 0.44, 0.22));
        float scatter = 1.0 - exp(-path * 0.84);
        lit = refracted * transmit * (1.0 + causticLight * 0.36) + waterTint * scatter * (0.98 + causticLight * 0.22);

        float mirrorHeight = hFront + depth * 0.82;
        float mirror = pow(clamp(1.0 - depth / 0.22, 0.0, 1.0), 2.6) * 0.38 * (1.0 - smoothstep(0.93, 1.0, mirrorHeight));
        if (mirror > 0.001) {
            float2 mirrorUV = float2(uv.x, 1.0 - mirrorHeight) + uvOffsetFromWorld(offset * 1.8, u);
            lit = mix(lit, toLinear(sceneTex.sample(s, mirrorUV).rgb) * float3(0.72, 0.94, 1.0), mirror);
        }
    } else {
        lit = waterTint * (1.25 + causticLight * 0.9);
        alpha = clamp(0.40 + depth * 0.26 + dot(max(causticLight, 0.0), float3(0.07)) + abs(relief) * rippleMask * 0.30, 0.0, 0.88);
    }

    float3 skyGlow = float3(0.50, 0.86, 0.94);
    lit *= 1.0 + relief * (0.12 + 1.15 * rippleMask);
    lit += skyGlow * (shafts * 0.17 + fresnel * 0.16);
    lit += float3(0.42, 0.95, 0.84) * crestLine * 0.42;
    lit += float3(0.85, 0.97, 1.0) * (spec * 0.60 * rippleMask + ripple.shock * 0.10);
    lit *= 1.0 - bubbles.dark * bubbleMask;
    lit += float3(0.80, 0.96, 1.0) * bubbles.light * bubbleMask * 0.62;

    float whitewater = clamp(foam, 0.0, 0.95);
    lit = mix(lit, float3(0.30, 0.68, 0.76), aeration * 0.50);
    lit = mix(lit, float3(0.86, 0.96, 0.98), whitewater);
    float3 plumeColor = mix(float3(0.10, 0.42, 0.52), float3(0.92, 0.99, 1.0), plume.y * (0.45 + 0.55 * plume.x));
    lit = mix(lit, plumeColor, plume.x);
    lit += float3(0.75, 0.95, 1.0) * (meniscus * 0.75 + underline * 0.20);

    if (!hasScene) {
        alpha = max(alpha, max(whitewater * 0.85, plume.x));
        alpha = clamp(alpha + (bubbles.light * bubbleMask + spec * rippleMask) * 0.4 + meniscus * 0.45 + fresnel * 0.3, 0.0, 0.95) * u.overlayOpacity;
    }

    float2 centered = (uv - 0.5) * float2(1.1, 1.0);
    lit *= 1.0 - 0.20 * dot(centered, centered);
    float4 underwater = float4(toDisplay(lit, in.position.xy) * alpha, alpha);
    return mix(underwater, color, aboveFront);
}

struct ParticleVertexOut {
    float4 position [[position]];
    float2 local;
    float2 screenUV;
    float2 axis;
    float radius;
    float alpha;
    float edge;
    float seed;
};

static inline ParticleVertexOut particleQuad(
    uint vid, float2 world, float2 axis, float radius, float stretch, float alpha, float pixel, float seed,
    constant WaterUniforms &u
) {
    constexpr float2 corners[4] = { float2(-1, -1), float2(1, -1), float2(-1, 1), float2(1, 1) };
    float drawn = max(radius, pixel * 0.9);
    float2 local = corners[vid];
    float2 side = float2(-axis.y, axis.x);
    float2 offset = (axis * local.x * stretch + side * local.y / sqrt(stretch)) * drawn;
    float2 uv = uvFromWorld(world + offset, u);

    ParticleVertexOut out;
    out.position = alpha > 0.002 ? float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 0.0, 1.0) : float4(2.0, 2.0, 0.0, 1.0);
    out.local = local;
    out.screenUV = uv;
    out.axis = axis;
    out.radius = drawn;
    out.alpha = alpha * min(1.0, radius / drawn);
    out.edge = clamp(1.6 * pixel / drawn, 0.03, 1.0);
    out.seed = seed;
    return out;
}

vertex ParticleVertexOut burstVertex(
    uint vid [[vertex_id]],
    uint iid [[instance_id]],
    constant WaterUniforms &u [[buffer(0)]],
    constant uint2 &counts [[buffer(1)]],
    constant float2 &pixelUV [[buffer(2)]]
) {
    float p = u.rippleProgress;
    float tau = p * kBurstSeconds;
    float startR = burstStartRadius(u);
    float pixel = pixelUV.y * worldScale(u).y;
    float h0 = hashID(iid, 1u), h1 = hashID(iid, 2u), h2 = hashID(iid, 3u), h3 = hashID(iid, 4u), h4 = hashID(iid, 5u);
    float globalFade = 1.0 - smoothstep(0.78, 1.0, p);

    float2 world;
    float2 velocity;
    float radius;
    float alpha;
    if (iid < counts.x) {
        float size = pow(h0, 6.0);
        radius = mix(0.0011, 0.021, size) * (0.8 + 0.4 * h4);
        float angle = 6.2831853 * h1;
        float2 dir = float2(cos(angle), sin(angle));
        float age = max(tau - 0.16 * h4 * h4, 0.0);
        float drag = mix(4.6, 2.7, sqrt(size));
        float speed = mix(0.25, 3.0, pow(h2, 1.7)) * burstLobe(dir) * mix(1.0, 0.72, size);
        float travel = (1.0 - exp(-drag * age)) / drag;
        float rise = (0.10 + 0.95 * radius / 0.021 * 0.28 + 0.10 * h3) * (age - travel);
        float sway = sin(age * (5.0 + 5.0 * h3) + h2 * 30.0) * 0.012 * smoothstep(0.1, 0.6, age);
        world = dir * (startR * mix(0.80, 1.02, h3) + speed * travel) + float2(sway, rise);
        velocity = dir * speed * exp(-drag * age) + float2(0.0, rise);
        float life = mix(0.62, 1.15, h4 * 0.5 + size * 0.5);
        radius *= smoothstep(0.0, 0.07, age) * (1.0 + 0.35 * age);
        alpha = smoothstep(0.0, 0.03, age) * (1.0 - smoothstep(life * 0.72, life, age / 1.25)) * globalFade;
    } else {
        // Small bubbles shaken loose as the swell front passes, on every linked display
        float reach = max(1.12 / max(u.rippleScale.z, 0.15), startR * 2.0);
        float2 home = worldFromUV(float2(h1, h2), u);
        float r = max(length(home), 1e-4);
        float2 dir = home / r;
        float front = mix(startR * 0.80, reach, 1.0 - pow(1.0 - p, 1.45));
        float passed = clamp((front - r) / 0.30, 0.0, 1.0);
        radius = mix(0.0018, 0.0150, pow(h0, 3.5)) * passed;
        float rise = (0.05 + 0.10 * h3) * max(tau - 0.1, 0.0);
        world = home + dir * 0.03 * passed + float2(sin(tau * 6.0 + h2 * 40.0) * 0.006, rise);
        velocity = float2(0.0, 0.1);
        alpha = r > startR ? passed * globalFade * (0.45 + 0.4 * h4) : 0.0;
    }

    float pace = length(velocity);
    float stretch = 1.0 + clamp(pace * 0.28, 0.0, 0.75);
    float wobble = 1.0 + 0.10 * sin(tau * (16.0 + 14.0 * h3) + h1 * 50.0) * smoothstep(0.004, 0.016, radius);
    float2 axis = pace > 1e-4 ? velocity / pace : float2(0.0, 1.0);
    float edgeHeight = waveBaseHeight(u.fillLevel);
    float2 uv = uvFromWorld(world, u);
    alpha *= smoothstep(0.0, 0.02, edgeHeight - (1.0 - uv.y));
    return particleQuad(vid, world, axis, radius, stretch * wobble, alpha, pixel, h3, u);
}

fragment float4 burstFragment(
    ParticleVertexOut in [[stage_in]],
    texture2d<float> waterTex [[texture(0)]],
    constant WaterUniforms &u [[buffer(0)]]
) {
    constexpr sampler s(mag_filter::linear, min_filter::linear, address::mirrored_repeat);
    float2 d = in.axis * in.local.x + float2(-in.axis.y, in.axis.x) * in.local.y;
    BubbleShade b = shadeBubble(d, in.edge);
    if (b.cover <= 0.0) discard_fragment();

    float2 lens = -b.lens * in.radius * 2.1;
    float4 behind = float4(
        waterTex.sample(s, in.screenUV + uvOffsetFromWorld(lens * 1.06, u)).r,
        waterTex.sample(s, in.screenUV + uvOffsetFromWorld(lens, u)).g,
        waterTex.sample(s, in.screenUV + uvOffsetFromWorld(lens * 0.94, u)).b,
        waterTex.sample(s, in.screenUV + uvOffsetFromWorld(lens, u)).a
    );
    float3 film = 0.5 + 0.5 * cos(6.2831853 * (dot(d, d) * 0.9 + in.seed + float3(0.0, 0.33, 0.67)));
    float3 glow = mix(float3(0.84, 0.97, 1.0), float3(0.72, 1.0, 0.90), in.seed) * b.light;
    glow += film * 0.10 * dot(d, d) * b.cover;
    float small = smoothstep(0.35, 1.0, in.edge);
    glow += float3(0.62, 0.90, 0.95) * small * 0.55 * b.cover;

    float opacity = clamp(max(glow.r, max(glow.g, glow.b)), 0.0, 1.0);
    float3 rgb = behind.rgb * (1.0 - b.dark) * (1.0 - opacity * 0.35) + glow;
    float a = behind.a + (1.0 - behind.a) * opacity;
    float cover = b.cover * in.alpha;
    return float4(min(rgb, float3(a)) * cover, a * cover);
}

vertex ParticleVertexOut sprayVertex(
    uint vid [[vertex_id]],
    uint iid [[instance_id]],
    constant WaterUniforms &u [[buffer(0)]],
    constant float2 &pixelUV [[buffer(1)]]
) {
    float h0 = hashID(iid, 31u);
    float period = 0.45 + 0.45 * h0;
    float clock = u.time / period + hashID(iid, 32u);
    uint cycle = uint(floor(clock));
    float age = fract(clock) * period;
    uint id = iid * 977u + cycle;
    float h1 = hashID(id, 33u), h2 = hashID(id, 34u), h3 = hashID(id, 35u), h4 = hashID(id, 36u);

    float vigor = smoothstep(0.45, 1.20, u.turbulence) * smoothstep(0.02, 0.10, u.fillLevel);
    float launch = mix(0.10, 0.46, h2 * h2) * (0.5 + 0.5 * vigor);
    float2 velocity = float2((h3 - 0.5) * 0.30, launch - 1.5 * age);
    float lift = launch * age - 0.75 * age * age;
    float x = h1 + (h3 - 0.5) * 0.30 * age / worldScale(u).x;
    float surface = waveBaseHeight(u.fillLevel) + waveOffset(x, u.fillLevel, u.time, u.turbulence);
    float2 uv = float2(x, 1.0 - surface);
    float2 world = worldFromUV(uv, u) + float2(0.0, lift);

    float radius = mix(0.0010, 0.0050, h4 * h4 * h4);
    float alpha = vigor * step(h0, vigor) * smoothstep(-0.004, 0.004, lift) * smoothstep(0.0, 0.03, age);
    float pace = length(velocity);
    float2 axis = pace > 1e-4 ? velocity / pace : float2(0.0, 1.0);
    float pixel = pixelUV.y * worldScale(u).y;
    return particleQuad(vid, world, axis, radius, 1.0 + clamp(pace * 0.9, 0.0, 0.5), alpha, pixel, h2, u);
}

fragment float4 sprayFragment(
    ParticleVertexOut in [[stage_in]],
    texture2d<float> sceneTex [[texture(0)]],
    constant WaterUniforms &u [[buffer(0)]]
) {
    constexpr sampler s(mag_filter::linear, min_filter::linear, address::mirrored_repeat);
    float2 d = in.axis * in.local.x + float2(-in.axis.y, in.axis.x) * in.local.y;
    BubbleShade b = shadeBubble(d, in.edge);
    if (b.cover <= 0.0) discard_fragment();

    float3 glow = float3(0.88, 0.97, 1.0) * b.light * 0.8;
    float cover = b.cover * in.alpha;
    if (u.hasBackdrop != 0) {
        float3 behind = sceneTex.sample(s, in.screenUV + uvOffsetFromWorld(-d * in.radius * 5.0, u)).rgb;
        float3 rgb = min(mix(behind, float3(0.74, 0.93, 0.98), 0.30) * (1.0 - b.dark * 0.5) + glow, 1.0);
        return float4(rgb * cover, cover);
    }
    float a = clamp(0.30 + b.light * 0.7, 0.0, 1.0) * cover * u.overlayOpacity;
    return float4(float3(0.70, 0.93, 1.0) * a, a);
}
