#include <metal_stdlib>
using namespace metal;

namespace DesktopDash {
    struct Quad {
        short4 destination;
        short4 sprite;
    };

    struct Vertex {
        float4 position [[position]];
        float2 uv;
        float2 point;
        short tile [[flat]];
        short effect [[flat]];
    };

    // A scrolling Finder landscape. Keep the mountain ridges and folder silhouettes
    // stippled so the solid black obstacles stay legible on a one-bit display.
    bool landscape(int2 p, float distance, int ground, bool night) {
        int x = p.x, y = p.y;
        if (y == 31 || y == 253) return true;
        if (y < 32 || y > 253) return false;
        if (night && y < 133) {
            int2 moon = (p - int2(289, 77)) / 2;
            int2 shadow = moon - int2(4, -3);
            if (moon.x * moon.x + moon.y * moon.y <= 81 &&
                shadow.x * shadow.x + shadow.y * shadow.y > 81) return true;
            // A different star in each cell, slowly drifting past the moon.
            int u = x + int(distance * 0.04f);
            int seed = 37 * (u / 44) + 17 * (y / 34);
            int dx = abs(u % 44 - (6 + seed % 31));
            int dy = abs(y % 34 - (6 + seed * 13 % 21));
            return min(dx, dy) == 0 && max(dx, dy) <= 1 + seed % 3;
        }
        if (y >= ground) {
            int u = x + int(distance);
            int v = y - ground;
            return v < 2 || (v < 7 && (u + v) % 2 == 0) ||
                   (v == 11 && u % 49 < 6) || (v == 15 && (u + 11) % 73 < 11);
        }

        int farX = (x + int(distance * 0.10f)) / 2;
        int slope = abs(farX % 118 - 59);
        int ridge = min(slope + 3, abs(farX % 72 - 36) + 12);
        int h = (ground - y) / 2;
        int depth = 43 - ridge - h;
        bool ink = depth == 0 || (depth > 0 && (x + 3 * y) % 17 == 0);
        if (depth > 0 && depth < 6 + (farX % 7) / 2) {
            ink = (x + y) % 3 == 0;
        }

        int nearX = x + int(distance * 0.28f);
        int u = nearX % 84;
        int v = ground - y;
        int height = 21 + ((nearX / 84) * 17) % 22;
        if (u >= 6 && u < 76 && v < height + 6) {
            bool tab = u >= 9 && u < 32;
            int top = height + (tab ? 5 : 0);
            if (v <= top) {
                bool edge = u == 6 || u == 75 || v == top || v == height - 4 ||
                            (tab && v >= height && (u == 9 || u == 31));
                ink = edge ? (u + v) % 2 == 0 : (u + v * 2) % 13 == 0;
            }
        }
        return ink;
    }
}

vertex DesktopDash::Vertex dashVertex(uint vertexID [[vertex_id]], uint instanceID [[instance_id]],
                                      constant DesktopDash::Quad *quads [[buffer(0)]],
                                      constant float4 &scene [[buffer(1)]]) {
    DesktopDash::Quad q = quads[instanceID];
    float2 corner = float2(vertexID & 1, vertexID >> 1);
    float2 p = float2(q.destination.xy) + corner * float2(q.destination.zw);
    DesktopDash::Vertex out;
    out.position = float4((p / scene.xy * 2 - 1) * float2(1, -1), 0, 1);
    out.point = p;
    if (q.sprite.y < 0) corner.x = 1 - corner.x;
    out.uv = corner * abs(float2(q.sprite.yz));
    out.tile = q.sprite.x;
    out.effect = q.sprite.w;
    return out;
}

fragment half4 dashFragment(DesktopDash::Vertex in [[stage_in]],
                            texture2d_array<uint, access::read> atlas [[texture(0)]],
                            constant float4 &scene [[buffer(1)]],
                            constant float &sunset [[buffer(2)]]) {
    int2 p = int2(in.uv);
    bool night = in.point.x >= sunset && in.point.y >= 32 && in.point.y < 253;
    bool black;
    if (in.tile < 0) {
        black = DesktopDash::landscape(p, scene.z, int(scene.w), night);
    } else {
        // Sway the tail independently of the feet, keeping its base attached.
        if (p.x >= 23 && p.y < 9) p.y -= in.effect;
        if (p.y < 0) discard_fragment();
        uint ink = atlas.read(uint2(p), uint(in.tile)).r;
        if (ink == 0) discard_fragment();
        black = ink == 1;
    }
    return half4(half3(black != night ? 0.0h : 1.0h), 1.0h);
}
