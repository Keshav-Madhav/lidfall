#include <metal_stdlib>
using namespace metal;

// The settings window's MacBook, front on, drawn by the GPU. Each part is a flat quad in 3D put on screen by a true
// perspective camera (the base's front, its deck, the lid's face or back, the lid's top edge, the shadow on the table),
// and what's on each part (the rounded corners, the aluminium edge round the glass, the screen with its rounded top
// corners, the notch, the thumb scoop, the feet) is worked out per pixel from its distance to each shape's edge, with
// the edge's softness one pixel wide: sharp at any size and any lid angle, with no pictures to blur. Only the settings
// window process compiles this file; the agent never does.

struct QuadIn {
    float4 corners[4];   // world positions (w = 1): bottom-left, bottom-right, top-right, top-left
    float4x4 viewProj;
    float4 tint;         // a colour (gradients: the bottom edge's)
    float4 tint2;        // gradients: the top edge's colour
    float4 extra;        // x: kind, y: dashes along a side, z: line width, w: opacity
    float4 rect;         // the quad's own coordinates (in widths): top left (xy) and bottom right (zw), y down
    float4 shape;        // per kind: the part's size (xy) and corner radii (zw)
};

struct QuadOut {
    float4 pos [[position]];
    float2 uv;
};

vertex QuadOut quadVertex(uint vid [[vertex_id]], constant QuadIn& q [[buffer(0)]]) {
    const uint order[6] = { 0, 1, 2, 0, 2, 3 };
    const float2 uvs[4] = { float2(0, 1), float2(1, 1), float2(1, 0), float2(0, 0) };
    uint i = order[vid];
    QuadOut o;
    o.pos = q.viewProj * q.corners[i];
    o.uv = uvs[i];
    return o;
}

constexpr sampler smooth(filter::linear, mip_filter::linear, address::clamp_to_edge);

// distance to a rounded box (negative inside): p from the box's centre, y up; b half its size; r its corners' radii
// (x top right, y bottom right, z top left, w bottom left)
static float box(float2 p, float2 b, float4 r) {
    r.xy = p.x > 0 ? r.xy : r.zw;
    r.x = p.y > 0 ? r.x : r.y;
    float2 q = abs(p) - b + r.x;
    return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r.x;
}
// the same for a box given by its top left corner and size, in coordinates with y down
static float boxTL(float2 p, float2 tl, float2 size, float4 r) {
    float2 c = tl + size * 0.5;
    return box(float2(p.x - c.x, c.y - p.y), size * 0.5, r);
}
// how much of this pixel a shape covers, from its distance and how fast that changes across the pixel (so an edge seen at
// a slant is as sharp as one seen square on)
static float cover(float d, float unused) { return saturate(0.5 - d / max(fwidth(d), 1e-7)); }

