# Threadify

A raymarched GLSL take on Houdini's Labs **Threadify**: curves turned into
yarn. The yarn is built in levels, each twisting against the one above:

- three **plies** twist around the centre curve,
- each ply is a core **fibre** plus a ring of six fibres,
- each fibre is a ring of five **fibrils** (`-D LEVELS=2` drops them),
- a soft **fuzz** of loose fibres surrounds the yarn (`-D FUZZ=0.0` drops
  it); discrete stray **hairs** that curl off the surface are off by default
  (`-D HAIRS=1.0`, slower).

Every thread follows a quadratic B-spline (one quadratic Bezier per span).
The default scene (`WEAVE=1`) is a plain weave: three warp and three weft
threads alternate above and below the fabric plane at every crossing, so
each passes over one thread and under the next. `-D WEAVE=0` is the single
thread that makes a loose loop crossing over itself. Every point is
expressed in tube coordinates of its nearest curve point: arc length along
the curve and a cross-section in a frame that follows the tangent. Where
spans come close (a crossing, a joint), all of them are evaluated.

A buffer pass (`spans.glsl`) evaluates the splines once per frame and stores
each span's control points, arc length and bounds in a row of texels. The
image pass reads them with `texelFetch`; building them per pixel kept large
arrays in every invocation and cost more than the marching. Before marching,
each ray tests the chord of every span (minus its bulge) and keeps a bit mask
of the spans it can come near, so `map()` only looks at those.

Every level uses the same trick. The cross-section is rotated by an angle
that grows along the curve and folded into angular sectors. Then the strand
in the nearest two sectors is evaluated. The distance is scaled by the
Lipschitz bound of the twists, so the march does not overstep. Fibrils are
only refined for the nearest fibre, and hairs only for the nearest span;
shadow and AO lookups skip fibrils, fuzz and hairs.

The fuzz is not geometry. It is a translucent shell, 0.12 thick, around each
thread, with streaky noise in arc length and angle for the fibres and a
second noise for how far each one sticks out. The march only records the
ray's first pass through a shell (entry, exit and the frame of the curve
point it passes closest to). Afterwards 12 density samples along that pass
are integrated front to back, with tube coordinates linearised around that
point. Sampling inside the march loop cost more: on the GPU's SIMD lanes,
every lane waited for any lane that was in a shell.

Frame times at 1280x720 on an Iris Xe (laptop GPU; absolute numbers drift
by ±20 % with heat, so the columns were measured interleaved):

| Scene             | no fuzz | fuzz halo (default) | hairs (`HAIRS=1`) |
| ----------------- | ------- | ------------------- | ----------------- |
| weave (`WEAVE=1`) | 86      | 108                 | 125               |
| loop (`WEAVE=0`)  | 20      | 26                  | 31                |

The weave fills most of the frame and every crossing brings two threads
within reach, so it costs about four times the loop. Supersampling is off by
default; use `-D AA=2` for stills.

Every parameter is a define (see `shaders/params.glsl`), e.g.

```sh
just shot 0 -D AA=2 -D N_PLY=4 -D TWIST_FIB=-14.0 -D FUZZ=0.5 -D HAIRS=0.5
just shot 3 -D WEAVE=0     # the loop instead of the weave
just shot 3 -D N_WEAVE=2   # 2x2 weave (at most 3: one mask bit per span)
```

## Usage

Requires Go and [just](https://github.com/casey/just); the runner needs GLFW
(`libgl1-mesa-dev xorg-dev` on Debian/Ubuntu).

```sh
just run          # window with hot reload (Space pauses, P saves a PNG)
just shot 0,3     # offscreen frames into out/
just clip 0 8     # 8 s at 60 fps into out/clip.mp4
just bench        # frame time at 1280x720 and 2x
just bundle       # Shadertoy export: out/shadertoy.glsl plus out/shadertoy_bufferA.glsl
```

## Layout

| Path                  | Content                                                |
| --------------------- | ------------------------------------------------------ |
| `shaders/main.glsl`   | image pass: span masks, yarn SDF, fuzz, hairs, shading |
| `shaders/spans.glsl`  | Buffer A: the spans of every centre curve, per frame   |
| `shaders/curve.glsl`  | control polygons (weave and loop), Bezier helpers      |
| `shaders/params.glsl` | every define, strand sizes, span counts                |
| `shaders/common.glsl` | rotation, hashes, colour and distance helpers          |
| `*.go`                | the Shadertoy-compatible runner                        |
