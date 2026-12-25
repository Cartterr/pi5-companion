#include <metal_stdlib>
#include "StageShared.h"
using namespace metal;

// MARK: Helpers

static float hash11(float p) { p = fract(p * 0.1031); p *= p + 33.33; p *= p + p; return fract(p); }
static float hash21(float2 p) { float3 q = fract(float3(p.xyx) * 0.1031); q += dot(q, q.yzx + 33.33); return fract((q.x + q.y) * q.z); }
static float noise1(float x) { float i = floor(x), f = fract(x); f = f * f * (3 - 2 * f); return mix(hash11(i), hash11(i + 1), f); }
static float3 drift(float3 p, float t) {
    return float3(sin(p.y * 0.9 + p.z * 0.31 + t * 0.7), sin(p.x * 0.23 + p.z * 0.7 + t * 0.5), sin(p.x * 0.37 + p.y * 0.8 + t * 0.6));
}

struct FullOut { float4 pos [[position]]; float2 uv; };

vertex FullOut fullVertex(uint id [[vertex_id]]) {
    float2 p = float2((id << 1) & 2, id & 2);
    return { float4(p * 2 - 1, 1, 1), float2(p.x, 1 - p.y) };
}

/// The paper. Everything that fades out fades into exactly this colour, so nothing needs sorting.
static float3 paper(float2 px, constant StageUniforms &u) {
    float2 p = (px - u.center.xy) / u.size.x;
    float d = length(p * float2(1.0, 0.72));
    return mix(u.paper0.rgb, u.paper1.rgb, smoothstep(0.0, 1.05, d));
}

/// Light on a dark page adds. Ink on a light page covers.
static float3 glow(float3 c, float3 emit, float light) {
    float m = max3(emit.r, emit.g, emit.b);
    return mix(c + emit, mix(c, emit / max(m, 1e-3) * 0.86, saturate(m)), light);
}

/// A ping travelling outwards from the part that was touched.
static float3 waveLight(float3 world, constant StageUniforms &u, float width) {
    float3 sum = 0;
    for (int i = 0; i < STAGE_WAVES; i++) {
        if (u.waves[i].w < 0) continue;
        float d = (distance(world, u.waves[i].xyz) - u.waves[i].w) / width;
        sum += u.waveColor[i].rgb * u.waveColor[i].w * exp(-d * d);
    }
    return sum;
}

/// Light thrown by whatever is carrying energy: the liquid in the cells, the processor, the power input.
static float3 lampLight(float3 p, float3 n, constant StageUniforms &u) {
    float3 sum = 0;
    for (int i = 0; i < STAGE_LAMPS; i++) {
        float3 d = u.lamps[i].xyz - p;
        float r2 = dot(d, d), q = r2 / (u.lamps[i].w * u.lamps[i].w);
        sum += u.lampColor[i].rgb * (0.25 + 0.75 * saturate(dot(n, d) * rsqrt(max(r2, 1e-3)))) / (1 + q + 0.35 * q * q);
    }
    return sum;
}

/// When the ink gets to a point: how far it is from where the power comes in. The wall cable is inked first, from its far end.
static float born(float3 world, float early, constant StageUniforms &u) {
    return early < 0 ? early : distance(world, u.contact.xyz) / u.contact.w;
}

/// 0 while something is still dust, 1 once the Pi's answer has reached it.
static float inked(float birth, constant StageUniforms &u, float lag) {
    return smoothstep(birth, birth + 0.09, u.reveal - lag);
}

/// Ordered noise so a part can fade in front of others without sorting: each pixel keeps some of its four samples.
static uint dissolve(float presence, float2 px) {
    float n = fract(52.9829189 * fract(dot(px, float2(0.06711056, 0.00583715))));
    uint k = uint(clamp(floor(presence * 4.0 + n), 0.0, 4.0));
    return (1u << k) - 1u;
}

// MARK: Background and floor

