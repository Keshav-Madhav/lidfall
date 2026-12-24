#include <metal_stdlib>
using namespace metal;

// Lidfall's effects. Each draws the whole built-in display for one frame: the desktop (a picture of it, `src`, and a
// half-size blur chain made from it, `chain`) bent by the lid, or, for Dusk, a night that comes down over the real
// desktop through a transparent window. Written for Lidfall from the geometry of a lid; no shader code from elsewhere.
//
// uv runs 0…1 with (0, 0) at the top left; the hinge is the bottom edge. Lengths in the 3D models are screen heights,
// and the viewer sits 2.4 heights in front of the screen, a little above its middle.
//
// Two promises every effect keeps (Lidfall --check passthrough proves them): at progress 0 the output is the picture,
// bit for bit (the `exact` path: the overlay appears without a visible change), and at progress 1 it is black.

struct Uniforms {
    float2 size;       // the target, in pixels
    float2 srcSize;    // the desktop picture, in pixels
    float progress;    // 0 open … 1 closed (smoothed)
    float blur;        // blur radius, in target pixels
    float strength;    // 0…1, 0.5 is normal
    float shadow;      // 0…1
    float angle;       // the lid now, in degrees (smoothed)
    float rest;        // the angle this fold started from, in degrees
    float travel;      // how far the lid has moved this fold (Drain's ripples follow the lid, not the clock)
    float exact;       // 1: progress 0, no blur, picture at the target's size: copy its texels
    float levels;      // levels in the blur chain
    float pad0, pad1, pad2;
};

struct VOut { float4 pos [[position]]; };

// one triangle that covers the target
vertex VOut fullscreen(uint vid [[vertex_id]]) {
    float2 p = float2((vid << 1) & 2, vid & 2);
    VOut o;
    o.pos = float4(p * 2 - 1, 0, 1);
    return o;
}

constexpr sampler lin(filter::linear, mip_filter::linear, address::clamp_to_edge);

constant float3 E = float3(0, 0.55, 2.4);        // the viewer

static float rad(float d) { return d * (M_PI_F / 180); }

static float closing(float p) { float p2 = p * p; return 1 - p2 * p2 * p2; }

static bool inside(float2 m) { return m.x >= 0 && m.x <= 1 && m.y >= 0 && m.y <= 1; }

// how much of this pixel the picture's edge covers, so a bent edge isn't a staircase
static float edge(float2 m) {
    float2 w = max(fwidth(m), float2(1e-6));
    float2 d = min(m, 1 - m) / w;
    return saturate(min(d.x, d.y) + 0.5);
}

// The desktop at uv, softened by `r` target pixels: the sharp picture up close, the half-size chain further out,
// sampled in a small rotated cross so its texels never show.
static float3 desk(texture2d<float> src, texture2d<float> chain, float2 uv, float r, constant Uniforms& u) {
    // where the geometry shrinks the picture, one output pixel spans several of its pixels: soften by that much too,
    // so nothing shimmers and the GPU reads a level the right size (the full-size picture, minified, thrashes its cache)
    float2 f = fwidth(uv) * u.size;
    r = max(r, (max(f.x, f.y) - 1) * 0.6);
    float sharp = 1 - smoothstep(0.4, 1.6, r);
    float3 c = 0;
    if (sharp > 0) c = src.sample(lin, uv, level(0)).rgb;
    if (sharp < 1) {
        float k = u.size.y / float(chain.get_height());           // target pixels per chain texel at level 0
        float L = clamp(log2(max(r / k, 0.001)) + 0.3, 0.0, u.levels - 1);
        float2 o = 0.55 * r / u.size;
        float3 b = chain.sample(lin, uv, level(L)).rgb
                 + chain.sample(lin, uv + float2( o.x,  o.y * 0.4), level(L)).rgb
                 + chain.sample(lin, uv + float2(-o.x * 0.4,  o.y), level(L)).rgb
                 + chain.sample(lin, uv + float2(-o.x, -o.y * 0.4), level(L)).rgb
                 + chain.sample(lin, uv + float2( o.x * 0.4, -o.y), level(L)).rgb;
        c = mix(b * 0.2, c, sharp);
    }
    return c;
}

#define ARGS VOut in [[stage_in]], constant Uniforms& u [[buffer(0)]], texture2d<float> src [[texture(0)]], texture2d<float> chain [[texture(1)]]
#define EXACT if (u.exact > 0.5) return src.read(uint2(in.pos.xy));
#define OUT(c) return float4((c) * closing(u.progress), 1);

