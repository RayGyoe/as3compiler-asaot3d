'use strict';
// Batch 35 (roadmap v2): bake shared GPU/GLSL tables for NycShaderLib + NycTables.
// Produces assets/nyc/v2/tables/ (+ mirror to apps/nyc-m36/assets/nyc/v2/tables/) and
// tables-manifest.json recording sizes, sha256, mip offsets and sampler contracts.
// Every table is cross-checked against batch-33 reference exports or three@0.188.0 constants.
const fs = require('fs');
const path = require('path');
const zlib = require('zlib');
const crypto = require('crypto');
const { startAbServer } = require('./ab-server.cjs');
const { launchChrome, sleep } = require('./cdp.cjs');

const REPO = path.resolve(__dirname, '..', '..');
const REF_DIR = process.env.NYC_REF_DIR || path.join(REPO, 'temp', 'refnew', 'slop-3c90d3d');
const OUT_REPO = path.join(REPO, 'assets', 'nyc', 'v2', 'tables');
const OUT_APP = path.join(REPO, 'apps', 'nyc-m36', 'assets', 'nyc', 'v2', 'tables');

function sha256(buf) { return crypto.createHash('sha256').update(buf).digest('hex'); }

// Exact THREE.DataUtils.toHalfFloat from three@0.188.0 (baseTable/shiftTable lookup, truncation).
const HALF_TABLES = (() => {
  const baseTable = new Uint32Array(512), shiftTable = new Uint32Array(512);
  for (let i = 0; i < 256; ++i) {
    const e = i - 127;
    if (e < -27) {
      baseTable[i] = 0x0000; baseTable[i | 0x100] = 0x8000;
      shiftTable[i] = 24; shiftTable[i | 0x100] = 24;
    } else if (e < -14) {
      baseTable[i] = 0x0400 >> (-e - 14); baseTable[i | 0x100] = (0x0400 >> (-e - 14)) | 0x8000;
      shiftTable[i] = -e - 1; shiftTable[i | 0x100] = -e - 1;
    } else if (e <= 15) {
      baseTable[i] = (e + 15) << 10; baseTable[i | 0x100] = ((e + 15) << 10) | 0x8000;
      shiftTable[i] = 13; shiftTable[i | 0x100] = 13;
    } else if (e < 128) {
      baseTable[i] = 0x7c00; baseTable[i | 0x100] = 0xfc00;
      shiftTable[i] = 24; shiftTable[i | 0x100] = 24;
    } else {
      baseTable[i] = 0x7c00; baseTable[i | 0x100] = 0xfc00;
      shiftTable[i] = 13; shiftTable[i | 0x100] = 13;
    }
  }
  return { baseTable, shiftTable, f32: new Float32Array(1), u32: null };
})();
HALF_TABLES.u32 = new Uint32Array(HALF_TABLES.f32.buffer);
function toHalf(val) {
  HALF_TABLES.f32[0] = Math.max(-65504, Math.min(65504, val));
  const f = HALF_TABLES.u32[0];
  const e = (f >> 23) & 0x1ff;
  return (HALF_TABLES.baseTable[e] + ((f & 0x007fffff) >> HALF_TABLES.shiftTable[e])) & 0xffff;
}
function halfToFloat(h) {
  const s = (h & 0x8000) ? -1 : 1, e = (h >> 10) & 0x1f, m = h & 0x3ff;
  if (e === 0) return s * Math.pow(2, -14) * (m / 1024);
  if (e === 31) return m ? NaN : s * Infinity;
  return s * Math.pow(2, e - 15) * (1 + m / 1024);
}