fragment float4 paperFragment(FullOut in [[stage_in]], constant StageUniforms &u [[buffer(0)]]) {
    float2 px = in.pos.xy;
    float3 c = paper(px, u);
    float2 ndc = float2(px.x / u.size.x * 2 - 1, 1 - px.y / u.size.y * 2);
    float4 h = u.invViewProj * float4(ndc, 0.5, 1);
    float3 dir = normalize(h.xyz / h.w - u.eye.xyz);
    float t = (u.floorY - u.eye.y) / dir.y;
    float3 w = u.eye.xyz + dir * max(t, 0.0);
    float px2mm = max(length(fwidth(w.xz)) * 0.7, 1e-4);
    if (t > 0 && u.floorAlpha > 0.001) {
        float r = length(w.xz);
        float fade = exp(-r * r / (88.0 * 88.0)) * u.floorAlpha;
        float2 e = w.xz * float2(0.85, 1.05);
        c = glow(c, u.pool.rgb * u.pool.w * exp(-dot(e, e) / (44.0 * 44.0)) * u.floorAlpha, u.center.z);
        // A drafting lattice on the bench, 6 mm pitch.
        float2 f = (fract(w.xz / 6.0) - 0.5) * 6.0;
        float radius = max(0.17, px2mm * 0.6);
        float cover = saturate((radius - length(f)) / px2mm + 0.5) * min(1.0, 0.03 / (radius * radius));
        float3 wave = waveLight(w, u, 7.0);
        c = glow(c, (u.ink.rgb * 0.34 * fade + wave * 2.6 * fade) * cover + wave * fade * 0.03, u.center.z);
    }
    return float4(c, 1);
}

// MARK: Solids

struct SolidOut {
    float4 pos [[position]];
    float3 world;
    float3 normal;
    float2 uv;
    float birth;
    uint part [[flat]];
    uint finish [[flat]];
};

vertex SolidOut solidVertex(uint id [[vertex_id]], const device StageVertex *v [[buffer(0)]],
                            constant StageUniforms &u [[buffer(1)]], constant StagePart *parts [[buffer(2)]]) {
    StageVertex s = v[id];
    uint part = uint(s.normal.w);
    float4 world = parts[part].model * float4(s.position.xyz, 1);
    SolidOut o;
    o.pos = parts[part].body.w > 0.004 ? u.viewProj * world : float4(0, 0, -1, 1);
    o.world = world.xyz;
    o.normal = (parts[part].model * float4(s.normal.xyz, 0)).xyz;
    o.uv = s.uv.xy;
    o.birth = born(world.xyz, s.uv.z, u);
    o.part = part;
    o.finish = uint(s.position.w);
    return o;
}

// Nothing fades most of the time. Without a mask the chip can leave out every surface that another one hides.
constant bool fading [[function_constant(0)]];
struct SolidPixel { float4 color [[color(0)]]; uint mask [[sample_mask, function_constant(fading)]]; };

