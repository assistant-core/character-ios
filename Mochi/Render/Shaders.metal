// Mochi's renderer: a port of the web character's three.js materials.
//
// The plush lighting follows three.js r186 MeshPhysicalMaterial (GGX
// specular, Charlie sheen with energy compensation, clearcoat, multiscatter
// IBL) with the web build's tweaks: a fresnel fuzz and a fine grain. The
// face is painted by signed distance functions in angular coordinates on
// the head, so it stays crisp at any size.
//
// Everything outside the face shades in linear light; each pipeline tone
// maps (where three.js would) and encodes sRGB itself, so blending happens on
// display-encoded values exactly as it does in WebGL.

#include <metal_stdlib>
#include "ShaderTypes.h"
using namespace metal;

constant float PI = 3.14159265358979;
constant float RECIPROCAL_PI = 0.318309886183791;

struct Vertex {
    packed_float3 position;
    packed_float3 normal;
    packed_float3 color;
    packed_float3 faceDir;
};

// MARK: - Color

static float3 linearToSRGB(float3 c) {
    c = max(c, 0.0);
    return select(1.055 * pow(c, 1.0 / 2.4) - 0.055, c * 12.92, c <= 0.0031308);
}

/// Khronos PBR Neutral tone mapping (three.js NeutralToneMapping).
static float3 neutralToneMap(float3 color, float exposure) {
    color *= exposure;
    const float startCompression = 0.8 - 0.04;
    const float desaturation = 0.15;
    float x = min(color.r, min(color.g, color.b));
    float offset = x < 0.08 ? x - 6.25 * x * x : 0.04;
    color -= offset;
    float peak = max(color.r, max(color.g, color.b));
    if (peak < startCompression) return color;
    float d = 1.0 - startCompression;
    float newPeak = 1.0 - d * d / (peak + d - startCompression);
    color *= newPeak / peak;
    float g = 1.0 - 1.0 / (desaturation * (peak - newPeak) + 1.0);
    return mix(color, float3(newPeak), g);
}

