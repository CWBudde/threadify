// spans.glsl - Buffer A: the spans of every centre curve, once per frame.
//
// Row i holds span i (thread i / SPT, arc length from 0 per thread):
//   texel 0  (A, arc length at the span start)
//   texel 1  (B, span length)
//   texel 2  (C, max distance of the span from its chord A-C)
//   texel 3  bounding sphere (centre, radius)
// Every other texel stays black. The image pass reads these with texelFetch
// instead of building the spans in every pixel, which would keep large
// arrays in each shader invocation.

#include "params.glsl"
#include "curve.glsl"

void mainImage(out vec4 fragColor, in vec2 fragCoord) {
    fragColor = vec4(0.0);
    ivec2 q = ivec2(fragCoord);
    if (q.x >= 4 || q.y >= NSEG) return;
    gTime = iTime * ANIM;

    int th = q.y / SPT, j = q.y - th * SPT;
    vec3 A, B, C;
    float s0 = 0.0;
    for (int k = 0; k < j; k++) {
        spanPoints(th, k, A, B, C);
        s0 += bezierLength(A, B, C);
    }
    spanPoints(th, j, A, B, C);
    vec3 ctr = (A + B + C) / 3.0;
    fragColor = q.x == 0 ? vec4(A, s0)
              : q.x == 1 ? vec4(B, bezierLength(A, B, C))
              // P(t) - chord(t) = 2t(1-t) (B - (A+C)/2), largest at t = 1/2
              : q.x == 2 ? vec4(C, 0.5 * length(B - 0.5 * (A + C)))
                         : vec4(ctr, sqrt(max(dot2(A - ctr), max(dot2(B - ctr), dot2(C - ctr)))));
}