fragment SolidPixel solidFragment(SolidOut in [[stage_in]], constant StageUniforms &u [[buffer(0)]],
                              constant StagePart *parts [[buffer(1)]],
                              texture2d<float> plateA [[texture(0)]], texture2d<float> plateB [[texture(1)]]) {
    constexpr sampler smp(filter::linear, mip_filter::linear, address::clamp_to_edge, max_anisotropy(8));
    constant StagePart &part = parts[in.part];
    SolidPixel out;
    if (fading) {
        out.mask = dissolve(saturate(part.body.w) * inked(in.birth, u, 0.05), in.pos.xy);
        if (out.mask == 0) discard_fragment();
    }
    float3 n = normalize(in.normal), v = normalize(u.eye.xyz - in.world);
    float3 r = reflect(-v, n);
    float facing = saturate(dot(n, v));
    float light = u.center.z;

    // Studio: soft light from the upper left, one long strip overhead, a cool rim from behind.
    float key = pow(saturate(dot(n, normalize(float3(-0.45, 0.80, 0.42))) * 0.5 + 0.5), 1.8);
    float strip = smoothstep(0.50, 0.97, r.y) * smoothstep(1.0, 0.15, abs(r.x * 0.8 + 0.22));
    float rim = pow(1 - facing, 3.0);
    float3 base = part.body.rgb;
    float3 ink = part.line.rgb * part.line.w;
    float3 c = base * (0.42 + 1.05 * key);
    float gloss = 0.30;
    float3 emit = 0;

    switch (in.finish) {
    case 1: // board: contact shadows, silkscreen and pads come from a plate drawn once at launch
        if (n.y > 0.5) {
            float4 t = part.aux.w > 0.5 ? plateB.sample(smp, in.uv) : plateA.sample(smp, in.uv);
            c *= mix(1.0, 0.34, t.r);
            c += (ink + lampLight(in.world, n, u) * 0.9) * (t.g * 0.30 + t.b * 0.085);
            gloss = 0.16 * (1 - t.r);
        }
        break;
    case 2: { // folded steel
        float brushed = 0.90 + 0.10 * noise1((abs(n.y) > 0.5 ? in.world.z : in.world.y) * 9.0);
        c *= 1.9 * brushed;
        gloss = 0.95 * brushed;
        break; }
    case 3: { // a cell drawn as graduated glass, one shared level across all four
        float fill = part.aux.x, busy = part.aux.y, x = in.uv.x, turn = in.uv.y * 6.2832;
        float aa = max(fwidth(x), 1e-4);
        float edge = fill + (noise1(in.uv.y * 9.0 + u.time * 0.8) - 0.5) * 0.007 * busy;
        float some = step(0.0005, fill);
        float inside = some * smoothstep(edge + aa, edge - aa, x);
        float core = pow(facing, 1.35);                      // more liquid to look through in the middle of the tube
        float3 hue = part.glow.rgb, deep = hue * hue;
        // Slow light that climbs towards the surface of the liquid while it charges.
        float swell = pow(0.5 + 0.5 * sin(x * 21.0 - u.time * 1.9 + 0.7 * sin(turn * 2.0)), 4.0) * busy * smoothstep(edge - 0.75, edge, x);
        float3 liquid = mix(deep * 0.13, hue * 0.80, core) + hue * swell * core * 0.55;
        float gone = max(x - edge, 0.0);
        float3 spill = hue * some * (0.26 * exp(-gone * 15.0) + 0.055 * exp(-gone * 3.4)) * (0.45 + 0.55 * core);
        float surface = exp(-abs(x - edge) / 0.0042) * some;
        emit = mix(spill, liquid, inside) + hue * surface * part.aux.z * (0.35 + 0.85 * core);
        // Graduations every 10 %, longer at the middle.
        float g = x * 10.0, k = round(g);
        float tick = saturate(1.0 - abs(g - k) / (aa * 10.0 * 1.2)) * step(0.5, k) * step(k, 9.5);
        float along = saturate(1.0 - abs(in.uv.y - 0.385) / (k == 5.0 ? 0.16 : 0.085));
        c = mix(base * (0.25 + 0.6 * key), base * 0.2, inside) + ink * tick * smoothstep(0.0, 0.10, along) * mix(0.42, 0.14, inside);
        c += ink * strip * mix(0.16, 0.30, inside);
        if (part.aux.w > 0) c += ink * 1.5 * exp(-abs(x - part.aux.w) / max(aa, 0.003)) * step(0.45, fract(in.uv.y * 16.0));   // where it is now, dashed, while the level shows another moment
        gloss = 0.5;
        break; }
    case 4: { // processor lid: four tiles, one per core, lit by real load
        gloss = 0.7;
        c *= 1.7;
        if (n.y > 0.5) {
            float2 q = in.uv * 2.0;
            float2 cell = floor(clamp(q, 0.0, 1.999));
            float2 f = abs(fract(q) - 0.5) * 2.0;
            float fw = fwidth(q.x) * 2.0 + 1e-4;
            float tile = smoothstep(0.74 + fw, 0.74 - fw, max(f.x, f.y));
            float load = u.cores[int(cell.x + cell.y * 2.0)];
            emit += part.glow.rgb * tile * (0.05 + 1.5 * load * load + 0.25 * load) * smoothstep(0.0, 0.12, load + 0.02);
            c += ink * tile * 0.05;
        }
        break; }
    case 5: // gold
        c = base * (0.5 + 1.3 * key); gloss = 0.8;
        emit = part.glow.rgb;
        break;
    case 6: // inside an opening
        c = base * 0.22; gloss = 0.0;
        break;
    case 7: // lamp
        emit = part.glow.rgb;
        break;
    default:
        emit = part.glow.rgb * (0.10 + 0.9 * rim);
        break;
    }

    c += lampLight(in.world, n, u) * base * (in.finish == 2 ? 11.0 : 6.5);
    c += (base * 3.0 + ink * 0.05) * strip * gloss;
    c += ink * rim * 0.10;
    if (part.aux.w < 0.5 || in.finish != 1) c += part.glow.rgb * part.aux.x * (in.finish == 3 ? 0.0 : 0.12);
    c = glow(c, emit, light);
    c = glow(c, waveLight(in.world, u, 6.0) * (0.10 + 0.5 * rim), light);
    out.color = float4(c, 1);
    return out;
}

// MARK: Ink

