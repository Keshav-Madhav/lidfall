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

// how much of the picture is left as the lid comes down: all of it until about halfway, then a long, even fade to black
// (1 - p^6 kept nearly everything to 84% and left the last few degrees to drop to black at once: three critics saw it)
static float closing(float p) { float x = saturate((p - 0.45) / 0.55); return 1 - pow(x * x * (3 - 2 * x), 1.5); }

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
        // a level finer than the radius alone asks for, and five taps (the middle and a turned cross) over it, so a
        // wide blur is smooth rather than stepped: a coarse level magnified shows its texels as blocks
        float k = u.size.y / float(chain.get_height());           // target pixels per chain texel at level 0
        float L = clamp(log2(max(r / k, 0.001)) - 0.45, 0.0, u.levels - 1);
        float2 o = 0.7 * r / u.size;
        float3 b = chain.sample(lin, uv, level(L)).rgb * 0.2
                 + chain.sample(lin, uv + o * float2( 0.92,  0.38), level(L)).rgb * 0.2
                 + chain.sample(lin, uv + o * float2(-0.38,  0.92), level(L)).rgb * 0.2
                 + chain.sample(lin, uv + o * float2(-0.92, -0.38), level(L)).rgb * 0.2
                 + chain.sample(lin, uv + o * float2( 0.38, -0.92), level(L)).rgb * 0.2;
        c = mix(b, c, sharp);
    }
    return c;
}

#define ARGS VOut in [[stage_in]], constant Uniforms& u [[buffer(0)]], texture2d<float> src [[texture(0)]], texture2d<float> chain [[texture(1)]]
#define EXACT if (u.exact > 0.5) return src.read(uint2(in.pos.xy));
// half a level of noise against banding in wide soft gradients; it fades with the picture, so 1 is still black
static float grain(float2 q) { return fract(sin(dot(q, float2(12.9898, 78.233))) * 43758.5453) - 0.5; }
#define OUT(c) return float4(saturate((c) * closing(u.progress) + grain(in.pos.xy) * (1.0 / 255) * closing(u.progress) * step(0.0005, u.progress)), 1);

// Ghost: as the lid comes down, the desktop turns into a glowing outline of itself, from the top: every window, the
// moon, the hills and the lines of text drawn in pale light on the dark, a ghost of the screen, which then fades. The
// outline is the picture's own edges (how fast its brightness changes, at two sizes, the larger counting most), so
// it's whatever is on screen. The colour leaves first and the outline glows in after it, over a short band that comes
// down with the lid's top edge, and the picture settles a little toward the hinge. (Ghost held the desktop still in
// the air until 2026-12-25, which blind critics took for Card; then it sank into a band of light at the hinge, which
// they found plain. Six rounds of three blind critics led here.)
static float lum(float3 c) { return dot(c, float3(0.3, 0.59, 0.11)); }

fragment float4 ghost(ARGS) {
    EXACT
    float2 uv0 = in.pos.xy / u.size;
    float p = u.progress;
    float2 hb = float2(0.5, 1.0);
    float2 uv = hb + (uv0 - hb) * (1 + 0.06 * smoothstep(0.0, 1.0, p));
    float soft = 0.22;
    float front = mix(-0.02, 1.0 + soft, saturate(p / 0.7));       // at the top from the first degrees, at the hinge by 70%
    float g = smoothstep(0.0, 1.0, saturate((front - uv0.y) / soft));
    float3 c = inside(uv) ? desk(src, chain, uv, u.blur * 0.4, u) * edge(uv) : float3(0);
    float3 col = c;
    if (g > 0.001) {
        float k = u.size.y / float(chain.get_height());
        float2 d1 = 3.0 / u.size, d2 = 8.0 / u.size;
        float L1 = clamp(log2(2.4 / k), 0.0, u.levels - 1), L2 = clamp(log2(6.0 / k), 0.0, u.levels - 1);
        #define LS(o, L) lum(chain.sample(lin, uv + (o), level(L)).rgb)
        float e1 = length(float2(LS(float2(d1.x, 0), L1) - LS(float2(-d1.x, 0), L1), LS(float2(0, d1.y), L1) - LS(float2(0, -d1.y), L1)));
        float e2 = length(float2(LS(float2(d2.x, 0), L2) - LS(float2(-d2.x, 0), L2), LS(float2(0, d2.y), L2) - LS(float2(0, -d2.y), L2)));
        #undef LS
        // one soft line per real edge: faint gradients (the sky) give nothing, strong ones never blow out
        float line = smoothstep(0.035, 0.32, e1 * 0.3 + e2 * 1.4);
        float3 outline = float3(0.6, 0.76, 1.0) * line * 0.9 * (1 - 0.35 * p) + float3(0.3, 0.4, 0.65) * lum(c) * 0.08;
        // the colour leaves first, then the outline glows in: never a grey mixture of the two
        col = c * (1 - smoothstep(0.0, 0.55, g)) + outline * smoothstep(0.35, 1.0, g) * edge(uv);
    }
    // a faint light along the band where it's changing, as if the lid's edge passed
    col += float3(0.55, 0.7, 1.0) * 0.07 * exp(-pow((uv0.y - front + soft * 0.5) / 0.035, 2)) * smoothstep(0.0, 0.08, p) * (1 - smoothstep(0.55, 0.75, p));
    col *= 1 - u.shadow * 0.2 * p;
    OUT(col)
}

