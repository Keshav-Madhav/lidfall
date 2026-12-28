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
// the same with an effect's own fade to black, k (exactly 0 at progress 1)
#define OUTK2(c, k) return float4(saturate((c) * (k) + grain(in.pos.xy) * (1.0 / 255) * (k) * step(0.0005, u.progress)), 1);

static float lum(float3 c) { return dot(c, float3(0.3, 0.59, 0.11)); }

// the desktop softened by a level of the chain, read once and filtered between levels: a smooth blur that never doubles
// (half sharp and half blurred, two reads of one line of text looked bold and smeared, to critics)
static float3 haze(texture2d<float> src, texture2d<float> chain, float2 m, float L, float t, constant Uniforms& u) {
    float3 c = chain.sample(lin, m, level(clamp(L, 0.0, u.levels - 1))).rgb;
    if (t < 0.12) c = mix(src.sample(lin, m, level(0)).rgb, c, smoothstep(0.0, 0.12, t));   // (only the first degrees: a pixel's difference)
    return c;
}
// Ghost: the desktop sinks into the middle of the hinge at its own proportions and becomes its own ghost as it goes:
// pale and cool, its colours drained, its bright shapes glowing softly and the dark between them lifting, so it looks
// see-through; its edges and corners going soft from the first degrees; fading before the end. One layer: nothing is
// drawn twice. (Until 2026-12-28 a glowing outline of the desktop, drawn from the top, whose text read as garbled
// glyphs: 4 to 5 of 10. Three fresh directions, then six rounds of three blind critics: build/review/gf. Copies of the
// desktop left behind, trailing or round it read as doubled windows and screen tearing in every form tried.)
fragment float4 ghost(ARGS) {
    EXACT
    float2 uv = in.pos.xy / u.size;
    float p = u.progress, sc = u.size.y / 1964.0;
    float e = smoothstep(0.0, 1.0, p);
    float t = smoothstep(0.02, 0.85, p);                            // how much of a ghost it has become: steadily, all the way
    // toward a point just above the middle of the hinge, so the whole picture, the Dock too, shrinks inside a margin (on
    // the hinge itself the Dock stayed put on the black below it, to critics)
    float2 H = float2(0.5, 0.9);
    float s = 1 - mix(0.24, 0.44, u.strength) * e;                  // how far it sinks (Strength)
    float2 mb = H + (uv - H) / s;
    float2 px = float2(u.size.x, u.size.y) * s;
    float dx = min(mb.x, 1 - mb.x) * px.x, dy = min(mb.y, 1 - mb.y) * px.y;   // to its nearest edge, in screen pixels
    // its top corners rounding and its edges going soft together, evenly from the first degrees (square, crisp corners
    // read as a scaled-down thumbnail, to critics)
    float grow = smoothstep(0.0, 0.3, p);
    float rc = 60.0 * sc * grow;
    float d = (dx < rc && dy < rc) ? rc - length(float2(rc - dx, rc - dy)) : min(dx, dy);   // (every corner rounds)
    float ba = p == 0 ? 1.0 : saturate(d / (1 + (6.0 + 64.0 * t) * sc * grow));
    float3 col = 0;
    if (ba > 0) {
        float3 c = haze(src, chain, mb, 2.4 * t * t + u.blur * 0.02 * t, t, u);
        float l = lum(c);
        float3 avg = chain.sample(lin, mb, level(u.levels - 1)).rgb;
        float3 tone = mix(float3(l), c, 0.32) * float3(0.86, 0.95, 1.1);
        // see-through: the dark between the shapes lifts toward the whole screen's own cool tone, the bright shapes glow
        tone = mix(tone, float3(lum(avg)) * float3(0.8, 0.92, 1.2) * 1.6, 0.28);
        float3 halo = chain.sample(lin, mb, level(clamp(3.4, 0.0, u.levels - 1))).rgb;
        tone += float3(0.3, 0.42, 0.9) * smoothstep(0.3, 0.9, lum(halo)) * 0.16;
        c = mix(c, tone, t);
        // its sides fade to dark, not to light (the wallpaper's bright horizon at the edges stood as slivers of light)
        c *= mix(1.0, smoothstep(0.0, 0.22, min(mb.x, 1 - mb.x)), min(1.0, t * 1.5) * 0.9);
        c *= 1 - mix(0.75, 0.92, u.shadow) * smoothstep(0.3, 0.95, p);
        col = c * ba;
    }
    OUTK2(col, 1 - pow(smoothstep(0.72, 1.0, p), 1.4))
}