struct LineOut {
    float4 pos [[position]];
    float2 p [[center_no_perspective]];     // pixels along and across
    float s [[center_no_perspective]];      // mm along the whole path
    float3 world [[center_no_perspective]];
    float length [[flat]];
    float half_ [[flat]];
    float gain [[flat]];
    float perMM [[flat]];
    float tone [[flat]];
    float birth [[flat]];
    uint part [[flat]];
};

static LineOut expand(uint vid, float4 wa, float4 wb, StageLine l, constant StageUniforms &u) {
    LineOut o;
    float4 ca = u.viewProj * wa, cb = u.viewProj * wb;
    const float nearest = 2.0;
    if (ca.w < nearest && cb.w < nearest) { o.pos = float4(0, 0, -1, 1); return o; }
    if (ca.w < nearest) { float k = (nearest - ca.w) / (cb.w - ca.w); ca = mix(ca, cb, k); wa = mix(wa, wb, k); l.a = mix(l.a, l.b, k); }
    if (cb.w < nearest) { float k = (nearest - cb.w) / (ca.w - cb.w); cb = mix(cb, ca, k); wb = mix(wb, wa, k); l.b = mix(l.b, l.a, k); }
    float2 h = u.size * 0.5;
    float2 a = ca.xy / ca.w * h, b = cb.xy / cb.w * h, d = b - a;
    float len = length(d);
    float2 t = len > 1e-3 ? d / len : float2(1, 0), n = float2(-t.y, t.x);
    float width = l.info.y * u.scale, drawn = max(width, 1.15);  // never thinner than a pixel, fainter instead
    float ext = drawn * 0.5 + 1.0;
    float2 c = float2(vid == 1 || vid == 2 || vid == 4 ? 1 : 0, vid == 2 || vid == 4 || vid == 5 ? 1 : -1);
    float2 q = mix(a, b, c.x) + t * (c.x * 2 - 1) * ext + n * c.y * ext;
    float w = mix(ca.w, cb.w, c.x), z = mix(ca.z / ca.w, cb.z / cb.w, c.x);
    o.pos = float4(q / h * w, z * w, w);
    float along = c.x > 0.5 ? len + ext : -ext;
    o.p = float2(along, c.y * ext);
    o.perMM = len / max(l.b.w - l.a.w, 1e-3);
    o.s = l.a.w + along / max(o.perMM, 1e-3);
    o.world = mix(wa.xyz, wb.xyz, c.x);
    o.length = len;
    o.half_ = drawn * 0.5;
    o.gain = width / drawn;
    o.tone = l.info.z;
    o.birth = l.info.w;
    o.part = uint(l.info.x);
    return o;
}

vertex LineOut lineVertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device StageLine *lines [[buffer(0)]],
                          constant StageUniforms &u [[buffer(1)]], constant StagePart *parts [[buffer(2)]]) {
    StageLine l = lines[iid];
    constant StagePart &part = parts[uint(l.info.x)];
    if (part.line.w <= 0.004) { LineOut o; o.pos = float4(0, 0, -1, 1); return o; }
    float4 wa = part.model * float4(l.a.xyz, 1), wb = part.model * float4(l.b.xyz, 1);
    // Without a link the drawing loses its tension.
    wa.xyz += drift(l.a.xyz, u.time) * (1 - inked(born(wa.xyz, l.info.w, u), u, 0.0)) * 1.3;
    wb.xyz += drift(l.b.xyz, u.time) * (1 - inked(born(wb.xyz, l.info.w, u), u, 0.0)) * 1.3;
    wa.xyz += normalize(u.eye.xyz - wa.xyz) * 0.30; // ink sits on its own surface
    wb.xyz += normalize(u.eye.xyz - wb.xyz) * 0.30;
    return expand(vid, wa, wb, l, u);
}

/// Energy inside a cable is drawn on its skin. Cells use this slot for something else and mark it with a meniscus.
static float skin(constant StagePart &p) { return p.aux.z > 0 ? 0.0 : p.aux.y; }