// Hinge: the desktop swells from the hinge and goes soft, and the dark comes in from the top corners.
fragment float4 hinge(ARGS) {
    EXACT
    float2 uv = in.pos.xy / u.size;
    float a = u.size.x / u.size.y, p = u.progress;
    float2 c = float2(0.5, 1.0);
    float2 d = (uv - c) * float2(a, 1);
    float grow = 1 + p * mix(0.15, 0.6, u.strength);
    float2 m = c + (uv - c) / grow;                                    // swelling from the middle of the hinge
    float3 col = inside(m) ? desk(src, chain, m, u.blur, u) * edge(m) : float3(0);
    // the dark closes in from every edge toward the middle of the hinge, soft all round (it came down from the top
    // until 2026-12-25, and critics took it for Dusk with a blur: 6 and 7 of 10 alike)
    float reach = mix(1.75, 0.05, pow(p, 0.8));                       // how far from the hinge the light still reaches
    float dark = smoothstep(reach - 0.55, reach + 0.25, length(d * float2(1.2, 0.65)));   // (from the sides more than the top: from the top it was Dusk again)
    col *= (1 - mix(0.75, 1.0, u.shadow) * dark) * (1 - u.shadow * 0.25 * p);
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
    float3 c = desk(src, chain, m, u.blur * mix(0.25, 1.3, h), u);      // softer the further up the card
    c *= (1 - u.shadow * 0.62 * sin(phi) * mix(0.6, 1.2, h)) * edge(m);   // and darker as it leans away
    c += 0.05 * sin(phi) * exp(-pow((h - 0.25 - 0.6 * p) / 0.12, 2));      // a faint sheen sliding up as it tips
    c += 0.14 * sin(phi) * exp(-(1 - h) / 0.008) * edge(m);                // its far edge catching the light
    OUT(c)
}

// Roll: the sheet rolls up from the top onto a roll that grows as it travels down to the hinge.
fragment float4 roll(ARGS) {
    EXACT
    float2 uv = in.pos.xy / u.size;
    float p = u.progress, v = uv.y;
    float R0 = 0.004, R = R0 + 0.1 * p * mix(0.6, 1.4, u.strength);   // (it grows from nothing: a 4% tube at the start read as a pipe from nowhere)
    float vc = p * (1 + 2 * R0) - R0;                                 // where the roll touches the sheet
    float3 col = 0;
    if (v > vc + R) {                                                 // the flat sheet still to come: it hasn't moved
        col = desk(src, chain, uv, u.blur * 0.2, u);
        col *= 1 - u.shadow * 0.75 * exp(-(v - vc - R) / (0.025 + 0.05 * p)) * saturate(p * 8);   // the roll's shadow on it
    } else if (v >= vc - R) {                                         // the roll: the back of the paper, wound up
        float s = clamp((vc - v) / R, -1.0, 1.0);
        float psi = M_PI_F - asin(s);                                 // round from the contact line
        float mat = vc - R * psi;                                     // the sheet wound to here
        float nz = -cos(psi);                                         // 1 facing you
        float lit = 0.3 + 0.7 * max(nz, 0.0);
        // paper, a blue grey that sits with the desktop (neutral grey read as a chrome pipe; the picture's colours through
        // it, even faint, read as a smeared copy of the desktop)
        float3 paper = float3(0.33, 0.355, 0.42);
        if (mat < 0) col = paper * lit + pow(max(nz, 0.0), 24) * 0.12;   // the first turn
        else {
            float wrap = 1 - 0.25 * smoothstep(0.9, 1.0, fract(-mat / (2 * M_PI_F * R)));   // where one turn lies on the last
            col = paper * lit * wrap + pow(max(nz, 0.0), 24) * 0.12;
        }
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
    float3 e = float3(0, 0.05, 2.9);                                  // the viewer, from the crease (further than the others: nearer, the
                                                                      // flap's near edge spread so wide that its lines seemed to shear)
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
            if (dot(n, e) > 0) c = desk(src, chain, m, u.blur, u) * mix(1.0, 0.12 + 0.88 * pow(max(cos(phi), 0.0), 1.4), u.shadow);
            else {                                                    // the back of the page: paper, the print faint through it
                float l = dot(chain.sample(lin, m, level(max(0.0, u.levels - 1))).rgb, float3(0.3, 0.59, 0.11));
                c = (float3(0.15, 0.16, 0.19) + l * 0.07) * (0.3 + 0.7 * max(0.0, -cos(phi))) * mix(0.7, 1.15, h / 0.5);   // paper, lit along its length, the print through it
            }
            c += 0.08 * sin(phi) * exp(-h / 0.025) * smoothstep(0.03, 0.2, p);   // a soft roundness along the crease, not a line
            OUT(c * edge(float2(m.x, m.y * 2)))
        }
    }
    if (uv.y < 0.5) OUT(float3(0))                                    // where the flap was
    float3 c = desk(src, chain, uv, u.blur * 0.3, u);                 // the half that stays put stays sharp
    // the flap's shadow, falling from the crease and spreading as the flap comes over
    float spread = mix(0.06, 0.22, smoothstep(0.3, 0.9, p));
    float ease = smoothstep(0.02, 0.2, p);
    c *= (1 - u.shadow * 0.7 * sin(phi) * ease * exp(-(uv.y - 0.5) / spread)) * (1 - 0.2 * sin(phi) * ease * exp(-(uv.y - 0.5) / 0.05));
    OUT(c)
}