// Ghost: the picture stays where the lid was resting while the glass tilts toward you, so you look through the glass
// at a desktop that holds still in the air behind it.
fragment float4 ghost(ARGS) {
    EXACT
    float2 uv = in.pos.xy / u.size;
    float a = u.size.x / u.size.y, p = u.progress;
    float k = mix(0.55, 1.45, u.strength);
    float t0 = rad(u.rest), t1 = rad(max(2.0, u.rest - (u.rest - u.angle) * k));
    float h = 1 - uv.y;
    float3 P = float3((uv.x - 0.5) * a, h * sin(t1), h * cos(t1));     // this pixel, on the glass
    float3 N = float3(0, cos(t0), -sin(t0));                          // the resting plane's normal
    float den = dot(N, P - E);
    if (abs(den) < 1e-6) OUT(float3(0))
    float t = -dot(N, E) / den;
    float3 Q = E + t * (P - E);                                       // where the ray meets the resting plane
    float2 m = float2(Q.x / a + 0.5, 1 - dot(Q, float3(0, sin(t0), cos(t0))));
    if (t <= 0 || !inside(m)) OUT(float3(0))
    float3 c = desk(src, chain, m, u.blur * mix(1.0, 1.35, p), u);
    float rim = smoothstep(0.0, 0.09, min(min(m.x, 1 - m.x), min(m.y, 1 - m.y)));
    c *= (1 - u.shadow * 0.5 * p) * mix(1.0, rim, u.shadow * p) * edge(m);
    OUT(c)
}

// Hinge: the desktop swells from the hinge and goes soft, and the dark comes in from the top corners.
fragment float4 hinge(ARGS) {
    EXACT
    float2 uv = in.pos.xy / u.size;
    float a = u.size.x / u.size.y, p = u.progress;
    float2 c = float2(0.5, 1.0);
    float2 d = (uv - c) * float2(a, 1);
    float grow = 1 + p * mix(0.15, 0.6, u.strength);
    float2 m = c + (uv - c) / grow * (1 + 0.1 * p * dot(d, d));        // the middle swells most
    float3 col = inside(m) ? desk(src, chain, m, u.blur, u) : float3(0);
    col *= 1 - u.shadow * saturate(p * 1.4) * 0.92 * smoothstep(0.25, 1.15, length(d));
    OUT(col)
}

// Card: the whole desktop tips back from the hinge as one rigid card.
fragment float4 card(ARGS) {
    EXACT
    float2 uv = in.pos.xy / u.size;
    float a = u.size.x / u.size.y, p = u.progress;
    float phi = p * rad(mix(70.0f, 96.0f, u.strength));
    float Y = 1 - uv.y, X = (uv.x - 0.5) * a;
    float den = E.z * cos(phi) - (Y - E.y) * sin(phi);
    if (den <= 1e-4) OUT(float3(0))
    float h = Y * E.z / den;                                          // height up the card
    float s = E.z / (E.z + h * sin(phi));                             // perspective at that height
    float2 m = float2(X / s / a + 0.5, 1 - h);
    if (h < 0 || !inside(m)) OUT(float3(0))
    float3 c = desk(src, chain, m, u.blur * mix(1.0, 0.7, p), u);
    c *= (1 - u.shadow * 0.62 * sin(phi)) * edge(m);
    OUT(c)
}

// Roll: the sheet rolls up from the top onto a roll that grows as it travels down to the hinge.
fragment float4 roll(ARGS) {
    EXACT
    float2 uv = in.pos.xy / u.size;
    float p = u.progress, v = uv.y;
    float R0 = 0.02, R = R0 + 0.1 * p * mix(0.6, 1.4, u.strength);
    float vc = p * (1 + 2 * R0) - R0;                                 // where the roll touches the sheet
    float3 col = 0;
    if (v > vc + R) {                                                 // the flat sheet still to come
        col = desk(src, chain, uv, u.blur, u);
        col *= 1 - u.shadow * 0.5 * exp(-(v - vc - R) / 0.03) * saturate(p * 6);
    } else if (v >= vc - R) {                                         // the roll's front
        float s = clamp((vc - v) / R, -1.0, 1.0);
        float psi = M_PI_F - asin(s);                                 // round from the contact line
        float mat = vc - R * psi;                                     // the sheet wound to here
        float nz = -cos(psi);                                         // 1 facing you
        if (mat < 0) col = float3(0.05, 0.06, 0.1) * (0.4 + 0.6 * nz);     // the bare core
        else col = desk(src, chain, float2(uv.x, mat), u.blur + 1.5, u) * (0.3 + 0.7 * nz) + pow(max(nz, 0.0), 30) * 0.22;
    }
    OUT(col)
}