/// Both ends of an energy line can ride on different layers.
vertex LineOut flowVertex(uint vid [[vertex_id]], uint iid [[instance_id]], const device StageLine *lines [[buffer(0)]],
                          constant StageUniforms &u [[buffer(1)]], constant StagePart *parts [[buffer(2)]]) {
    StageLine l = lines[iid];
    uint ids = uint(l.info.x), pa = ids % 256, pb = ids / 256;
    float4 wa = parts[pa].model * float4(l.a.xyz, 1), wb = parts[pb].model * float4(l.b.xyz, 1);
    wa.xyz += normalize(u.eye.xyz - wa.xyz) * (0.45 + skin(parts[pa]));
    wb.xyz += normalize(u.eye.xyz - wb.xyz) * (0.45 + skin(parts[pb]));
    LineOut o = expand(vid, wa, wb, l, u);
    o.gain *= min(saturate(parts[pa].line.w), saturate(parts[pb].line.w));
    return o;
}

/// Distance to a dash. With a link the dash is as long as the gap and the line is whole. Without one only dots are left.
static float inkDistance(LineOut in, float dash, float period) {
    float over = max(max(-in.p.x, in.p.x - in.length), 0.0);
    float gap = max(abs((fract(in.s / period) - 0.5) * period) - dash * period * 0.5, 0.0) * in.perMM;
    return length(float2(max(over, gap), in.p.y));
}

fragment float4 lineFragment(LineOut in [[stage_in]], constant StageUniforms &u [[buffer(0)]], constant StagePart *parts [[buffer(1)]]) {
    constant StagePart &part = parts[in.part];
    float birth = born(in.world, in.birth, u);   // worked out here so a long line is drawn from one end to the other
    float whole = inked(birth, u, 0.0);
    float cover = saturate(in.half_ + (1 - whole) * 0.25 - inkDistance(in, whole, 2.1) + 0.5) * in.gain;
    float depth = distance(in.world, u.eye.xyz) - u.center.w;
    float far = clamp(1.0 - depth / 190.0, 0.38, 1.12);
    float a = cover * saturate(mix(0.42, in.tone, whole) * part.line.w * far);
    // The nib: a short bright front where the ink is being laid down right now.
    float front = exp(-pow((u.reveal - birth - 0.040) / 0.035, 2.0)) * step(-0.38, u.reveal) * step(u.reveal, 1.98);
    float3 lit = waveLight(in.world, u, 5.0) * 1.5 + u.pool.rgb * front * 2.4;
    float light = u.center.z;
    float extra = saturate(max3(lit.r, lit.g, lit.b)) * cover;
    lit += lampLight(in.world, normalize(u.eye.xyz - in.world), u) * a * 0.55 * (1 - light) / max(cover, 1e-3);
    return float4(part.line.rgb * a + lit * cover * (1 - light) + lit * extra * light, max(a, extra * light));
}

fragment float4 flowFragment(LineOut in [[stage_in]], constant StageUniforms &u [[buffer(0)]], constant StageFlow *flows [[buffer(1)]]) {
    StageFlow f = flows[uint(in.tone)];
    if (f.color.w <= 0.001) discard_fragment();
    float cover = saturate(in.half_ - inkDistance(in, 1, 1) + 0.5) * in.gain;
    float k = fract((in.s - f.motion.x) / f.motion.y) * f.motion.y; // mm behind the next head
    float back = f.motion.y - k;
    float pulse = exp(-back / f.motion.z) + smoothstep(0.7, 0.0, k) * 0.6;
    float amount = (f.motion.w + pulse) * f.color.w * inked(born(in.world, in.birth, u), u, 0.08) * u.link;
    float light = u.center.z;
    return float4(f.color.rgb * cover * mix(amount, saturate(amount), light), cover * saturate(amount) * light);
}

// MARK: Leaders, drawn on the GPU so they never lag behind the model

struct LeaderOut { float4 pos [[position]]; float2 p [[center_no_perspective]]; float2 a [[flat]]; float2 b [[flat]]; float alpha [[flat]]; float ring [[flat]]; };

