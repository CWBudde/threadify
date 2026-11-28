// Threadify - WebGL2 player and variant gallery for the bundled shaders.
//
// variants.json (written by tools/site/build.sh) lists every variant; each
// lives in v/<id>/ as shadertoy.glsl and, for multipass shaders,
// shadertoy_bufferA.glsl. Buffer A only holds a few texels per curve span
// (see shaders/spans.glsl), so it renders into a small RGBA32F target that
// the image pass reads with texelFetch on iChannel0.
//
// URL parameters:
//   ?v=<id>          variant (default: the first)
//   ?t=<s>           start time
//   ?scale=<f>       fixed render scale (default: adaptive)
//   ?shot=1&w=&h=    render a single frame at w x h and expose it as
//                    window.__shot (a PNG data URL); used by thumbs.mjs

const MAX_LINES = 1080; // render height cap at scale 1
const SCALE_STEP = 0.8; // scale ratio between adaptive levels
const MAX_LEVEL = 6; // lowest adaptive scale is SCALE_STEP^MAX_LEVEL (0.26)
const SLOW_MS = 45; // median frame interval above which the scale steps down
const FAST_MS = 20; // median frame interval below which it steps back up
const WINDOW = 40; // frame intervals per decision
const BUFFER_W = 4; // Buffer A target: 4 texels per span ...
const BUFFER_H = 32; // ... and at most 31 spans (one mask bit each)

const params = new URLSearchParams(location.search);
const shotMode = params.get("shot") === "1";
const canvas = document.getElementById("view");
const statusEl = document.getElementById("status");
const errorEl = document.getElementById("error");

function showError(msg) {
  errorEl.textContent = msg;
  errorEl.hidden = false;
  window.__shotError = msg;
}

function setStatus(msg) {
  statusEl.textContent = msg;
  statusEl.hidden = !msg;
}

const gl = canvas.getContext("webgl2", {
  antialias: false,
  alpha: false,
  depth: false,
  preserveDrawingBuffer: shotMode,
});
if (!gl) {
  showError("WebGL2 is not available in this browser.");
  throw new Error("no WebGL2");
}
const floatTarget = gl.getExtension("EXT_color_buffer_float") !== null;
const parallel = gl.getExtension("KHR_parallel_shader_compile");

const vertexSource = `#version 300 es
void main() {
    vec2 p = vec2((gl_VertexID << 1) & 2, gl_VertexID & 2);
    gl_Position = vec4(p * 2.0 - 1.0, 0.0, 1.0);
}
`;

// Same uniform set as the Go runner.
const fragmentPrefix = `#version 300 es
precision highp float;
precision highp int;
precision highp sampler2D;
uniform vec3  iResolution;
uniform float iTime;
uniform float iTimeDelta;
uniform float iFrameRate;
uniform int   iFrame;
uniform vec4  iMouse;
uniform vec4  iDate;
uniform float iSampleRate;
uniform float iChannelTime[4];
uniform vec3  iChannelResolution[4];
uniform sampler2D iChannel0;
uniform sampler2D iChannel1;
uniform sampler2D iChannel2;
uniform sampler2D iChannel3;
out vec4 shadertoyFragColor;
`;

// The image pass is opaque; buffer passes keep alpha, which Buffer A uses
// for data (arc length, bulge, bound radius).
const fragmentPostfix = (opaque) => `
void main() {
    shadertoyFragColor = vec4(0.0, 0.0, 0.0, 1.0);
    mainImage(shadertoyFragColor, gl_FragCoord.xy);
    ${opaque ? "shadertoyFragColor.a = 1.0;" : ""}
}
`;

const UNIFORMS = [
  "iResolution",
  "iTime",
  "iTimeDelta",
  "iFrameRate",
  "iFrame",
  "iMouse",
  "iDate",
  "iChannel0",
  "iChannelResolution",
];

