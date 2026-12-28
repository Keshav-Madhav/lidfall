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

// Ghost: as the lid comes down, the desktop turns into a glowing outline of itself, from the top: windows, the moon,
// the hills and the text drawn in pale light on the dark, a ghost of the screen, which then fades. The lines are the
// picture's own edges at two sizes, over a soft band that comes down with the lid's top edge. (Ghost held the desktop
// still in the air until 2026-12-25, which blind critics took for Card; then it sank into a band of light at the
// hinge, which they found plain. Eight rounds of three blind critics: build/review/ghost-r1 to r8. This is round 5's,
// the best liked of the refinements tried after it.)
static float lum(float3 c) { return dot(c, float3(0.3, 0.59, 0.11)); }

fragment float4 ghost(ARGS) {
    EXACT
    float2 uv = in.pos.xy / u.size;
    float p = u.progress;
    // a front that comes down with the lid: a thin line of light, the desktop below it, its outline above it
    float front = mix(-0.04, 1.2, saturate(p / 0.8));
    float g = smoothstep(0.0, 1.0, saturate((front - uv.y) / 0.045));
    float k = u.size.y / float(chain.get_height());
    float3 c = g < 0.5 ? desk(src, chain, uv, u.blur * 0.4, u) : float3(0);
    float3 col = c;
    if (g > 0.001) {
        // the outlines of shapes (windows, the moon, the hills, the Dock), thin: a fine edge (about 3 pixels), kept only
        // where the picture softened to about 28 pixels has an edge too. At that size text is an even grey with no edges,
        // so text and the menu bar's words get no outline at all (outlined, they read as garbled glyphs, then as sausages,
        // to blind critics in four rounds), while every window's border, the moon and the hills keep theirs. Colour
        // counts as much as brightness, so a dark window on the dark sky still has its border.
        #define S(o, L) chain.sample(lin, uv + (o), level(L)).rgb
        #define EDGE(d, L) (length(float2(length(S(float2(d.x, 0), L) - S(float2(-d.x, 0), L)), length(S(float2(0, d.y), L) - S(float2(0, -d.y), L)))) * 0.5)
        float Lf = clamp(log2(3.0 / k), 0.0, u.levels - 1), Lc = clamp(log2(28.0 / k), 0.0, u.levels - 1);
        float ec = EDGE(20.0 / u.size, Lc), gate = smoothstep(0.08, 0.18, ec);
        // (the fine edge only where the coarse one says there's a shape: most of the screen is flat, and skipping its four
        // reads there kept Ghost under 1 ms on a busy GPU)
        float ef = gate > 0 ? EDGE(2.5 / u.size, Lf) : 0.0;
        float3 here = S(float2(0), Lc);
        #undef EDGE
        #undef S
        float lines = smoothstep(0.08, 0.32, ef) * gate;
        float3 ghost = float3(0.62, 0.78, 1.0) * lines * 0.85 + float3(0.26, 0.34, 0.58) * lum(here) * 0.14;
        col = mix(c, ghost, g);
    }
    col += float3(0.6, 0.72, 1.0) * 0.12 * exp(-pow((front - uv.y) / 0.003, 2)) * smoothstep(0.0, 0.05, p) * (1 - smoothstep(0.7, 0.92, p));
    col *= 1 - u.shadow * 0.25 * p;
    OUT(col)
}