vertex LeaderOut leaderVertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant StageLeader *leaders [[buffer(0)]],
                              constant StageUniforms &u [[buffer(1)]], constant StagePart *parts [[buffer(2)]]) {
    StageLeader l = leaders[iid / 3];
    uint piece = iid % 3;
    float4 world = parts[uint(l.anchor.w)].model * float4(l.anchor.xyz, 1), clip = u.viewProj * world;
    float2 anchor = (clip.xy / clip.w * float2(0.5, -0.5) + 0.5) * u.size;
    float2 label = l.label.xy * u.scale;
    float side = l.label.w; // +1 the label is to the right of the point
    float room = max((label.x - anchor.x) * side - 10 * u.scale, 0.0);
    float2 elbow = float2(anchor.x + side * min(abs(label.y - anchor.y) * 0.62, room), label.y);
    float2 a = piece == 1 ? elbow : anchor, b = piece == 0 ? elbow : (piece == 1 ? label : anchor);
    float ext = piece == 2 ? 7.0 * u.scale : 2.0 * u.scale;
    float2 d = b - a, t = length(d) > 1e-3 ? normalize(d) : float2(1, 0), n = float2(-t.y, t.x);
    float2 c = float2(vid == 1 || vid == 2 || vid == 4 ? 1 : 0, vid == 2 || vid == 4 || vid == 5 ? 1 : -1);
    float2 q = mix(a, b, c.x) + t * (c.x * 2 - 1) * ext + n * c.y * ext;
    LeaderOut o;
    o.pos = float4(q.x / u.size.x * 2 - 1, 1 - q.y / u.size.y * 2, 0, 1);
    o.p = q; o.a = a; o.b = b; o.alpha = l.label.z * inked(born(world.xyz, 0, u), u, 0.05); o.ring = piece == 2 ? 1 : (piece == 0 ? 2 : 0);
    return o;
}

fragment float4 leaderFragment(LeaderOut in [[stage_in]], constant StageUniforms &u [[buffer(0)]]) {
    float s = u.scale;
    float cover;
    if (in.ring == 1) {
        float d = distance(in.p, in.a);
        cover = saturate(1.4 * s - d + 0.5) + saturate(0.45 * s - abs(d - 4.2 * s) + 0.5) * 0.55;
    } else {
        float2 pa = in.p - in.a, ba = in.b - in.a;
        float h = saturate(dot(pa, ba) / max(dot(ba, ba), 1e-3));
        float d = length(pa - ba * h);
        cover = saturate(0.33 * s - d + 0.5) * 0.62;
        if (in.ring == 2) cover *= smoothstep(3.6 * s, 5.0 * s, distance(in.p, in.a)); // leaves the ring open
    }
    float a = cover * in.alpha;
    return float4(u.ink.rgb * a, a);
}

// MARK: Commands leave the button as a comet and land on the part they are for

struct CometOut { float4 pos [[position]]; float size [[point_size]]; float4 color; };

vertex CometOut cometVertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant StageComet *comets [[buffer(0)]], constant StageUniforms &u [[buffer(1)]]) {
    StageComet c = comets[iid];
    float r1 = hash11(vid * 1.7 + 0.3), r2 = hash11(vid * 3.1 + 9.2), r3 = hash11(vid * 5.3 + 4.7);
    float t = saturate(c.to.z - r1 * 0.34);
    float e = t * t * (3 - 2 * t);
    float2 p = mix(mix(c.from.xy, c.from.zw, e), mix(c.from.zw, c.to.xy, e), e);
    float spread = sin(e * M_PI_F);
    p += float2(cos(r2 * 6.283 + t * 5), sin(r2 * 6.283 + t * 5)) * r3 * 20 * spread * (0.4 + r1);
    CometOut o;
    float2 q = p * u.scale;
    o.pos = float4(q.x / u.size.x * 2 - 1, 1 - q.y / u.size.y * 2, 0, 1);
    float alive = smoothstep(0.0, 0.05, t) * smoothstep(1.0, 0.93, t);
    o.size = (0.9 + 2.0 * r3 * r3) * u.scale * (0.5 + 0.5 * alive);
    o.color = float4(c.color.rgb * alive * (0.5 + 2.2 * r3) * c.to.w, 0);
    return o;
}

fragment float4 cometFragment(CometOut in [[stage_in]], float2 at [[point_coord]]) {
    float d = length(at - 0.5) * 2;
    return in.color * smoothstep(1.0, 0.2, d);
}

// MARK: The last minute of processor load. Every inked profile is one real sample, the newest in front.

struct GroundOut { float4 pos [[position]]; float3 world; float height; float wall; float age; };

/// Four cores side by side, each one a hill as high as its load.
static float profile(float4 load, float x) {
    float h = 0;
    for (int c = 0; c < 4; c++) { float d = (x - (c + 0.5) / 4.0) * 4.0; h += load[c] * exp(-d * d * 6.5); }
    return h;
}

static float3 groundPoint(float x, float z, float h, constant StageUniforms &u) {
    return float3((x - 0.5) * u.terrainSize.x, u.terrainSize.w + h * u.terrainSize.y * u.terrain, (0.5 - z) * u.terrainSize.z);
}