static float hash12(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

static float glslMod(float x, float y) { return x - y * floor(x / y); }

// MARK: - Environment
//
// A procedural stand-in for three.js RoomEnvironment as PMREM-filtered at
// the web build's intensity: a softly lit room, brighter toward the ceiling,
// with the room's six emissive panels as soft lobes.

// The room three.js's RoomEnvironment renders into the environment map:
// six emissive panels around a softly lit box, captured from the origin
// (the scene sits 3.5 below it). Radiance is scaled to this renderer's
// calibration (0.73 of the emissive intensity).
struct EnvPanel {
    float3 center;
    float3 u;       // in-plane axes
    float3 v;
    float2 halfSize;
    float radiance;
};

constant EnvPanel ENV_PANELS[6] = {
    { float3(-16.116, 10.870, 8.208), float3(0, 1, 0), float3(0, 0, 1), float2(1.214, 1.369), 36.5 },
    { float3(-16.109, 14.521, -8.207), float3(0, 1, 0), float3(0, 0, 1), float2(1.212, 1.375), 36.5 },
    { float3(14.904, 8.698, -1.832), float3(0, 1, 0), float3(0, 0, 1), float2(2.132, 3.166), 12.4 },
    { float3(-0.462, 5.390, 14.520), float3(1, 0, 0), float3(0, 1, 0), float2(2.190, 2.720), 31.4 },
    { float3(3.235, 7.986, -12.541), float3(1, 0, 0), float3(0, 1, 0), float2(1.250, 1.000), 14.6 },
    { float3(0.0, 16.5, 0.0), float3(1, 0, 0), float3(0, 0, 1), float2(0.5, 0.5), 73.0 },
};

// The same panels as lobes: direction and power (radiance * solid angle).
constant float4 ENV_LOBES[6] = {
    float4(-0.764, 0.515, 0.389, 0.416),
    float4(-0.695, 0.626, -0.354, 0.315),
    float4(0.859, 0.501, -0.106, 0.956),
    float4(-0.030, 0.348, 0.937, 2.92),
    float4(0.213, 0.525, -0.824, 0.260),
    float4(0.0, 1.0, 0.0, 0.268),
};

static float envBase(float y) {
    return 0.62 + 0.8 * pow(max(y, 0.0), 2.0) - 0.15 * max(-y, 0.0);
}

/// Share of [-h, h] covered by a window of half-width w around q: a panel
/// edge blurred by a box, which keeps the panel's energy at any blur.
static float blurredSpan(float q, float h, float w) {
    return max(0.0, min(h, q + w) - max(-h, q - w)) / (2.0 * w);
}

/// Radiance seen along `dir` through a surface of `roughness`. Glossy
/// surfaces (the eyes, the sprout) see the panels as soft rectangles; rough
/// ones a smooth blur of them.
static float3 envRadiance(float3 dir, float roughness) {
    float result = envBase(dir.y);
    float spread = 0.012 + roughness * roughness * 0.9;
    float sharpness = 1.0 - smoothstep(0.3, 0.6, roughness);
    float blur = 0.035 + roughness * roughness * 0.8;
    for (int i = 0; i < 6; i++) {
        float4 lobe = ENV_LOBES[i];
        float c = dot(dir, normalize(lobe.xyz));
        float soft = lobe.w / (2.0 * PI * spread) * exp((c - 1.0) / spread);
        float sharp = 0.0;
        if (sharpness > 0.0) {
            EnvPanel panel = ENV_PANELS[i];
            float3 normal = cross(panel.u, panel.v);
            float facing = dot(dir, normal) * sign(dot(panel.center, normal));
            if (facing > 1e-3) {
                float t = abs(dot(panel.center, normal)) / facing;
                float3 offset = dir * t - panel.center;
                float w = max(blur * t, 1e-3);
                sharp = panel.radiance * blurredSpan(dot(offset, panel.u), panel.halfSize.x, w)
                    * blurredSpan(dot(offset, panel.v), panel.halfSize.y, w);
            }
        }
        result += mix(soft, sharp, sharpness);
    }
    return float3(result);
}

/// Irradiance (not divided by pi) on a surface with normal `n`. Like
/// three.js, this is pi times the roughest prefiltered radiance along the
/// normal, which is more directional than a true cosine integral: faces
/// turned down see mostly the dim floor.
static float3 envIrradiance(float3 n) {
    return PI * envRadiance(n, 1.0);
}

// MARK: - BRDFs (three.js)

static float3 F_Schlick(float3 f0, float f90, float dotVH) {
    float fresnel = exp2((-5.55473 * dotVH - 6.98316) * dotVH);
    return f0 * (1.0 - fresnel) + f90 * fresnel;
}

static float V_GGX_SmithCorrelated(float alpha, float dotNL, float dotNV) {
    float a2 = alpha * alpha;
    float gv = dotNL * sqrt(a2 + (1.0 - a2) * dotNV * dotNV);
    float gl = dotNV * sqrt(a2 + (1.0 - a2) * dotNL * dotNL);
    return 0.5 / max(gv + gl, 1e-6);
}

static float D_GGX(float alpha, float dotNH) {
    float a2 = alpha * alpha;
    float denom = dotNH * dotNH * (a2 - 1.0) + 1.0;
    return RECIPROCAL_PI * a2 / (denom * denom);
}

static float3 BRDF_GGX(float3 l, float3 v, float3 n, float3 f0, float f90, float roughness) {
    float alpha = roughness * roughness;
    float3 h = normalize(l + v);
    float dotNL = saturate(dot(n, l));
    float dotNV = saturate(dot(n, v));
    float dotNH = saturate(dot(n, h));
    float dotVH = saturate(dot(v, h));
    return F_Schlick(f0, f90, dotVH) * (V_GGX_SmithCorrelated(alpha, dotNL, dotNV) * D_GGX(alpha, dotNH));
}

static float D_Charlie(float roughness, float dotNH) {
    float alpha = roughness * roughness;
    float invAlpha = 1.0 / alpha;
    float cos2h = dotNH * dotNH;
    float sin2h = max(1.0 - cos2h, 0.0078125);
    return (2.0 + invAlpha) * pow(sin2h, invAlpha * 0.5) / (2.0 * PI);
}

static float V_Neubelt(float dotNV, float dotNL) {
    return saturate(1.0 / (4.0 * (dotNL + dotNV - dotNL * dotNV)));
}

static float3 BRDF_Sheen(float3 l, float3 v, float3 n, float3 sheenColor, float sheenRoughness) {
    float3 h = normalize(l + v);
    float dotNL = saturate(dot(n, l));
    float dotNV = saturate(dot(n, v));
    float dotNH = saturate(dot(n, h));
    return sheenColor * (D_Charlie(sheenRoughness, dotNH) * V_Neubelt(dotNV, dotNL));
}

static float2 DFGApprox(float3 n, float3 v, float roughness) {
    float dotNV = saturate(dot(n, v));
    const float4 c0 = float4(-1, -0.0275, -0.572, 0.022);
    const float4 c1 = float4(1, 0.0425, 1.04, -0.04);
    float4 r = roughness * c0 + c1;
    float a004 = min(r.x * r.x, exp2(-9.28 * dotNV)) * r.x + r.y;
    return float2(-1.04, 1.04) * a004 + r.zw;
}

static float IBLSheenBRDF(float3 n, float3 v, float roughness) {
    float dotNV = saturate(dot(n, v));
    float r2 = roughness * roughness;
    float rInv = 1.0 / (roughness + 0.1);
    float a = -1.9362 + 1.0678 * roughness + 0.4573 * r2 - 0.8469 * rInv;
    float b = -0.6014 + 0.5538 * roughness - 0.4670 * r2 - 0.1255 * rInv;
    return saturate(exp(a * dotNV + b));
}

static float max3(float3 v) { return max(v.x, max(v.y, v.z)); }

// MARK: - Face

constant float2 EYE_R = float2(0.148, 0.192);
constant float2 EYE_C = float2(0.335, -0.06);
constant float MOUTH_Y = -0.3;
constant float NOSE_Y = -0.215;

static float sdEllipse(float2 p, float2 r) {
    // Cheap ellipse distance (exact on the boundary, good near it).
    float k0 = length(p / r);
    float k1 = length(p / (r * r));
    float d = k0 * (k0 - 1.0) / max(k1, 1e-6);
    // Far off-axis it collapses for very flat ellipses (a closed eye),
    // inking arcs across the face. The ellipse lies inside its bounding box,
    // so the box distance is a lower bound that repairs it.
    float2 b = abs(p) - r;
    float box = length(max(b, 0.0)) + min(max(b.x, b.y), 0.0);
    return max(d, box);
}

static float sdSegment(float2 p, float2 a, float2 b, thread float &h) {
    float2 pa = p - a;
    float2 ba = b - a;
    h = clamp(dot(pa, ba) / dot(ba, ba), 0.0, 1.0);
    return length(pa - ba * h);
}

static float sdHeart(float2 p) {
    p.x = abs(p.x);
    if (p.y + p.x > 1.0) return sqrt(dot(p - float2(0.25, 0.75), p - float2(0.25, 0.75))) - sqrt(2.0) / 4.0;
    float2 a = p - float2(0.0, 1.0);
    float2 b = p - 0.5 * max(p.x + p.y, 0.0);
    return sqrt(min(dot(a, a), dot(b, b))) * sign(p.x - p.y);
}

static float fill(float d) {
    float w = max(fwidth(d), 1e-5);
    return clamp(0.5 - d / w, 0.0, 1.0);
}

static float4 over(float4 dst, float3 src, float a) {
    return float4(dst.rgb * (1.0 - a) + src * a, dst.a * (1.0 - a) + a);
}

struct EyeShape {
    float d;    // signed distance of the visible eye
    float2 e;   // eye-normalized coordinates (full open radius)
    float open;
};

// Lid shape; side = -1 left, 1 right (inner side faces the nose).
static EyeShape eyeShape(float2 q, float4 lid, float side, float scale) {
    float2 R = EYE_R * scale;
    float open = clamp(lid.x, 0.0, 1.0);
    // The lids meet a little below the middle, on a soft "u" curve.
    float2 c = float2(0.0, -R.y * 0.3 * (1.0 - open));
    float2 p = q - c;
    p.y -= (1.0 - open) * 0.32 * R.y * (p.x * p.x) / (R.x * R.x);
    float d = sdEllipse(p, float2(R.x * (1.0 + 0.05 * (1.0 - open)), max(R.y * open, 0.0045)));
    // Smiling eyes: carve a large circle from below -> "^" crescent.
    float happy = clamp(lid.y, 0.0, 1.0);
    if (happy > 0.001) {
        float dc = length(q - float2(0.0, -R.y * (2.25 - 1.45 * happy))) - R.y * 1.75;
        d = max(d, -dc);
    }
    float angry = clamp(lid.z, 0.0, 1.0);
    if (angry > 0.001) {
        float2 n = normalize(float2(-side * 0.6, 1.0));
        d = max(d, dot(q, n) - R.y * (1.05 - 0.8 * angry));
    }
    float sad = clamp(lid.w, 0.0, 1.0);
    if (sad > 0.001) {
        float2 n = normalize(float2(side * 0.65, 1.0));
        d = max(d, dot(q, n) - R.y * (1.05 - 0.75 * sad));
    }
    EyeShape s;
    s.d = d;
    s.e = q / R;
    s.open = open;
    return s;
}

static float3 irisColor(float2 e, float2 gaze, float pupil, constant FaceUniforms &f) {
    float2 d = (e - gaze) * float2(1.0, 0.93);
    float r = length(d);
    float aa = fwidth(r) * 1.5;
    // Iris: deep at the top under the lid, luminous toward the bottom.
    float vertical = smoothstep(0.65, -0.8, d.y);
    float3 iris = mix(f.irisDeep.rgb, f.irisLight.rgb, vertical);
    float angle = atan2(d.y, d.x);
    float fibers = sin(angle * 23.0 + sin(angle * 7.0) * 1.3) * 0.5 + 0.5;
    iris *= 0.9 + 0.14 * fibers * smoothstep(0.28, 0.72, r);
    // Bright caustic band on the far side of the light.
    iris += f.irisLight.rgb * 0.55 * smoothstep(0.2, 0.0, abs(r - 0.6) - 0.06) * smoothstep(-0.05, -0.75, d.y);
    float3 col = mix(f.ink.rgb, iris, smoothstep(0.86 + aa, 0.8 - aa, r));
    // Pupil.
    float pr = 0.37 * pupil;
    col = mix(col, f.ink.rgb * 0.55, smoothstep(pr + aa, pr - aa, r));
    // Shadow of the upper lid and lashes.
    col = mix(col, f.ink.rgb * 0.85, smoothstep(0.3, 1.0, e.y) * 0.45);
    return col;
}

// Glints are fixed to the eye (they reflect the room), not to the gaze.
static float glints(float2 e, float hearts, float time) {
    float big = sdEllipse((e - float2(-0.36, 0.38)) * float2x2(float2(0.92, 0.38), float2(-0.38, 0.92)), float2(0.27, 0.21));
    float small = length(e - float2(0.36, -0.42)) - 0.11;
    float tiny = length(e - float2(-0.05, 0.6)) - 0.055;
    float g = fill(min(big, small)) + fill(tiny) * 0.85;
    // Loving: the big glint becomes a heart.
    if (hearts > 0.001) {
        float size = 0.5;
        float h = sdHeart((e - float2(-0.12, 0.08)) / size + float2(0.0, 0.55)) * size;
        g = mix(g, max(fill(h), fill(small)), hearts);
    }
    // A slow twinkle on the small glint.
    float star = abs(e.x - 0.36) * abs(e.y + 0.42);
    g += fill((star - 0.0018) * 400.0) * (0.5 + 0.5 * sin(time * 2.1)) * 0.6 * step(length(e - float2(0.36, -0.42)), 0.32);
    return clamp(g, 0.0, 1.0);
}

static float lashTick(float2 q, float side, float scale, float open) {
    float2 R = EYE_R * scale;
    float a = 0.55;
    float2 c = float2(0.0, -R.y * 0.3 * (1.0 - open));
    float2 base = c + float2(side * R.x * cos(a) * 1.02, R.y * max(open, 0.04) * sin(a));
    float2 tip = base + float2(side * 0.048, 0.03 + 0.012 * open) * scale;
    float h;
    float d = sdSegment(q, base, tip, h);
    return d - mix(0.0115, 0.0035, h) * scale;
}

static float brow(float2 p, float side, float raise, float tilt, float scale) {
    float2 q = p - float2(0.0, EYE_R.y * scale + 0.068 + 0.05 * raise);
    q.y += side * 0.5 * tilt * q.x;
    q.y += 2.2 * q.x * q.x;
    return length(float2(max(abs(q.x) - 0.045, 0.0), q.y)) - 0.0105;
}

struct Face {
    float4 color;   // premultiplied
    float gloss;    // eyes: wet, glassy
    float height;   // eye dome, for the bump
};

static Face faceLayer(float3 dir, constant FaceUniforms &u) {
    float2 p = float2(atan2(dir.x, dir.z), asin(clamp(dir.y, -1.0, 1.0)));
    float scale = u.eyeMisc.x;
    float2 gaze = u.eyeMisc.yz;
    float time = u.faceFx.z;
    Face f;
    f.color = float4(0.0);
    f.gloss = 0.0;
    f.height = 0.0;

    // Blush: soft cheeks, with little strokes when it's strong.
    float blush = u.mouthMisc.y;
    for (int s = 0; s < 2; s++) {
        float side = s == 0 ? -1.0 : 1.0;
        float2 c = float2(side * 0.53, -0.255);
        float2 bq = (p - c) * float2(1.0, 1.55);
        float b = 1.0 - smoothstep(0.0, 0.13, length(bq));
        f.color = over(f.color, u.blushColor.rgb, b * b * (0.42 + 0.45 * blush));
        if (blush > 0.55) {
            float strokes = 1e3;
            for (int k = -1; k <= 1; k++) {
                float2 o = c + float2(float(k) * 0.034, 0.0);
                float h;
                strokes = min(strokes, sdSegment(p, o + float2(0.012, 0.016), o + float2(-0.008, -0.016), h) - 0.0042);
            }
            f.color = over(f.color, u.blushColor.rgb * 0.82, fill(strokes) * smoothstep(0.55, 0.85, blush) * 0.85);
        }
    }

    for (int s = 0; s < 2; s++) {
        float side = s == 0 ? -1.0 : 1.0;
        float4 lid = s == 0 ? u.eyeL : u.eyeR;
        float2 center = float2(side * EYE_C.x, EYE_C.y);
        float2 q = p - center - gaze * float2(0.022, 0.016);
        EyeShape eye = eyeShape(q, lid, side, scale);

        // Ink rim, heavier along the top lid like a lash line.
        float lash = 0.0055 + 0.0105 * smoothstep(-0.25, 0.85, eye.e.y);
        float rim = min(eye.d - lash, lashTick(q, side, scale, eye.open));
        f.color = over(f.color, u.ink.rgb, fill(rim));

        float inside = fill(eye.d + 0.002);
        float3 col = irisColor(eye.e, gaze * float2(0.24, 0.2), u.mouthMisc.w, u);
        float glint = glints(eye.e, u.faceFx.x, time) * smoothstep(0.35, 0.75, eye.open) * (1.0 - clamp(lid.y, 0.0, 1.0));
        col = mix(col, float3(1.0), glint);
        f.color = over(f.color, col, inside);
        f.gloss = max(f.gloss, inside);
        float r2 = clamp(dot(eye.e, eye.e), 0.0, 1.0);
        f.height = max(f.height, (1.0 - r2) * (1.0 - r2) * inside);

        // Tears welling along the lower lid.
        float tears = u.faceFx.y;
        if (tears > 0.001) {
            float2 tq = q - float2(side * EYE_R.x * 0.25 * scale, -EYE_R.y * 0.82 * scale);
            float pool = sdEllipse(tq, float2(EYE_R.x * 0.95 * scale, 0.014 + 0.012 * tears));
            float drop = length((q - float2(side * EYE_R.x * 0.8 * scale, -EYE_R.y * scale - 0.03 - 0.06 * fract(time * 0.45))) * float2(1.0, 0.75)) - 0.013;
            float t = min(pool, drop);
            f.color = over(f.color, float3(0.78, 0.92, 1.0), fill(t) * tears * 0.8);
            f.gloss = max(f.gloss, fill(t) * tears);
        }

        float raise = u.eyeMisc.w;
        float tilt = u.mouthMisc.z;
        float ba = fill(brow(p - center - gaze * float2(0.008, 0.006), side, raise, tilt, scale));
        ba *= smoothstep(0.1, 0.4, max(abs(raise), abs(tilt)));
        f.color = over(f.color, u.ink.rgb, ba * 0.9);
    }

    // Nose: a tiny rounded triangle.
    float2 np = p - float2(0.0, NOSE_Y);
    float nose = sdEllipse(np * float2(1.0, 1.0 + 0.9 * smoothstep(-0.01, 0.02, -np.y)), float2(0.022, 0.0135));
    f.color = over(f.color, u.nose.rgb, fill(nose));
    f.color = over(f.color, float3(1.0), fill(length(np - float2(-0.007, 0.004)) - 0.0045) * 0.7);

    // Mouth.
    float open = u.mouth.x;
    float spread = u.mouth.y;
    float teeth = u.mouth.z;
    float smile = u.mouth.w;
    float skew = u.mouthMisc.x;
    float2 q = p - float2(skew * 0.012, MOUTH_Y);
    float w = 0.068 * (1.0 + 0.3 * spread) * (1.0 - 0.1 * open) + 0.01 * max(smile, 0.0);
    w = max(w, 0.03);
    float h = 0.0072 + 0.095 * open * (1.0 - 0.2 * max(spread, 0.0)) + 0.012 * max(-spread, 0.0) * open + 0.012 * teeth;
    float uu = clamp(q.x / w, -1.4, 1.4);
    q.y -= smile * 0.03 * uu * uu * (1.0 - 0.45 * open) + skew * 0.013 * uu;
    // Open smiles flatten the top lip into a "D".
    if (q.y > 0.0) q.y *= 1.0 + max(smile, 0.0) * 1.1 * smoothstep(0.05, 0.5, open);
    float stadium = length(float2(max(abs(q.x) - (w - h), 0.0), q.y)) - h;
    float ellipse = sdEllipse(q, float2(w, h));
    float dm = mix(stadium, ellipse, smoothstep(0.08, 0.45, open));
    float am = fill(dm);
    float inside = smoothstep(0.02, 0.12, open + teeth * 0.5);
    float rim = fill(dm + 0.0055);
    float3 mouth = mix(u.ink.rgb, u.mouthInside.rgb, inside * rim);
    float dt = length((q - float2(0.0, -h * 0.95)) * float2(0.8, 1.2)) - h * 0.8;
    mouth = mix(mouth, u.tongue.rgb, fill(dt) * rim * smoothstep(0.15, 0.38, open));
    float teethAmount = max(teeth, smoothstep(0.35, 0.8, open) * 0.4);
    float dTeeth = max(dm + 0.0055, (h * (1.0 - 0.42 * teethAmount)) - q.y);
    mouth = mix(mouth, float3(1.0, 0.99, 0.98), fill(dTeeth) * smoothstep(0.08, 0.3, teethAmount) * inside);
    f.color = over(f.color, mouth, am);
    f.gloss = max(f.gloss, am * inside * 0.35);
    return f;
}

// MARK: - Plush grain

static float grainHash(float3 p) {
    p = fract(p * 0.3183099 + 0.1);
    p *= 17.0;
    return fract(p.x * p.y * p.z * (p.x + p.y + p.z));
}

static float grainNoise(float3 x) {
    float3 i = floor(x);
    float3 f = fract(x);
    f = f * f * (3.0 - 2.0 * f);
    return mix(mix(mix(grainHash(i), grainHash(i + float3(1, 0, 0)), f.x), mix(grainHash(i + float3(0, 1, 0)), grainHash(i + float3(1, 1, 0)), f.x), f.y),
               mix(mix(grainHash(i + float3(0, 0, 1)), grainHash(i + float3(1, 0, 1)), f.x), mix(grainHash(i + float3(0, 1, 1)), grainHash(i + float3(1, 1, 1)), f.x), f.y), f.z);
}

/// Bumps `normal` by the screen-space gradient of `height` (three.js perturbNormalArb).
static float3 bump(float3 normal, float3 position, float height) {
    float3 dpdx = dfdx(position);
    float3 dpdy = dfdy(position);
    float3 r1 = cross(dpdy, normal);
    float3 r2 = cross(normal, dpdx);
    float det = dot(dpdx, r1);
    float3 grad = sign(det) * (dfdx(height) * r1 + dfdy(height) * r2);
    return normalize(abs(det) * normal - grad);
}

// MARK: - Lit meshes

struct LitOut {
    float4 position [[position]];
    float3 worldPosition;
    float3 normal;
    float3 color;
    float3 faceDir;
    float3 objectPosition;
};

vertex LitOut litVertex(uint vid [[vertex_id]],
                        const device Vertex *vertices [[buffer(0)]],
                        constant FrameUniforms &frame [[buffer(1)]],
                        constant DrawUniforms &draw [[buffer(2)]]) {
    Vertex v = vertices[vid];
    float4 world = draw.model * float4(float3(v.position), 1.0);
    LitOut out;
    out.position = frame.viewProjection * world;
    out.worldPosition = world.xyz;
    out.normal = (draw.normalMatrix * float4(float3(v.normal), 0.0)).xyz;
    out.color = float3(v.color) * draw.color.rgb;
    out.faceDir = float3(v.faceDir);
    out.objectPosition = float3(v.position);
    return out;
}

fragment float4 litFragment(LitOut in [[stage_in]], bool frontFacing [[front_facing]],
                            constant FrameUniforms &frame [[buffer(1)]],
                            constant DrawUniforms &draw [[buffer(2)]],
                            constant FaceUniforms &face [[buffer(3)]]) {
    bool hasFace = draw.flags.x > 0.5;
    bool plush = draw.flags.y > 0.5;
    float3 diffuseColor = in.color;
    float roughness = draw.color.w;
    float3 sheenColor = draw.sheen.rgb;
    float sheenRoughness = max(draw.sheen.w, 0.07);
    float clearcoat = draw.emissive.w;
    float clearcoatRoughness = draw.flags.z;

    float3 normal = normalize(in.normal);
    if (!frontFacing) normal = -normal;
    float3 geometryNormal = normal;
    float3 viewDir = normalize(frame.cameraPosition.xyz - in.worldPosition);

    // Face paint.
    float4 faceColor = float4(0.0);
    float faceGloss = 0.0;
    float faceHeight = 0.0;
    if (hasFace) {
        float facing = smoothstep(0.0, 0.3, in.faceDir.z);
        if (facing > 0.0) {
            Face f = faceLayer(normalize(in.faceDir), face);
            faceColor = f.color * facing;
            faceGloss = f.gloss * facing;
            faceHeight = f.height * facing;
        }
        diffuseColor = diffuseColor * (1.0 - faceColor.a) + faceColor.rgb;
        roughness = mix(roughness, 0.22, faceColor.a);
    }

    if (plush) {
        // Fine plush grain: two octaves of noise bumped into the normal,
        // faded out where it would shimmer (far away or on the face paint).
        float3 gp = in.objectPosition * 150.0;
        float grainFade = 1.0 - smoothstep(0.35, 0.9, length(fwidth(gp)));
        float g = (grainNoise(gp) * 0.65 + grainNoise(gp * 2.7) * 0.35) * frame.fuzz.w * grainFade * (1.0 - faceColor.a);
        normal = bump(normal, in.worldPosition, g);
    }
    if (hasFace) {
        // Eye domes: bump the normal so the glass catches the room.
        normal = bump(normal, in.worldPosition, faceHeight * 0.022);
    }
    float3 clearcoatNormal = normalize(mix(geometryNormal, normal, faceGloss));
    if (hasFace) {
        clearcoat = faceGloss;
        clearcoatRoughness = mix(clearcoatRoughness, 0.16, faceGloss);
        sheenColor *= 1.0 - faceColor.a;
    }
    // Rough out the specular where normals change fast (three.js geometryRoughness).
    float3 dxy = max(abs(dfdx(geometryNormal)), abs(dfdy(geometryNormal)));
    float geometryRoughness = max3(dxy);
    roughness = min(max(roughness, 0.0525) + geometryRoughness, 1.0);
    clearcoatRoughness = min(max(clearcoatRoughness, 0.0525) + geometryRoughness, 1.0);

    // Lighting as in three.js r186 MeshPhysicalMaterial.
    const float3 f0 = float3(0.04);
    float sheenMax = max3(sheenColor);
    float sheenAlbedoV = IBLSheenBRDF(normal, viewDir, sheenRoughness);
    float2 fab = DFGApprox(normal, viewDir, roughness);
    float Ess = fab.x + fab.y;
    float3 multiScatterCompensation = 1.0 + f0 * (1.0 / Ess - 1.0);

    float3 directDiffuse = 0.0;
    float3 directSpecular = 0.0;
    float3 sheenDirect = 0.0;
    float3 clearcoatDirect = 0.0;
    for (int i = 0; i < 3; i++) {
        float3 l = normalize(frame.lightDirection[i].xyz);
        float3 lightColor = frame.lightColor[i].rgb;
        // Plain Lambert: the web build's wrapped-diffuse patch never matched
        // three.js r186, so its tuned look has none.
        float3 irradiance = saturate(dot(normal, l)) * lightColor;
        if (clearcoat > 0.0) {
            float ccNL = saturate(dot(clearcoatNormal, l));
            clearcoatDirect += ccNL * lightColor * BRDF_GGX(l, viewDir, clearcoatNormal, f0, 1.0, clearcoatRoughness);
        }
        sheenDirect += irradiance * BRDF_Sheen(l, viewDir, normal, sheenColor, sheenRoughness);
        // Light the sheen layer reflects never reaches the fur below; near
        // the terminator that is most of it.
        irradiance *= 1.0 - sheenMax * max(sheenAlbedoV, IBLSheenBRDF(normal, l, sheenRoughness));
        directSpecular += irradiance * BRDF_GGX(l, viewDir, normal, f0, 1.0, roughness) * multiScatterCompensation;
        float3 F = F_Schlick(f0, 1.0, saturate(dot(viewDir, normalize(l + viewDir))));
        directDiffuse += irradiance * RECIPROCAL_PI * diffuseColor * (1.0 - F);
    }

    // Indirect: hemisphere light plus the room environment.
    float envIntensity = frame.params.x;
    float sheenEnergy = 1.0 - sheenMax * sheenAlbedoV;
    float3 FssEss = f0 * fab.x + fab.y;
    float Ems = 1.0 - Ess;
    float3 Favg = f0 + (1.0 - f0) * 0.047619;
    float3 multiScatter = FssEss * Favg / (1.0 - Ems * Favg) * Ems;
    float3 diffuseShare = diffuseColor * (1.0 - FssEss - multiScatter);

    float hemiWeight = 0.5 * dot(normal, float3(0, 1, 0)) + 0.5;
    float3 hemiIrradiance = mix(frame.hemiGround.rgb, frame.hemiSky.rgb, hemiWeight);
    float3 indirectDiffuse = hemiIrradiance * RECIPROCAL_PI * diffuseShare * sheenEnergy;
    float3 sheenIndirect = hemiIrradiance * sheenColor * sheenAlbedoV * RECIPROCAL_PI;

    float3 iblIrradiance = envIrradiance(normal) * envIntensity;
    float3 reflected = normalize(mix(reflect(-viewDir, normal), normal, pow(roughness, 4.0)));
    float3 radiance = envRadiance(reflected, roughness) * envIntensity;
    float3 cosineWeightedIrradiance = iblIrradiance * RECIPROCAL_PI;
    sheenIndirect += iblIrradiance * sheenColor * sheenAlbedoV * RECIPROCAL_PI;
    float3 indirectSpecular = (radiance * FssEss + multiScatter * cosineWeightedIrradiance) * sheenEnergy;
    indirectDiffuse += diffuseShare * cosineWeightedIrradiance * sheenEnergy;

    float3 clearcoatIndirect = 0.0;
    if (clearcoat > 0.0) {
        float3 ccReflected = normalize(mix(reflect(-viewDir, clearcoatNormal), clearcoatNormal, pow(clearcoatRoughness, 4.0)));
        float3 ccRadiance = envRadiance(ccReflected, clearcoatRoughness) * envIntensity;
        float2 ccFab = DFGApprox(clearcoatNormal, viewDir, clearcoatRoughness);
        clearcoatIndirect = ccRadiance * (f0 * ccFab.x + ccFab.y);
    }

    if (plush) {
        float fuzzAmount = pow(1.0 - saturate(dot(normal, viewDir)), 2.4);
        indirectDiffuse += frame.fuzz.rgb * fuzzAmount * 0.55 * (1.0 - faceGloss);
    }

    float3 outgoing = directDiffuse + indirectDiffuse + directSpecular + indirectSpecular + draw.emissive.rgb
        + sheenDirect + sheenIndirect;
    if (clearcoat > 0.0) {
        float3 Fcc = F_Schlick(f0, 1.0, saturate(dot(clearcoatNormal, viewDir)));
        outgoing = outgoing * (1.0 - clearcoat * Fcc) + (clearcoatDirect + clearcoatIndirect) * clearcoat;
    }
    return float4(linearToSRGB(neutralToneMap(outgoing, frame.params.y)), 1.0);
}

// MARK: - Backdrop

struct BackdropOut {
    float4 position [[position]];
    float2 uv;
};

vertex BackdropOut backdropVertex(uint vid [[vertex_id]]) {
    const float2 corners[3] = { float2(-1, -1), float2(3, -1), float2(-1, 3) };
    BackdropOut out;
    out.position = float4(corners[vid], 1.0, 1.0);
    out.uv = corners[vid] * 0.5 + 0.5;
    return out;
}

fragment float4 backdropFragment(BackdropOut in [[stage_in]], constant BackdropUniforms &u [[buffer(0)]]) {
    float aspect = u.resolution.x / u.resolution.y;
    float2 uv = in.uv;
    float time = u.center.w;
    float3 col = mix(u.bottom.rgb, u.top.rgb, smoothstep(0.05, 1.0, uv.y));
    // Halo behind the character and a warm bloom low on one side.
    float2 c = (uv - u.center.xy) * float2(aspect, 1.0);
    col = mix(col, u.glow.rgb, exp(-dot(c, c) * 3.2) * 0.55);
    float2 c2 = (uv - float2(0.88, 0.12)) * float2(aspect, 1.0);
    col = mix(col, u.glow2.rgb, exp(-dot(c2, c2) * 4.0) * 0.45);
    float2 c3 = (uv - float2(0.1, 0.85)) * float2(aspect, 1.0);
    col = mix(col, u.glow2.rgb, exp(-dot(c3, c3) * 6.0) * 0.18);
    // A soft pool of light on the floor under the character.
    float2 f = (uv - float2(u.center.x, u.center.y - 0.26)) * float2(aspect * 0.9, 3.6);
    col = mix(col, u.floorColor.rgb, exp(-dot(f, f) * 2.2) * 0.5);

    if (u.center.z > 0.0) {
        float2 grid = uv * float2(aspect, 1.0) * 60.0;
        float2 cell = floor(grid);
        float h = hash12(cell);
        if (h > 0.965) {
            float2 pos = cell + 0.5 + (float2(hash12(cell + 1.3), hash12(cell + 7.1)) - 0.5) * 0.7;
            float d = length(grid - pos);
            float twinkle = 0.55 + 0.45 * sin(time * (0.6 + h * 2.0) + h * 40.0);
            float star = smoothstep(0.12 + 0.1 * fract(h * 13.0), 0.0, d) * twinkle;
            col += float3(0.85, 0.9, 1.0) * star * u.center.z * smoothstep(0.2, 0.9, uv.y) * 0.8;
        }
    }

    float vignette = smoothstep(0.35, 1.25, length((uv - float2(0.5, 0.52)) * float2(aspect, 1.0)));
    col *= 1.0 - vignette * 0.22;
    float3 display = linearToSRGB(col);
    // Dither in display space to hide banding in the long gradients.
    display += (hash12(in.position.xy + fract(time)) - 0.5) / 255.0;
    return float4(display, 1.0);
}

// MARK: - Particles (floating motes)

struct ParticleOut {
    float4 position [[position]];
    float pointSize [[point_size]];
    float seed;
    float fade;
};

vertex ParticleOut particleVertex(uint vid [[vertex_id]],
                                  const device float4 *particles [[buffer(0)]],
                                  constant FrameUniforms &frame [[buffer(1)]],
                                  constant ParticleUniforms &u [[buffer(2)]]) {
    float4 data = particles[vid];
    float3 p = data.xyz;
    float seed = data.w;
    float time = u.params.x;
    float height = u.params.z;
    float speed = 0.04 + seed * 0.06;
    p.y = glslMod(p.y + time * speed + seed * 10.0, height) - height * 0.45;
    p.x += sin(time * 0.3 + seed * 30.0) * 0.12;
    p.z += cos(time * 0.25 + seed * 20.0) * 0.08;
    ParticleOut out;
    out.position = frame.viewProjection * float4(p, 1.0);
    float depth = max(dot(p - frame.cameraPosition.xyz, frame.cameraForward.xyz), 0.1);
    float size = mix(6.0, 22.0, pow(fract(seed * 7.31), 2.0));
    out.pointSize = size * u.params.y * (3.0 / depth);
    out.seed = seed;
    // Fade in and out at the ends of the loop.
    float y01 = (p.y + height * 0.45) / height;
    out.fade = smoothstep(0.0, 0.15, y01) * smoothstep(1.0, 0.7, y01);
    return out;
}

fragment float4 particleFragment(ParticleOut in [[stage_in]], float2 pointCoord [[point_coord]],
                                 constant ParticleUniforms &u [[buffer(2)]]) {
    float2 q = pointCoord * 2.0 - 1.0;
    float r = length(q);
    float disc = smoothstep(1.0, 0.0, r);
    disc = disc * disc;
    float time = u.params.x;
    float twinkle = 0.6 + 0.4 * sin(time * (1.0 + in.seed * 2.0) + in.seed * 50.0);
    float3 col = mix(u.colorA.rgb, u.colorB.rgb, fract(in.seed * 3.7));
    return float4(linearToSRGB(col), disc * u.colorA.w * twinkle * in.fade);
}

// MARK: - Flat quads: contact shadow and sprout halo

struct FlatOut {
    float4 position [[position]];
    float2 uv;
};

vertex FlatOut flatVertex(uint vid [[vertex_id]],
                          constant FrameUniforms &frame [[buffer(1)]],
                          constant FlatUniforms &u [[buffer(2)]]) {
    const float2 corners[4] = { float2(-0.5, -0.5), float2(0.5, -0.5), float2(-0.5, 0.5), float2(0.5, 0.5) };
    float2 corner = corners[vid];
    float3 world;
    if (u.params.x < 0.5) {
        // Shadow: a plane in the model's xy, laid flat by the model matrix.
        world = (u.model * float4(corner, 0.0, 1.0)).xyz;
    } else {
        // Halo: a camera-facing sprite at the model's origin, model x scale as size.
        float3 center = u.model[3].xyz;
        float size = length(u.model[0].xyz);
        world = center + (frame.cameraRight.xyz * corner.x + frame.cameraUp.xyz * corner.y) * size;
    }
    FlatOut out;
    out.position = frame.viewProjection * float4(world, 1.0);
    out.uv = corner * 2.0;
    return out;
}

/// The web build's radial canvas gradients: alpha at distance `r` (0 centre, 1 edge).
static float radialStops(float r, float mid, float midAlpha) {
    r = saturate(r);
    return r < mid ? mix(1.0, midAlpha, r / mid) : mix(midAlpha, 0.0, (r - mid) / (1.0 - mid));
}

fragment float4 flatFragment(FlatOut in [[stage_in]],
                             constant FrameUniforms &frame [[buffer(1)]],
                             constant FlatUniforms &u [[buffer(2)]]) {
    float3 color = linearToSRGB(neutralToneMap(u.color.rgb, frame.params.y));
    if (u.params.x < 0.5) {
        // Elliptical shadow: the gradient circle squashed vertically.
        float r = length(float2(in.uv.x, in.uv.y / u.params.y));
        return float4(color, radialStops(r, 0.3, 0.6) * u.color.w);
    }
    float r = length(in.uv);
    float alpha = radialStops(r, 0.25, 0.45) * u.color.w;
    // Additive: premultiply here, blend ONE + ONE.
    return float4(color * alpha, 0.0);
}