// Drain: the desktop is drawn into water draining at the hinge: a whirlpool that turns most near the opening and
// hardly at all far from it (never the whole sheet at once), a pull toward the hinge, ripples that bend the picture as
// the lid moves, and water that darkens smoothly toward the opening with no hard edge.
fragment float4 drain(ARGS) {
    EXACT
    float2 uv = in.pos.xy / u.size;
    float a = u.size.x / u.size.y, p = u.progress;
    float2 c = float2(0.5, 1.02);
    float2 d = (uv - c) * float2(a, 1);
    float r = length(d);
    float on = saturate(p * 4);
    float reach = mix(0.25, 0.6, p);                                  // how far the water's pull reaches
    float hole = 1.25 * pow(p, 1.8);                                  // the opening
    float pin = (1 - smoothstep(0.15, 1.0, r)) * (1 - smoothstep(0.15, 1.0, r));   // nothing turns at the frame's edges
    float swirl = p * mix(0.12, 0.3, u.strength) / (r + 0.08) * pin;  // a vortex: fast near the opening, the edges stay put
    float pull = 1 + p * 0.5 * exp(-r / reach) * pin;
    float ripple = sin(r * 48 - u.travel * 30) * exp(-r * 4) * on;
    float an = atan2(d.y, d.x) - swirl;
    float rs = r * pull + ripple * 0.004;
    float2 m = c + float2(cos(an), sin(an)) * rs / float2(a, 1);
    // (the frame's edges are pinned, so only the whirlpool itself reaches past the picture, by the hinge: there the
    // nearest edge of the picture stands in, never a hole of black)
    float3 col = desk(src, chain, saturate(m), u.blur + 4 * p * exp(-r * 3), u);
    col *= 1 - u.shadow * 0.5 * exp(-r * 3) * saturate(p * 3);
    col *= mix(float3(1), float3(0.84, 0.91, 1.0), on * exp(-r * 2.2));
    col = mix(col, float3(0.01, 0.02, 0.05), smoothstep(hole + 0.14, hole - 0.16, r));      // the water, no hard edge
    col += float3(0.7, 0.82, 1.0) * pow(max(ripple, 0.0), 3) * 0.06;
    OUT(col)
}

// Dusk: night comes down from the top of the screen with a soft light along the hinge. It needs no picture of the
// desktop: the window is transparent and the desktop shows through it (output is premultiplied).
fragment float4 dusk(VOut in [[stage_in]], constant Uniforms& u [[buffer(0)]]) {
    float2 uv = in.pos.xy / u.size;
    float p = u.progress;
    float front = p * 1.6 - 0.21;                                     // where night has reached: from the first degrees (it waited until 25%),
                                                                      // and nowhere at all at 0
    float d = smoothstep(0.0, 1.0, saturate((front - uv.y) / 0.42 + 0.5));
    float alpha = mix(d * mix(0.86, 0.97, u.shadow), 1.0, pow(p, 5.0));
    float3 night = mix(float3(0.02, 0.03, 0.08), float3(0.0), smoothstep(0.0, 0.9, front - uv.y)) * alpha;
    // (no stars: Dusk can't see the desktop, and stars drawn over windows read as dust)
    // the light along the hinge, over the night (premultiplied "over": it never adds past opaque)
    float g = exp(-(1 - uv.y) / mix(0.03, 0.07, u.strength)) * 6.75 * p * (1 - p) * (1 - p) * 0.5;
    float3 rgb = float3(0.62, 0.72, 1.0) * g + night * (1 - g);
    float a = g + alpha * (1 - g);
    return float4(rgb * closing(p), a);
}

// the chain's first level: the picture at half size (each texel the average of the four under it)
fragment float4 halve(VOut in [[stage_in]], texture2d<float> src [[texture(0)]], constant float2& size [[buffer(0)]]) {
    return float4(src.sample(lin, in.pos.xy / size, level(0)).rgb, 1);
}