// Fold: a crease across the middle, and the top half folds down over the bottom like a page. Its back shows the
// desktop faintly, the wrong way round, as a printed sheet does held to the light.
fragment float4 fold(ARGS) {
    EXACT
    float2 uv = in.pos.xy / u.size;
    float a = u.size.x / u.size.y, p = u.progress;
    float phi = p * M_PI_F;
    float3 e = E - float3(0, 0.5, 0);                                 // the viewer, from the crease
    float3 S = float3((uv.x - 0.5) * a, 0.5 - uv.y, 0);
    float3 n = float3(0, -sin(phi), cos(phi));
    float den = dot(n, S - e);
    if (abs(den) > 1e-6) {
        float t = -dot(n, e) / den;
        float3 Q = e + t * (S - e);
        float h = Q.y * cos(phi) + Q.z * sin(phi);                    // height up the flap
        float2 m = float2(Q.x / a + 0.5, 0.5 - h);
        if (t > 0 && Q.z >= -1e-4 && h >= 0 && h <= 0.5 && m.x >= 0 && m.x <= 1) {
            float3 c;
            if (dot(n, e) > 0) c = desk(src, chain, m, u.blur, u) * mix(1.0, 0.25 + 0.75 * cos(phi), u.shadow);
            else c = desk(src, chain, m, u.blur + 26, u) * float3(0.2, 0.22, 0.27) * (0.5 + 0.5 * abs(cos(phi)));
            c += 0.25 * sin(phi) * exp(-h / 0.004);                   // light on the crease
            OUT(c * edge(float2(m.x, m.y * 2)))
        }
    }
    if (uv.y < 0.5) OUT(float3(0))                                    // where the flap was
    float3 c = desk(src, chain, uv, u.blur, u);
    c *= 1 - u.shadow * 0.65 * sin(phi) * exp(-(uv.y - 0.5) / 0.14);
    OUT(c)
}

// Drain: the desktop is drawn into water draining at the hinge, turning as it goes, with ripples that move as the lid
// moves and a lip of light round the opening.
fragment float4 drain(ARGS) {
    EXACT
    float2 uv = in.pos.xy / u.size;
    float a = u.size.x / u.size.y, p = u.progress;
    float2 c = float2(0.5, 1.04);
    float2 d = (uv - c) * float2(a, 1);
    float r = length(d);
    float Rh = 1.42 * pow(p, 1.7);                                   // the opening
    float on = saturate(p * 4);
    if (r < Rh) {                                                     // deep water
        float lip = exp(-(Rh - r) / 0.02);
        OUT(float3(0.02, 0.035, 0.07) * lip * on)
    }
    float e = r - Rh;
    float turn = mix(0.25, 1.1, u.strength) * p * exp(-e * 3.0);
    float ripple = sin(e * 55 - u.travel * 30) * exp(-e * 6) * on;
    float rs = sqrt(r * r + Rh * Rh) + ripple * 0.004;               // pulled in toward the opening
    float an = atan2(d.y, d.x) + turn;
    float2 m = c + float2(cos(an), sin(an)) * rs / float2(a, 1);
    float3 col = desk(src, chain, saturate(m), u.blur + 3 * p * exp(-e * 4), u);
    col *= 1 - u.shadow * 0.6 * exp(-e * 5) * saturate(p * 3);
    col += float3(0.72, 0.84, 1.0) * (pow(max(ripple, 0.0), 3) * 0.16 + exp(-pow(e / 0.01, 2)) * 0.35 * on);
    OUT(col)
}

// Dusk: night comes down from the top of the screen with a soft light along the hinge. It needs no picture of the
// desktop: the window is transparent and the desktop shows through it (output is premultiplied).
static float hash(float2 q) { return fract(sin(dot(q, float2(12.9898, 78.233))) * 43758.5453); }

fragment float4 dusk(VOut in [[stage_in]], constant Uniforms& u [[buffer(0)]]) {
    float2 uv = in.pos.xy / u.size;
    float p = u.progress;
    float front = p * 1.6 - 0.35;                                     // where night has reached
    float d = smoothstep(0.0, 1.0, saturate((front - uv.y) / 0.5 + 0.5));
    float alpha = mix(d * mix(0.86, 0.97, u.shadow), 1.0, pow(p, 5.0));
    float3 night = mix(float3(0.02, 0.03, 0.08), float3(0.0), smoothstep(0.0, 0.9, front - uv.y)) * alpha;
    float2 cell = floor(in.pos.xy / 3);
    night += step(0.9986, hash(cell)) * d * smoothstep(0.3, 0.6, p) * (1 - pow(p, 4.0)) * 0.7;      // a few stars
    // the light along the hinge, over the night (premultiplied "over": it never adds past opaque)
    float g = exp(-(1 - uv.y) / mix(0.03, 0.07, u.strength)) * 4 * p * (1 - p) * 0.6;
    float3 rgb = float3(0.62, 0.72, 1.0) * g + night * (1 - g);
    float a = g + alpha * (1 - g);
    return float4(rgb * closing(p), a);
}

// the chain's first level: the picture at half size (each texel the average of the four under it)
fragment float4 halve(VOut in [[stage_in]], texture2d<float> src [[texture(0)]], constant float2& size [[buffer(0)]]) {
    return float4(src.sample(lin, in.pos.xy / size, level(0)).rgb, 1);
}
