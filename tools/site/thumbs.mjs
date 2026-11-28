// thumbs.mjs SITE: render a thumbnail of every variant in headless Chromium.
//
// Serves SITE (the output of build.sh) on a local port, opens the player in
// shot mode for each variant and writes v/<id>/thumb.png. A variant whose
// shader does not compile in the browser fails the run, so this doubles as
// a WebGL2 (ANGLE) smoke test of every bundle. Without a GPU, Chromium
// renders with SwiftShader, which is slow but exact enough for a thumbnail.
//
// Env: THUMB_SIZE (default 480x270), THUMB_TIME (default 3),
// CHROME_CHANNEL (e.g. "chrome" to use an installed Chrome).

import { createServer } from "node:http";
import { readFile, writeFile } from "node:fs/promises";
import { extname, join, normalize, resolve } from "node:path";
import { chromium } from "playwright";

const site = resolve(process.argv[2] ?? "_site");
const [w, h] = (process.env.THUMB_SIZE ?? "480x270").split("x").map(Number);
const t = process.env.THUMB_TIME ?? "3";
const types = {
  ".html": "text/html",
  ".js": "text/javascript",
  ".css": "text/css",
  ".json": "application/json",
  ".glsl": "text/plain",
  ".png": "image/png",
};

const server = createServer(async (req, res) => {
  const path = normalize(decodeURIComponent(new URL(req.url, "http://x").pathname));
  const file = join(site, path.endsWith("/") ? path + "index.html" : path);
  try {
    const body = await readFile(file);
    res.writeHead(200, { "content-type": types[extname(file)] ?? "application/octet-stream" });
    res.end(body);
  } catch {
    res.writeHead(404);
    res.end();
  }
});
await new Promise((r) => server.listen(0, "127.0.0.1", r));
const base = `http://127.0.0.1:${server.address().port}/`;

const browser = await chromium.launch({
  channel: process.env.CHROME_CHANNEL || undefined,
  args: ["--use-angle=swiftshader", "--enable-unsafe-swiftshader", "--ignore-gpu-blocklist"],
});
const variants = JSON.parse(await readFile(join(site, "variants.json"), "utf8"));
let failed = 0;
for (const v of variants) {
  const page = await browser.newPage({ viewport: { width: w, height: h } });
  page.on("pageerror", (e) => console.error(`  ${v.id}: ${e.message}`));
  const started = Date.now();
  try {
    await page.goto(`${base}?v=${encodeURIComponent(v.id)}&shot=1&w=${w}&h=${h}&t=${t}`);
    await page.waitForFunction(() => window.__shot || window.__shotError, null, {
      timeout: 600_000,
      polling: 250,
    });
    const err = await page.evaluate(() => window.__shotError);
    if (err) throw new Error(err);
    const url = await page.evaluate(() => window.__shot);
    await writeFile(join(site, "v", v.id, "thumb.png"), Buffer.from(url.split(",")[1], "base64"));
    console.log(`${v.id}: ${((Date.now() - started) / 1000).toFixed(1)} s`);
  } catch (e) {
    failed++;
    console.error(`${v.id}: FAILED\n${e.message}`);
  }
  await page.close();
}
await browser.close();
server.close();
process.exit(failed ? 1 : 0);
