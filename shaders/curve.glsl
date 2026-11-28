// curve.glsl - control polygons of the centre curves, shared by the span
// pass (spans.glsl) and the image pass.

float gTime;

#if WEAVE
// Plain weave. Each thread runs straight across the patch and alternates its
// control points above and below the fabric plane (z) at every crossing,
// warp and weft with opposite signs, so one always passes over the other.
// The B-spline reaches WEAVE_Z / 2 at a crossing (0.75 q1 - 0.125 (q0 + q2)).
vec3 controlPoint(int th, int i) {
    int dir = th / N_WEAVE, lane = th - dir * N_WEAVE;
    float along = (float(i) - 0.5 * float(NQ - 1)) * WEAVE_D;
    if (i == 0 || i == NQ - 1) along *= 1.8;        // run out of the frame
    float across = (float(lane) - 0.5 * float(N_WEAVE - 1)) * WEAVE_D;
    float z = ((lane + i) % 2 == 0 ? WEAVE_Z : -WEAVE_Z) * (dir == 0 ? 1.0 : -1.0);
    float fi = float(i) + 3.7 * float(th);
    along += 0.05 * sin(0.5 * gTime + fi * 1.9);
    across += 0.05 * sin(0.37 * gTime + fi * 2.7);
    return dir == 0 ? vec3(along, across, z) : vec3(across, along, z);
}
#else
// Control polygon of the thread: in from the left, one loose loop that
// crosses behind itself, out to the right. It breathes slowly with time.
vec3 controlPoint(int th, int i) {
    vec3 q = i == 0 ? vec3(-5.0, -0.9, 0.6)
           : i == 1 ? vec3(-2.6, -0.7, 0.4)
           : i == 2 ? vec3(-0.4, -0.6, 0.5)
           : i == 3 ? vec3( 1.3, -0.1, 0.3)
           : i == 4 ? vec3( 0.9,  1.1, -0.2)
           : i == 5 ? vec3(-0.8,  0.6, -0.6)
           : i == 6 ? vec3(-0.2, -0.9, -0.5)
           : i == 7 ? vec3( 2.2, -0.6, 0.0)
                    : vec3( 5.0, -0.2, 0.3);
    float fi = float(i);
    return q + 0.12 * vec3(sin(0.5 * gTime + fi * 1.9), sin(0.37 * gTime + fi * 2.7), 0.0);
}
#endif

vec3 bezierPoint(vec3 A, vec3 B, vec3 C, float t) {
    return mix(mix(A, B, t), mix(B, C, t), t);
}

// Bezier control points of span j of thread th: one quadratic Bezier per
// span of the quadratic B-spline, clamped to the end control points.
void spanPoints(int th, int j, out vec3 A, out vec3 B, out vec3 C) {
    vec3 q0 = controlPoint(th, j), q1 = controlPoint(th, j + 1), q2 = controlPoint(th, j + 2);
    A = j == 0 ? q0 : 0.5 * (q0 + q1);
    B = q1;
    C = j == SPT - 1 ? q2 : 0.5 * (q1 + q2);
}

float bezierLength(vec3 A, vec3 B, vec3 C) {
    float len = 0.0;
    vec3 prev = A;
    for (int k = 1; k <= 8; k++) {
        vec3 cur = bezierPoint(A, B, C, float(k) / 8.0);
        len += length(cur - prev);
        prev = cur;
    }
    return len;
}
