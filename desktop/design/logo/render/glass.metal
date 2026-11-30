// The big logo renders: signed distance fields marched through as real glass.
#include <metal_stdlib>
using namespace metal;

struct Params { int scene; int strands; int points; int size; int tileY; int tileH; int aa; int light; };

constant float3 TEAL = float3(0.10, 0.83, 0.74);
constant float3 VIOLET = float3(0.46, 0.36, 1.0);
constant float3 INK = float3(0.013, 0.016, 0.034);

static float smin(float a, float b, float k) {
    float h = max(k - abs(a - b), 0.0) / k;
    return min(a, b) - h * h * k * 0.25;
}

// Point data: xyz is the center line, w the half width of the ribbon.
static float ribbon(float3 p, constant float4 *pts, int n, thread float &along) {
    float best = 1e9;
    for (int i = 0; i < n - 1; i++) {
        float3 a = pts[i].xyz, b = pts[i + 1].xyz;
        float3 ab = b - a, ap = p - a;
        float h = clamp(dot(ap, ab) / max(dot(ab, ab), 1e-8), 0.0, 1.0);
        float r = mix(pts[i].w, pts[i + 1].w, h);
        float d = length(ap - ab * h) - r;
        if (d < best) { best = d; along = (float(i) + h) / float(n - 1); }
    }
    return best;
}

static float box(float3 p, float3 b, float r) {
    float3 q = abs(p) - b + r;
    return length(max(q, 0.0)) + min(max(q.x, max(q.y, q.z)), 0.0) - r;
}

static float scene(float3 p, constant Params &q, constant float4 *pts, thread float &along) {
    if (q.scene == 2) {
        // The block. Its cut is a hollow, so light enters along it.
        float block = box(p, float3(0.70, 0.70, 0.24), 0.20);
        float t;
        float3 flat = float3(p.xy, (p.z - 0.10) * 0.55);
        float cut = ribbon(flat, pts, q.points, t);
        along = t;
        return max(block, -cut + 0.0);
    }
    float d = 1e9;
    along = 0;
    for (int s = 0; s < q.strands; s++) {
        float t;
        float one = ribbon(p, pts + s * q.points, q.points, t);
        if (one < d) along = s < q.light ? t * 0.8 : t;
        d = smin(d, one, 0.045);
    }
    return d;
}

static float3 normalAt(float3 p, constant Params &q, constant float4 *pts) {
    float t;
    float2 e = float2(0.004, 0);
    return normalize(float3(
        scene(p + e.xyy, q, pts, t) - scene(p - e.xyy, q, pts, t),
        scene(p + e.yxy, q, pts, t) - scene(p - e.yxy, q, pts, t),
        scene(p + e.yyx, q, pts, t) - scene(p - e.yyx, q, pts, t)));
}

static float soft(float3 d, float3 dir, float size) {
    return smoothstep(1.0 - size, 1.0, dot(d, normalize(dir)));
}

// The room: ink, two pools of aurora and a few long softboxes for the rims.
static float3 room(float3 d) {
    float3 c = INK * 2.0;
    float band = exp(-8.0 * pow(d.y * 0.8 + d.x * 0.45 + 0.12 * sin(d.x * 5.0), 2.0));
    c += mix(TEAL, VIOLET, smoothstep(-0.7, 0.7, d.x + d.y * 0.6)) * band * 0.55;
    c += float3(1.0) * soft(d, float3(-0.7, 0.9, 0.5), 0.10) * 3.0;
    c += float3(0.75, 0.9, 1.0) * soft(d, float3(0.95, 0.25, 0.25), 0.06) * 1.8;
    c += VIOLET * soft(d, float3(0.6, 0.5, -0.8), 0.30) * 1.6;
    c += TEAL * soft(d, float3(-0.6, -0.6, -0.7), 0.34) * 1.6;
    return c;
}

// What is behind the glass, seen straight.
static float3 backdrop(float2 uv) {
    float3 c = INK;
    float r = length(uv);
    float2 flow = uv + 0.10 * float2(sin(uv.y * 3.1), cos(uv.x * 2.3));
    float band = exp(-4.5 * pow(flow.x * 0.62 + flow.y * 0.60, 2.0)) * exp(-1.6 * r * r);
    c += mix(TEAL, VIOLET, smoothstep(-0.55, 0.55, uv.x * 0.5 + uv.y)) * band * 0.26;
    return c;
}

