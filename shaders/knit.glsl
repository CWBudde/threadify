// knit.glsl - a band knitted in the round, after "In the round" by emty01
// (a Houdini piece). Proof of concept: the yarn of yarn.glsl on a knit
// stitch curve instead of the B-spline threads of main.glsl.
//
// Each row (course) of stitches is one periodic curve, theta = TAU per
// stitch:
//   x = KW theta / TAU - KA sin(2 theta)   along the row; backtracks at the
//                                          loop heads and the sinker loops
//   y = row height    - KB cos(theta)      head up, sinker down
//   z = KC cos(2 theta)                    legs in front, heads behind
// Rows overlap by 2 KB - KH, so the legs of one row pass in front of the
// heads of the row below and its sinker loops behind them: the rows
// interlock. The rows are wrapped around a ring (x becomes the angle), and
// in a window of each row the stitch amplitude goes to zero, so the yarn
// runs straight there, as if pulled out.
//
// The nearest curve point is found by sampling theta around the point's own
// stitch and refining twice; only the three nearest rows are searched.
// Single pass, no buffer. Defines are in params.glsl, plus:
//   KNIT_ROWS   7    rows (courses) across the band
//   KNIT_ST     28   stitches around the ring
//   UNRAVEL     1.0  how far the pulled-out window opens (0 = none)

#ifndef R_FIB
#define R_FIB 0.03
#endif
#ifndef KNIT_ROWS
#define KNIT_ROWS 7
#endif
#ifndef KNIT_ST
#define KNIT_ST 28
#endif
#ifndef UNRAVEL
#define UNRAVEL 1.0
#endif

#include "params.glsl"
#include "yarn.glsl"

#define KW    (5.4 * THREAD_R)               // stitch width
#define KH    (4.0 * THREAD_R)               // row height
#define KA    (0.20 * KW)                    // sideways swing: loops where x backtracks
#define KB    (3.3 * THREAD_R)               // head / sinker height
#define KC    (1.15 * THREAD_R)              // depth of legs against heads
#define RING  (float(KNIT_ST) * KW / TAU)    // ring radius at the yarn centre
#define BAND  (float(KNIT_ROWS) * KH)        // band width

float rowY(float j) { return (j - 0.5 * float(KNIT_ROWS - 1)) * KH; }

// Stitch amplitude of row j at ring angle phi: 1 = knitted, 0 = pulled out.
// Each row's window has its own width and breathes slowly.
float knitAmp(float j, float phi) {
    if (UNRAVEL <= 0.0) return 1.0;
    float w = UNRAVEL * (0.35 + 0.25 * sin(1.7 * j + 0.4 * gTime) + 0.12 * j / float(KNIT_ROWS));
    float a = abs(mod(phi - 2.4 + 0.2 * sin(j) + PI, TAU) - PI);   // distance to the window centre
    return smoothstep(w, w + 0.45, a);
}

// Point of row j at parameter theta, in ring-unrolled coordinates.
vec3 stitchCurve(float j, float th) {
    float x = KW * th / TAU;
    float k = knitAmp(j, x / RING);
    return vec3(x - k * KA * sin(2.0 * th), rowY(j) - k * KB * cos(th), k * KC * cos(2.0 * th));
}

// Nearest point of row j to q: (squared distance, theta).
vec2 nearestTheta(float j, vec3 q) {
    float th0 = TAU * q.x / KW;
    vec2 best = vec2(1e9, th0);
    float step = PI / 6.0;
    for (int i = ZERO; i < 13; i++) {
        float th = th0 + float(i - 6) * step;
        float d = dot2(stitchCurve(j, th) - q);
        if (d < best.x) best = vec2(d, th);
    }
    for (int r = ZERO; r < 2; r++) {
        step *= 0.3;
        float c = best.y;
        for (int i = ZERO; i < 5; i++) {
            float th = c + float(i - 2) * step;
            float d = dot2(stitchCurve(j, th) - q);
            if (d < best.x) best = vec2(d, th);
        }
    }
    return best;
}

