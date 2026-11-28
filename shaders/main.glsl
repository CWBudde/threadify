// Threadify - a yarn made of twisted strands, after Houdini's Labs Threadify.
//
// Every thread follows a centre curve: a quadratic B-spline through a control
// polygon, one quadratic Bezier per span. WEAVE=1 weaves N_WEAVE warp and
// N_WEAVE weft threads over and under each other; WEAVE=0 is one thread
// that makes a loose loop. A point is expressed in tube coordinates of its
// nearest curve point: arc length s along the curve and a cross-section
// (y, z) in a frame that follows the tangent.
//
// The yarn itself is recursive, one level per strand size:
//   ply    N_PLY plies twist around the centre curve
//   fibre  each ply is a core fibre plus a ring of N_FIB fibres
//   fibril (LEVELS=3) each fibre is a ring of N_SUB fibrils
// Every level twists against the one above it, which is what reads as yarn.
// Each level uses the same trick: rotate the cross-section by an angle that
// grows along s, fold it into angular sectors and take the strand in the
// nearest two sectors. Twisting space is not distance-preserving, so the
// distance is scaled by the Lipschitz bound of every level.
//
// Fuzz (FUZZ) is a soft halo of loose fibres: a translucent shell around the
// yarn whose density the primary ray integrates on its way through. Discrete
// stray hairs (HAIRS, off by default) are short Bezier arcs that leave the
// surface, one cell of hairs per HAIR_STEP of arc length.
//// Buffer A (spans.glsl) evaluates the centre curves once per frame; this
// pass reads the spans from it. Defines are in params.glsl.

#bufferA "spans.glsl"
#include "params.glsl"
#include "curve.glsl"

bool gCoarse = false;  // shadow and AO lookups: no fibrils, no hairs
int gMask = -1;        // spans map() looks at (bit i = span i)
// Nearest centre curve point of the last map() call, for the fuzz halo: its
// distance, the point, its tube frame (tangent, normal, binormal), the arc
// length there and the thread.
float gNearR;
vec3 gNearP, gNearT, gNearN, gNearB;
float gNearS, gNearTh;
mat2 gSpin;            // rot(-0.6 gTime): hairs and fuzz turn with the yarn's spin

// Closest point on a quadratic Bezier: (distance, t). After Inigo Quilez.
vec2 sdBezier(vec3 pos, vec3 A, vec3 B, vec3 C) {
    vec3 a = B - A;
    vec3 b = A - 2.0 * B + C;
    vec3 c = a * 2.0;
    vec3 d = A - pos;
    float kk = 1.0 / max(dot(b, b), 1e-8);
    float kx = kk * dot(a, b);
    float ky = kk * (2.0 * dot(a, a) + dot(d, b)) / 3.0;
    float kz = kk * dot(d, a);
    float p = ky - kx * kx;
    float q = kx * (2.0 * kx * kx - 3.0 * ky) + kz;
    float h = q * q + 4.0 * p * p * p;
    vec2 res;
    if (h >= 0.0) {
        h = sqrt(h);
        vec2 x = (vec2(h, -h) - q) / 2.0;
        vec2 uv = sign(x) * pow(abs(x), vec2(1.0 / 3.0));
        float t = clamp(uv.x + uv.y - kx, 0.0, 1.0);
        res = vec2(dot2(d + (c + b * t) * t), t);
    } else {
        float z = sqrt(-p);
        float v = acos(q / (p * z * 2.0)) / 3.0;
        float m = cos(v);
        float n = sin(v) * 1.732050808;
        vec2 t = clamp(vec2(m + m, -n - m) * z - kx, 0.0, 1.0);
        float dx = dot2(d + (c + b * t.x) * t.x);
        float dy = dot2(d + (c + b * t.y) * t.y);
        res = dx < dy ? vec2(dx, t.x) : vec2(dy, t.y);
    }
    return vec2(sqrt(res.x), res.y);
}

// ---- spans (from Buffer A) ------------------------------------------------------
vec4 spanTexel(int i, int k) { return texelFetch(iChannel0, ivec2(k, i), 0); }

// Lower bound of the distance from p to span i: the larger of the bounding
// sphere and the chord minus the bulge.
float spanBound(vec3 p, int i) {
    vec4 bound = spanTexel(i, 3), c = spanTexel(i, 2);
    return max(length(p - bound.xyz) - bound.w, sdSegment(p, spanTexel(i, 0).xyz, c.xyz) - c.w);
}