fragment float4 quadFragment(QuadOut in [[stage_in]], constant QuadIn& q [[buffer(0)]],
                             texture2d<float> tex [[texture(0)]], texture2d<float> over [[texture(1)]]) {
    float kind = q.extra.x, alpha = q.extra.w;
    float2 p = mix(q.rect.xy, q.rect.zw, in.uv);
    float2 fw = fwidth(p);
    float px = max(fw.x, fw.y);                                          // one pixel, in the part's own units (the larger way: a tipped lid squeezes one)
    if (kind < 0.5) {                                                    // a picture, premultiplied
        return tex.sample(smooth, in.uv) * q.tint * alpha;
    }
    if (kind < 1.5) {                                                    // a gradient from the bottom edge (tint) to the top (tint2)
        float4 c = mix(q.tint, q.tint2, 1 - in.uv.y);
        return float4(c.rgb * c.a, c.a) * alpha;
    }
    if (kind < 2.5) {                                                    // a dashed rounded outline (where the effect starts)
        float2 size = q.shape.xy;
        float d = boxTL(p, float2(0), size, float4(q.shape.z, q.shape.w, q.shape.z, q.shape.w));
        float lw = q.extra.z;
        float line = cover(abs(d) - lw * 0.5, px);
        float2 e = min(p, size - p);                                     // dash along whichever side is nearer
        float along = e.x < e.y ? p.y : p.x;
        line *= 1 - smoothstep(size.y - 0.08, size.y - 0.04, p.y);         // (not along the hinge: there it showed under the real lid)
        float f = fract(along * q.extra.y / size.x);
        float dash = smoothstep(0.0, 0.04, f) * (1 - smoothstep(0.52, 0.56, f));
        float a = line * dash * q.tint.a * alpha;
        return float4(q.tint.rgb * a, a);
    }
    if (kind < 4.5) {                                                    // the lid's face: aluminium edge, black glass, screen, notch, chin
        float2 size = q.shape.xy;                                        // (1, the lid's height)
        float rOut = q.shape.z;
        // the screen's coordinates, worked out before any branch (how fast they change sets how widely it's sampled)
        const float sx = 0.0169, sy = 0.0179, sw = 0.9662, sh = 0.6275, sr = 0.016, nw = 0.119, nh = 0.0204, chin = 0.6565, rim = 0.0032;
        float2 suv = float2((p.x - sx) / sw, (p.y - sy) / sh);
        float2 dx = dfdx(suv), dy = dfdy(suv);
        float2 major = length(dx) > length(dy) ? dx : dy;               // (as the lid tips, the screen squeezes one way: sample along it)
        float rB = q.shape.w;                                            // (its corners at the hinge: tighter)
        float dOut = boxTL(p, float2(0), size, float4(rOut, rB, rOut, rB));
        float a = cover(dOut, px);
        float3 c = float3(0.29, 0.285, 0.30);                            // the aluminium edge, lit
        c = mix(c, float3(0.15), cover(boxTL(p, float2(0.0015), size - 0.003, float4(rOut - 0.0015, max(rB - 0.0015, 0.0), rOut - 0.0015, max(rB - 0.0015, 0.0))), px));
        float dGlass = boxTL(p, float2(rim), size - 2 * rim, float4(rOut - rim, max(rB - rim, 0.0), rOut - rim, max(rB - rim, 0.0)));
        float g = cover(dGlass, px);
        c = mix(c, float3(0.0), g);                                      // black glass
        // its top edge catching the light
        float top = (1 - smoothstep(0.0, max(0.0011, px), p.y)) * smoothstep(rOut * 0.6, rOut * 1.4, min(p.x, size.x - p.x));
        c = mix(c, float3(0.64, 0.63, 0.65), top * 0.85);
        // the chin: the hinge's dark cover below the glass
        float ch = cover(chin - p.y, px) * g;
        c = mix(c, mix(float3(0.075), float3(0.024), saturate((p.y - chin) / (size.y - chin))), ch);
        // the screen, its top corners rounded: the effect over the desktop (Dusk is see-through)
        float s = cover(boxTL(p, float2(sx, sy), float2(sw, sh), float4(sr, 0, sr, 0)), px);
        float4 e = 0, d = 0;
        for (int k = 0; k < 4; k++) {
            float2 o = major * ((float(k) + 0.5) / 4 - 0.5);
            e += tex.sample(smooth, suv + o); d += over.sample(smooth, suv + o);
        }
        e *= 0.25; d *= 0.25;
        c = mix(c, e.rgb + d.rgb * (1 - e.a), s);
        // the notch, its bottom corners rounded, and its camera, a shade lighter than the black
        float dN = boxTL(p, float2(0.5 - nw / 2, sy - 0.01), float2(nw, nh + 0.01), float4(0, 0.0065, 0, 0.0065));
        c = mix(c, float3(0.0), cover(dN, px));
        c = mix(c, float3(0.06, 0.058, 0.056), cover(length(p - float2(0.5, sy + nh * 0.45)) - 0.0021, px));
        return float4(c * a, a) * alpha;
    }
    if (kind < 5.5) {                                                    // the lid's back: Space Black aluminium, plain
        float2 size = q.shape.xy;
        float4 r = float4(q.shape.z, q.shape.w, q.shape.z, q.shape.w);
        float a = cover(boxTL(p, float2(0), size, r), px);
        float3 c = mix(q.tint.rgb, q.tint2.rgb, 1 - p.y / size.y);
        c = mix(c * 1.3, c, cover(boxTL(p, float2(0.002), size - 0.004, max(r - 0.002, 0.0)), px));   // its edge, catching the light
        return float4(c * a, a) * alpha;
    }
    if (kind < 6.5) {                                                    // the base's front: lit along the top, the thumb scoop, the feet below
        float2 size = q.shape.xy;                                        // (1, its thickness)
        float t = p.y / size.y;
        float3 c = mix(float3(0.46, 0.455, 0.47), float3(0.34, 0.335, 0.35), smoothstep(0.0, 0.42, t));
        c = mix(c, float3(0.16, 0.155, 0.165), smoothstep(0.4, 0.52, t));
        c = mix(c, float3(0.11, 0.105, 0.115), smoothstep(0.55, 0.82, t));
        c = mix(c, float3(0.30, 0.295, 0.31), exp(-pow((t - 0.88) / 0.05, 2.0)) * 0.8);   // its rounded bottom edge's highlight
        c *= mix(0.55, 1.0, smoothstep(0.0, 0.028, min(p.x, size.x - p.x)));            // its ends turning away
        float dB = boxTL(p, float2(0.004, 0), float2(size.x - 0.008, size.y), float4(size.y * 0.48, size.y * 0.45, size.y * 0.48, size.y * 0.45));   // (its ends round, under the deck's round corners: square, they stuck out past them)
        // the thumb scoop: a shallow cut in the top edge, its far side lit
        float sc = cover(boxTL(p, float2(0.415, -0.002), float2(0.17, 0.0095), float4(0, 0.006, 0, 0.006)), px);
        c = mix(c, mix(float3(0.47, 0.465, 0.48), float3(0.30, 0.295, 0.31), saturate(p.y / 0.0075)), sc);
        float a = cover(dB, px);
        // the feet, dark, just showing under its ends
        float feet = 0;
        for (int k = 0; k < 2; k++) {
            float fx = k == 0 ? 0.075 : size.x - 0.075;
            feet = max(feet, cover(boxTL(p, float2(fx - 0.04, size.y - 0.004), float2(0.08, 0.0095), float4(0.004)), px));
        }
        float A = a + feet * (1 - a);
        float3 C = (c * a + float3(0.07, 0.068, 0.072) * feet * (1 - a)) / max(A, 1e-4);
        return float4(C * A, A) * alpha;
    }
    if (kind < 7.5) {                                                    // the deck, seen across: aluminium, the keyboard, the trackpad
        float2 size = q.shape.xy;                                        // (1, its depth), y from the back
        float a = cover(boxTL(p, float2(0), size, float4(q.shape.z)), px);
        float3 c = mix(float3(0.27, 0.265, 0.28), float3(0.34, 0.335, 0.35), p.y / size.y);
        // the keyboard: a black well, six rows of keys a shade lighter (a full-height function row, as on the 14-inch)
        const float2 kb0 = float2(0.085, 0.045), kbs = float2(0.83, 0.31);
        c = mix(c, float3(0.03), cover(boxTL(p, kb0, kbs, float4(0.01)), px));
        float gap = 0.0055 * kbs.x, rowH = (kbs.y - gap * 7) / 6;
        int row = int(floor((p.y - kb0.y - gap) / (rowH + gap)));
        if (row >= 0 && row < 6) {
            // each row's keys, in key widths (as Lidfall's icon and the old drawing had them)
            float w[14]; int n = 14; float total = 14;
            for (int i = 0; i < 14; i++) w[i] = 1;
            if (row == 1) { w[13] = 1.5; total = 14.5; }
            if (row == 2) { w[0] = 1.5; total = 14.5; n = 14; }
            if (row == 3) { n = 13; w[0] = 1.8; w[12] = 1.8; total = 14.6; }
            if (row == 4) { n = 12; w[0] = 2.3; w[11] = 2.4; total = 14.7; }
            if (row == 5) { n = 8; w[0] = 1; w[1] = 1; w[2] = 1; w[3] = 1.25; w[4] = 5.0; w[5] = 1.25; w[6] = 1; w[7] = 3.1; total = 14.6; }
            float unit = (kbs.x - gap * float(n + 1)) / total, x = kb0.x + gap;
            float ky = kb0.y + gap + float(row) * (rowH + gap);
            float key = 1e3;
            for (int i = 0; i < 14; i++) {
                if (i >= n) break;
                key = min(key, boxTL(p, float2(x, ky), float2(unit * w[i], rowH), float4(rowH * 0.16)));
                x += unit * w[i] + gap;
            }
            c = mix(c, float3(0.085, 0.083, 0.09), cover(key, px));
        }
        // the speaker grilles either side: fine dots, read as a faint texture
        for (int k = 0; k < 2; k++) {
            float gx = k == 0 ? 0.022 : 0.93;
            float g = boxTL(p, float2(gx, kb0.y), float2(0.048, kbs.y), float4(0.004));
            float2 cell = fract(float2((p.x - gx) / 0.0105, (p.y - kb0.y) / 0.0105)) - 0.5;
            float dots = smoothstep(0.32, 0.22, length(cell));
            dots = mix(0.3, dots, smoothstep(3.0, 6.0, 0.0105 / max(fw.x, 1e-6)));   // (dots under a few pixels apart: an even tone, never a moiré)
            c = mix(c, c * 0.7, cover(g, px) * dots * 0.6);
        }
        float tp = boxTL(p, float2(0.26, 0.40), float2(0.48, 0.28), float4(0.016));
        c = mix(c, float3(0.31, 0.305, 0.32), cover(tp, px));
        c = mix(c, float3(0.44), cover(abs(tp) - 0.0012, px) * 0.6);
        return float4(c * a, a) * alpha;
    }
    // the soft shadow under the MacBook, on the table
    float2 size = q.shape.xy;
    float d = boxTL(p, float2(0), size, float4(q.shape.z));
    float a = (1 - smoothstep(-q.shape.w, q.shape.w, d)) * q.tint.a * alpha;
    return float4(0, 0, 0, a);
}