// Ring orientation: tilted towards the camera, wobbling slowly.
mat3 ringFrame() {
    float a = 0.75 + 0.08 * sin(0.3 * gTime), b = 1.15 + 0.1 * sin(0.21 * gTime + 1.0);
    mat3 rx = mat3(1.0, 0.0, 0.0, 0.0, cos(a), sin(a), 0.0, -sin(a), cos(a));
    mat3 rz = mat3(cos(b), sin(b), 0.0, -sin(b), cos(b), 0.0, 0.0, 0.0, 1.0);
    return rz * rx;
}

mat3 gRing;

// (distance, 16 row + ply, fibre, angle around the strand)
vec4 map(vec3 p) {
    p = p * gRing;                                 // into ring space (axis y)
    float rad = length(p.xz);
    float phi = atan(p.x, p.z);
    vec3 q = vec3(phi * RING, p.y, RING - rad);    // unrolled: x around, z inwards
#ifdef FLAT
    p = p * transpose(gRing); q = vec3(p.x, p.y, -p.z); rad = RING;   // debug: the unrolled patch
#endif

    // outside the band's bounding shell: a cheap bound
    float reach = KB + THREAD_R + 0.05;
    float shell = max(abs(rad - RING) - (KC + THREAD_R + 0.05), abs(p.y) - (0.5 * BAND + reach));
#ifndef FLAT
    if (shell > 0.2) return vec4(shell, 0.0, 0.0, 0.0);
#endif

    float jc = clamp(floor(q.y / KH + 0.5 * float(KNIT_ROWS - 1) + 0.5), 0.0, float(KNIT_ROWS - 1));
    vec4 res = vec4(1e9, 0.0, 0.0, 0.0);
    float scale = 0.7 * min(1.0, rad / RING);     // unrolling stretches x by RING / rad
    for (int k = ZERO; k < 3; k++) {
        float j = jc + float(k - 1);
        if (j < 0.0 || j > float(KNIT_ROWS - 1)) continue;
        vec2 n = nearestTheta(j, q);
        float r = sqrt(n.x);
        if (r - THREAD_R > res.x / scale + 0.02) {  // too far for the yarn to matter
            res.x = min(res.x, (r - THREAD_R) * scale);
            continue;
        }
        vec3 c0 = stitchCurve(j, n.y);
        vec3 T = normalize(stitchCurve(j, n.y + 0.01) - stitchCurve(j, n.y - 0.01));
        vec3 N = normalize(cross(T, vec3(0.0, 0.0, 1.0)));
        vec3 B = cross(T, N);
        vec3 d = q - c0;
        float s = n.y * KW / TAU * 1.25 + 7.1 * j;
        vec4 y = mapYarn(vec2(dot(d, N), dot(d, B)), s);
        y.x *= scale;
        if (y.x < res.x) res = vec4(y.x, y.y + 16.0 * j, y.z, y.w);
    }
    return res;
}

// ---- shading ------------------------------------------------------------------------
vec3 calcNormal(vec3 p) {
    const vec2 e = vec2(1.0, -1.0) * 0.0004;
    return normalize(e.xyy * map(p + e.xyy).x + e.yyx * map(p + e.yyx).x
                   + e.yxy * map(p + e.yxy).x + e.xxx * map(p + e.xxx).x);
}

float calcAO(vec3 p, vec3 n) {
    float occ = 0.0, w = 1.0;
    for (int i = ZERO; i < 5; i++) {
        float h = 0.01 + 0.03 * float(i);
        occ += (h - map(p + n * h).x) * w;
        w *= 0.7;
    }
    return clamp(1.0 - 6.0 * occ, 0.0, 1.0);
}

float softShadow(vec3 ro, vec3 rd) {
    float res = 1.0, t = 0.01;
    for (int i = ZERO; i < 40 && t < 2.5; i++) {
        float h = map(ro + rd * t).x;
        res = min(res, 10.0 * h / t);
        if (res < 0.001) break;
        t += clamp(h, 0.01, 0.2);
    }
    return clamp(res, 0.0, 1.0);
}