// Distance between the segments p1 + u d1 and p2 + v d2, u and v in [0, 1].
float segSegDist(vec3 p1, vec3 d1, vec3 p2, vec3 d2) {
    vec3 r = p1 - p2;
    float a = dot(d1, d1), e = max(dot(d2, d2), 1e-8), b = dot(d1, d2);
    float c = dot(d1, r), f = dot(d2, r);
    float den = a * e - b * b;
    float u = den > 1e-8 ? clamp((b * f - c * e) / den, 0.0, 1.0) : 0.0;
    float v = (b * u + f) / e;
    if (v < 0.0) { v = 0.0; u = clamp(-c / a, 0.0, 1.0); }
    else if (v > 1.0) { v = 1.0; u = clamp((b - c) / a, 0.0, 1.0); }
    return length(r + d1 * u - d2 * v);
}

// Spans whose geometry (within reach of the curve) the ray ro + t rd can come
// near for t in [0, tmax]: the ray passes the chord closer than bulge + reach.
// A span the ray never comes near cannot stop the march, so map() may leave
// it out.
int rayMask(vec3 ro, vec3 rd, float reach, float tmax) {
    int m = 0;
    for (int i = ZERO; i < NSEG; i++) {
        vec4 c = spanTexel(i, 2);
        vec3 A = spanTexel(i, 0).xyz;
        if (segSegDist(ro, rd * tmax, A, c.xyz - A) < c.w + reach + 0.05) m |= 1 << i;
    }
    return m;
}

// Spans within reach of a small neighbourhood (radius rad) of p.
int pointMask(vec3 p, float reach, float rad) {
    int m = 0;
    for (int i = ZERO; i < NSEG; i++)
        if (spanBound(p, i) < reach + rad) m |= 1 << i;
    return m;
}

// ---- strands --------------------------------------------------------------------
// Folds q into the angular sector of the given index (sector centre on +x).
vec2 toSector(vec2 q, float id, float n) {
    return rot(-id * TAU / n) * q;
}

// Nearest sector index and the neighbouring one on the other side of q.
vec2 sectors(vec2 q, float n) {
    float a = atan(q.y, q.x) / (TAU / n);
    float id = floor(a + 0.5);
    return vec2(id, id + (a > id ? 1.0 : -1.0));
}

// Fibrils of one fibre, r in the fibre's cross-section (centre at the origin).
// Returns (distance, angle around the fibril).
vec2 mapFibrils(vec2 r, float s, float seed) {
    r = rot((TWIST_SUB - TWIST_FIB) * s + seed) * r;
    vec2 ids = sectors(r, float(N_SUB));
    vec2 res = vec2(1e9, 0.0);
    for (int k = ZERO; k < 2; k++) {
        vec2 u = toSector(r, k == 0 ? ids.x : ids.y, float(N_SUB)) - vec2(SUB_RING, 0.0);
        float d = length(u) - SUB_R;
        if (d < res.x) res = vec2(d, atan(u.y, u.x));
    }
    res.x *= LIP_SUB;
    return res;
}

// One ply, in its own cross-section q (ply centre at the origin), at arc
// length s. Returns (distance, fibre id, angle around the strand); fibre
// id 0 is the core, 1..N_FIB the ring. Distances are in twisted units.
vec3 mapPly(vec2 q, float s, float plyId) {
    // nearest and second-nearest fibre (coarse: plain circles)
    vec2 best = q;
    vec3 res = vec3(length(q) - R_FIB, 0.0, 0.0);
    float second = 1e9;
    vec2 qr = rot((TWIST_FIB - TWIST_PLY) * s + plyId * 1.7) * q;
    vec2 ids = sectors(qr, float(N_FIB));
    for (int k = ZERO; k < 2; k++) {
        float id = k == 0 ? ids.x : ids.y;
        vec2 r = toSector(qr, id, float(N_FIB)) - vec2(RING_R, 0.0);
        float d = length(r) - R_FIB;
        if (d < res.x) {
            second = res.x;
            res = vec3(d, 1.0 + mod(id, float(N_FIB)), 0.0);
            best = r;
        } else {
            second = min(second, d);
        }
    }
    res.z = atan(best.y, best.x);
#if LEVELS >= 3
    // refine the nearest fibre into fibrils; the others stay coarse, which
    // is a lower bound of their fibrils
    if (res.x < 0.02 && !gCoarse) {
        vec2 f = mapFibrils(best, s, res.y * 2.1 + plyId * 5.3);
        res.x = min(f.x, second);
        res.z = f.y;
    }
#endif
    return res;
}

