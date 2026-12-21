#include <metal_stdlib>
using namespace metal;

namespace TimeWarp {
    constant float tau = 2.0f * M_PI_F;
    constant float2 canvas = float2(410, 406);
    constant float2 center = float2(205, 144);

    // One instanced strip per element, back to front. See WormholeView.draw(in:).
    constant uint rings = 173;
    constant uint orbits = 5;
    constant uint stars = 198;
    constant uint firstParticle = 1 + rings + orbits + stars;

    struct Frame {
        float time;
        float dive;
        float homecoming;
        float particleCount;
    };

    struct Vertex {
        float4 position [[position]];
        float2 local;
        float2 point;
        float2 radii [[flat]];
        float4 color [[flat]];
        uint index [[flat]];
    };

    float2 rotate(float2 p, float angle) {
        float s = sin(angle), c = cos(angle);
        return float2(c * p.x - s * p.y, s * p.x + c * p.y);
    }

    // Match both velocity and acceleration at the ends of each sweep.
    float sweep(float start, float end, float time) {
        float x = saturate((time - start) / (end - start));
        return x * x * x * (10.0f + x * (6.0f * x - 15.0f));
    }

    float randomSample(uint i) {
        // Integer noise keeps each point fixed across frames and display scales.
        i ^= i >> 16;
        i *= 0x7feb352du;
        i ^= i >> 15;
        i *= 0x846ca68bu;
        i ^= i >> 16;
        return float(i) / 4294967296.0f;
    }

    float3 spectrum(float t) {
        constexpr float3 colors[] = {
            {97, 153, 255}, {134, 89, 255}, {229, 118, 255},
            {250, 85, 150}, {255, 144, 64}, {255, 231, 130}
        };
        float f = saturate(t) * 5.0f;
        uint i = min(uint(f), 4u);
        return mix(colors[i], colors[i + 1], f - float(i)) / 255.0f;
    }

    // Half of the stars draw the visor, a fifth fill the pupil, and the rest smile.
    float2 buddy(float index, float count, float blink, float2 jitter) {
        float t = index / count;
        float2 p;
        if (t < 0.5f) {
            float d = fract(t * 4) * (100 + M_PI_F * 38);
            float a = (d - 100) / 38 - M_PI_F / 2;
            p = d < 100 ? float2(d - 50, -38) : float2(50 + 38 * cos(a), 38 * sin(a));
            if (t >= 0.25f) p = -p;
        } else if (t < 0.705f) {
            p = rotate(float2(22 * sqrt((t - 0.5f) / 0.205f), 0), index * 2.39996f);
        } else {
            float a = mix(0.39f, M_PI_F - 0.39f, (t - 0.705f) / 0.295f);
            return float2(67 * cos(a), 6 + 68 * sin(a)) + 8 * jitter;
        }
        return float2(p.x, -32 + p.y * (1 - blink)) + 4 * jitter;
    }
}

using namespace TimeWarp;