// Rows fade from deep red at one edge of the band to off-white at the other.
vec3 rowColour(float row, float plyId) {
    float t = row / float(KNIT_ROWS - 1);
    vec3 c = mix(vec3(0.62, 0.02, 0.03), vec3(0.86, 0.36, 0.32), smoothstep(0.0, 0.55, t));
    c = mix(c, vec3(0.88, 0.84, 0.82), smoothstep(0.45, 1.0, t));
    c *= 0.88 + 0.12 * mod(plyId, 3.0);
    return srgbToLinear(c);
}

vec3 background(vec2 uv) {
    float v = 1.0 - 0.18 * dot(uv, uv);
    return srgbToLinear(vec3(0.53, 0.60, 0.66)) * v;
}

vec3 render(vec2 fragCoord) {
    vec2 uv = (2.0 * fragCoord - iResolution.xy) / iResolution.y;
    vec3 ro = vec3(0.0, 0.3, 12.0), ta = vec3(0.0, 0.0, 0.0);
    vec3 ww = normalize(ta - ro);
    vec3 uu = normalize(cross(ww, vec3(0.0, 1.0, 0.0)));
    vec3 vv = cross(uu, ww);
    vec3 rd = normalize(uv.x * uu + uv.y * vv + 2.0 * ww);
    vec3 L = normalize(vec3(-0.5, 0.7, 0.6));

    float t = 3.0;
    vec4 h = vec4(0.0);
    bool hit = false;
    for (int i = ZERO; i < 280; i++) {
        h = map(ro + rd * t);
        if (h.x < 0.0003 * t) { hit = true; break; }
        t += h.x;
        if (t > 16.0) break;
    }
    if (!hit) return background(uv);

    vec3 p = ro + rd * t;
    vec3 n = calcNormal(p);
    gCoarse = true;
    float sha = softShadow(p + n * 0.003, L);
    float ao = calcAO(p, n);
    gCoarse = false;

    float row = floor(h.y / 16.0), plyId = h.y - 16.0 * row;
    vec3 alb = rowColour(row, plyId) * (0.85 + 0.3 * hash12(vec2(h.y, h.z)));
    alb *= 0.9 + 0.1 * sin(h.w * 5.0 + h.z * 2.3);

    float dif = clamp(dot(n, L), 0.0, 1.0);
    float wrap = clamp(0.5 + 0.5 * dot(n, L), 0.0, 1.0);
    vec3 hv = normalize(L - rd);
    float spe = pow(clamp(dot(n, hv), 0.0, 1.0), 24.0) * dif * sha;
    float rim = pow(clamp(1.0 + dot(n, rd), 0.0, 1.0), 2.0);   // a hint of fuzz at the silhouette
    vec3 col = alb * (2.2 * dif * sha * vec3(1.0, 0.97, 0.93) + 0.8 * wrap * vec3(0.62, 0.7, 0.85) * ao)
             + 0.15 * spe + 0.5 * rim * ao * mix(alb, vec3(0.9), 0.4);
    return col * (0.55 + 0.45 * ao);
}

void mainImage(out vec4 fragColor, in vec2 fragCoord) {
    gTime = iTime * ANIM;
#ifdef FLAT
    gRing = mat3(1.0);
#else
    gRing = ringFrame();
#endif
    vec3 col = vec3(0.0);
    for (int j = ZERO; j < AA; j++)
        for (int i = ZERO; i < AA; i++)
            col += render(fragCoord + (vec2(i, j) + 0.5) / float(AA) - 0.5);
    col /= float(AA * AA);
    col *= EXPOSURE;
    col = col / (1.0 + col);
    col = linearToSrgb(col * 1.4);
    vec2 q = fragCoord / iResolution.xy;
    col *= 0.7 + 0.3 * pow(16.0 * q.x * q.y * (1.0 - q.x) * (1.0 - q.y), 0.15);
    fragColor = vec4(col, 1.0);
}
