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

static inline float hash21(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

static inline float causticPattern(float2 p, float t) {
    float2 uv = p * 5.5;
    float c1 = sin(uv.x * 1.3 + t * 1.2 + sin(uv.y * 1.7 - t * 0.9));
    float c2 = sin(uv.y * 1.5 - t * 1.1 + cos(uv.x * 1.4 + t * 1.3));
    float c3 = sin((uv.x + uv.y) * 1.1 + t * 1.6 + sin((uv.x - uv.y) * 1.8 - t));
    float v = abs(c1 + c2 + c3) / 3.0;
    return pow(clamp(1.0 - v, 0.0, 1.0), 4.2);
}

static inline float2 waterNormalXY(float2 aspectUV, float t, float turbulence) {
    float scale = 1.0 + 0.35 * clamp(turbulence, 0.0, 1.5);
    float2 p = aspectUV * 9.0;

    float d1 = cos(p.x * 1.15 + p.y * 0.45 + t * 2.3);
    float d2 = cos(p.x * -0.85 + p.y * 1.35 - t * 2.7 + 1.7);
    float d3 = cos(p.x * 2.30 - p.y * 1.90 + t * 3.8 + 0.4);
    float d4 = cos(p.x * -3.10 - p.y * 2.60 - t * 4.6 + 2.9);

    float nx = (d1 * 0.45 - d2 * 0.35 + d3 * 0.22 - d4 * 0.14) * scale;
    float ny = (d1 * 0.18 + d2 * 0.48 - d3 * 0.19 - d4 * 0.16) * scale;
    return float2(nx, ny);
}

static inline float bubbleLayer(float2 aspectUV, float t, float scale, float speed) {
    float2 p = aspectUV * scale;
    p.y -= t * speed;
    float2 cell = floor(p);
    float2 f = fract(p) - 0.5;
    float rnd = hash21(cell);
    if (rnd < 0.72) return 0.0;

    float sway = sin(t * (2.0 + rnd * 2.5) + rnd * 19.0) * 0.18;
    float2 offset = float2((hash21(cell + 7.1) - 0.5) * 0.42 + sway, (hash21(cell + 3.3) - 0.5) * 0.42);
    float radius = 0.06 + 0.09 * fract(rnd * 37.3);
    float d = length(f - offset);
    float rim = smoothstep(radius, radius * 0.65, d) * smoothstep(radius * 0.15, radius * 0.72, d);
    float glint = smoothstep(radius * 0.36, 0.0, length(f - offset - float2(-radius * 0.32, -radius * 0.32)));
    return rim * 0.42 + glint * 0.85;
}

fragment float4 waterFragment(
    FullscreenVertexOut in [[stage_in]],
    texture2d<float> sceneTex [[texture(0)]],
    constant WaterUniforms &u [[buffer(0)]]
) {
    constexpr sampler s(mag_filter::linear, min_filter::linear, address::clamp_to_edge);

    if (u.fillLevel <= 0.0001) {
        return float4(0.0, 0.0, 0.0, 0.0);
    }

    float2 uv = in.uv;
    float heightY = 1.0 - uv.y;
    float2 aspectUV = float2(uv.x * u.aspectRatio, heightY);

    float hFront = waveBaseHeight(u.fillLevel) + waveOffset(uv.x, u.fillLevel, u.time, u.turbulence);
    float meniscusThickness = (0.013 + 0.005 * clamp(u.turbulence, 0.0, 1.5)) * smoothstep(0.0, 0.08, u.fillLevel);
    float hBack = waveBaseHeight(u.fillLevel)
        + waveOffset(uv.x * 1.04 + 0.17, u.fillLevel, u.time * 0.86 + 1.4, u.turbulence * 0.85)
        + meniscusThickness;
    float hTop = max(hFront, hBack);

    if (heightY > hTop + 0.004) {
        if (u.hasBackdrop != 0) {
            return float4(sceneTex.sample(s, uv).rgb, 1.0);
        }
        return float4(0.0, 0.0, 0.0, 0.0);
    }

    // Grazing-angle 3D surface strip between front crest and back crest
    if (heightY > hFront) {
        float stripT = clamp((heightY - hFront) / max(hTop - hFront, 0.003), 0.0, 1.0);
        float edgeAA = 1.0 - smoothstep(hTop - 0.002, hTop + 0.004, heightY);
        float2 ripple = waterNormalXY(aspectUV * 1.4, u.time * 1.2, u.turbulence) * 0.012;

        float3 surfaceColor = mix(float3(0.55, 0.88, 0.98), float3(0.88, 0.97, 1.0), 1.0 - stripT);
        if (u.hasBackdrop != 0) {
            float2 reflectUV = clamp(float2(uv.x + ripple.x, uv.y - (0.04 + stripT * 0.09) + ripple.y), 0.001, 0.999);
            float3 skyReflect = sceneTex.sample(s, reflectUV).rgb;
            float3 underneath = sceneTex.sample(s, uv).rgb;
            float3 topSheen = mix(skyReflect * 1.08, surfaceColor, 0.42);
            float3 finalStrip = mix(underneath, topSheen, edgeAA * 0.88);
            return float4(finalStrip, 1.0);
        } else {
            return float4(surfaceColor, edgeAA * 0.62 * u.overlayOpacity);
        }
    }

    // Underwater region (heightY <= hFront)
    float depth = max(0.0, hFront - heightY);
    float2 normal = waterNormalXY(aspectUV, u.time, u.turbulence);
    float surfaceProximity = exp(-depth * 4.5);

    // Procedural caustics and bubbles
    float caustics = (causticPattern(aspectUV + normal * 0.05, u.time)
        + 0.65 * causticPattern(aspectUV * 1.45 - normal * 0.04 + 2.1, u.time * 1.25)) * 0.5;
    float causticMask = exp(-depth * 1.45) * (0.55 + 0.45 * surfaceProximity);
    float bubbles = bubbleLayer(aspectUV, u.time, 14.0, 0.95)
        + 0.7 * bubbleLayer(aspectUV + 3.7, u.time, 23.0, 1.35);
    bubbles *= smoothstep(0.0, 0.04, depth) * (0.45 + 0.55 * clamp(u.turbulence, 0.0, 1.2));

    // Specular meniscus crest & foam right under the waterline
    float crestLine = exp(-depth * 135.0);
    float foamNoise = 0.5 + 0.5 * sin(uv.x * 95.0 + u.time * 6.5 + normal.x * 5.0);
    float foamBand = exp(-depth * 32.0) * (0.35 + 0.65 * foamNoise) * (0.45 + 0.55 * clamp(u.turbulence, 0.0, 1.2));

    // Unified global multi-screen 3D triple-ring confirmation ripple emanating from the primary camera circle
    float2 rippleDeltaOffset = float2(0.0);
    float rippleHighlight = 0.0;
    float rippleTrough = 0.0;
    float rippleGlow = 0.0;
    if (u.rippleProgress > 0.001 && u.rippleProgress < 1.0) {
        float rp = clamp(u.rippleProgress, 0.0, 1.0);
        float eased1 = 1.0 - pow(1.0 - rp, 1.75);
        float eased2 = 1.0 - pow(1.0 - clamp((rp - 0.09) / 0.91, 0.0, 1.0), 1.85);
        float eased3 = 1.0 - pow(1.0 - clamp((rp - 0.19) / 0.81, 0.0, 1.0), 1.95);

        float2 origin = u.rippleParams.xy;
        float2 diff = uv - origin;
        float2 globalScale = max(u.rippleScale.xy, float2(0.05));
        float2 metricDiff = diff * globalScale;
        float dist = length(metricDiff);
        float2 radialDir = dist > 0.0001 ? (metricDiff / dist) : float2(0.0, -1.0);

        // Band thickness stays physically consistent in points across all displays
        float unitH = max(u.rippleScale.z, 0.15);
        float startR = max(u.rippleParams.w, 0.05);
        float maxRadius = 1.12;
        float r1 = mix(startR, maxRadius, eased1);
        float r2 = mix(startR * 0.92, maxRadius * 0.92, eased2);
        float r3 = mix(startR * 0.85, maxRadius * 0.78, eased3);

        float w1 = 0.068 * unitH;
        float d1 = dist - r1;
        float env1 = exp(-(d1 * d1) / (2.0 * w1 * w1));
        float wave1 = sin(d1 * (40.0 / unitH)) * env1;
        float crest1 = exp(-pow((d1 - 0.014 * unitH) / (0.024 * unitH), 2.0));
        float trough1 = exp(-pow((d1 + 0.030 * unitH) / (0.032 * unitH), 2.0));

        float w2 = 0.056 * unitH;
        float d2 = dist - r2;
        float env2 = (rp > 0.09 ? 1.0 : 0.0) * exp(-(d2 * d2) / (2.0 * w2 * w2));
        float wave2 = sin(d2 * (50.0 / unitH)) * env2 * 0.80;
        float crest2 = (rp > 0.09 ? 1.0 : 0.0) * exp(-pow((d2 - 0.011 * unitH) / (0.020 * unitH), 2.0)) * 0.74;
        float trough2 = (rp > 0.09 ? 1.0 : 0.0) * exp(-pow((d2 + 0.023 * unitH) / (0.026 * unitH), 2.0)) * 0.65;

        float w3 = 0.048 * unitH;
        float d3 = dist - r3;
        float env3 = (rp > 0.19 ? 1.0 : 0.0) * exp(-(d3 * d3) / (2.0 * w3 * w3));
        float wave3 = sin(d3 * (58.0 / unitH)) * env3 * 0.56;
        float crest3 = (rp > 0.19 ? 1.0 : 0.0) * exp(-pow((d3 - 0.008 * unitH) / (0.018 * unitH), 2.0)) * 0.50;

        float fade = (1.0 - smoothstep(0.75, 1.0, rp)) * smoothstep(0.0, 0.04, rp) * u.rippleParams.z;
        float combinedWave = (wave1 + wave2 + wave3) * fade;
        rippleDeltaOffset = (radialDir / globalScale) * combinedWave * (0.135 * unitH);
        rippleHighlight = clamp((crest1 + crest2 + crest3) * fade, 0.0, 1.0);
        rippleTrough = clamp((trough1 + trough2) * fade, 0.0, 1.0);
        rippleGlow = clamp((env1 * 0.95 + env2 * 0.70 + env3 * 0.45) * fade, 0.0, 1.0);
    }

    if (u.hasBackdrop != 0) {
        // Snell-inspired refraction with subtle RGB chromatic dispersion + shockwave distortion
        float refractAmp = (0.015 + 0.016 * surfaceProximity) * u.refractionStrength;
        float2 refractOffset = float2(normal.x / max(u.aspectRatio, 0.1), normal.y) * refractAmp + rippleDeltaOffset;
        float dispScale = 1.0 + rippleGlow * 1.45;

        float2 uvR = clamp(uv + refractOffset * (1.0 + 0.14 * dispScale), 0.001, 0.999);
        float2 uvG = clamp(uv + refractOffset,                           0.001, 0.999);
        float2 uvB = clamp(uv + refractOffset * (1.0 - 0.14 * dispScale), 0.001, 0.999);

        float3 refracted = float3(
            sceneTex.sample(s, uvR).r,
            sceneTex.sample(s, uvG).g,
            sceneTex.sample(s, uvB).b
        );

        // Beer-Lambert depth absorption + luminous aquatic tint
        float3 absorption = exp(-depth * float3(1.15, 0.42, 0.18));
        float3 waterBodyTint = mix(u.shallowTint.rgb, u.deepTint.rgb, clamp(depth * 1.35, 0.0, 1.0));
        float tintMix = clamp(0.18 + depth * 0.34, 0.0, 0.56);
        float3 underwater = mix(refracted * absorption, waterBodyTint, tintMix);

        // Inverted surface reflection of content right above the wave crest
        if (depth < 0.22) {
            float reflectedHeight = hFront + depth * 0.82;
            float2 reflectUV = clamp(
                float2(uv.x + refractOffset.x * 1.8, 1.0 - reflectedHeight + refractOffset.y * 0.9),
                0.001,
                0.999
            );
            float3 reflected = sceneTex.sample(s, reflectUV).rgb;
            float fresnel = pow(1.0 - clamp(depth / 0.22, 0.0, 1.0), 2.6) * 0.42;
            underwater = mix(underwater, reflected * float3(0.84, 0.96, 1.05), fresnel);
        }

        // 3D wave-trough shadowing + bright crest highlight so ripple pops over any window content
        underwater *= (1.0 - rippleTrough * 0.42);
        underwater += float3(0.45, 0.85, 0.98) * caustics * causticMask * 0.32;
        underwater += float3(0.82, 0.96, 1.0) * bubbles * 0.42;
        underwater += float3(0.24, 0.98, 0.76) * rippleGlow * 0.34;
        underwater = mix(underwater, float3(0.92, 1.0, 0.97), clamp(rippleHighlight * 0.84, 0.0, 0.90));
        underwater = mix(underwater, float3(0.92, 0.98, 1.0), clamp(foamBand * 0.55 + crestLine * 0.78, 0.0, 0.92));

        // Subtle vignette for aquatic depth
        float edgeVignette = 1.0 - 0.12 * pow(length((uv - 0.5) * float2(1.1, 1.0)), 2.0);
        return float4(clamp(underwater * edgeVignette, 0.0, 1.0), 1.0);
    } else {
        // Permissionless translucent overlay mode (shows real macOS desktop through alpha)
        float3 bodyColor = mix(u.shallowTint.rgb, u.deepTint.rgb, clamp(depth * 1.3, 0.0, 1.0));
        bodyColor *= (1.0 - rippleTrough * 0.38);
        bodyColor += float3(0.42, 0.86, 1.0) * caustics * causticMask * 0.48;
        bodyColor += float3(0.85, 0.97, 1.0) * bubbles * 0.55;
        bodyColor += float3(0.26, 0.98, 0.78) * rippleGlow * 0.46;
        bodyColor = mix(bodyColor, float3(0.95, 1.0, 0.98), clamp(rippleHighlight * 0.88, 0.0, 0.94));
        bodyColor = mix(bodyColor, float3(0.94, 0.99, 1.0), clamp(foamBand * 0.6 + crestLine * 0.85, 0.0, 0.95));

        float baseAlpha = clamp(0.36 + depth * 0.28 + crestLine * 0.35 + foamBand * 0.22 + rippleHighlight * 0.40 + rippleTrough * 0.16, 0.0, 0.90);
        return float4(clamp(bodyColor, 0.0, 1.0), baseAlpha * u.overlayOpacity);
    }
}