// Yarn cross-section c at arc length s. Returns (distance, ply, fibre, angle).
vec4 mapYarn(vec2 c, float s) {
    c = rot(TWIST_PLY * s - 0.6 * gTime) * c;
    vec2 ids = sectors(c, float(N_PLY));
    vec4 res = vec4(1e9);
    for (int k = ZERO; k < 2; k++) {
        float id = k == 0 ? ids.x : ids.y;
        float plyId = mod(id, float(N_PLY));
        vec2 q = toSector(c, id, float(N_PLY)) - vec2(CENTRE_R, 0.0);
        vec3 f = mapPly(q, s, plyId);
        if (f.x < res.x) res = vec4(f.x, plyId, f.y, f.z);
    }
    res.x *= LIP;
    return res;
}

// Stray hairs around tube coordinates (s, c). Returns (distance, hair seed);
// hairs farther than dmax are skipped.
vec2 mapHairs(float s, vec2 c, float dmax) {
    vec2 res = vec2(dmax, 0.0);
    float cell = floor(s / HAIR_STEP);
    vec3 p = vec3(s, c);
    for (int k = ZERO; k < 3; k++) {
        float id = cell + float(k - 1);
        vec4 h = vec4(hash22(vec2(id, 1.3)), hash22(vec2(id, 7.1)));
        if (h.w > HAIRS * 0.6) continue;                // density
        float phi = TAU * h.x;
        vec2 o = vec2(cos(phi), sin(phi));              // outward
        float curl = h.w < HAIRS * 0.3 ? 1.0 : -1.0;    // which way it bends
        vec2 side = curl * vec2(-o.y, o.x);
        float len = HAIR_LEN * (0.3 + 0.7 * h.z * h.z * h.z);
        float s0 = (id + h.y) * HAIR_STEP;
        // leaves the surface at a slant, then curls back around the yarn
        vec3 A = vec3(s0, o * THREAD_R * 0.85);
        vec3 B = A + vec3(HAIR_STEP * (h.y - 0.5), (0.55 * o + 0.45 * side) * len);
        vec3 C = B + vec3(HAIR_STEP * (h.z - 0.5), (0.05 * o + 0.6 * side - 0.2 * o * h.y) * len);
        // the arc stays in the triangle ABC, so within this of A
        if (length(p - A) - sqrt(max(dot2(B - A), dot2(C - A))) - HAIR_R > res.x) continue;
        vec2 b = sdBezier(p, A, B, C);
        float d = b.x - HAIR_R * (1.0 - 0.7 * b.y);
        if (d < res.x) res = vec2(d, h.x);
    }
    return res;
}