vertex GroundOut groundVertex(uint vid [[vertex_id]], constant StageUniforms &u [[buffer(0)]], constant simd_float4 *history [[buffer(1)]]) {
    const uint W = 96, D = STAGE_HISTORY;
    uint q = vid / 6, k = vid % 6;
    uint2 g = uint2(q % W, q / W) + uint2(k == 1 || k == 2 || k == 4 ? 1 : 0, k == 2 || k == 4 || k == 5 ? 1 : 0);
    float x = float(g.x) / W, row = float(g.y) - 1;      // row -1 is the foot of the front face, row 0 its top
    float z = row <= 0 ? 0 : min((row - 1 + u.terrainShift) / (D - 2), 1.0);
    float h = profile(history[uint(clamp(row - 1, 0.0, D - 1.0))], x);
    GroundOut o;
    o.height = row < 0 ? 0 : h;
    o.wall = row < 0 ? 0 : (row == 0 ? 1 : 2);
    o.age = z;
    o.world = groundPoint(x, z, o.height, u);
    o.pos = u.viewProj * float4(o.world, 1);
    return o;
}

fragment SolidPixel groundFragment(GroundOut in [[stage_in]], constant StageUniforms &u [[buffer(0)]]) {
    SolidPixel out;
    out.mask = dissolve(smoothstep(0.55, 0.95, u.terrain), in.pos.xy);
    if (out.mask == 0) discard_fragment();
    float3 back = paper(in.pos.xy, u);
    float h = saturate(in.height); // seen edge on it is guessed far outside the triangle
    float3 emit = u.terrainHigh.rgb * (in.wall <= 1.001 ? 0.30 * pow(saturate(in.wall), 3.0) * (0.12 + h) : 0.10 * h * h * (1 - in.age));
    out.color = float4(glow(back * mix(0.62, 0.92, in.age), emit * u.terrain, u.center.z), 1);
    return out;
}

vertex LineOut ridgeVertex(uint vid [[vertex_id]], uint iid [[instance_id]], constant simd_float4 *history [[buffer(0)]], constant StageUniforms &u [[buffer(1)]]) {
    const uint S = 72;
    uint row = iid / S, k = iid % S;
    float z = min((float(row) + u.terrainShift) / (STAGE_HISTORY - 2), 1.0);
    float x0 = float(k) / S, x1 = float(k + 1) / S;
    StageLine l;
    l.a = float4(groundPoint(x0, z, profile(history[row], x0), u), x0 * u.terrainSize.x);
    l.b = float4(groundPoint(x1, z, profile(history[row], x1), u), x1 * u.terrainSize.x);
    float cut = u.slice.y * saturate(1.0 - abs(float(row) - u.slice.x)), front = u.slice.y * step(float(row) + 0.5, u.slice.x);
    l.info = float4(0, mix(row == 0 ? 1.7 : 0.85, 2.2, cut), z, cut - front);
    float4 wa = float4(l.a.xyz, 1), wb = float4(l.b.xyz, 1);
    wa.xyz += normalize(u.eye.xyz - wa.xyz) * 0.5;
    wb.xyz += normalize(u.eye.xyz - wb.xyz) * 0.5;
    return expand(vid, wa, wb, l, u);
}

fragment float4 ridgeFragment(LineOut in [[stage_in]], constant StageUniforms &u [[buffer(0)]]) {
    float h = saturate((in.world.y - u.terrainSize.w) / u.terrainSize.y), age = in.tone;
    float cover = saturate(in.half_ - inkDistance(in, 1, 1) + 0.5) * in.gain;
    float now = smoothstep(0.02, 0.0, age);
    float warm = smoothstep(0.03, 0.62, h);
    float3 c = mix(u.terrainLow.rgb * 0.55, u.terrainHigh.rgb * (0.55 + 1.7 * h), warm);
    float a = cover * smoothstep(0.55, 0.95, u.terrain) * pow(1 - age, 0.9) * (0.75 + 1.1 * now) * smoothstep(1.0, 0.96, age);
    a *= 1.0 - 0.72 * max(-in.birth, 0.0);                           // what came after steps aside
    float cut = max(in.birth, 0.0);
    c = mix(c, u.ink.rgb * 1.7, cut); a = mix(a, cover, cut);
    return float4(c * a, a * mix(1.0, u.center.z, warm));
}

// MARK: Light that spreads

struct BloomParams { float2 texel; float threshold; float spread; };

