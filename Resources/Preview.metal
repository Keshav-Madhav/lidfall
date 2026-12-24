#include <metal_stdlib>
using namespace metal;

// The settings window's MacBook, drawn by the GPU: every flat part of it (the base as one picture, the lid's shell, its
// screen, its glass, the shadow it casts on the keys, the dashed lid where the effect starts) is a quad in 3D, put on
// screen by a true perspective camera, so the lid can stand at any angle at all and a drag moves it smoothly. Only the
// settings window process compiles this file; the agent never does.

struct QuadIn {
    float4 corners[4];   // world positions (w = 1): bottom-left, bottom-right, top-right, top-left
    float4x4 viewProj;
    float4 tint;         // multiplies the texture (or is the colour, untextured)
    float4 tint2;        // gradients: the colour at the top edge
    float4 extra;        // x: kind (0 texture, 1 vertical gradient, 2 dashed outline, 3 screen with dusk), y: dash phase, z: line width (uv), w: opacity
};

struct QuadOut {
    float4 pos [[position]];
    float2 uv;
};

vertex QuadOut quadVertex(uint vid [[vertex_id]], constant QuadIn& q [[buffer(0)]]) {
    // two triangles: 0 1 2, 0 2 3
    const uint order[6] = { 0, 1, 2, 0, 2, 3 };
    const float2 uvs[4] = { float2(0, 1), float2(1, 1), float2(1, 0), float2(0, 0) };
    uint i = order[vid];
    QuadOut o;
    o.pos = q.viewProj * q.corners[i];
    o.uv = uvs[i];
    return o;
}

constexpr sampler smooth(filter::linear, mip_filter::linear, address::clamp_to_edge);

fragment float4 quadFragment(QuadOut in [[stage_in]], constant QuadIn& q [[buffer(0)]],
                             texture2d<float> tex [[texture(0)]], texture2d<float> over [[texture(1)]]) {
    float kind = q.extra.x, alpha = q.extra.w;
    if (kind < 0.5) {                                                    // a picture, premultiplied
        float4 c = tex.sample(smooth, in.uv) * q.tint;
        return c * alpha;
    }
    if (kind < 1.5) {                                                    // a gradient from the bottom edge (tint) to the top (tint2)
        float4 c = mix(q.tint, q.tint2, 1 - in.uv.y);
        return float4(c.rgb * c.a, c.a) * alpha;
    }
    if (kind < 2.5) {                                                    // a dashed outline round the quad's edge
        float2 d = min(in.uv, 1 - in.uv);
        float2 w = fwidth(in.uv);
        float lw = q.extra.z;
        float onX = 1 - smoothstep(lw * 0.5, lw * 0.5 + w.x, d.x);
        float onY = 1 - smoothstep(lw * 0.5, lw * 0.5 + w.y, d.y);
        float line = max(onX, onY);
        float along = onX > onY ? in.uv.y : in.uv.x;                     // dash along whichever edge this is
        float dash = smoothstep(0.42, 0.5, fract(along * q.extra.y)) * (1 - smoothstep(0.92, 1.0, fract(along * q.extra.y)));
        float a = line * (1 - dash) * q.tint.a * alpha;
        return float4(q.tint.rgb * a, a);
    }
    // the screen: the effect over the desktop (Dusk is see-through: the desktop shows where it is)
    float4 e = tex.sample(smooth, in.uv);
    float4 d = over.sample(smooth, in.uv);
    float3 c = e.rgb + d.rgb * (1 - e.a);
    return float4(c * alpha, alpha);
}