// Starts compiling a pass; finishPass() waits for it without blocking the
// page where KHR_parallel_shader_compile is available.
function startPass(body, name, opaque) {
  const vs = gl.createShader(gl.VERTEX_SHADER);
  gl.shaderSource(vs, vertexSource);
  gl.compileShader(vs);
  const fs = gl.createShader(gl.FRAGMENT_SHADER);
  gl.shaderSource(fs, fragmentPrefix + body + fragmentPostfix(opaque));
  gl.compileShader(fs);
  const prog = gl.createProgram();
  gl.attachShader(prog, vs);
  gl.attachShader(prog, fs);
  gl.linkProgram(prog);
  return { prog, vs, fs, name };
}

async function finishPass(p) {
  if (parallel) {
    while (!gl.getProgramParameter(p.prog, parallel.COMPLETION_STATUS_KHR)) {
      await new Promise((r) => setTimeout(r, 30));
    }
  }
  if (!gl.getProgramParameter(p.prog, gl.LINK_STATUS)) {
    const log = gl.getShaderParameter(p.fs, gl.COMPILE_STATUS)
      ? gl.getProgramInfoLog(p.prog)
      : gl.getShaderInfoLog(p.fs);
    throw new Error(`${p.name}: compile failed\n\n${log}`);
  }
  gl.deleteShader(p.vs);
  gl.deleteShader(p.fs);
  const loc = {};
  for (const n of UNIFORMS) loc[n] = gl.getUniformLocation(p.prog, n);
  return { prog: p.prog, loc };
}

async function fetchText(url) {
  const res = await fetch(url);
  if (!res.ok) throw new Error(`${url}: ${res.status} ${res.statusText}`);
  return res.text();
}

gl.bindVertexArray(gl.createVertexArray());

// ---- Buffer A target ---------------------------------------------------------
let bufTarget = null;

function makeBufferTarget() {
  if (bufTarget) return;
  if (!floatTarget) {
    throw new Error(
      "This variant needs float render targets (EXT_color_buffer_float).",
    );
  }
  const tex = gl.createTexture();
  gl.bindTexture(gl.TEXTURE_2D, tex);
  gl.texStorage2D(gl.TEXTURE_2D, 1, gl.RGBA32F, BUFFER_W, BUFFER_H);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
  const fbo = gl.createFramebuffer();
  gl.bindFramebuffer(gl.FRAMEBUFFER, fbo);
  gl.framebufferTexture2D(
    gl.FRAMEBUFFER,
    gl.COLOR_ATTACHMENT0,
    gl.TEXTURE_2D,
    tex,
    0,
  );
  if (gl.checkFramebufferStatus(gl.FRAMEBUFFER) !== gl.FRAMEBUFFER_COMPLETE) {
    throw new Error("Buffer A framebuffer is incomplete.");
  }
  gl.bindFramebuffer(gl.FRAMEBUFFER, null);
  bufTarget = { tex, fbo };
}

// ---- variants ------------------------------------------------------------------
let variants = [];
let current = null; // { variant, image, bufA }
let loadToken = 0;

async function loadVariant(v) {
  const token = ++loadToken;
  setStatus(`compiling ${v.title} …`);
  errorEl.hidden = true;
  try {
    const dir = `v/${v.id}/`;
    const [imageSrc, bufferSrc] = await Promise.all([
      fetchText(dir + "shadertoy.glsl"),
      v.buffer ? fetchText(dir + "shadertoy_bufferA.glsl") : null,
    ]);
    if (v.buffer) makeBufferTarget();
    const pending = [startPass(imageSrc, `${v.id}/shadertoy.glsl`, true)];
    if (v.buffer)
      pending.push(
        startPass(bufferSrc, `${v.id}/shadertoy_bufferA.glsl`, false),
      );
    const [image, bufA] = await Promise.all(pending.map(finishPass));
    if (token !== loadToken) return; // superseded by a newer choice
    if (current) {
      gl.deleteProgram(current.image.prog);
      if (current.bufA) gl.deleteProgram(current.bufA.prog);
    }
    current = { variant: v, image, bufA: bufA ?? null };
    frame = 0;
    resetAdapt();
    setStatus("");
    showInfo(v);
  } catch (e) {
    if (token === loadToken) {
      setStatus("");
      showError(e.message);
    }
  }
}