fragment float4 bloomDown(FullOut in [[stage_in]], texture2d<float> t [[texture(0)]], constant BloomParams &p [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 h = p.texel;
    float3 c = t.sample(s, in.uv).rgb * 4 + t.sample(s, in.uv - h).rgb + t.sample(s, in.uv + h).rgb
             + t.sample(s, in.uv + float2(h.x, -h.y)).rgb + t.sample(s, in.uv - float2(h.x, -h.y)).rgb;
    c /= 8;
    if (p.threshold > 0) {
        float m = max3(c.r, c.g, c.b);
        c *= smoothstep(p.threshold * 0.55, p.threshold * 1.5, m);
        c = min(c, 12.0);
    }
    return float4(c, 1);
}

fragment float4 bloomUp(FullOut in [[stage_in]], texture2d<float> t [[texture(0)]], constant BloomParams &p [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 h = p.texel * p.spread;
    float3 c = t.sample(s, in.uv + float2(-h.x * 2, 0)).rgb + t.sample(s, in.uv + float2(h.x * 2, 0)).rgb
             + t.sample(s, in.uv + float2(0, h.y * 2)).rgb + t.sample(s, in.uv + float2(0, -h.y * 2)).rgb
             + (t.sample(s, in.uv + float2(-h.x, h.y)).rgb + t.sample(s, in.uv + h).rgb
             + t.sample(s, in.uv + float2(h.x, -h.y)).rgb + t.sample(s, in.uv - h).rgb) * 2;
    return float4(c / 12, 1);
}

// MARK: Final image

fragment float4 finishFragment(FullOut in [[stage_in]], constant StageUniforms &u [[buffer(0)]],
                               texture2d<float> scene [[texture(0)]], texture2d<float> bloom [[texture(1)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 px = in.uv * u.size, offset = 0;
    float shimmer = 0;
    for (int i = 0; i < STAGE_WAVES; i++) {
        float4 w = u.waveScreen[i];
        if (w.w <= 0.001) continue;
        float2 d = px - w.xy;
        float r = max(length(d), 1.0), x = (r - w.z) / (24.0 * u.scale);
        float g = exp(-x * x) * w.w;
        offset += d / r * -x * g * 15.0 * u.scale;
        shimmer += g;
    }
    float3 c;
    if (shimmer > 0.002) {
        float2 o = offset / u.size;
        c = float3(scene.sample(s, in.uv + o).r, scene.sample(s, in.uv + o * 0.82).g, scene.sample(s, in.uv + o * 0.64).b);
    } else {
        c = scene.sample(s, in.uv).rgb;
    }
    c += bloom.sample(s, in.uv).rgb * u.bloom * (1 - u.center.z);

    // Light running along the physical edge of the phone. Only real transitions light it.
    if (u.edge.w > 0.001) {
        float2 half_ = u.size * 0.5, q = abs(px - half_) - half_ + u.cornerRadius * u.scale;
        float d = u.cornerRadius * u.scale - (length(max(q, 0.0)) + min(max(q.x, q.y), 0.0));
        float2 p = (px - half_) / half_;
        float where = (1 - p.y) * 0.5;   // sweeps from the connector at the bottom to the top
        float sweep = smoothstep(u.edgePhase * 1.5 - 0.5, u.edgePhase * 1.5 - 0.1, 1 - where) ;
        sweep = smoothstep(0.0, 0.35, u.edgePhase * 1.4 - where) * (1 - sweep * 0.0);
        float e = exp(-d / (5.0 * u.scale)) * 1.5 + exp(-d / (26.0 * u.scale)) * 0.45;
        c = glow(c, u.edge.rgb * e * u.edge.w * sweep, u.center.z);
    }

    // Roll off towards what the display can really show right now instead of clipping.
    float peak = max3(c.r, c.g, c.b), knee = 0.72, limit = max(u.headroom, 1.0);
    if (peak > knee) {
        float to = knee + (limit - knee) * (1 - exp(-(peak - knee) / (limit - knee)));
        c *= to / peak;
        c = mix(c, float3(to), 0.22 * saturate((peak - 1.4) / 4.0));
    }
    // Dark gradients band on OLED without a little noise.
    float n = hash21(in.pos.xy + fract(u.time) * 61.0) + hash21(in.pos.xy + 17.3 + fract(u.time) * 37.0) - 1.0;
    c += n * (0.0011 + 0.004 * sqrt(max(peak, 0.0)) * 0.25);
    return float4(max(c, 0.0), 1);
}
