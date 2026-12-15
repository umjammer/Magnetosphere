#include <metal_stdlib>
using namespace metal;

// ---- shared uniforms (bound at buffer(1) on every pass) ----
struct Uniforms {
    float4x4 ctm;      // clip-transform matrix (world -> clip)
    float4   p0;       // x: bass  y: level  z: time  w: beatEnv
    float4   p1;       // x: mid   y: treble z: unused w: unused
    float4   camRight; // camera basis (xyz), w unused
    float4   camUp;
};

// ---- instanced billboard sprites (swarm, flares, sparkles, haze, orbs) ----
struct SpriteData {
    float4 posSize;   // xyz position, w world-space radius
    float4 color;     // rgb, intensity
    float2 rot;       // cos, sin
};

struct SpriteOut {
    float4 pos [[position]];
    float2 uv;
    float4 color;
};

static inline SpriteOut billboardVertex(uint vid, uint iid,
                                        device const SpriteData* sprites,
                                        constant Uniforms& u) {
    float2 corner = float2((vid & 1) != 0 ? 1.0 : -1.0,
                           (vid & 2) != 0 ? 1.0 : -1.0); // strip: (-1,-1),(1,-1),(-1,1),(1,1)
    device const SpriteData& s = sprites[iid];
    float cs = s.rot.x, sn = s.rot.y;
    // camera-aligned billboard: offset in the view plane, then project
    float3 off = (corner.x * cs - corner.y * sn) * u.camRight.xyz +
                 (corner.x * sn + corner.y * cs) * u.camUp.xyz;
    float4 vp = u.ctm * float4(s.posSize.xyz + off * s.posSize.w, 1.0);
    SpriteOut out;
    out.pos = vp;
    out.uv = corner;
    out.color = s.color;
    return out;
}

vertex SpriteOut spriteVertex(uint vid [[vertex_id]],
                              uint iid [[instance_id]],
                              device const SpriteData* sprites [[buffer(0)]],
                              constant Uniforms& u [[buffer(1)]]) {
    return billboardVertex(vid, iid, sprites, u);
}

fragment float4 spriteFragment(SpriteOut in [[stage_in]]) {
    float d2 = dot(in.uv, in.uv);
    if (d2 > 1.0) discard_fragment();
    float a = exp(-d2 * 3.2) * (1.0 - d2);   // soft gaussian disc
    return float4(in.color.rgb * in.color.a * a, 0.0);
}

// ---- background: full-screen gradient (observed violet <-> teal drift) ----
struct BGOut {
    float4 pos [[position]];
    float2 uv;
};

vertex BGOut bgVertex(uint vid [[vertex_id]]) {
    constexpr float2 verts[4] = { {-1,-1}, {-1,1}, {1,-1}, {1,1} };
    constexpr float2 uvs[4]   = { {0,0},   {0,1},  {1,0},  {1,1} };
    BGOut o;
    o.pos = float4(verts[vid], 0, 1);
    o.uv  = uvs[vid];
    return o;
}

fragment float4 bgFragment(BGOut in [[stage_in]],
                           constant Uniforms& u [[buffer(1)]]) {
    // Sampled from Music.app's live full-screen capture: dark olive-gold field,
    // slightly brighter toward the center, vignetted corners.
    float2 d = in.uv - 0.5;
    d.x *= 1.4;                        // 16:9-ish aspect compensation
    float r = length(d);
    float3 warm = float3(0.310, 0.295, 0.150);
    float3 dim  = float3(0.245, 0.235, 0.115);
    float  mixT = 0.5 + 0.5 * sin(u.p0.z * 0.06 + 3.7);
    float3 base = mix(warm, dim, mixT);
    float  vig    = 1.0 - 0.28 * smoothstep(0.35, 0.9, r);
    float3 c      = base * vig * (0.92 + 0.14 * u.p0.y);
    return float4(c, 1.0);
}

// ---- opaque black orbs (depth-writing discs) ----
vertex SpriteOut orbVertex(uint vid [[vertex_id]],
                           uint iid [[instance_id]],
                           device const SpriteData* orbs [[buffer(0)]],
                           constant Uniforms& u [[buffer(1)]]) {
    return billboardVertex(vid, iid, orbs, u);
}

fragment float4 orbFragment(SpriteOut in [[stage_in]]) {
    float d = length(in.uv);
    float coverage = 1.0 - smoothstep(0.94, 1.0, d);
    if (coverage <= 0.0) discard_fragment();
    // soft-edged black: fully black at the center, fading into the haze at the
    // rim (the live capture shows the disc blending into the cloud, no hard cut)
    float body = 0.92 * smoothstep(0.45, 0.85, d);
    float a = clamp(body + coverage, 0.0, 1.0);
    return float4(0.0, 0.0, 0.0, a);
}

// ---- ribbon strips (falling-orb trails, filaments) ----
struct RibbonVertex {
    float3 pos;
    float4 color;    // rgb, alpha
};

struct RibbonOut {
    float4 pos [[position]];
    float4 color;
};

vertex RibbonOut ribbonVertex(uint vid [[vertex_id]],
                              device const RibbonVertex* v [[buffer(0)]],
                              constant Uniforms& u [[buffer(1)]]) {
    RibbonOut out;
    out.pos = u.ctm * float4(v[vid].pos, 1.0);
    out.color = v[vid].color;
    return out;
}

fragment float4 ribbonFragment(RibbonOut in [[stage_in]]) {
    return float4(in.color.rgb * in.color.a, 0.0);
}