vertex Vertex timeWarpVertex(uint vertexID [[vertex_id]], uint i [[instance_id]],
                             constant Frame &frame [[buffer(0)]]) {
    float2 corner = float2(vertexID & 1, vertexID >> 1) * 2 - 1;
    float t = frame.time;
    float progress = frame.homecoming;
    float gather = sweep(0.0f, 0.38f, progress);
    float release = sweep(0.60f, 1.0f, progress);
    float reveal = 1 - gather + release;
    float dive = frame.dive;
    float zoom = 1.0f - 0.18f * sin(dive * M_PI_F) + 1.9f * dive * dive;
    float spin = dive * 2.7f;

    Vertex out = {};
    out.index = i;
    out.color = float4(1);
    float2 p;
    if (i == 0) {
        p = canvas * 0.5f * (corner + 1) - center;
    } else if (i <= rings + orbits) {
        float2 origin = 0;
        float angle;
        if (i <= rings) {
            // Slowly precess the three lobes while a second wave tilts each loop.
            // At time zero these are the original portal's parametric ellipses.
            float u = tau * float(i - 1) / rings + t * 0.012f;
            float wave = u * 3 - t * 0.24f;
            float breath = 1.0f + 0.025f * sin(t * 0.67f);
            origin = breath * float2(88 * cos(u) + 11 * cos(wave + 1),
                                     86 * sin(u) + 8 * sin(wave));
            out.radii = float2(34 + 7.1f * sin(wave + 0.6f),
                               11 + 9.2f * powr(abs(cos(2 * u + t * 0.16f)), 2.0f));
            angle = u + 0.51f + 0.38f * sin(wave + 0.13f);
            out.color.a = 0.27f + 0.12f * cos(wave);
        } else {
            float n = float(i - rings - 1);
            out.radii = n == 4 ? float2(152, 83) : float2(141 + 6 * n, 78 + 4 * n);
            angle = -0.62f + 0.065f * sin(t * 0.33f);
            out.color.a = n == 0 ? 0.65f : 0.34f;
        }
        // Wind in and unwind in the same direction, resetting the angle only
        // while the rings are invisible behind the assembled face.
        spin += 0.62f * (gather - 2 * sweep(0.38f, 0.60f, progress) + release);
        zoom *= mix(0.81f, 1.0f, reveal);
        out.radii *= zoom;
        out.local = corner * (out.radii + 2);
        p = rotate(origin * zoom, spin) + rotate(out.local, angle + spin);
        out.color.a *= reveal * (1 - smoothstep(0.65f, 1.0f, dive));
    } else {
        float2 seed = float2(randomSample(i * 3), randomSample(i * 3 + 1));
        float noise = randomSample(i * 3 + 2);
        float radius;
        if (i < firstParticle) {
            p = seed * float2(canvas.x, 277) - center;
            radius = (i % 21 == 0) ? 2.2f : 0.4f + 0.55f * noise;
            out.color = float4(0.87f, 0.83f, 1, (0.48f + 0.17f * sin(t * 0.8f + i)) * reveal);
        } else {
            float index = float(i - firstParticle);
            float u = index * tau / frame.particleCount;
            float2 home = rotate(float2(86 + 35 * noise, 0), u + t * 0.033f + spin) * zoom;
            p = home;
            float weight = 0;
            if (progress > 0 && progress < 1) {
                // A wave travels around the portal. Neighboring stars set off
                // together, with a small, stable variation in their timing.
                float lead = 0.045f * (1 + sin(u * 2)) + 0.035f * seed.x;
                float trail = 0.045f * (1 + cos(u + 0.7f)) + 0.035f * seed.y;
                float inward = sweep(lead, 0.285f + lead, progress);
                float outward = sweep(0.59f + trail, 0.875f + trail, progress);
                weight = inward - outward;

                float blink = smoothstep(0.42f, 0.49f, progress) * (1 - smoothstep(0.49f, 0.59f, progress));
                float2 face = buddy(index, frame.particleCount, blink, seed - 0.5f);
                face += 1.6f * float2(sin(t * 2 + face.y * 0.03f), cos(t * 2.5f + face.x * 0.025f));

                // Bend the inbound and outbound paths to opposite sides of
                // the chord so the current continues through the wink.
                float2 chord = face - home;
                float2 tangent = float2(chord.y, -chord.x);
                float bend = inward * (1 - inward) - outward * (1 - outward);
                p += weight * chord + tangent * bend * (0.8f + 0.65f * noise);
            }
            radius = (1.1f + 1.35f * noise) * mix(0.34f, 0.8f, weight);
            out.color = float4(spectrum(seed.x), mix(0.43f, 0.85f, weight));
        }
        out.radii = float2(radius);
        out.local = corner * (radius * 2 + 1);
        p += out.local;
    }

    out.point = p;
    out.position = float4(((p + center) / canvas * 2 - 1) * float2(1, -1), 0, 1);
    return out;
}

fragment half4 timeWarpFragment(Vertex in [[stage_in]]) {
    float2 p = in.point;
    if (in.index == 0) {
        float r = length((p + float2(0, 22)) / float2(205, 284));
        float3 sky = mix(float3(35, 20, 66), float3(16, 14, 36), saturate(r / 0.47f));
        sky = mix(sky, float3(9, 9, 19), smoothstep(0.47f, 0.82f, r));
        sky += float3(18, 9, 40) * saturate(1 - length(p + float2(75, 35)) / 106);
        sky += float3(35, 8, 18) * saturate(1 - length(p - float2(85, 25)) / 104);
        sky += float3(18, 5, 3) * saturate(1 - length(p - float2(0, 25)) / 101);
        return half4(half3(sky / 255), 1);
    }

    float fade = 1 - smoothstep(127.0f, 133.0f, p.y);
    float2 q = in.local / in.radii;
    float coverage;
    float3 color = in.color.rgb;
    if (in.index <= rings + orbits) {
        // Approximate signed distance in points. Integrate the hairline over one
        // screen pixel so that fine loops don't shimmer on a non-Retina display.
        float distance = abs(dot(q, q) - 1) / max(2 * length(q / in.radii), 0.0001f);
        float pixel = fwidth(p.x);
        float width = in.index <= rings ? 0.72f : 0.65f;
        coverage = saturate((width * 0.5f - distance) / pixel + 0.5f) * min(1.0f, width / pixel);
        if (in.index > rings) {
            float n = float(in.index - rings - 1);
            bool visible = n == 4 ? q.y > 0.12f : q.y < 0 && q.x > -cos(0.17f + n * 0.2f) && q.x < 0.85f;
            if (!visible) coverage = 0;
        }
        color = spectrum(dot(p + float2(118, 74), float2(233, 151)) / 77090.0f);
    } else {
        float radius = in.radii.x;
        float d = length(in.local);
        if (in.index < firstParticle && in.index % 21 == 0) {
            d = max(abs(in.local.x), abs(in.local.y)) + 3 * min(abs(in.local.x), abs(in.local.y));
        }
        coverage = saturate(radius - d + 0.5f) + 0.11f * saturate(2 - d / radius);
    }
    return half4(half3(color * (in.color.a * coverage * fade)), 0);
}