// Hinge: the desktop swells from the hinge and goes soft, and the dark comes in from the top corners.
fragment float4 hinge(ARGS) {
    EXACT
    float2 uv = in.pos.xy / u.size;
    float a = u.size.x / u.size.y, p = u.progress;
    float2 c = float2(0.5, 1.0);
    float2 d = (uv - c) * float2(a, 1);
    float grow = 1 + pow(p, 1.4) * mix(0.15, 0.6, u.strength);           // (from nothing: at p it pushed the menu bar out by 6%)
    float2 m = c + (uv - c) / grow;                                    // swelling from the middle of the hinge
    float3 col = inside(m) ? desk(src, chain, m, min(u.blur, 14.0 * u.size.y / 1964), u) * edge(m) : float3(0);
    // the dark closes in from every edge toward the middle of the hinge, soft all round (it came down from the top
    // until 2026-12-25, and critics took it for Dusk with a blur: 6 and 7 of 10 alike)
    float reach = mix(1.75, 0.05, pow(p, 0.8));                       // how far from the hinge the light still reaches
    float dark = smoothstep(reach - 0.55, reach + 0.25, length(d * float2(1.2, 0.65)));   // (from the sides more than the top: from the top it was Dusk again)
    col *= (1 - mix(0.75, 1.0, u.shadow) * dark) * (1 - u.shadow * 0.25 * p);
    // the brightest things dim first, so a soft white window never glows in the dark (critics: "a glowing grey slab")
    col /= 1 + lum(col) * 3.0 * smoothstep(0.1, 0.55, p);
    col *= 1 - 0.45 * smoothstep(0.2, 0.75, p);                       // and it all dims as it goes, ahead of the blur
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
    float r = u.blur * mix(0.12, 0.85, h) * smoothstep(0.1, 0.55, p);   // (text was already soft at a third, to critics)                             // softer the further up the card (less than it was: text
                                                                      // read as mush by a third of the way, to critics)
    float3 c = desk(src, chain, m, r, u);
    // its edges as soft as the picture next to them, so a blurred card never has a razor-sharp rim against the black
    float2 w = max(fwidth(m), float2(1e-6));
    float2 dd = min(m, 1 - m) / (w * (1.6 + r * 0.6));
    float rim = saturate(min(dd.x, dd.y) + 0.5);
    c *= 1 - u.shadow * 0.7 * sin(phi) * mix(0.45, 1.25, h * h);     // darker the further it leans away
    c *= mix(1.0, 0.6, smoothstep(0.3, 0.85, p));                     // and the light going from the middle on, not all at the end
    c += 0.05 * sin(phi) * exp(-pow((h - 0.25 - 0.6 * p) / 0.12, 2)) * (1 - smoothstep(0.5, 0.9, p));   // a faint sheen sliding up as it tips
    c += 0.06 * sin(phi) * exp(-(1 - h) / 0.02);                     // its far edge catching the light, softly
    OUT(c * rim)
}

// Roll: the sheet rolls up from the top onto a roll that grows as it travels down to the hinge.
fragment float4 roll(ARGS) {
    EXACT
    float2 uv = in.pos.xy / u.size;
    float p = u.progress, v = uv.y;
    float R0 = 0.003, R = R0 + 0.009 * p * mix(0.6, 1.4, u.strength); // (slim: a fat tube read as a pipe, then as a grey toolbar)
    float vc = p * (1 + 2 * R0) - R0;                                 // where the roll touches the sheet
    float aa = 1.5 / u.size.y;                                        // a pixel and a half: the roll's edges, never stepped
    float3 col = 0;
    float3 sheet = desk(src, chain, uv, u.blur * 0.2, u);
    // the roll's shadow on the sheet still to come: dark at the contact line, soft and short
    float shade = u.shadow * 0.8 * exp(-max(v - vc - R, 0.0) / (0.03 + 0.025 * p)) * saturate(p * 8);   // 3 to 5% of the screen
    if (v > vc + R) col = sheet * (1 - shade);
    else if (v >= vc - R - aa) {                                      // the roll: the back of the sheet, wound up
        float s = clamp((vc - v) / R, -1.0, 1.0);
        float psi = M_PI_F - asin(s);                                 // round from the contact line
        float mat = vc - R * psi;                                     // the sheet wound to here
        float nz = -cos(psi), ny = sin(psi);                          // facing you; facing up
        // the back of a print: a dark blue grey, lit from above, a thin bright line where it turns toward the light, its
        // underside in shadow (a lighter grey with a broad shine read as a chrome pipe, then as plastic)
        float3 paper = float3(0.075, 0.085, 0.11);
        float lit = 0.35 + 0.65 * saturate(nz * 0.6 + ny * 0.55);
        float wrap = mat < 0 ? 1.0 : 1 - 0.3 * smoothstep(0.88, 1.0, fract(-mat / (2 * M_PI_F * R)));   // where one turn lies on the last
        float line = exp(-pow((s + 0.6) / 0.25, 2)) * 0.1;            // a soft sheen near its top
        col = paper * lit * wrap + float3(0.75, 0.8, 0.9) * line;
        // its two edges blend into what's beside them
        float top = saturate((v - (vc - R - aa)) / aa), bottom = saturate((vc + R - v) / aa);
        col = mix(float3(0), col, top);
        col = mix(sheet * (1 - shade), col, bottom);
    }
    OUT(col)
}

