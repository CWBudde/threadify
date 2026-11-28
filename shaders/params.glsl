// params.glsl - defines, strand sizes and span counts, shared by every pass.
//
// Defines (override with -D NAME=VALUE):
//   LEVELS     3      strand levels: 2 = plies of fibres, 3 = plus fibrils
//   N_PLY      3      plies around the centre curve
//   N_FIB      6      fibres in the ring around each ply's core fibre
//   N_SUB      5      fibrils per fibre (LEVELS=3)
//   R_FIB      0.05   fibre radius
//   TWIST_PLY  3.0    ply twist, radians per unit length
//   TWIST_FIB  -9.0   fibre twist (opposite sign to the plies)
//   TWIST_SUB  7.0    fibril twist (opposite sign to the fibres)
//   FUZZ       1.0    density of the soft fuzz halo (0 = none)
//   HAIRS      0.0    density of discrete stray hairs (0 = none; slow)
//   ANIM       1.0    animation speed (0 = still)
//   AA         1      supersampling per axis (2 for stills)
//   EXPOSURE   1.0    overall brightness
//   WEAVE      1      1 = plain weave of several threads, 0 = one looped thread
//   N_WEAVE    3      threads per direction (WEAVE=1)
//   WEAVE_D    1.0    spacing between neighbouring threads
//   WEAVE_Z    2 THREAD_R + 0.08   over/under amplitude of the control points

#ifndef LEVELS
#define LEVELS 3
#endif
#ifndef N_PLY
#define N_PLY 3
#endif
#ifndef N_FIB
#define N_FIB 6
#endif
#ifndef N_SUB
#define N_SUB 5
#endif
#ifndef R_FIB
#define R_FIB 0.05
#endif
#ifndef TWIST_PLY
#define TWIST_PLY 3.0
#endif
#ifndef TWIST_FIB
#define TWIST_FIB -9.0
#endif
#ifndef TWIST_SUB
#define TWIST_SUB 7.0
#endif
#ifndef FUZZ
#define FUZZ 1.0
#endif
#ifndef HAIRS
#define HAIRS 0.0
#endif
#ifndef ANIM
#define ANIM 1.0
#endif
#ifndef AA
#define AA 1
#endif
#ifndef EXPOSURE
#define EXPOSURE 1.0
#endif
#ifndef WEAVE
#define WEAVE 1
#endif
#ifndef N_WEAVE
#define N_WEAVE 3
#endif
#ifndef WEAVE_D
#define WEAVE_D 1.0
#endif
#ifndef WEAVE_Z
#define WEAVE_Z (2.0 * THREAD_R + 0.08)
#endif

#include "common.glsl"

float gTime;  // iTime * ANIM, set by every pass

// ---- strand sizes -------------------------------------------------------------
// Ring fibres touch their neighbours and the core (ring radius * sin(pi/N) =
// fibre radius), and the plies touch each other. PACK < 1 presses the strands
// a little into each other.
#define PACK     0.92
#define RING_R   (PACK * R_FIB / sin(PI / float(N_FIB)))
#define PLY_R    (RING_R + R_FIB)
#define CENTRE_R (PACK * PLY_R / sin(PI / float(N_PLY)))
#define THREAD_R (CENTRE_R + PLY_R)
// fibrils: a ring inside the fibre circle, touching each other
#define SUB_SIN  sin(PI / float(N_SUB))
#define SUB_R    (R_FIB * SUB_SIN / (1.0 + SUB_SIN) / PACK)
#define SUB_RING (R_FIB - SUB_R)

// Lipschitz bounds of the twists, as distance scales. 0.9 covers the curve's
// own bending of the tube coordinates.
#define LIP (0.9 / (sqrt(1.0 + TWIST_PLY * TWIST_PLY * THREAD_R * THREAD_R) \
                  * sqrt(1.0 + (TWIST_FIB - TWIST_PLY) * (TWIST_FIB - TWIST_PLY) * PLY_R * PLY_R)))
#define LIP_SUB (1.0 / sqrt(1.0 + (TWIST_SUB - TWIST_FIB) * (TWIST_SUB - TWIST_FIB) * R_FIB * R_FIB))

// ---- stray hairs ----------------------------------------------------------------
#define HAIR_STEP 0.028   // arc length per hair cell
#define HAIR_LEN  0.22    // longest hair
#define HAIR_R    0.0028  // hair radius at the root
// Farthest a hair gets from the centre curve. A hair stays in the triangle of
// its control points, and the tip corner is the farthest one: 0.85 THREAD_R +
// 0.6 len outwards and 1.05 len sideways (see mapHairs).
#define HAIR_REACH (length(vec2(0.85 * THREAD_R + 0.6 * HAIR_LEN, 1.05 * HAIR_LEN)) + HAIR_R)

// ---- fuzz halo ------------------------------------------------------------------
// A translucent shell of loose fibres around the yarn, integrated along the
// primary ray instead of marched as geometry.
#define HALO_W    0.12    // shell thickness beyond THREAD_R
#define HALO_R    (THREAD_R + HALO_W)
#define HALO_N    12      // halo samples along the ray's pass through the shell
#define HALO_DENS 1.6     // optical density at the yarn surface, per unit length

// reach of everything around the centre curve, for marching and masks
#define REACH     max(HAIRS > 0.0 ? HAIR_REACH : THREAD_R, FUZZ > 0.0 ? HALO_R : THREAD_R)

// ---- centre curves ---------------------------------------------------------------
#if WEAVE
#define NTHREAD (2 * N_WEAVE)  // N_WEAVE warp threads along x, as many weft along y
#define NQ      (N_WEAVE + 4)  // control points per thread: one per crossing, two more each end
#else
#define NTHREAD 1
#define NQ      9
#endif
#define SPT  (NQ - 2)          // quadratic B-spline spans per thread
#define NSEG (NTHREAD * SPT)
#if NSEG > 31
#error too many spans for the span mask (one bit each)
#endif
