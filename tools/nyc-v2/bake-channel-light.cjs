'use strict';
// Batch 39 offline bake: sample reference `channelLight(0..11)` mean RGB over one full
// 450 s spot-schedule period (SPOT_SECONDS=9, SPOTS=10, both groups repeat every 50 cues -> 450 s).
// Uses the real reference WebGPU BillboardChannels atlas mip 9 via __ab.__internals.h.
// Writes assets/nyc/v2/light/channel-light.r32f.z (900 * 12 * 3 little-endian f32, t-major) + .json manifest.
const fs = require('fs');
const path = require('path');
const zlib = require('zlib');
const { startAbServer } = require('./ab-server.cjs');
const { launchChrome, sleep } = require('./cdp.cjs');

const PERIOD = 450; // s
const DT = 0.5;     // s per table entry
const SAMPLES = PERIOD / DT; // 900
const CHANNELS = 12;

async function main() {
  const R = path.resolve(__dirname, '..', '..');
  const refDir = path.join(R, 'temp/refnew/slop-3c90d3d');
  const srv = await startAbServer({ refDir, cacheDir: path.join(R, 'temp/three-cdn-cache') });
  let cdp = null;
  for (let a = 0; a < 6 && !cdp; a++) {
    try { cdp = await launchChrome({ width: 1440, height: 900, headless: true }); }
    catch (e) { console.log('chrome retry: ' + e.message.slice(0, 120)); await sleep(300); }
  }
  if (!cdp) throw new Error('chrome failed');
  try {
    await cdp.send('Page.navigate', { url: srv.url + '/?msaa=0' });
    const t0 = Date.now();
    while (Date.now() - t0 < 150000) {
      const ok = await cdp.eval('!!(window.__ab && typeof window.__ab.prepare === "function")').catch(() => false);
      if (ok) break;
      await sleep(500);
    }
    const prep = await cdp.eval('window.__ab.prepare()', 120000);
    console.log('prepare ok:', JSON.stringify(prep).slice(0, 160));

    // Setup a 12x1 float render target with 12 quads, each fragmentNode = channelLight(i).
    await cdp.eval(`(() => {
      const ab = window.__ab, h = ab.__internals.h;
      const { renderer, THREE, channelLight } = h;
      const scene = new THREE.Scene();
      const cam = new THREE.OrthographicCamera(-1, 1, 1, -1, 0, 10);
      cam.position.z = 5; cam.lookAt(0, 0, 0); cam.updateMatrixWorld(true);
      const meshes = [];
      for (let i = 0; i < 12; i++) {
        const m = new THREE.NodeMaterial();
        m.fragmentNode = channelLight(i);
        m.depthTest = false; m.depthWrite = false;
        const q = new THREE.Mesh(new THREE.PlaneGeometry(2 / 12, 2), m);
        q.position.set(-1 + (i + 0.5) * (2 / 12), 0, 0);
        q.frustumCulled = false;
        scene.add(q); meshes.push(q);
      }
      const rt = new THREE.RenderTarget(12, 1, { type: THREE.FloatType, format: THREE.RGBAFormat, depthBuffer: false });
      window.__clbake = { scene, cam, rt, oldTone: renderer.toneMapping, oldCS: renderer.outputColorSpace };
      renderer.toneMapping = THREE.NoToneMapping;
      renderer.outputColorSpace = THREE.LinearSRGBColorSpace;
      renderer.autoClear = true;
      return 'setup-ok';
    })()`, 60000).then((r) => console.log('bake setup:', r));

    // Park camera near Times Square screens so billboard tiles are wanted & updated.
    await cdp.eval(`(() => {
      const cam = window.__ab.camera;
      cam.position.set(-560, 20, -240);
      cam.lookAt(-595, 35, -150);
      cam.updateMatrixWorld(true);
      window.__ab.__internals.h.cameraSystem.currentPos.set(-560, 20, -240);
      return cam.position.toArray();
    })()`, 30000);

    const all = [];
    const STEPS_PER_SAMPLE = 30; // 30 * 1/60 s = 0.5 s
    for (let k = 0; k < SAMPLES; k++) {
      // Advance 0.5 s at 60 Hz steps of billboard ad clock (matching main.js per-frame update).
      await cdp.eval(`(() => {
        const h = window.__ab.__internals.h, cam = window.__ab.camera;
        if (window.__clBakeNow === undefined) window.__clBakeNow = 0;
        for (let s = 0; s < ${STEPS_PER_SAMPLE}; s++) {
          window.__clBakeNow += 1 / 60;
          h.billboards.update(h.renderer, cam, window.__clBakeNow);
        }
        const b = window.__clbake;
        h.renderer.setRenderTarget(b.rt);
        h.renderer.render(b.scene, b.cam);
        h.renderer.setRenderTarget(null);
        return window.__clBakeNow;
      })()`, 60000);
      const row = await cdp.eval(`(async () => {
        const b = window.__clbake, h = window.__ab.__internals.h;
        const buf = await h.renderer.readRenderTargetPixelsAsync(b.rt, 0, 0, 12, 1);
        const out = [];
        for (let c = 0; c < 12; c++) { out.push(buf[c * 4], buf[c * 4 + 1], buf[c * 4 + 2]); }
        return out;
      })()`, 60000);
      if (!row || row.length !== 36) throw new Error('bad row at sample ' + k + ': ' + JSON.stringify(row));
      all.push(row);
      if (k % 150 === 0) console.log('sample ' + k + '/' + SAMPLES + ' ch0=' + row.slice(0, 3).map((v) => v.toFixed(4)).join(','));
    }

    // Restore renderer state in page
    await cdp.eval(`(() => {
      const b = window.__clbake, h = window.__ab.__internals.h;
      h.renderer.toneMapping = b.oldTone; h.renderer.outputColorSpace = b.oldCS;
      return 'restored';
    })()`);

    const flat = new Float32Array(SAMPLES * CHANNELS * 3);
    for (let k = 0; k < SAMPLES; k++) for (let j = 0; j < 36; j++) flat[k * 36 + j] = all[k][j];
    const raw = Buffer.from(flat.buffer);
    const z = zlib.deflateSync(raw, { level: 9 });
    const outDir = path.join(R, 'apps/nyc-m36/assets/nyc/v2/light');
    fs.mkdirSync(outDir, { recursive: true });
    fs.writeFileSync(path.join(outDir, 'channel-light.r32f.z'), z);
    const meta = {
      file: 'assets/nyc/v2/light/channel-light.r32f.z',
      kind: 'channel-light-r32f-zlib',
      period: PERIOD, dt: DT, samples: SAMPLES, channels: CHANNELS,
      layout: 'row k = sample at t=k*dt (k=0 at t=0.5s), 12 channels * rgb linear floats',
      uncompressedBytes: raw.length, compressedBytes: z.length,
      note: 'Sampled from reference billboard atlas mip9 channelLight(i) after 30 steps of 1/60s per 0.5s bin; at runtime wrap t into [0,450).',
    };
    fs.writeFileSync(path.join(outDir, 'channel-light.json'), JSON.stringify(meta, null, 2) + '\n');
    // Copy into already-built site tree too (incremental web publish convenience).
    const siteDir = path.join(R, 'site/nyc-m36/assets/nyc/v2/light');
    if (fs.existsSync(siteDir)) {
      fs.writeFileSync(path.join(siteDir, 'channel-light.r32f.z'), z);
      fs.writeFileSync(path.join(siteDir, 'channel-light.json'), JSON.stringify(meta, null, 2) + '\n');
    }
    console.log('wrote channel-light.r32f.z ' + z.length + ' bytes (raw ' + raw.length + ')');
    // Print first two sample rows summary for sanity
    console.log('sample k=0 ch0..3:', all[0].slice(0, 12).map((v) => +v.toFixed(4)));
    console.log('sample k=40 ch0..3:', all[40].slice(0, 12).map((v) => +v.toFixed(4)));
  } finally {
    await cdp.close().catch(() => {});
    await srv.close();
  }
}

main().catch((e) => { console.error(e); process.exit(1); });