// Fold: a crease across the middle, and the top half folds down over the bottom like a page. Both halves are the same
// picture, equally soft (a sharp half against a soft one made a seam at the crease); the flap darkens as it turns
// edge-on, and its back is a dark, softly lit sheet that covers the lower half as it comes down. (Its back showed the
// desktop faintly through grey paper until 2026-12-28: three blind critics took it for a failed render.)
fragment float4 fold(ARGS) {
    EXACT
    float2 uv = in.pos.xy / u.size;
    float a = u.size.x / u.size.y, p = u.progress;
    float phi = p * M_PI_F;
    float3 e = float3(0, 0.02, 7.0);                                  // the viewer, far from the crease: nearly flat, so the flap folds
                                                                      // without its edges shearing or spilling past the sides (critics)
    float3 S = float3((uv.x - 0.5) * a, 0.5 - uv.y, 0);
    float3 n = float3(0, -sin(phi), cos(phi));
    float den = dot(n, S - e);
    float r = u.blur * 0.5;
    if (abs(den) > 1e-6) {
        float t = -dot(n, e) / den;
        float3 Q = e + t * (S - e);
        float h = Q.y * cos(phi) + Q.z * sin(phi);                    // height up the flap
        float2 m = float2(Q.x / a + 0.5, 0.5 - h);
        if (t > 0 && Q.z >= -1e-4 && h >= 0 && h <= 0.5 && m.x >= 0 && m.x <= 1) {
            float3 c;
            if (dot(n, e) > 0) {                                      // its face: darker the nearer it is to edge-on
                float face = max(cos(phi), 0.0);
                c = desk(src, chain, m, r, u) * (1 - mix(0.6, 0.95, u.shadow) * pow(1 - face, 1.5));
            } else {                                                  // its back: a dark sheet, lit along its length
                float back = max(0.0, -cos(phi));
                float3 sheet = mix(float3(0.012, 0.014, 0.02), float3(0.05, 0.056, 0.075), h / 0.5);
                c = sheet * (0.4 + 0.6 * back) + float3(0.6, 0.66, 0.8) * 0.035 * back * exp(-pow((h - 0.48) / 0.02, 2));
            }
            c *= 1 - 0.3 * exp(-h / 0.06) * smoothstep(0.25, 0.6, p);    // the crease, a soft shadow along it once it's well on
            OUT(c * edge(float2(m.x, m.y * 2)))
        }
    }
    if (uv.y < 0.5) OUT(float3(0))                                    // where the flap was
    float3 c = desk(src, chain, uv, r, u);
    // the flap's shadow, falling from the crease and spreading as the flap comes over; the crease itself in shadow
    float spread = mix(0.05, 0.3, smoothstep(0.2, 0.9, p));
    float ease = smoothstep(0.02, 0.2, p);
    c *= (1 - u.shadow * 0.75 * sin(phi * 0.5 + 0.0001) * ease * exp(-(uv.y - 0.5) / spread));
    c *= 1 - 0.3 * exp(-(uv.y - 0.5) / 0.06) * smoothstep(0.25, 0.6, p);
    c *= 1 - 0.8 * smoothstep(0.25, 0.85, p);                         // the half that stays dims from a quarter of the way
    c /= 1 + lum(c) * 2.5 * smoothstep(0.35, 0.8, p);                 // its brightest parts first: nothing bright is left alone
    OUT(c)
}