function mulberry32(seed) {
  let s = seed >>> 0;
  return () => {
    s = (s + 0x6d2b79f5) | 0;
    let t = Math.imul(s ^ (s >>> 15), 1 | s);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

// Verbatim math from slop-newyork@3c90d3d tsl-materials.js fft2DInverse + getWaterWaveTexture.
function fft2DInverse(re, im, n) {
  const ar = new Float64Array(n);
  const ai = new Float64Array(n);
  const fft1D = () => {
    for (let i = 1, j = 0; i < n; i++) {
      let bit = n >> 1;
      for (; j & bit; bit >>= 1) j ^= bit;
      j ^= bit;
      if (i < j) { let t = ar[i]; ar[i] = ar[j]; ar[j] = t; t = ai[i]; ai[i] = ai[j]; ai[j] = t; }
    }
    for (let len = 2; len <= n; len <<= 1) {
      const half = len >> 1;
      const wr = Math.cos((2 * Math.PI) / len), wi = Math.sin((2 * Math.PI) / len);
      for (let i = 0; i < n; i += len) {
        let cr = 1, ci = 0;
        for (let k = 0; k < half; k++) {
          const a = i + k, b = a + half;
          const tr = ar[b] * cr - ai[b] * ci, ti = ar[b] * ci + ai[b] * cr;
          ar[b] = ar[a] - tr; ai[b] = ai[a] - ti;
          ar[a] += tr; ai[a] += ti;
          const nr = cr * wr - ci * wi;
          ci = cr * wi + ci * wr;
          cr = nr;
        }
      }
    }
  };
  for (let pass = 0; pass < 2; pass++) {
    for (let r = 0; r < n; r++) {
      for (let c = 0; c < n; c++) { const idx = pass === 0 ? r * n + c : c * n + r; ar[c] = re[idx]; ai[c] = im[idx]; }
      fft1D();
      for (let c = 0; c < n; c++) { const idx = pass === 0 ? r * n + c : c * n + r; re[idx] = ar[c]; im[idx] = ai[c]; }
    }
  }
}

function computeWaterWaveMips() {
  const N = 256, size = N * N;
  const rand = mulberry32(0x2f6b9d1);
  const gRe = new Float64Array(size), gIm = new Float64Array(size);
  for (let i = 0; i < size; i++) {
    const r = Math.sqrt(-2 * Math.log(Math.max(rand(), 1e-9)));
    const a = 2 * Math.PI * rand();
    gRe[i] = r * Math.cos(a); gIm[i] = r * Math.sin(a);
  }
  const sRe = new Float64Array(size), sIm = new Float64Array(size);
  const hRe = new Float64Array(size), hIm = new Float64Array(size);
  const kPeak = 5.0, kCut = 56.0, windU = Math.cos(0.3), windV = Math.sin(0.3);
  for (let y = 0; y < N; y++) {
    const ky = y < N / 2 ? y : y - N;
    for (let x = 0; x < N; x++) {
      const kx = x < N / 2 ? x : x - N, k = Math.hypot(kx, ky);
      if (k < 1 || k > N / 2 - 2) continue;
      const c = (kx * windU + ky * windV) / k;
      const spread = 0.22 + c * c;
      const amp = Math.sqrt(spread * Math.exp(-1.25 * Math.pow(kPeak / k, 2) - Math.pow(k / kCut, 2))) / (k * k);
      const i = y * N + x, m = ((N - y) % N) * N + ((N - x) % N);
      const aRe = (gRe[i] + gRe[m]) * amp, aIm = (gIm[i] - gIm[m]) * amp;
      hRe[i] = aRe; hIm[i] = aIm;
      sRe[i] = -kx * aIm - ky * aRe; sIm[i] = kx * aRe - ky * aIm;
    }
  }
  fft2DInverse(sRe, sIm, N);
  fft2DInverse(hRe, hIm, N);
  let s2 = 0, h2 = 0;
  for (let i = 0; i < size; i++) { s2 += sRe[i] * sRe[i] + sIm[i] * sIm[i]; h2 += hRe[i] * hRe[i]; }
  const sNorm = 1 / Math.sqrt(s2 / size), hNorm = 1 / Math.sqrt(h2 / size);
  let w = N, level = new Float32Array(size * 4);
  for (let i = 0; i < size; i++) {
    const sx = sRe[i] * sNorm, sy = sIm[i] * sNorm;
    level[i * 4] = sx; level[i * 4 + 1] = sy; level[i * 4 + 2] = sx * sx + sy * sy; level[i * 4 + 3] = hRe[i] * hNorm;
  }
  const mipLevels = [], offsets = [];
  let total = 0;
  for (;;) {
    const u16 = new Uint16Array(level.length);
    for (let i = 0; i < level.length; i++) u16[i] = toHalf(level[i]);
    offsets.push({ level: offsets.length, w, h: w, byteOffset: total, byteLength: u16.byteLength });
    mipLevels.push(Buffer.from(u16.buffer, u16.byteOffset, u16.byteLength));
    total += u16.byteLength;
    if (w === 1) break;
    const h = w >> 1, next = new Float32Array(h * h * 4);
    for (let y = 0; y < h; y++) {
      for (let x = 0; x < h; x++) {
        for (let c = 0; c < 4; c++) {
          const a = (2 * y * w + 2 * x) * 4 + c;
          next[(y * h + x) * 4 + c] = 0.25 * (level[a] + level[a + 4] + level[a + w * 4] + level[a + w * 4 + 4]);
        }
      }
    }
    level = next; w = h;
  }
  return { packed: Buffer.concat(mipLevels), offsets, mip0Half: mipLevels[0] };
}

function computeNoiseMips() {
  const N = 256;
  const data = new Uint8Array(N * N * 4);
  let seed = 0x2545f491;
  for (let i = 0; i < data.length; i++) { seed ^= seed << 13; seed ^= seed >>> 17; seed ^= seed << 5; data[i] = seed >>> 24; }
  // Store byte values (0..255 integers are exact in float16!) as RGBA16F so component order .rgba is
  // identical on D3D12 (R16G16B16A16_FLOAT), WebGL2 (GL_RGBA16F) and Metal; GLSL scales by 1/255.
  const mips = [], offsets = [];
  let level = new Float32Array(N * N * 4);
  for (let i = 0; i < level.length; i++) level[i] = data[i];
  let w = N, total = 0;
  for (;;) {
    const u16 = new Uint16Array(level.length);
    for (let i = 0; i < level.length; i++) u16[i] = toHalf(level[i]);
    const b = Buffer.from(u16.buffer, u16.byteOffset, u16.byteLength);
    offsets.push({ level: offsets.length, w, h: w, byteOffset: total, byteLength: b.length });
    mips.push(b); total += b.length;
    if (w === 1) break;
    const h = w >> 1, next = new Float32Array(h * h * 4);
    for (let y = 0; y < h; y++) {
      for (let x = 0; x < h; x++) {
        for (let c = 0; c < 4; c++) {
          const sum = level[(2 * y * w + 2 * x) * 4 + c] + level[(2 * y * w + 2 * x + 1) * 4 + c]
            + level[((2 * y + 1) * w + 2 * x) * 4 + c] + level[((2 * y + 1) * w + 2 * x + 1) * 4 + c];
          next[(y * h + x) * 4 + c] = sum * 0.25;
        }
      }
    }
    level = next; w = h;
  }
  return { data, packed: Buffer.concat(mips), offsets, mip0U16: mips[0] };
}

// Extract the exact 512 uint16 DATA hex literals from three 0.188 build/three.nodes.js DFGLUT section.
function extractThreeDfgData() {
  const s = fs.readFileSync(path.join(REPO, 'temp', 'three-cdn-cache', 'build', 'three.nodes.js'), 'utf8');
  const endMarker = s.indexOf("lut.name = 'DFG_LUT'");
  if (endMarker < 0) throw new Error('DFG_LUT marker not found in three.nodes.js');
  const head = s.slice(Math.max(0, endMarker - 20000), endMarker);
  const arrStart = head.lastIndexOf('DATA =') >= 0 ? head.lastIndexOf('DATA =') : head.lastIndexOf('DATA');
  const dataBlock = head.slice(arrStart);
  const hexes = dataBlock.match(/0x[0-9a-fA-F]{1,4}/g) || [];
  if (hexes.length !== 512) throw new Error('expected 512 uint16 DATA values, got ' + hexes.length);
  const buf = Buffer.alloc(1024);
  for (let i = 0; i < 512; i++) buf.writeUInt16LE(parseInt(hexes[i], 16), i * 2);
  return buf;
}

// Synthesize a deterministic analytic 16-slice equirect IBL atlas (same 1024x512 layout as ibl-*).
// C(d, r) = mix(base(d), gray(luma(base)), r * 0.5), base(d) = d*0.5+0.5. Used for exact LOD/texel tests.
function synthPmremAtlas() {
  const TW = 256, TH = 128, SLICES = 16, COLS = 4, ROWS = 4;
  const outW = TW * COLS, outH = TH * ROWS;
  const buf = Buffer.alloc(outW * outH * 8);
  for (let k = 0; k < SLICES; k++) {
    const rough = k / (SLICES - 1);
    const tx0 = (k % COLS) * TW, ty0 = Math.floor(k / COLS) * TH;
    for (let y = 0; y < TH; y++) {
      const t = (y + 0.5) / TH;
      const tPolar = t * Math.PI;
      for (let x = 0; x < TW; x++) {
        const u = (x + 0.5) / TW;
        const theta = (u - 0.5) * Math.PI * 2;
        const dx = Math.sin(tPolar) * Math.cos(theta), dy = Math.cos(tPolar), dz = Math.sin(tPolar) * Math.sin(theta);
        const br = dx * 0.5 + 0.5, bg = dy * 0.5 + 0.5, bb = dz * 0.5 + 0.5;
        const luma = 0.2126 * br + 0.7152 * bg + 0.0722 * bb;
        const f = rough * 0.5;
        const cr = br + (luma - br) * f, cg = bg + (luma - bg) * f, cb = bb + (luma - bb) * f;
        const off = ((ty0 + y) * outW + (tx0 + x)) * 8;
        buf.writeUInt16LE(toHalf(cr), off);
        buf.writeUInt16LE(toHalf(cg), off + 2);
        buf.writeUInt16LE(toHalf(cb), off + 4);
        buf.writeUInt16LE(toHalf(1), off + 6);
      }
    }
  }
  return buf;
}

const PAGE_INSTALL = `
window.__b35Install = () => {
  const ab = window.__ab;
  const h = ab.__internals.h;
  const T = ab.THREE;
  const cache = {};
  function b64(u8) {
    let s = ''; const CH = 0x8000;
    for (let i = 0; i < u8.length; i += CH) s += String.fromCharCode.apply(null, u8.subarray(i, i + CH));
    return btoa(s);
  }
  function pull(id, off, len) { const u8 = cache[id]; return b64(u8.subarray(off, Math.min(u8.length, off + len))); }
  function release(id) { delete cache[id]; }

  function storeHeight() {
    const hm = h.heightMap;
    const u8 = new Uint8Array(hm.data.buffer, hm.data.byteOffset, hm.data.byteLength);
    cache['hf32'] = u8;
    return { width: hm.width, depth: hm.depth, minX: hm.minX, minZ: hm.minZ, cell: hm.cell, byteLength: u8.byteLength };
  }

  async function bakePmremTruth(preset) {
    const tsl = await import('three/tsl');
    const r = h.renderer, ls = h.lightingSystem;
    ls.applyPreset(preset, true);
    const envTex = ls.envRenderTarget.texture;
    const dirs = [];
    // 16 well-spread directions (azimuth * elevation) + near zenith / horizon / below horizon cases
    const azs = [0, 0.9, 1.7, 2.6, 3.4, 4.3, 5.1, 5.9];
    for (const el of [1.25, 0.45, -0.35]) {
      for (let i = 0; i < (el === 0.45 ? 8 : 4); i++) {
        const a = azs[i * (el === 0.45 ? 1 : 2) % azs.length];
        dirs.push([Math.cos(el) * Math.cos(a), Math.sin(el), Math.cos(el) * Math.sin(a)]);
      }
    }
    dirs.push([0, 1, 0], [0, -1, 0], [0.02, 0.98, 0.17], [0.7, 0.03, -0.7]);
    const roughs = [];
    for (let k = 0; k < 16; k += 3) roughs.push({ r: k / 15, exactSlice: true });
    for (const r of [0.04, 0.19, 0.37, 0.53, 0.74, 0.91]) roughs.push({ r, exactSlice: false });
    const rt = new T.RenderTarget(1, 1, { type: T.FloatType, format: T.RGBAFormat, depthBuffer: false });
    const cam = new T.OrthographicCamera(-1, 1, 1, -1, 0, 1);
    let mat = null, quad = null;
    const pts = [];
    for (const d of dirs) {
      const len = Math.hypot(d[0], d[1], d[2]);
      const dir = [d[0] / len, d[1] / len, d[2] / len];
      for (const rr of roughs) {
        const col = tsl.pmremTexture(envTex, tsl.vec3(dir[0], dir[1], dir[2]), tsl.float(rr.r)).rgb;
        if (!mat) { mat = new T.NodeMaterial(); mat.depthTest = false; mat.depthWrite = false; mat.colorNode = tsl.vec4(col, 1); quad = T.QuadMesh ? new T.QuadMesh(mat) : new T.Mesh(new T.PlaneGeometry(2, 2), mat); }
        else { mat.colorNode = tsl.vec4(col, 1); mat.needsUpdate = true; }
        r.setRenderTarget(rt); r.render(quad, cam); r.setRenderTarget(null);
        const px = await r.readRenderTargetPixelsAsync(rt, 0, 0, 1, 1);
        pts.push({ dir, rough: rr.r, exactSlice: rr.exactSlice, rgb: [px[0], px[1], px[2]] });
      }
    }
    mat.dispose(); rt.dispose();
    ls.applyPreset('golden', true);
    return { preset, points: pts };
  }

  return { cache, storeHeight, bakePmremTruth, pull, release };
};
true;
`;

async function pullBlob(ch, id, byteLength) {
  const parts = [];
  const CH = 1024 * 1024; // 1 MB raw per pull (CDP-safe)
  for (let off = 0; off < byteLength; off += CH) {
    const n = Math.min(byteLength - off, CH);
    const b64s = await ch.eval(`window.__b35.pull(${JSON.stringify(id)}, ${off}, ${n})`);
    parts.push(Buffer.from(b64s, 'base64'));
  }
  await ch.eval(`window.__b35.release(${JSON.stringify(id)})`);
  return Buffer.concat(parts);
}

function writeTable(relName, rawBuf, compress) {
  const cleanRel = compress && relName.endsWith('.z') ? relName.slice(0, -2) : relName;
  const outName = compress ? cleanRel + '.z' : cleanRel;
  const data = compress ? zlib.deflateSync(rawBuf, { level: 9 }) : rawBuf;
  fs.mkdirSync(path.dirname(path.join(OUT_REPO, outName)), { recursive: true });
  fs.writeFileSync(path.join(OUT_REPO, outName), data);
  fs.mkdirSync(path.dirname(path.join(OUT_APP, outName)), { recursive: true });
  fs.writeFileSync(path.join(OUT_APP, outName), data);
  return { file: 'assets/nyc/v2/tables/' + outName, compressed: !!compress, bytes: data.length, rawBytes: rawBuf.length, sha256: sha256(data), rawSha256: sha256(rawBuf) };
}

async function main() {
  const t0 = Date.now();
  const assetsDir = path.join(REPO, 'assets', 'nyc', 'v2');
  const cat = JSON.parse(fs.readFileSync(path.join(assetsDir, 'tex', 'catalog.json'), 'utf8'));
  const catArr = Array.isArray(cat.textures || cat.items) ? (cat.textures || cat.items) : Object.values(cat.textures || cat.items || cat);
  const t24Meta = catArr.find((x) => (x.id || x.catalogId) === 't24');
  const t23Meta = catArr.find((x) => (x.id || x.catalogId) === 't23');
  const t20Meta = catArr.find((x) => (x.id || x.catalogId) === 't20');
  if (!t24Meta || !t23Meta || !t20Meta) throw new Error('missing t20/t23/t24 in catalog.json');

  // 1) Noise table (pure Node, verified byte-exact vs baked t24 level 0)
  const noise = computeNoiseMips();
  const t24Raw = zlib.inflateSync(fs.readFileSync(path.join(REPO, t24Meta.file)));
  const t24M0 = t24Raw.subarray(t24Meta.mipChain[0].byteOffset, t24Meta.mipChain[0].byteOffset + t24Meta.mipChain[0].byteLength);
  let noiseMatch = 0;
  for (let i = 0; i < noise.data.length; i++) if (noise.data[i] === t24M0[i]) noiseMatch++;
  if (noiseMatch !== noise.data.length) throw new Error('noise mip0 mismatch vs t24: ' + noiseMatch + '/' + noise.data.length);
  console.log('[b35] noise table mip0 matches t24 byte-for-byte (262144/262144)');

  // 2) Water wave IFFT (pure Node exact math, verified vs baked t23)
  const water = computeWaterWaveMips();
  const t23Raw = zlib.inflateSync(fs.readFileSync(path.join(REPO, t23Meta.file)));
  console.log('[b35] t23 raw length=' + t23Raw.length + ' mipChain0=' + JSON.stringify(t23Meta.mipChain[0]));
  // t23 `image.data` (first 524288 bytes) is level 0 half floats.
  let totalWaterWords = 0, exactWaterWords = 0;
  for (let lv = 0; lv < t23Meta.mipChain.length; lv++) {
    const mc = t23Meta.mipChain[lv];
    const ref = t23Raw.subarray(mc.byteOffset, mc.byteOffset + mc.byteLength);
    const ours = water.packed.subarray(water.offsets[lv].byteOffset, water.offsets[lv].byteOffset + water.offsets[lv].byteLength);
    let ex = 0, maxD = 0;
    for (let i = 0; i < mc.byteLength / 2; i++) {
      const a = ours.readUInt16LE(i * 2), b = ref.readUInt16LE(i * 2);
      if (a === b) ex++; else maxD = Math.max(maxD, Math.abs(a - b));
    }
    console.log('[b35] water mip ' + lv + ' exact half words=' + ex + '/' + (mc.byteLength / 2) + ' maxULPdiff=' + maxD);
    totalWaterWords += mc.byteLength / 2; exactWaterWords += ex;
  }
  if (exactWaterWords !== totalWaterWords) throw new Error('water IFFT mips differ from reference t23 mipChain: ' + exactWaterWords + '/' + totalWaterWords);

  // 3) DFG LUT from three 0.188 DATA constants, verified vs t20
  const dfgBuf = extractThreeDfgData();
  const t20Raw = zlib.inflateSync(fs.readFileSync(path.join(REPO, t20Meta.file)));
  if (!dfgBuf.equals(t20Raw.subarray(0, 1024))) throw new Error('DFG LUT from three.nodes.js DATA differs from t20 export');
  console.log('[b35] DFG LUT matches three.nodes.js DATA and t20 (1024/1024 bytes)');

  // 4) Synthesized PMREM analytic atlas
  const synthPm = synthPmremAtlas();

  // 5) Reference page: exact Float32 heightmap + PMREM truth points
  const srv = await startAbServer({ refDir: REF_DIR, cacheDir: path.join(REPO, 'temp', 'three-cdn-cache') });
  const ch = await launchChrome({ width: 1440, height: 900, headless: true });
  let hmInfo = null, hmF32 = null, truthGolden = null;
  try {
    await ch.send('Page.navigate', { url: srv.url + '/?msaa=0' });
    let ok = false;
    for (let i = 0; i < 120; i++) { await sleep(1000); if (await ch.eval('!!window.__ab').catch(() => false)) { ok = true; break; } }
    if (!ok) throw new Error('reference __ab never became ready');
    await sleep(2500);
    await ch.eval('window.__ab.prepare()');
    await ch.eval(PAGE_INSTALL + '\nwindow.__b35 = window.__b35Install();');
    hmInfo = await ch.eval('window.__b35.storeHeight()');
    hmF32 = await pullBlob(ch, 'hf32', hmInfo.byteLength);
    console.log('[b35] pulled reference heightmap Float32 ' + hmF32.length + ' B in ' + ((Date.now() - t0) / 1000).toFixed(1) + 's');
    truthGolden = await ch.eval('window.__b35.bakePmremTruth("golden")', 180000);
    console.log('[b35] baked PMREM truth points: ' + truthGolden.points.length);
  } finally {
    await ch.close();
    srv.close && srv.close();
    if (srv.server && srv.server.close) srv.server.close();
  }

  // Cross-check Float32 heightmap -> half conversion against batch-33 heightmap.r16f.z
  if (hmInfo.width !== 1248 || hmInfo.depth !== 3501 || hmInfo.minX !== -2242 || hmInfo.minZ !== -7316 || hmInfo.cell !== 4) {
    throw new Error('heightmap metadata changed from batch-33 pin: ' + JSON.stringify(hmInfo));
  }
  const r16 = zlib.inflateSync(fs.readFileSync(path.join(assetsDir, 'light', 'heightmap.r16f.z')));
  const f32 = new Float32Array(hmF32.buffer, hmF32.byteOffset, hmF32.length / 4);
  let halfExact = 0, nonZero = 0;
  for (let i = 0; i < f32.length; i++) {
    const hv = f32[i] > 0 ? toHalf(f32[i]) : 0;
    const ref = r16.readUInt16LE(i * 2);
    if (ref !== 0) nonZero++;
    if (hv === ref) halfExact++;
  }
  if (halfExact !== f32.length) throw new Error('f32 heightmap half roundtrip differs from baked r16f at ' + (f32.length - halfExact) + ' cells');
  console.log('[b35] heightmap f32 -> half matches baked r16f 100% (' + halfExact + '/' + f32.length + ' cells, nonzero=' + nonZero + ')');

  // Write all tables & manifest
  const files = [];
  files.push({ name: 'heightmapF32', ...writeTable('heightmap.f32.z', hmF32, true), format: 'r32f-le-float32', w: hmInfo.width, h: hmInfo.depth, minX: hmInfo.minX, minZ: hmInfo.minZ, cell: hmInfo.cell, row0IsMinZ: true });
  files.push({ name: 'noiseTableRGBA16FMips', ...writeTable('noise-table.rgba16f.mips.z', noise.packed, true), format: 'rgba16f-le', scale: 'values are 0..255 byte units; multiply sampled value by (1/255)', w: 256, h: 256, mipCount: 9, mipLevels: noise.offsets });
  files.push({ name: 'waterWaveRGBA16FMips', ...writeTable('water-wave.rgba16f.mips.z', water.packed, true), format: 'rgba16f-le', w: 256, h: 256, mipCount: 9, mipLevels: water.offsets });
  files.push({ name: 'dfgLutRG16F', ...writeTable('dfg-lut.rg16f.z', dfgBuf, true), format: 'rg16f-le', w: 16, h: 16 });
  files.push({ name: 'pmremSynthRGBA16F', ...writeTable('pmrem-synth.rgba16f.z', synthPm, true), format: 'rgba16f-le', w: 1024, h: 512, tileW: 256, tileH: 128, cols: 4, rows: 4, slices: 16 });

  const manifest = {
    version: 1,
    batch: 35,
    generatedAt: new Date().toISOString(),
    refCommit: '3c90d3d6d80a60a15c422c9c4e77b3a3501fdad2',
    threeVersion: '0.188.0',
    crossChecks: {
      noiseM0ExactBytes: noiseMatch,
      waterAllMipsExactHalfWords: exactWaterWords, waterTotalHalfWords: totalWaterWords,
      dfgExactBytesVsThreeDataAndT20: true,
      heightmapF32ToR16fExactCells: halfExact,
      heightmapTotalCells: f32.length,
    },
    samplerContracts: {
      noiseTable: { format: 'rgbaHalfFloat', scale: 'half values hold integer byte values 0..255 at mip0; GLSL multiplies by (1/255)', channels: 'R,G,B,A are the 4 independent PRNG channels in original order (rgbaHalfFloat uses R16G16B16A16 / GL_RGBA16F on every backend)', wrap: 'repeat', filter: 'linear + trilinear mip (9 uploaded mip levels)', tV: 'row 0 of data is at v=0 (verified by GPU probe)' },
      waterWave: { format: 'rgbaHalfFloat', channels: 'R,G = slope dh/du, dh/dv (unit RMS); B = slope^2 (squared magnitude) for LEAN variance; A = height (unit RMS)', wrap: 'repeat', filter: 'linear mipmap linear, anisotropy 8', customMips: 'reference LEAN box-filtered mips uploaded per level via mipLevel render or mip staging' },
      heightmap: { format: 'r32f', lookup: 'texelFetch integer cell lookup identical to city-light createLookUp: i=floor((x-minX)/4), j=floor((z-minZ)/4), 0 outside [0,w)x[0,h); row j is at texture y=j', wrap: 'clamp', filter: 'nearest' },
      dfgLut: { format: 'rg16f', uv: 'vec2(roughness, dotNV)', wrap: 'clamp', filter: 'linear, textureLod(..., 0.0)' },
      iblAtlas: { layout: '1024x512 RGBA16F, 4x4 tiles of 256x128, tile k corresponds to roughness k/15 (k=0..15)', dirToTexel: 'u=atan(d.z,d.x)/(2PI)+0.5; t=acos(clamp(d.y,-1,1))/PI (t=0 zenith = row 0 of tile); GLSL texel row = tileRow*128 + t*128 (v=0 is data row 0)', files: ['assets/nyc/v2/env/ibl-golden.rgba16f.z', 'assets/nyc/v2/env/ibl-midday.rgba16f.z', 'assets/nyc/v2/env/ibl-twilight.rgba16f.z', 'assets/nyc/v2/env/ibl-midnight.rgba16f.z'] },
    },
    files,
    pmremTruth: truthGolden,
  };

  const mfBuf = Buffer.from(JSON.stringify(manifest, null, 2), 'utf8');
  fs.writeFileSync(path.join(OUT_REPO, 'tables-manifest.json'), mfBuf);
  fs.writeFileSync(path.join(OUT_APP, 'tables-manifest.json'), mfBuf);
  console.log('[b35] tables baked into ' + OUT_REPO + ' in ' + ((Date.now() - t0) / 1000).toFixed(1) + 's');
  for (const f of files) console.log('  ' + f.file + ' ' + (f.bytes / 1024).toFixed(1) + ' KB (raw ' + (f.rawBytes / 1024).toFixed(1) + ' KB)');
}

main().then(() => process.exit(0)).catch((e) => { console.error(e); process.exit(1); });