// Hinge: the desktop swells from the hinge and goes soft, and the dark closes in on the middle of the hinge.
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
    float dark = smoothstep(reach - 0.24, reach + 0.12, length(d * float2(1.2, 0.65)));   // (from the sides more than the top: from the top it was Dusk again;
                                                                      // its edge soft but clear, an arch of light sinking into the hinge)
    col *= (1 - mix(0.75, 1.0, u.shadow) * dark) * (1 - u.shadow * 0.15 * p);
    // the brightest things dim first, so a soft white window never glows in the dark (critics: "a glowing grey slab")
    col /= 1 + lum(col) * 1.6 * smoothstep(0.1, 0.55, p);
    col *= 1 - 0.2 * smoothstep(0.2, 0.75, p);                        // and a little all over (more, and the light's shape was lost:
                                                                      // "a zoom and a fade", "like Dusk", to critics on the site)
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

// Roll: the sheet rolls up from the top onto a roll that grows as it travels down to the hinge, the desktop wound round it.
fragment float4 roll(ARGS) {
    EXACT
    float2 uv = in.pos.xy / u.size;
    float p = u.progress, v = uv.y;
    // (slim at the default: a fat tube read as a pipe, then as a grey toolbar; fuller at a high Strength, where its curl reads
    // at a glance)
    float k = u.strength < 0.5 ? mix(0.6, 1.0, u.strength * 2) : mix(1.0, 2.2, u.strength * 2 - 1);
    float R0 = 0.003, R = R0 + 0.012 * p * k;
    float vc = p * (1 + 2 * R0) - R0;                                 // where the roll touches the sheet
    float aa = 1.5 / u.size.y;                                        // a pixel and a half: the roll's edges, never stepped
    float3 col = 0;
    float3 sheet = desk(src, chain, uv, u.blur * 0.2, u);
    // the roll's shadow on the sheet still to come: dark at the contact line, soft and short
    float shade = u.shadow * 0.8 * exp(-max(v - vc - R, 0.0) / (0.03 + 0.025 * p)) * saturate(p * 8);   // 3 to 5% of the screen
    if (v > vc + R) col = sheet * (1 - shade);
    else if (v >= vc - R - aa) {                                      // the roll: the desktop itself, wound up printed side out
        float s = clamp((vc - v) / R, -1.0, 1.0);
        float psi = M_PI_F - asin(s);                                 // round from the contact line
        float mat = vc - R * psi;                                     // the sheet wound to here
        float nz = -cos(psi), ny = sin(psi);                          // facing you; facing up
        // what was just above the contact line runs round the roll, squeezed toward its edges and lit from above as a
        // cylinder, its underside in shadow: a roll of the desktop, not a band (the plain back of a print, dark, read as a
        // blind or a wipe on the site; lighter and shiny it read as a chrome pipe, then as plastic)
        float3 face = mat >= 0 ? desk(src, chain, float2(uv.x, mat), 0.0, u) : float3(0.075, 0.085, 0.11);
        float lit = 0.42 + 0.58 * saturate(nz * 0.55 + ny * 0.6);
        float wrap = mat < 0 ? 1.0 : 1 - 0.3 * smoothstep(0.88, 1.0, fract(-mat / (2 * M_PI_F * R)));   // where one turn lies on the last
        float line = exp(-pow((s - 0.45) / 0.2, 2)) * 0.12;           // a soft sheen where it turns toward the light
        col = face * lit * wrap * (0.75 + 0.25 * smoothstep(-1.0, -0.3, s)) + float3(0.75, 0.8, 0.9) * line;
        // its two edges blend into what's beside them
        float top = saturate((v - (vc - R - aa)) / aa), bottom = saturate((vc + R - v) / aa);
        col = mix(float3(0), col, top);
        col = mix(sheet * (1 - shade), col, bottom);
    }
    OUT(col)
}

