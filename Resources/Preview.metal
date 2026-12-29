#include <metal_stdlib>
using namespace metal;

// The settings window's MacBook is drawn by SceneKit (Sources/MacBookModel.swift, through Sources/Scene.swift). This
// file has only the small passes round it: the screen picture's mipmap levels (so the desktop on the screen stays
// smooth as the lid tilts away), and a picture drawn at 2x halved for a 1x display (so thin edges stay whole).

struct VOut { float4 pos [[position]]; };

vertex VOut previewFull(uint vid [[vertex_id]]) {
    float2 p = float2((vid << 1) & 2, vid & 2);
    VOut o;
    o.pos = float4(p * 2 - 1, 0, 1);
    return o;
}

constexpr sampler middle(filter::linear, address::clamp_to_edge);

// Each pixel the average of the 2 x 2 pixels under it (one bilinear sample at their middle), alpha and all.
fragment float4 previewHalve(VOut in [[stage_in]], texture2d<float> src [[texture(0)]]) {
    float2 uv = in.pos.xy * 2 / float2(src.get_width(), src.get_height());
    return src.sample(middle, uv, level(0));
}

// Dusk (see-through) laid over the desktop it darkens: both the screen's size.
fragment float4 previewOver(VOut in [[stage_in]], texture2d<float> fx [[texture(0)]], texture2d<float> desk [[texture(1)]]) {
    uint2 p = uint2(in.pos.xy);
    float4 f = fx.read(p), d = desk.read(p);
    return float4(f.rgb + d.rgb * (1 - f.a), 1);
}
