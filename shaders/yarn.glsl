// yarn.glsl - the yarn cross-section: plies, fibres and fibrils twisted
// around a centre curve. Shared by every scene; the scene supplies the tube
// coordinates (arc length s and cross-section c) of its own centre curves.
// Needs params.glsl (strand sizes, twists) and sets nothing but gCoarse.

bool gCoarse = false;  // shadow and AO lookups: no fibrils (and no hairs)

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