// Drain: the desktop drains away like water, its level falling from the top of the screen to the hinge as the lid comes
// down. Above the surface it has gone (dark); at the surface a gentle wave and a thin bright line; below it the desktop
// is seen through moving water, rippling most near the surface and a little cooler with depth. The ripples follow the
// lid (they move as it moves, and rest when it rests). (A whirlpool at the hinge until 2026-12-28: in three rounds of
// blind critics it tore the Dock, banded, and pulled against the lid's top-down motion.)
fragment float4 drain(ARGS) {
    EXACT
    float2 uv = in.pos.xy / u.size;
    float a = u.size.x / u.size.y, p = u.progress;
    float x = uv.x * a, t = u.travel * 14.0;
    float level = mix(-0.03, 1.02, pow(p, 0.9));                     // where the surface is
    float wave = (0.006 * sin(x * 9.0 + t) + 0.004 * sin(x * 23.0 - t * 1.3) + 0.002 * sin(x * 51.0 + t * 2.1)) * smoothstep(0.0, 0.08, p);
    float s = level + wave;                                           // the surface here
    float depth = uv.y - s;                                           // how far below it (negative above)
    float px = 1.0 / u.size.y;
    // below: the desktop through water, bent by ripples that die away with depth
    float near = exp(-max(depth, 0.0) / 0.12) * smoothstep(0.0, 0.08, p);
    float2 bend = float2(sin(uv.y * 26.0 + x * 4.0 + t * 1.7), sin(x * 16.0 - uv.y * 12.0 - t)) * float2(0.0016, 0.0024) * near;
    float2 m = uv + bend;
    m.y = 1 - (1 - m.y) / max(1 - 0.38 * max(level, 0.0), 0.2);      // sinking toward the hinge: the top comes down, the Dock goes last
    m = saturate(m);
    float3 col = desk(src, chain, m, u.blur * 0.5 + 3.0 * near * p, u);
    col *= mix(float3(1), float3(0.82, 0.9, 1.0), saturate(p * 2.0) * 0.6);          // water, a little cooler
    col *= 1 - 0.55 * smoothstep(0.3, 0.85, p);                                        // and darker as it drains
    col *= 1 - 0.35 * near * u.shadow;                                                 // darker just under the surface
    // the surface: a thin bright line and a soft dark band just above it, where the water has drawn away
    float line = exp(-pow(depth / (2.5 * px + 0.0012), 2));
    float3 above = float3(0.01, 0.015, 0.03) + float3(0.05, 0.07, 0.12) * exp(depth / 0.05);   // the dark it leaves, lit a little near the water
    col = mix(above, col, smoothstep(-1.5 * px, 1.5 * px, depth));
    col += float3(0.6, 0.72, 1.0) * line * 0.35 * smoothstep(0.0, 0.05, p);
    OUT(col)
}

// Dusk: night comes down from the top of the screen with a soft light along the hinge. It needs no picture of the
// desktop: the window is transparent and the desktop shows through it (output is premultiplied).
fragment float4 dusk(VOut in [[stage_in]], constant Uniforms& u [[buffer(0)]]) {
    float2 uv = in.pos.xy / u.size;
    float p = u.progress;
    // where night has reached: from the first degrees, quickest at the start (it was linear and waited: the first fifth
    // of a fold showed nothing, to critics), and nowhere at all at 0
    float front = 1.38 * pow(p, 0.75) - 0.22;
    float d = smoothstep(0.0, 1.0, saturate((front - uv.y) / 0.3 + 0.5)) * step(0.0005, p);
    float alpha = mix(d * mix(0.86, 0.97, u.shadow), 1.0, pow(p, 5.0));
    float3 night = mix(float3(0.02, 0.03, 0.08), float3(0.0), smoothstep(0.0, 0.9, front - uv.y)) * alpha;
    // (no stars: Dusk can't see the desktop, and stars drawn over windows read as dust)
    // the light along the hinge, over the night (premultiplied "over": it never adds past opaque)
    float g = exp(-(1 - uv.y) / mix(0.03, 0.07, u.strength)) * 6.75 * p * (1 - p) * (1 - p) * 0.5;
    float3 rgb = float3(0.62, 0.72, 1.0) * g + night * (1 - g);
    float a = g + alpha * (1 - g);
    // half a level of noise in the coverage, against banding in the long soft gradient (scaled with it: 0 stays clear)
    float a2 = saturate(a + grain(in.pos.xy) * (1.0 / 255) * step(0.002, a) * step(a, 0.998));
    rgb *= a > 1e-5 ? a2 / a : 1.0;
    return float4(rgb * closing(p), a2);
}

// the chain's first level: the picture at half size (each texel the average of the four under it)
fragment float4 halve(VOut in [[stage_in]], texture2d<float> src [[texture(0)]], constant float2& size [[buffer(0)]]) {
    return float4(src.sample(lin, in.pos.xy / size, level(0)).rgb, 1);
}