// ---- sizing ------------------------------------------------------------------
const fixedScale = params.has("scale")
  ? Math.min(Math.max(parseFloat(params.get("scale")) || 1, 0.1), 2)
  : null;
let level = 2;
let scale = fixedScale ?? SCALE_STEP ** level;

function resize() {
  if (shotMode) {
    canvas.width = parseInt(params.get("w")) || 480;
    canvas.height = parseInt(params.get("h")) || 270;
    return;
  }
  const dpr = window.devicePixelRatio || 1;
  let w = canvas.clientWidth * dpr;
  let h = canvas.clientHeight * dpr;
  const cap = Math.min(1, MAX_LINES / h);
  w = Math.max(1, Math.round(w * cap * scale));
  h = Math.max(1, Math.round(h * cap * scale));
  if (canvas.width !== w || canvas.height !== h) {
    canvas.width = w;
    canvas.height = h;
  }
}

// ---- frame loop --------------------------------------------------------------
let time = parseFloat(params.get("t")) || 0;
let frame = 0;
let last = null;
let samples = [];
let settle = 10;
let paused = false;

function resetAdapt() {
  last = null;
  samples = [];
  settle = 10;
}
document.addEventListener("visibilitychange", resetAdapt);

function adapt(ms) {
  if (fixedScale !== null) return;
  if (settle > 0) {
    settle--;
    return;
  }
  samples.push(ms);
  if (samples.length < WINDOW) return;
  const median = samples.sort((a, b) => a - b)[WINDOW >> 1];
  samples = [];
  let next = level;
  if (median > SLOW_MS && level < MAX_LEVEL) next++;
  else if (median < FAST_MS && level > 0) next--;
  updateFps(median);
  if (next === level) return;
  level = next;
  scale = SCALE_STEP ** level;
  settle = 10;
}

function setUniforms(p, w, h, dt) {
  const now = new Date();
  gl.uniform3f(p.loc.iResolution, w, h, 1);
  gl.uniform1f(p.loc.iTime, time);
  gl.uniform1f(p.loc.iTimeDelta, dt);
  gl.uniform1f(p.loc.iFrameRate, dt > 0 ? 1 / dt : 60);
  gl.uniform1i(p.loc.iFrame, frame);
  gl.uniform4f(p.loc.iMouse, 0, 0, 0, 0);
  gl.uniform4f(
    p.loc.iDate,
    now.getFullYear(),
    now.getMonth(),
    now.getDate(),
    now.getHours() * 3600 + now.getMinutes() * 60 + now.getSeconds(),
  );
}

function render(dt) {
  resize();
  const w = canvas.width;
  const h = canvas.height;
  if (current.bufA) {
    gl.bindTexture(gl.TEXTURE_2D, null);
    gl.bindFramebuffer(gl.FRAMEBUFFER, bufTarget.fbo);
    gl.viewport(0, 0, BUFFER_W, BUFFER_H);
    gl.useProgram(current.bufA.prog);
    setUniforms(current.bufA, BUFFER_W, BUFFER_H, dt);
    gl.drawArrays(gl.TRIANGLES, 0, 3);
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);
    gl.bindTexture(gl.TEXTURE_2D, bufTarget.tex);
  }
  gl.viewport(0, 0, w, h);
  gl.useProgram(current.image.prog);
  setUniforms(current.image, w, h, dt);
  gl.uniform1i(current.image.loc.iChannel0, 0);
  gl.uniform3fv(
    current.image.loc.iChannelResolution,
    [BUFFER_W, BUFFER_H, 1].concat(new Array(9).fill(0)),
  );
  gl.drawArrays(gl.TRIANGLES, 0, 3);
}