// Returns (distance, ply id + 16 thread, fibre id, angle around the strand).
// Hairs report -2 - (thread + seed), seed in [0, 1).
vec4 map(vec3 p) {
    float reach = gCoarse ? THREAD_R : REACH;

    // tube coordinates of every span the point is close to (a loop can
    // bring two of them within reach); the others only bound the step
    vec4 res = vec4(1e9, -1.0, -1.0, 0.0);
    vec4 hair = vec4(1e9, 0.0, 0.0, 0.0); // nearest curve point: (distance, s, thread, -)
    vec2 hairC = vec2(0.0);
    gNearR = 1e9;
    for (int i = ZERO; i < NSEG; i++) {
        if ((gMask & (1 << i)) == 0) continue;
        float bd = spanBound(p, i);
        // soft shadows read the distance itself, not only its sign: a loose
        // bound would darken the penumbra, so they get the exact one nearby
        if (bd > reach + (gCoarse ? 0.3 : 0.0)) { res.x = min(res.x, bd - reach + 0.03); continue; }
        vec4 ta = spanTexel(i, 0), tb = spanTexel(i, 1);
        vec3 A = ta.xyz, B = tb.xyz, C = spanTexel(i, 2).xyz;
        vec2 r = sdBezier(p, A, B, C);
        if (r.x > reach) { res.x = min(res.x, r.x - reach + 0.03); continue; }
        vec3 P = bezierPoint(A, B, C, r.y);
        vec3 T = normalize(mix(B - A, C - B, r.y));
        vec3 N = normalize(cross(T, abs(T.z) < 0.99 ? vec3(0.0, 0.0, 1.0) : vec3(1.0, 0.0, 0.0)));
        vec3 Bn = cross(T, N);
        vec3 d = p - P;
        float along = dot(d, T);       // non-zero only past the ends of a span
        float th = float(i / SPT);
        // the twist phase differs per thread, so no two look alike
        float s = ta.w + r.y * tb.w + along + 3.1 * th;
        vec2 c = vec2(dot(d, N), dot(d, Bn));

        if (r.x < THREAD_R + 0.05) {
            vec4 y = mapYarn(c, s);
            // cap: the span stops at its end, the next span takes over
            float out_ = (r.y <= 0.0 || r.y >= 1.0) ? abs(along) : 0.0;
            y.x = length(vec2(max(y.x, 0.0), out_)) + min(y.x, 0.0);
            y.y += 16.0 * th;
            if (y.x < res.x) res = y;
        } else {
            res.x = min(res.x, r.x - THREAD_R - 0.02);
        }
        if (r.x < hair.x && r.y > 0.0 && r.y < 1.0) { hair = vec4(r.x, s, th, 0.0); hairC = c; }
        if (r.x < gNearR) {
            gNearR = r.x;
            gNearP = P; gNearT = T; gNearN = N; gNearB = Bn;
            gNearS = s - along; gNearTh = th;
        }
    }
    // Hairs only of the nearest span: where two threads cross, each one's
    // hairs end where the other thread's curve is nearer. Hairs root at
    // 0.85 THREAD_R, so deep inside the yarn they cannot win.
    if (HAIRS > 0.0 && !gCoarse && hair.x > 0.6 * THREAD_R && hair.x < HAIR_REACH) {
        // hairs turn with the yarn's spin, but do not twist along s
        vec2 h = mapHairs(hair.y, gSpin * hairC, res.x);
        if (h.x < res.x) res = vec4(h.x, -2.0 - hair.z - h.y, 0.0, 0.0);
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

// Occluders farther than this along the light ray are ignored: the loop's far
// side for WEAVE=0, the threads above the fabric for WEAVE=1.
#define SHADOW_T (WEAVE == 1 ? 1.5 : 3.0)

float softShadow(vec3 ro, vec3 rd) {
    float res = 1.0, t = 0.01;
    for (int i = ZERO; i < 48 && t < SHADOW_T; i++) {
        float h = map(ro + rd * t).x;
        res = min(res, 10.0 * h / t);
        if (res < 0.001) break;
        t += clamp(h, 0.005, 0.15);
    }
    return clamp(res, 0.0, 1.0);
}

// Colour of a ply; the weft (threads N_WEAVE and up) is dyed with indigo.
vec3 plyColour(float thread, float plyId) {
    float k = mod(plyId, 3.0);
    vec3 c = k < 0.5 ? vec3(0.55, 0.06, 0.05)   // madder red
           : k < 1.5 ? vec3(0.80, 0.70, 0.52)   // undyed wool
                     : vec3(0.42, 0.10, 0.06);  // rust
#if WEAVE
    if (thread >= float(N_WEAVE))
        c = k < 0.5 ? vec3(0.10, 0.14, 0.34)    // indigo
          : k < 1.5 ? vec3(0.78, 0.74, 0.62)    // undyed linen
                    : vec3(0.20, 0.27, 0.44);   // faded indigo
#endif
    return srgbToLinear(c);
}

vec3 background(vec2 uv) {
    float v = 1.0 - 0.25 * dot(uv, uv);
    return srgbToLinear(vec3(0.10, 0.11, 0.13)) * v;
}

// Density of the fuzz halo at a point whose nearest curve point is n
// (distance, arc length, thread, angle). Loose fibres: streaks that lean
// along the yarn and thin out towards the edge of the shell.
float haloDensity(vec4 n) {
    if (n.x < 0.8 * THREAD_R) return 0.0;               // the grooves stay clear
    // radial position in the shell: 0 at the outer plies, 1 at its edge
    float x = (n.x - 0.92 * THREAD_R) / (HALO_R - 0.92 * THREAD_R);
    float a = n.w * (64.0 / TAU);                       // 64 fibre cells around
    vec2 q = vec2(n.y * 22.0 + 3.7 * n.z + a * 0.25, a);
    // how far a fibre sticks out (0.25 to 1); below 0.15 every one reaches
    float body = smoothstep(0.8 * THREAD_R, 0.95 * THREAD_R, n.x);
    if (x > 0.15) {
        float len = noiseWrapY(q * vec2(0.5, 0.25) + 11.0, 16.0);
        float reach = 0.25 + 0.75 * len * len;
        body *= 1.0 - smoothstep(0.6 * reach, reach, x);
        if (body <= 0.0) return 0.0;
    }
    float fib = noiseWrapY(q, 64.0);                    // fibre or gap
    return FUZZ * HALO_DENS * body * (0.06 + smoothstep(0.5, 0.8, fib));
}

// Albedo of a thread's fuzz: its mean ply colour, a little paler.
vec3 haloAlbedo(float thread) {
    vec3 alb = (plyColour(thread, 0.0) + plyColour(thread, 1.0) + plyColour(thread, 2.0)) / 3.0;
    return mix(alb, vec3(0.6, 0.55, 0.45), 0.15);
}

// Shading of a surface hit at ro + t rd. h is the result of map() there.
vec3 shadeHit(vec3 ro, vec3 rd, float t, vec4 h, vec3 L) {
    vec3 p = ro + rd * t;
    gMask = pointMask(p, REACH, 0.01);
    vec3 n = calcNormal(p);
    float dif = clamp(dot(n, L), 0.0, 1.0);
    gCoarse = true;
    gMask = rayMask(p, L, THREAD_R, SHADOW_T);
    float sha = softShadow(p + n * 0.003, L);
    gMask = pointMask(p, THREAD_R, 0.3);
    float ao = calcAO(p, n);
    gCoarse = false;

    if (h.y <= -2.0) {
        // stray hair: thin and translucent, lit from both sides
        float th = floor(-2.0 - h.y), seed = fract(-2.0 - h.y);
        vec3 alb = mix(plyColour(th, floor(seed * 3.0)), vec3(0.8, 0.72, 0.6), 0.15);
        float lit = 0.6 + 0.4 * abs(dot(n, L));
        float back = pow(clamp(dot(rd, L), 0.0, 1.0), 4.0);
        return alb * (1.6 * lit * sha + 0.25 + 1.5 * back) * (0.5 + 0.5 * ao);
    }

    // per-fibre tone, and fine stripes along each strand
    float fibId = h.z, th = floor(h.y / 16.0), plyId = h.y - 16.0 * th;
    vec3 alb = plyColour(th, plyId) * (0.8 + 0.35 * hash12(vec2(h.y, fibId)));
#if LEVELS < 3
    alb *= 0.82 + 0.18 * (0.5 + 0.5 * sin(h.w * 11.0 + fibId * 2.3));
#else
    alb *= 0.9 + 0.1 * sin(h.w * 5.0 + fibId * 2.3);
#endif

    float wrap = clamp(0.5 + 0.5 * dot(n, L), 0.0, 1.0);
    vec3 hv = normalize(L - rd);
    float spe = pow(clamp(dot(n, hv), 0.0, 1.0), 24.0) * dif * sha;
    float rim = pow(clamp(1.0 + dot(n, rd), 0.0, 1.0), 3.0);

    vec3 col = alb * (2.4 * dif * sha * vec3(1.0, 0.95, 0.88)
                      + 0.25 * wrap * vec3(0.55, 0.65, 0.85) * ao)
             + 0.12 * spe * vec3(1.0)
             + 0.25 * rim * ao * alb;
    col *= 0.4 + 0.6 * ao;
    return col;
}

vec3 render(vec2 fragCoord) {
    vec2 uv = (2.0 * fragCoord - iResolution.xy) / iResolution.y;

#if WEAVE
    // three-quarter view onto the fabric plane (z up)
    vec3 ro = vec3(2.0, -3.6, 5.4), ta = vec3(0.0, 0.0, -0.2), up = vec3(0.0, 0.0, 1.0);
    vec3 L = normalize(vec3(-0.6, -0.3, 0.75));
#else
    vec3 ro = vec3(0.2, 1.2, 5.2), ta = vec3(0.2, 0.0, 0.0), up = vec3(0.0, 1.0, 0.0);
    vec3 L = normalize(vec3(-0.5, 0.8, 0.6));
#endif
    vec3 ww = normalize(ta - ro);
    vec3 uu = normalize(cross(ww, up));
    vec3 vv = cross(uu, ww);
    vec3 rd = normalize(uv.x * uu + uv.y * vv + 2.4 * ww);

    // March. The first pass through a fuzz shell is only recorded: where the
    // ray enters and leaves it, and the frame of the curve point it passes
    // closest to. The halo is integrated after the march, so the SIMD lanes
    // never wait for each other's halo samples inside the loop.
    float t = 1.0;
    vec4 h = vec4(0.0);
    bool hit = false;
    float t0 = -1.0, t1 = -1.0;   // shell entry and exit
    float fR = 1e9, fS = 0.0, fTh = 0.0;
    vec3 fP = vec3(0.0), fT = fP, fN = fP, fB = fP;
    gMask = rayMask(ro, rd, REACH, 12.0);
    if (gMask == 0) return background(uv);
    for (int i = ZERO; i < 256; i++) {
        h = map(ro + rd * t);
        if (h.x < 0.0002 * t) { hit = true; break; }
        if (FUZZ > 0.0 && t1 < 0.0) {
            if (gNearR < HALO_R) {
                if (t0 < 0.0) t0 = t;
                if (gNearR < fR) {
                    fR = gNearR; fP = gNearP; fT = gNearT; fN = gNearN; fB = gNearB;
                    fS = gNearS; fTh = gNearTh;
                }
            } else if (t0 >= 0.0) {
                t1 = t;
            }
        }
        t += h.x;
        if (t > 12.0) break;
    }
    if (t1 < 0.0) t1 = t;

    // the halo along [t0, t1], front to back (premultiplied colour, opacity),
    // in tube coordinates linearised around the closest curve point
    vec4 fuzz = vec4(0.0);
    if (FUZZ > 0.0 && t0 >= 0.0) {
        vec3 alb = haloAlbedo(fTh);
        float fwd = 0.12 + 1.5 * pow(clamp(dot(rd, L), 0.0, 1.0), 4.0); // glow against the light
        float ds = min(t1 - t0, 0.6) / float(HALO_N);
        for (int k = ZERO; k < HALO_N; k++) {
            vec3 d = ro + rd * (t0 + (float(k) + 0.5) * ds) - fP;
            vec2 c = vec2(dot(d, fN), dot(d, fB));
            float r = length(c);
            vec2 cs = gSpin * c;  // the angle turns with the yarn's spin, like the hairs
            float dens = r < HALO_R ? haloDensity(vec4(r, fS + dot(d, fT), fTh, atan(cs.y, cs.x))) : 0.0;
            // lit from the light side of the yarn
            float lit = 1.4 * (0.35 + 0.65 * clamp(dot(fN * c.x + fB * c.y, L) / r, 0.0, 1.0)) + fwd;
            float a = 1.0 - exp(-dens * ds);
            fuzz += (1.0 - fuzz.a) * a * vec4(alb * lit, 1.0);
        }
    }
    vec3 col = hit ? shadeHit(ro, rd, t, h, L) : background(uv);
    return fuzz.rgb + (1.0 - fuzz.a) * col;
}

void mainImage(out vec4 fragColor, in vec2 fragCoord) {
    gTime = iTime * ANIM;
    gSpin = rot(-0.6 * gTime);
    vec3 col = vec3(0.0);
    for (int j = ZERO; j < AA; j++)
        for (int i = ZERO; i < AA; i++)
            col += render(fragCoord + (vec2(i, j) + 0.5) / float(AA) - 0.5);
    col /= float(AA * AA);
    col *= EXPOSURE;
    col = col / (1.0 + col); // soft shoulder
    col = linearToSrgb(col * 1.4);
    vec2 q = fragCoord / iResolution.xy;
    col *= 0.6 + 0.4 * pow(16.0 * q.x * q.y * (1.0 - q.x) * (1.0 - q.y), 0.15);
    fragColor = vec4(col, 1.0);
}