static float3 trace(float3 ro, float3 rd, float2 uv, constant Params &q, constant float4 *pts) {
    float t = 0, along = 0;
    bool hit = false;
    for (int i = 0; i < 160; i++) {
        float d = scene(ro + rd * t, q, pts, along);
        if (d < 0.0006) { hit = true; break; }
        t += d * 0.9;
        if (t > 6.0) break;
    }
    if (!hit) return backdrop(uv);
    float3 p = ro + rd * t;
    float3 n = normalAt(p, q, pts);
    float fres = 0.03 + 0.97 * pow(1.0 - saturate(dot(-rd, n)), 4.0);
    float3 reflected = room(reflect(rd, n));
    float3 color = float3(0);
    // Dispersion: one path for each color.
    for (int ch = 0; ch < 3; ch++) {
        float ior = 1.24 + 0.03 * float(ch);
        float3 dir = refract(rd, n, 1.0 / ior);
        float3 o = p - n * 0.004;
        float path = 0;
        float3 light = float3(0);
        float throughput = 1;
        for (int bounce = 0; bounce < 4; bounce++) {
            float s = 0, a2 = along;
            for (int i = 0; i < 140; i++) {
                float d = -scene(o + dir * s, q, pts, a2);
                if (d < 0.0007 && s > 0.01) break;
                s += max(d, 0.0015);
                if (s > 2.2) break;
            }
            // Light that lives in the glass, brighter toward its thick core.
            float3 mid = o + dir * s * 0.5;
            float depth = saturate(-scene(mid, q, pts, a2) * 7.0);
            float3 hue = mix(TEAL, VIOLET, smoothstep(-0.65, 0.6, mid.y * 0.8 + mid.x * 0.35));
            if (q.scene == 2) {
                // Light along the cut, which is the letter.
                float at;
                float3 m1 = float3(mid.xy, (mid.z - 0.10) * 0.55);
                float near = exp(-11.0 * max(ribbon(m1, pts, q.points, at), 0.0));
                light += throughput * mix(TEAL, VIOLET, 1.0 - at) * near * s * 2.6;
            } else {
                light += throughput * hue * (0.01 + 0.24 * depth * depth) * s;
                // The beads at the ends of the roots glow.
                light += throughput * TEAL * smoothstep(0.945, 0.975, a2) * s * 4.0;
            }
            path += s;
            float3 e = o + dir * s;
            float3 en = -normalAt(e, q, pts);
            float3 outDir = refract(dir, en, ior);
            float f = 0.04 + 0.96 * pow(1.0 - saturate(dot(-dir, en)), 5.0);
            if (dot(outDir, outDir) > 0.0) {
                float2 seen = e.xy + outDir.xy * 0.55;
                light += throughput * (1 - f) * (room(outDir) * 0.34 + backdrop(seen) * 1.5);
                throughput *= f;
            }
            dir = reflect(dir, en);
            o = e + en * 0.004;
            if (throughput < 0.04) break;
        }
        float3 tint = mix(float3(1.5, 0.28, 0.40), float3(0.80, 1.15, 0.16), smoothstep(-0.6, 0.6, p.y * 0.9 + p.x * 0.3));
        float3 absorb = exp(-path * tint * (q.scene == 2 ? 0.45 : 1.0));
        color[ch] = (light * absorb)[ch];
    }
    color = mix(color, reflected, fres);
    // The bright rim.
    float rim = pow(1.0 - saturate(dot(-rd, n)), 5.0);
    color += rim * mix(float3(0.65, 1.0, 0.95), float3(0.85, 0.82, 1.0), smoothstep(-0.5, 0.6, p.y)) * 0.85;
    color += pow(saturate(dot(reflect(rd, n), normalize(float3(-0.5, 0.8, 0.55)))), 90.0) * 1.4;
    return color;
}

kernel void render(
    texture2d<float, access::write> out [[texture(0)]], constant Params &q [[buffer(0)]],
    constant float4 *pts [[buffer(1)]], uint2 id [[thread_position_in_grid]]) {
    uint2 px = uint2(id.x, id.y + uint(q.tileY));
    if (px.y >= uint(q.size)) return;
    float3 sum = float3(0);
    float yaw = q.scene == 2 ? -0.34 : -0.30, pitch = 0.10;
    float3x3 turn = float3x3(
        float3(cos(yaw), 0, -sin(yaw)), float3(0, 1, 0), float3(sin(yaw), 0, cos(yaw)));
    float3x3 tip = float3x3(
        float3(1, 0, 0), float3(0, cos(pitch), sin(pitch)), float3(0, -sin(pitch), cos(pitch)));
    for (int y = 0; y < q.aa; y++) for (int x = 0; x < q.aa; x++) {
        float2 uv = (float2(px) + (float2(x, y) + 0.5) / float(q.aa)) / float(q.size) * 2.0 - 1.0;
        uv.y = -uv.y;
        float3 ro = turn * (tip * float3(uv * 0.28, 3.2));
        float3 rd = normalize(turn * (tip * float3(uv * 0.30, -1.0)));
        ro = turn * (tip * float3(uv * 0.42, 2.6));
        float3 c = trace(ro, rd, uv, q, pts);
        // Filmic curve.
        c = (c * (2.51 * c + 0.03)) / (c * (2.43 * c + 0.59) + 0.14);
        sum += pow(saturate(c), 1.0 / 2.2);
    }
    out.write(float4(sum / float(q.aa * q.aa), 1), px);
}