// Fold: the desktop folds up like a map, four panels pleating toward the hinge, seen in perspective (so panels leaning
// away narrow and the sides zig-zag) and lit from above. Its content stays sharp however far a panel is squeezed (see
// crisp). (Until 2026-12-28 the top half folded down over the bottom like a page: blind critics found it flat or broken,
// 4 to 5 of 10. Three fresh directions, then four rounds of three blind critics: build/review/gf.) Strength: how deep
// the pleats are.
constexpr sampler aniso(filter::linear, mip_filter::linear, max_anisotropy(8), address::clamp_to_edge);

// the desktop at m, sharp, however much the geometry squeezes it: the picture itself where it's near its own size, the
// chain filtered along the squeeze where it's smaller (a blur across both axes doubled its text, to critics)
// gx, gy: how far m moves for one screen pixel across and down (worked out from the geometry: a pixel that straddles a
// crease would get a nonsense difference from its neighbours, and drew a blurred line along every crease)
static float3 crisp(texture2d<float> src, texture2d<float> chain, float2 m, float2 gx, float2 gy, float soft, constant Uniforms& u) {
    float squeeze = max(length(gx * u.srcSize), length(gy * u.srcSize));   // picture pixels per screen pixel, the long way
    float3 c = 0;
    float t = smoothstep(1.4, 2.4, squeeze * (1 + soft));
    if (t < 1) c = src.sample(lin, m, level(0)).rgb;
    if (t > 0) {
        float k = 1 + soft;                                          // (softness widens the footprint: a blur with no doubling)
        c = mix(c, chain.sample(aniso, m, gradient2d(gx * k, gy * k)).rgb, t);
    }
    return c;
}
static float3 ray3(float2 uv, float a) { return float3((uv.x - 0.5) * a, 0.5 - uv.y, 0); }
static float hitT3(float3 e, float3 s, float3 o, float3 n) { float d = dot(n, s - e); return abs(d) < 1e-7 ? -1 : dot(n, o - e) / d; }
static float4 mapFold(float2 uv, float a, float p, int N, float depthK, thread float& glint, constant Uniforms& u, texture2d<float> src, texture2d<float> chain) {
    float ph = 1.0 / N;
    float Hs = 1 - 0.955 * p * smoothstep(-0.05, 0.3, p);           // the stack's height: a slight bend from the first degrees, then steady
    float ct = clamp(Hs, 0.0, 1.0), st = sqrt(1 - ct * ct);
    float3 e = float3(0, 0.12, 2.9), s = ray3(uv, a);
    depthK *= smoothstep(0.02, 0.25, p);                            // (depth grows in: no notch at the sides on the first degrees)
    float3 L = normalize(float3(0, 0.75, 0.9));
    float best = 1e9; float3 col = 0; float cov = 0; glint = 0;
    float sm = smoothstep(0.02, 0.22, p);                           // light and creases grow in with the fold
    for (int k = 0; k < N; k++) {
        bool back = (k % 2 == 0);                                   // from the hinge: lean back, forward, back, ...
        float y0 = -0.5 + k * ph * ct;
        float z0 = back ? 0.0 : -ph * st * depthK, z1 = back ? -ph * st * depthK : 0.0;
        float3 o = float3(0, y0, z0), dir = float3(0, ph * ct, z1 - z0);
        float3 n = normalize(float3(0, -(z1 - z0), ph * ct));
        float t = hitT3(e, s, o, n);
        if (t <= 0 || t >= best) continue;
        float3 Q = e + t * (s - e);
        float f = dot(Q - o, dir) / dot(dir, dir);
        if (f < -2e-4 || f > 1.0002 || abs(s.x * mix(1.0, t, 0.7)) > a / 2 + 0.02) continue;   // (a wider margin let a panel run past its crease: a line)
        f = saturate(f);
        best = t;
        // across, most of the perspective's narrowing, not all: the sides still zig-zag at the creases, without the bright
        // wedges at the ends of a crease that read as a crumpled box (and the text leans less)
        float qx = s.x * mix(1.0, t, 0.7);
        float2 m = float2(qx / a + 0.5, 1 - (k + f) * ph);
        float2 gx = float2(t / u.size.x, 0), gy = float2(0, t / (max(ct, 0.02) * u.size.y));
        float3 c = crisp(src, chain, m, gx, gy, u.blur / max(u.size.y, 1.0) * 60.0 * smoothstep(0.3, 0.9, p), u);
        float lit = dot(n, L) / dot(float3(0, 0, 1), L);            // 1 when flat
        float3 hv = normalize(L + normalize(e - Q));
        float spec = pow(saturate(dot(n, hv)), 60) - pow(saturate(dot(float3(0, 0, 1), hv)), 60);
        float toValley = back ? (1 - f) : f;                         // 0 at its valley end, 1 at its ridge end
        float valley = exp(-toValley / 0.09);
        float ridge = exp(-(1 - toValley) / 0.035) * (k > 0 || !back ? 1.0 : 0.0);   // (the hinge is no ridge)
        // as paper: each panel brightest at its ridge and falling off toward its valley (never one flat tone, so a crease is
        // a bend, not a step), those facing down a deeper tone, a soft shadow in each valley and a thin light on each ridge
        float across = pow(1 - toValley, 1.3);                       // 0 at the ridge end, 1 at the valley end
        float face = clamp(0.45 + 0.55 * lit, 0.45, 1.0);              // (darker, the file list's rows crushed into a smear)
        float shade = mix(1.0, face * (1 - 0.32 * across) * (1 - 0.35 * valley), sm * mix(0.4, 1.0, st));
        // its colour goes as it folds, so nothing (the Dock) stays bright and saturated on a dimming sheet
        c = mix(c, float3(lum(c)) * float3(0.9, 0.95, 1.08), 0.55 * smoothstep(0.3, 0.8, p));
        // the bend shows on the dark wallpaper too, not only on the bright windows (shaded by multiplying alone, only the
        // windows changed, and read as 3D boxes, to critics): a little light on the faces turned up, near their ridges,
        // and a little dark in every valley, whatever is printed there
        c = c * shade + float3(0.72, 0.78, 0.94) * 0.04 * max(spec, 0.0) * sm;
        c += float3(0.55, 0.62, 0.82) * 0.045 * (back ? 1.0 : 0.25) * (1 - across) * st * sm;
        c = max(c - 0.03 * valley * st * sm, 0.0);
        glint = 0.16 * ridge * st * sm * (1 - 0.5 * saturate(lum(c)));   // (the ridge's light, kept apart: it stays to the end)
        // the edges: the stack's top and both sides, smooth
        float2 w = max(fwidth(float2(Q.x, f)), float2(1e-5));
        // (its width across a pixel worked out, not taken from the neighbours: a pixel row straddling a crease got a huge
        // difference there and drew a dark hairline along every crease, which critics saw at 6%)
        float cv = saturate((a / 2 - abs(qx)) / (mix(1.0, t, 0.7) * a / u.size.x) + 0.5);
        if (k == N - 1) cv *= saturate((1 - f) / w.y + 0.5);
        col = c; cov = cv; glint *= cv * smoothstep(0.0, 0.12, a / 2 - abs(qx));   // (the glint tapers before the sides)
    }
    return float4(col, cov);
}
fragment float4 fold(ARGS) {
    EXACT
    float2 uv = in.pos.xy / u.size;
    float a = u.size.x / u.size.y, p = u.progress;
    float glint;
    float4 r = mapFold(uv, a, p, 4, mix(0.6, 1.4, u.strength), glint, u, src, chain);
    float3 col = r.rgb * r.a;
    // the whole sheet dimming steadily, its brightest parts first, so nothing bright is left alone at the end; the
    // ridges' light stays to the last sliver, so it ends as a fold, not as a strip
    col *= 1 - mix(0.6, 0.85, u.shadow) * smoothstep(0.25, 0.92, p);
    col /= 1 + lum(col) * 1.8 * smoothstep(0.35, 0.85, p);
    col += float3(0.72, 0.78, 0.94) * glint * (1 - 0.6 * smoothstep(0.6, 1.0, p));
    OUTK2(col, 1 - pow(smoothstep(0.7, 1.0, p), 1.4))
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