function draw(nowMs) {
  requestAnimationFrame(draw);
  if (!current) return;
  const raw = last === null ? 0 : nowMs - last;
  const dt = Math.min(raw / 1000, 0.1);
  last = nowMs;
  if (!paused) {
    time += dt;
    if (raw > 0) adapt(raw);
  }
  render(dt);
  if (!paused) frame++;
}

// ---- UI ----------------------------------------------------------------------
const listEl = document.getElementById("variants");
const titleEl = document.getElementById("title");
const textEl = document.getElementById("text");
const definesEl = document.getElementById("defines");
const filesEl = document.getElementById("files");
const fpsEl = document.getElementById("fps");

function updateFps(medianMs) {
  fpsEl.textContent = `${(1000 / medianMs).toFixed(0)} fps · scale ${scale.toFixed(2)}`;
}

function showInfo(v) {
  titleEl.textContent = v.title;
  textEl.textContent = v.text;
  definesEl.replaceChildren(
    ...(v.defines.length ? v.defines : ["defaults"]).map((d) => {
      const el = document.createElement("code");
      el.textContent = d;
      return el;
    }),
  );
  const files = ["shadertoy.glsl"].concat(
    v.buffer ? ["shadertoy_bufferA.glsl"] : [],
  );
  filesEl.replaceChildren(
    ...files.map((f) => {
      const a = document.createElement("a");
      a.href = `v/${v.id}/${f}`;
      a.textContent = f;
      return a;
    }),
  );
  for (const el of listEl.children) {
    el.classList.toggle("active", el.dataset.id === v.id);
  }
  document.title = `Threadify · ${v.title}`;
}

function buildList() {
  for (const v of variants) {
    const a = document.createElement("a");
    a.href = `?v=${encodeURIComponent(v.id)}`;
    a.dataset.id = v.id;
    a.className = "card";
    const img = document.createElement("img");
    img.src = `v/${v.id}/thumb.png`;
    img.alt = "";
    img.loading = "lazy";
    img.onerror = () => img.remove();
    const label = document.createElement("span");
    label.textContent = v.title;
    a.append(img, label);
    a.addEventListener("click", (e) => {
      e.preventDefault();
      history.pushState(null, "", a.href);
      loadVariant(v);
    });
    listEl.append(a);
  }
}

window.addEventListener("popstate", () => {
  const id = new URLSearchParams(location.search).get("v");
  loadVariant(variants.find((v) => v.id === id) ?? variants[0]);
});

window.addEventListener("keydown", (e) => {
  if (e.code === "Space") {
    paused = !paused;
    e.preventDefault();
  } else if (e.code === "KeyF") {
    if (document.fullscreenElement) document.exitFullscreen();
    else document.documentElement.requestFullscreen();
  } else if (e.code === "KeyH") {
    document.body.classList.toggle("bare");
  } else if (e.code === "ArrowRight" || e.code === "ArrowLeft") {
    const i = variants.indexOf(current?.variant);
    const n = variants.length;
    const v = variants[(i + (e.code === "ArrowRight" ? 1 : n - 1)) % n];
    history.pushState(null, "", `?v=${encodeURIComponent(v.id)}`);
    loadVariant(v);
  }
});

// ---- start -------------------------------------------------------------------
try {
  variants = JSON.parse(await fetchText("variants.json"));
} catch (e) {
  showError(e.message);
  throw e;
}
const first = variants.find((v) => v.id === params.get("v")) ?? variants[0];

if (shotMode) {
  document.body.classList.add("shot");
  await loadVariant(first);
  if (current) {
    render(0);
    gl.finish();
    window.__shot = canvas.toDataURL("image/png");
  }
} else {
  buildList();
  await loadVariant(first);
  requestAnimationFrame(draw);
}
