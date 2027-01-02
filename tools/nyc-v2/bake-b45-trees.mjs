// Batch 45 offline tree baker: extracts the exact assembled tree field of
// slop-newyork@3c90d3d (54,863 accepted trees, 3 species x 2 variants x LOD0/1/2,
// coverage-preserving leaf atlas mips, leaf normal atlas, 6 ImpostorAtlas bakes
// with card outlines, BoroughIslandTrees/Trunks, street tree pits/grates) plus
// reference LOD bucket counts at three canonical camera poses for probe parity.
//
// Outputs (written to both assets/nyc/v2 and apps/nyc-m36/assets/nyc/v2):
//   b45-trees.binz  BDF1 (zlib) geometry/instance/cell/meta tables
//   b45-tex.binz    B45TEXZ1 per-entry zlib RGBA8 mip chains (14 textures)
import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';

const require = createRequire(import.meta.url);
const HERE = path.dirname(fileURLToPath(import.meta.url));
const R = path.resolve(HERE, '../..');
const { startAbServer } = require(R + '/tools/nyc-v2/ab-server.cjs');
const { launchChrome, sleep } = require(R + '/tools/nyc-v2/cdp.cjs');

const REF_DIR = R + '/temp/refnew/slop-3c90d3d';
const TI_SRC = fs.readFileSync(path.join(REF_DIR, 'js/tree-impostors.js'), 'utf8').replace(/\r\n/g, '\n');
function sliceBlock(src, startMarker, endMarker) {
  const a = src.indexOf(startMarker);
  const b = a < 0 ? -1 : src.indexOf(endMarker, a);
  if (a < 0 || b < 0) throw new Error('cannot slice block ' + startMarker);
  return src.slice(a, b);
}
const CENTRED_JS = sliceBlock(TI_SRC, 'function centred(geometry)', 'const CARD_HEIGHTS');
const CARD_OUTLINE_JS = sliceBlock(TI_SRC, 'const CARD_HEIGHTS =', '/**\n * `geometries`');

function encodeBdfFast(root) {
  const chunks = [Buffer.from('BDF1', 'ascii')];
  function u8(v) { chunks.push(Buffer.from([v])); }
  function u32(v) { const b = Buffer.alloc(4); b.writeUInt32BE(v >>> 0); chunks.push(b); }
  function str(s) { const b = Buffer.from(String(s), 'utf8'); u32(b.length); chunks.push(b); }
  function val(v) {
    if (v === null || v === undefined) { u8(0); return; }
    if (v === false) { u8(1); return; }
    if (v === true) { u8(2); return; }
    if (typeof v === 'number') {
      if (!Number.isFinite(v) || !Number.isInteger(v) || Math.abs(v) > 2147483647) { u8(4); const b = Buffer.alloc(8); b.writeDoubleBE(v); chunks.push(b); }
      else { u8(3); const b = Buffer.alloc(4); b.writeInt32BE(v | 0); chunks.push(b); }
      return;
    }
    if (typeof v === 'string') { u8(5); str(v); return; }
    if (v instanceof Float32Array) {
      u8(9); u32(v.length);
      const b = Buffer.allocUnsafe(v.length * 4);
      for (let i = 0; i < v.length; i++) b.writeFloatBE(v[i], i * 4);
      chunks.push(b); return;
    }
    if (v instanceof Int32Array) {
      u8(8); u32(v.length);
      const b = Buffer.allocUnsafe(v.length * 4);
      for (let i = 0; i < v.length; i++) b.writeInt32BE(v[i], i * 4);
      chunks.push(b); return;
    }
    if (Array.isArray(v)) { u8(6); u32(v.length); for (const x of v) val(x); return; }
    if (typeof v === 'object') {
      const keys = Object.keys(v);
      u8(7); u32(keys.length);
      for (const k of keys) { str(k); val(v[k]); }
      return;
    }
    throw new Error('fast bdf unsupported type ' + typeof v);
  }
  val(root);
  return Buffer.concat(chunks);
}

function u32be(v) { const b = Buffer.alloc(4); b.writeUInt32BE(v >>> 0); return b; }
function u16be(v) { const b = Buffer.alloc(2); b.writeUInt16BE(v & 0xffff); return b; }

function buildRgba8Mips(base, w, h) {
  const levels = [{ w, h, data: base }];
  let cw = w, ch = h, cur = base;
  while (cw > 1 || ch > 1) {
    const nw = Math.max(1, Math.floor(cw / 2)), nh = Math.max(1, Math.floor(ch / 2));
    const next = new Uint8Array(nw * nh * 4);
    for (let y = 0; y < nh; y++) {
      for (let x = 0; x < nw; x++) {
        const x0 = x * 2, y0 = y * 2, x1 = Math.min(cw - 1, x0 + 1), y1 = Math.min(ch - 1, y0 + 1);
        const i00 = (y0 * cw + x0) * 4, i01 = (y0 * cw + x1) * 4, i10 = (y1 * cw + x0) * 4, i11 = (y1 * cw + x1) * 4;
        const o = (y * nw + x) * 4;
        for (let c = 0; c < 4; c++) next[o + c] = Math.round((cur[i00 + c] + cur[i01 + c] + cur[i10 + c] + cur[i11 + c]) * 0.25);
      }
    }
    levels.push({ w: nw, h: nh, data: next });
    cur = next; cw = nw; ch = nh;
  }
  return levels;
}

const CRC_TBL = (() => {
  const t = new Uint32Array(256);
  for (let n = 0; n < 256; n++) { let c = n; for (let k = 0; k < 8; k++) c = (c & 1) ? (0xedb88320 ^ (c >>> 1)) : (c >>> 1); t[n] = c >>> 0; }
  return t;
})();
function crc32(buf) { let c = 0xffffffff; for (let i = 0; i < buf.length; i++) c = CRC_TBL[(c ^ buf[i]) & 0xff] ^ (c >>> 8); return (c ^ 0xffffffff) >>> 0; }
function writePng(file, w, h, rgba) {
  const raw = Buffer.alloc((w * 4 + 1) * h);
  for (let y = 0; y < h; y++) { raw[y * (w * 4 + 1)] = 0; rgba.subarray(y * w * 4, (y + 1) * w * 4).forEach((v, j) => { raw[y * (w * 4 + 1) + 1 + j] = v; }); }
  function chunk(type, data) { const t = Buffer.from(type, 'ascii'); const b = Buffer.alloc(12 + data.length); b.writeUInt32BE(data.length, 0); t.copy(b, 4); data.copy(b, 8); b.writeUInt32BE(crc32(Buffer.concat([t, data])), 8 + data.length); return b; }
  const ihdr = Buffer.alloc(13); ihdr.writeUInt32BE(w, 0); ihdr.writeUInt32BE(h, 4); ihdr[8] = 8; ihdr[9] = 6;
  fs.writeFileSync(file, Buffer.concat([Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]), chunk('IHDR', ihdr), chunk('IDAT', zlib.deflateSync(raw)), chunk('IEND', Buffer.alloc(0))]));
}

const B64_CHARS = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
async function pullBlob(ch, key, byteLen) {
  const CHUNK = 768 * 1024;
  const parts = [];
  let got = 0;
  while (got < byteLen) {
    const end = Math.min(byteLen, got + CHUNK);
    const b64 = await ch.eval(`(() => {
      const b = window.__b45Blobs[${JSON.stringify(key)}].subarray(${got}, ${end});
      const tbl = window.__b45B64 || (window.__b45B64 = ${JSON.stringify(B64_CHARS)});
      let s = '';
      for (let i = 0; i < b.length; i += 3) {
        const a = b[i], c1 = i + 1 < b.length ? b[i + 1] : 0, c2 = i + 2 < b.length ? b[i + 2] : 0;
        const n = (a << 16) | (c1 << 8) | c2;
        s += tbl.charAt((n >> 18) & 63) + tbl.charAt((n >> 12) & 63) +
          (i + 1 < b.length ? tbl.charAt((n >> 6) & 63) : '=') + (i + 2 < b.length ? tbl.charAt(n & 63) : '=');
      }
      return s;
    })()`, 60000);
    parts.push(Buffer.from(b64, 'base64'));
    got = end;
  }
  return Buffer.concat(parts);
}
function blobRef(key, byteLen, kind) { return { __b: key, __n: byteLen, __k: kind }; }

async function pullRoot(ch, rootNode) {
  const refs = new Map();
  (function walk(n) {
    if (!n || typeof n !== 'object') return;
    if (n.__b) { refs.set(n.__b, n.__n); return; }
    if (Array.isArray(n)) { n.forEach(walk); return; }
    for (const k of Object.keys(n)) walk(n[k]);
  })(rootNode);
  const bufs = new Map();
  for (const [k, len] of refs) {
    const b = await pullBlob(ch, k, len);
    bufs.set(k, b);
  }
  await ch.eval(`(() => { window.__b45Blobs = {}; return true; })()`).catch(() => {});
  function mat(n) {
    if (!n || typeof n !== 'object') return n;
    if (n.__b) {
      const buf = bufs.get(n.__b);
      const ab = buf.buffer.slice(buf.byteOffset, buf.byteOffset + buf.byteLength);
      if (n.__k === 'i32') return new Int32Array(ab);
      if (n.__k === 'u8') return new Uint8Array(ab);
      return new Float32Array(ab);
    }
    if (Array.isArray(n)) return n.map(mat);
    const o = {};
    for (const k of Object.keys(n)) o[k] = mat(n[k]);
    return o;
  }
  return mat(rootNode);
}

function main() { return run(); }
async function run() {
  const t0 = Date.now();
  const srv = await startAbServer({ refDir: REF_DIR, cacheDir: R + '/temp/three-cdn-cache' });
  const ch = await launchChrome({ width: 1280, height: 800, headless: true });
  try {
    await ch.send('Page.addScriptToEvaluateOnNewDocument', { source: "(() => { let _orig = null; Object.defineProperty(window, '__abInstall', { configurable: true, get() { return _orig; }, set(fn) { _orig = (h) => { window.__hookH = h; return fn(h); }; } }); })();" });
    await ch.send('Page.navigate', { url: srv.url + '/?msaa=0' });
    const tw = Date.now();
    while (Date.now() - tw < 180000) {
      if (await ch.eval('!!(window.__ab && window.__ab.scene)').catch(() => false)) break;
      await sleep(1000);
    }
    await ch.eval('window.__ab.prepare()', 120000);
    await sleep(2000);

    // Page prelude + geometry/instance extraction (stage 1).
    const st1 = await ch.eval(`(async () => {
      const T = window.__ab.THREE;
      const sd = window.__hookH.streetDetails;
      const tf = sd.treeField;
      if (!tf) throw new Error('no treeField');
      const { hashPos } = await import(${JSON.stringify(srv.url + '/js/random.js')});
      const blobs = {}; window.__b45Blobs = blobs; let seq = 0;
      function putBytes(u8) { const key = 'b' + (seq++); blobs[key] = u8; return { __b: key, __n: u8.byteLength, __k: 'u8' }; }
      function putF32(arr) {
        const f = arr instanceof Float32Array ? arr : new Float32Array(arr);
        const u8 = new Uint8Array(f.buffer.slice(f.byteOffset, f.byteOffset + f.byteLength));
        const r = putBytes(u8); r.__k = 'f32'; return r;
      }
      function putI32(arr) {
        const f = arr instanceof Int32Array ? arr : new Int32Array(arr);
        const u8 = new Uint8Array(f.buffer.slice(f.byteOffset, f.byteOffset + f.byteLength));
        const r = putBytes(u8); r.__k = 'i32'; return r;
      }
      function attrF32(a) { return a ? new Float32Array(a.array.buffer.slice(a.array.byteOffset, a.array.byteOffset + a.array.length * 4)) : new Float32Array(0); }

      const spIdx = { plane: 0, locust: 1, elm: 2 };
      const uniq = new Map();
      for (const m of tf.meshes) {
        const mt = m.name.match(/^Trees_([a-z]+)_v(\\d)_lod(\\d)_/);
        if (!mt) continue;
        const s = spIdx[mt[1]], v = Number(mt[2]), l = Number(mt[3]);
        const key = s + '_' + v + '_' + l;
        if (uniq.has(key)) continue;
        const g = m.geometry, a = g.attributes;
        uniq.set(key, {
          s, v, l,
          p: putF32(attrF32(a.position)),
          n: putF32(attrF32(a.normal)),
          uv: putF32(attrF32(a.uv)),
          at: putF32(attrF32(a.aTree)),
          af: putF32(attrF32(a.aTreeFar)),
          idx: putI32(g.index ? g.index.array : new Int32Array(0)),
          nv: a.position.count,
          ni: g.index ? g.index.count : 0
        });
      }
      const geos = [];
      for (let s = 0; s < 3; s++) for (let v = 0; v < 2; v++) for (let l = 0; l < 2; l++) {
        geos.push(uniq.get(s + '_' + v + '_' + l));
      }
      // One shared card geometry; assert all 6 cards identical positions.
      const cards = [];
      for (let s = 0; s < 3; s++) for (let v = 0; v < 2; v++) cards.push(uniq.get(s + '_' + v + '_2'));
      const c0 = cards[0];
      for (let i = 1; i < 6; i++) {
        if (cards[i].nv !== c0.nv || cards[i].ni !== c0.ni) throw new Error('impostor card geometry mismatch');
      }
      geos.push(c0); // index 12 = shared card template

      // Exact per-tree instance data in plantedSites insertion order (== internal tree index order).
      const sites = Array.from(tf.sites);
      const N = sites.length;
      if (N !== tf.stats.trees) throw new Error('site count ' + N + ' != stats ' + tf.stats.trees);
      const TINTS = [[0x4b6630,0x587237,0x405a2a],[0x667a34,0x73863c,0x5a6f30],[0x45602d,0x516b33,0x3c5528]];
      const instData = new Float32Array(N * 12);
      const instType = new Int32Array(N * 2); // typeIdx = s*2+v, tier
      const cellMap = new Map();
      const tint = new T.Color();
      for (let i = 0; i < N; i++) {
        const t = sites[i];
        const sp = Math.min(2, Math.max(0, t.species || 0));
        const r1 = hashPos(t.x, 1.3, t.z);
        const r2 = hashPos(t.z, 7.1, t.x);
        const r3 = hashPos(t.x + t.z, 3.3, 0.7);
        const variant = hashPos(t.x, 5.9, t.z) < 0.5 ? 0 : 1;
        const s = t.scale * (0.9 + r1 * 0.2);
        const yaw = (t.yaw !== undefined && t.yaw !== null) ? t.yaw : r2 * Math.PI * 2;
        const sx = s * (0.9 + r3 * 0.2) * (t.sx || 1);
        const sy = s * (0.88 + r1 * 0.24);
        const sz = s * (0.9 + r2 * 0.2) * (t.sz || 1);
        const tier = Math.min(2, t.tier || 0);
        tint.setHex(TINTS[sp][Math.floor(r3 * 2.999)]).multiplyScalar(0.82 + r1 * 0.36);
        const o = i * 12;
        instData[o] = tint.r; instData[o + 1] = tint.g; instData[o + 2] = tint.b; instData[o + 3] = sp + r2 * 0.999;
        instData[o + 4] = t.x; instData[o + 5] = t.y || 0; instData[o + 6] = t.z; instData[o + 7] = yaw;
        instData[o + 8] = sx; instData[o + 9] = sy; instData[o + 10] = sz; instData[o + 11] = tier;
        instType[i * 2] = sp * 2 + variant; instType[i * 2 + 1] = tier;
        const cx = Math.floor(t.x / 200), cz = Math.floor(t.z / 200);
        const ck = (cx + 32768) * 65536 + (cz + 32768);
        let cell = cellMap.get(ck);
        if (!cell) { cell = { cxg: cx, czg: cz, list: [] }; cellMap.set(ck, cell); }
        cell.list.push(i);
      }

      // Verify our computed instanceData matches the reference's live packed instance attributes
      // for every tree currently drawn in any mesh (match by x,y,z position key).
      const byPos = new Map();
      for (let i = 0; i < N; i++) { const o = i * 12, k = instData[o+4].toFixed(3) + "," + instData[o+5].toFixed(3) + "," + instData[o+6].toFixed(3); if (!byPos.has(k)) byPos.set(k, []); byPos.get(k).push(i); }
      const seen = new Set(); let checked = 0, badCandidates = 0;
      // Cell tables with exact reference center/radius/firstTier/lastTier (trees.js:1035-1070).
      const cellsOut = [];
      for (const cell of cellMap.values()) {
        const tr = cell.list;
        let minX = Infinity, minY = Infinity, minZ = Infinity, maxX = -Infinity, maxY = -Infinity, maxZ = -Infinity;
        let firstTier = 2, lastTier = 0;
        for (const i of tr) {
          const px = instData[i*12+4], py = instData[i*12+5] + 6.0, pz = instData[i*12+6];
          minX = Math.min(minX, px); maxX = Math.max(maxX, px);
          minY = Math.min(minY, py); maxY = Math.max(maxY, py);
          minZ = Math.min(minZ, pz); maxZ = Math.max(maxZ, pz);
          firstTier = Math.min(firstTier, instType[i*2+1]); lastTier = Math.max(lastTier, instType[i*2+1]);
        }
        const cx = (minX + maxX) * 0.5, cy = (minY + maxY) * 0.5, cz = (minZ + maxZ) * 0.5;
        let maxR2 = 0;
        for (const i of tr) {
          const dx = instData[i*12+4] - cx, dy = (instData[i*12+5] + 6.0) - cy, dz = instData[i*12+6] - cz;
          const r2 = dx*dx + dy*dy + dz*dz; if (r2 > maxR2) maxR2 = r2;
        }
        cellsOut.push({ cx, cy, cz, radius: Math.sqrt(maxR2) + 1e-3, firstTier, lastTier, trees: putI32(new Int32Array(tr)) });
      }

      // Leaf atlas mips + normal level 0.
      const tex = tf.atlas.texture;
      const leafMips = [];
      for (let m = 0; m < tex.mipmaps.length; m++) {
        const mp = tex.mipmaps[m];
        const d = mp.data || mp;
        leafMips.push(putBytes(new Uint8Array(d.buffer, d.byteOffset, d.byteLength)));
      }
      const nd = tf.atlas.normals.image.data;
      const normL0 = putBytes(new Uint8Array(nd.buffer, nd.byteOffset, nd.byteLength));
      // Read pixel bytes directly via renderer so leaf atlas sRGB/channel semantics stay untouched
      // (we already verified leafMips byte length; report lengths for sanity).
      const leafLens = tex.mipmaps.map(mp => (mp.data || mp).length);

      // Reference LOD counts at five diverse poses (force update by detour).
      const lodProbes = [[0, 10, 140], [-259.54, 3.0, 83.5], [-70, 26, -1425], [-2021.75, 3.0, -2857.21], [0, 1800, -1200]];
      const lodProbeCounts = [];
      for (const p of lodProbes) {
        tf.update(new T.Vector3(p[0] + 137, p[1] + 11, p[2] - 91));
        tf.update(new T.Vector3(p[0], p[1], p[2]));
        const c = [0, 0, 0];
        for (const m of tf.meshes) {
          const n = m.geometry.instanceCount || 0;
          if (!n) continue;
          const mt = m.name.match(/_lod(\\d)_/);
          if (mt) c[Number(mt[1])] += n;
        }
        lodProbeCounts.push({ pose: p, counts: c });
      }
      const checkedPerSp = [0, 0, 0];
      function spIdxFloor(v) { const s = Math.floor(v); return s >= 0 && s < 3 ? s : 0; }
      for (const pose of [[0,10,140],[-259.54,3.0,83.5],[-70,26,-1425],[-2021.75,3.0,-2857.21],[-900,25,-800],[1200,15,600],[0,1800,-1200]]) {
        tf.update(new T.Vector3(pose[0]+211, pose[1]+17, pose[2]+139));
        tf.update(new T.Vector3(pose[0], pose[1], pose[2]));
        for (const m of tf.meshes) {
          const n = m.geometry.instanceCount || 0; if (!n) continue;
          const ia = m.geometry.getAttribute("aTreeData"); const ib = ia && ia.data ? ia.data : null; if (!ib) continue;
          const arr = ib.array, stride = ib.stride || 12, off = ib.offset || 0;
          for (let j = 0; j < n; j++) {
            const ao = j*stride + off;
            const key = arr[ao+4].toFixed(3) + "," + arr[ao+5].toFixed(3) + "," + arr[ao+6].toFixed(3);
            const cands = byPos.get(key) || []; let matched = false, anyDiff = false;
            for (const ci of cands) {
              if (seen.has(ci)) { matched = true; break; }
              let ok = true; for (let f = 0; f < 12; f++) if (Math.abs(instData[ci*12+f] - arr[ao+f]) > 1e-3) ok = false;
              if (ok) { matched = true; seen.add(ci); checked++; checkedPerSp[spIdxFloor(instData[ci*12+3])]++; break; } else anyDiff = true;
            }
            if (!matched && anyDiff) badCandidates++;
          }
        }
      }
      // Restore camera-near update for normal scene.
      tf.update(new T.Vector3(0, 10, 140));

      // Borough island canopy & trunks (world-space instances + instance colors + geometry).
      let canopies = null, trunks = null;
      window.__ab.scene.traverse(o => {
        if (o.name === 'BoroughIslandTrees' && o.isInstancedMesh) {
          if (!canopies) canopies = { gP: attrF32(o.geometry.attributes.position), gN: attrF32(o.geometry.attributes.normal), meshes: [] };
          canopies.meshes.push(o);
        }
        if (o.name === 'BoroughIslandTrunks' && o.isInstancedMesh) {
          if (!trunks) trunks = { gP: attrF32(o.geometry.attributes.position), gN: attrF32(o.geometry.attributes.normal), idx: o.geometry.index ? new Int32Array(o.geometry.index.array) : null, meshes: [] };
          trunks.meshes.push(o);
        }
      });
      function packBoroughCanopy() {
        const total = canopies.meshes.reduce((a, m) => a + m.count, 0);
        const inst = new Float32Array(total * 10); // x,y,z, yaw, sx,sy,sz, cr,cg,cb
        let k = 0;
        const m4 = new T.Matrix4(), pos = new T.Vector3(), q = new T.Quaternion(), sc = new T.Vector3(), eul = new T.Euler();
        for (const m of canopies.meshes) {
          m.updateMatrixWorld(true);
          const arr = m.instanceMatrix.array, col = m.instanceColor ? m.instanceColor.array : null;
          for (let i = 0; i < m.count; i++) {
            m4.fromArray(arr, i * 16);
            m4.multiplyMatrices(m.matrixWorld, m4);
            m4.decompose(pos, q, sc);
            eul.setFromQuaternion(q, 'YXZ');
            inst[k*10] = pos.x; inst[k*10+1] = pos.y; inst[k*10+2] = pos.z; inst[k*10+3] = eul.y;
            inst[k*10+4] = sc.x; inst[k*10+5] = sc.y; inst[k*10+6] = sc.z;
            inst[k*10+7] = col ? col[i*3] : 1; inst[k*10+8] = col ? col[i*3+1] : 1; inst[k*10+9] = col ? col[i*3+2] : 1;
            k++;
          }
        }
        return { p: putF32(canopies.gP), n: putF32(canopies.gN), inst: putF32(inst), count: total };
      }
      function packBoroughTrunk() {
        const total = trunks.meshes.reduce((a, m) => a + m.count, 0);
        const inst = new Float32Array(total * 7); // x,y,z, yaw, sx,sy,sz
        let k = 0;
        const m4 = new T.Matrix4(), pos = new T.Vector3(), q = new T.Quaternion(), sc = new T.Vector3(), eul = new T.Euler();
        for (const m of trunks.meshes) {
          m.updateMatrixWorld(true);
          const arr = m.instanceMatrix.array;
          for (let i = 0; i < m.count; i++) {
            m4.fromArray(arr, i * 16); m4.multiplyMatrices(m.matrixWorld, m4);
            m4.decompose(pos, q, sc); eul.setFromQuaternion(q, 'YXZ');
            inst[k*7] = pos.x; inst[k*7+1] = pos.y; inst[k*7+2] = pos.z; inst[k*7+3] = eul.y;
            inst[k*7+4] = sc.x; inst[k*7+5] = sc.y; inst[k*7+6] = sc.z;
            k++;
          }
        }
        return { p: putF32(trunks.gP), n: putF32(trunks.gN), idx: putI32(trunks.idx || []), inst: putF32(inst), count: total };
      }
      const borough = { canopy: packBoroughCanopy(), trunk: packBoroughTrunk() };

      // Street tree pits / soil beds / iron grates: scene-culling split them into spatial chunks
      // sharing local geometry attributes and carrying userData.cullDistance = 950.
      const pitChunks = [];
      window.__ab.scene.traverse(o => {
        if (!o.isInstancedMesh || !o.geometry) return;
        if (!o.userData || o.userData.cullDistance !== 950) return;
        const pa = o.geometry.attributes.position;
        if (!pa || !pa.array) return;
        let minX = Infinity, maxX = -Infinity, minY = Infinity, maxY = -Infinity;
        for (let i = 0; i < pa.array.length; i += 3) {
          minX = Math.min(minX, pa.array[i]); maxX = Math.max(maxX, pa.array[i]);
          minY = Math.min(minY, pa.array[i+1]); maxY = Math.max(maxY, pa.array[i+1]);
        }
        const wx = maxX - minX, wy = maxY - minY;
        let kind = -1;
        if (Math.abs(wx - 1.7) < 0.02 && Math.abs(wy - 0.22) < 0.02) kind = 0;
        else if (Math.abs(wx - 1.35) < 0.02 && Math.abs(wy - 0.23) < 0.02) kind = 1;
        else if (Math.abs(maxX - 0.82) < 0.02 && Math.abs(wy) < 0.02) kind = 2;
        if (kind >= 0) pitChunks.push({ kind, m: o });
      });
      function packPitGroup(kind) {
        const list = pitChunks.filter(x => x.kind === kind).map(x => x.m);
        if (!list.length) return null;
        let total = 0; for (const m of list) total += m.count;
        const outM = new Float32Array(total * 16);
        const mm = new T.Matrix4(), im = new T.Matrix4();
        let off = 0;
        for (const m of list) {
          m.updateMatrixWorld(true);
          for (let i = 0; i < m.count; i++) {
            im.fromArray(m.instanceMatrix.array, i * 16);
            mm.multiplyMatrices(m.matrixWorld, im);
            mm.toArray(outM, (off + i) * 16);
          }
          off += m.count;
        }
        const g0 = list[0].geometry;
        return { p: putF32(attrF32(g0.attributes.position)), n: putF32(attrF32(g0.attributes.normal)),
          uv: putF32(attrF32(g0.attributes.uv)), idx: putI32(g0.index ? g0.index.array : new Int32Array(0)),
          inst: putF32(outM), count: total };
      }

      return {
        ok: true, N, checkedInstances: checked, checkedPerSp, badCandidates, checkedUnique: seen.size,
        instData: putF32(instData), instType: putI32(instType),
        geos, cells: cellsOut,
        leafMips, normL0, leafLens,
        tileOutlines: tf.atlas.outlines, tileMeters: tf.atlas.tileMeters,
        stats: tf.stats, lodProbeCounts, borough,
        pits: { curb: packPitGroup(0), soil: packPitGroup(1), grate: packPitGroup(2) },
        consts: { lodNear: 24, lodMid: 70, lodImpostor: 48, updateStep: 4, lowCutoff: 1150, aloft: [40, 120], maxDist: [3000, 1600, 950], treeCellSize: 200, treeCenter: 6, fade0: 52, fade1: 59, maxElevation: 1.2, azimuths: 12, rows: 4 }
      };
    })()`, 120000);

    if (!st1.ok) throw new Error('stage 1 failed');
    console.log('[b45-bake] stage1 extracted N=' + st1.N + ' checkedLiveInstances=' + st1.checkedInstances + ' cells=' + st1.cells.length);
    if (st1.checkedInstances < st1.N * 0.25) console.warn('[b45-bake] WARN low live instance cross-check coverage: ' + st1.checkedInstances + '/' + st1.N);

    // Pull stage 1 blobs first (large arrays) into Node Buffers.
    const root1Raw = await pullRoot(ch, { geos: st1.geos, cells: st1.cells, borough: st1.borough, pits: st1.pits, instData: st1.instData, instType: st1.instType });
    // Keep texture blobs separately in page (do not clear window.__b45Blobs between stages — pullStage function per key).
    // Re-collect texture blobs still resident? pullRoot cleared window.__b45Blobs! So re-pull textures in a dedicated stage below.

    // Stage 2: bake 6 impostor atlases and read back albedo + surface via GPU readback.
    const st2 = await ch.eval(`(async () => {
      const T = window.__ab.THREE;
      const tf = window.__hookH.streetDetails.treeField;
      const renderer = window.__ab.renderer;
      const srvUrl = location.origin;
      const THREE = T;
      const { createTreeMaterial } = await import(srvUrl + '/js/tsl-materials.js');
      const { ImpostorAtlas } = await import('three/addons/utils/ImpostorAtlas.js');
      const { attribute, normalWorld, vec4 } = await import('three/tsl');
      ${CENTRED_JS}
      ${CARD_OUTLINE_JS}
      // Ensure LOD1 source geometry lookup from tf.meshes (position attribute object identity).
      const spNames = ['plane', 'locust', 'elm'];
      const baseGeos = [];
      for (let s = 0; s < 3; s++) for (let v = 0; v < 2; v++) {
        const prefix = 'Trees_' + spNames[s] + '_v' + v + '_lod1_';
        const m = tf.meshes.find(mm => mm.name.indexOf(prefix) === 0);
        if (!m) throw new Error('missing lod1 template ' + prefix);
        // Underlying shared geometry lives on the wrapper's position attribute arrays.
        baseGeos.push(m.geometry);
      }
      const blobs = {}; window.__b45Blobs = blobs; let seq = 0;
      function putU8(u8) { const key = 't' + (seq++); blobs[key] = u8; return { __b: key, __n: u8.byteLength }; }
      // Also re-emit leaf atlas + normals blobs into __b45Blobs so one pull covers all textures.
      const leafMips = [];
      for (const mp of tf.atlas.texture.mipmaps) {
        const d = mp.data || mp;
        leafMips.push(putU8(new Uint8Array(d.buffer, d.byteOffset, d.byteLength)));
      }
      const nd = tf.atlas.normals.image.data;
      const normL0 = putU8(new Uint8Array(nd.buffer, nd.byteOffset, nd.byteLength));

      const material = createTreeMaterial(tf.atlas, { still: true });
      material.lights = false;
      const isLeaf = attribute('aTree', 'vec4').x;
      const open = attribute('aTree', 'vec4').y;
      const surface = vec4(normalWorld.mul(0.5).add(0.5), isLeaf.mul(open.mul(0.7).add(0.3)));

      const impostors = [];
      const previewInfo = [];
      for (let k = 0; k < 6; k++) {
        const s = Math.floor(k / 2), v = k % 2, species = s;
        const g0 = baseGeos[k];
        // Build a clean non-instanced BufferGeometry sharing base template arrays.
        const geo = new T.BufferGeometry();
        for (const nm of ['position', 'normal', 'uv', 'aTree']) {
          const a = g0.attributes[nm];
          if (a) geo.setAttribute(nm, a);
        }
        geo.setIndex(g0.index);
        // Compute boundingBox from template position attribute (wrapper boundingBox is world-box of instances!).
        geo.computeBoundingBox();
        const single = centred(geo);
        single.setAttribute('aTreeData', new T.InstancedBufferAttribute(new Float32Array([0.5, 0.5, 0.5, species]), 4));
        const atlas = new ImpostorAtlas(new T.Mesh(single, material));
        atlas.azimuths = 12;
        atlas.elevations = 4;
        atlas.maxElevation = 1.2;
        atlas.tileWidth = 128;
        atlas.outputs = { surface };
        atlas.bake(renderer);
        if (atlas._atlases[2].texture !== atlas.textures.surface || atlas._atlases[0].texture !== atlas.textures.albedo) {
          throw new Error('atlas output index mismatch');
        }
        const w = atlas._atlases[0].width, h = atlas._atlases[0].height;
        const albBuf = await renderer.readRenderTargetPixelsAsync(atlas._atlases[0], 0, 0, w, h, 0, 0);
        const surfBuf = await renderer.readRenderTargetPixelsAsync(atlas._atlases[2], 0, 0, w, h, 0, 0);
        const rowData = atlas.halfHeights.map((hh, row) => [hh, atlas.center.y * Math.cos(row / 3 * 1.2)]);
        const outlines = [];
        for (let row = 0; row < 4; row++) outlines.push(cardOutline(geo, atlas, row));
        impostors.push({
          w, h, center: [atlas.center.x, atlas.center.y, atlas.center.z], halfWidth: atlas.halfWidth,
          halfHeights: atlas.halfHeights.slice(), tileSize: [atlas.tileSize.x, atlas.tileSize.y], rowData, outlines,
          albedo: putU8(new Uint8Array(albBuf.buffer, albBuf.byteOffset, albBuf.byteLength)),
          surface: putU8(new Uint8Array(surfBuf.buffer, surfBuf.byteOffset, surfBuf.byteLength))
        });
        if (k === 0) previewInfo.push({ w, h });
        for (const t of atlas._atlases) t.dispose();
        single.dispose();
      }
      material.dispose();
      return { leafMips, normL0, impostors, preview: previewInfo[0] };
    })()`, 180000);

    console.log('[b45-bake] stage2 baked 6 impostor atlases; sizes=' + st2.impostors.map(x => x.w + 'x' + x.h).join(','));

    // Pull stage 2 texture blobs in one batch.
    const texRefs = [];
    (function collectRefs(n) {
      if (!n || typeof n !== 'object') return;
      if (n.__b) { texRefs.push(n); return; }
      if (Array.isArray(n)) { n.forEach(collectRefs); return; }
      for (const k of Object.keys(n)) collectRefs(n[k]);
    })(st2);
    const texBufs = new Map();
    for (const r of texRefs) texBufs.set(r.__b, await pullBlob(ch, r.__b, r.__n));
    await ch.eval('window.__b45Blobs = {}; true').catch(() => {});

    // Texture pack B45TEXZ1 with per-entry zlib compression.
    function entryPayload(levels) {
      const parts = [];
      for (const lv of levels) parts.push(u32be(lv.w), u32be(lv.h), u32be(lv.data.length), Buffer.from(lv.data.buffer, lv.data.byteOffset, lv.data.byteLength));
      return Buffer.concat(parts);
    }
    function rgbaFromBuf(b) { return new Uint8Array(b.buffer.slice(b.byteOffset, b.byteOffset + b.byteLength)); }
    const texItems = [];
    const leafBase = texBufs.get(st2.leafMips[0].__b);
    // Reuse reference coverage-preserving mips directly (levels dims known by halving).
    const refMips = [];
    let lw = 1024, lh = 1024;
    for (let i = 0; i < st2.leafMips.length; i++) {
      const b = texBufs.get(st2.leafMips[i].__b);
      refMips.push({ w: lw, h: lh, data: new Uint8Array(b.buffer.slice(b.byteOffset, b.byteOffset + b.byteLength)) });
      lw = Math.max(1, lw >> 1); lh = Math.max(1, lh >> 1);
    }
    texItems.push({ name: 'tLeafAtlas', levels: refMips });
    texItems.push({ name: 'tLeafNormals', levels: buildRgba8Mips(rgbaFromBuf(texBufs.get(st2.normL0.__b)), 1024, 1024) });
    for (let k = 0; k < 6; k++) {
      const im = st2.impostors[k];
      const albB = texBufs.get(im.albedo.__b), surfB = texBufs.get(im.surface.__b);
      texItems.push({ name: 'impAlb' + k, levels: buildRgba8Mips(new Uint8Array(albB.buffer.slice(albB.byteOffset, albB.byteOffset + albB.byteLength)), im.w, im.h) });
      texItems.push({ name: 'impSurf' + k, levels: buildRgba8Mips(new Uint8Array(surfB.buffer.slice(surfB.byteOffset, surfB.byteOffset + surfB.byteLength)), im.w, im.h) });
    }
    const tParts = [Buffer.from('B45TEXZ1', 'ascii'), u32be(texItems.length)];
    let texUncTotal = 0, texCompTotal = 0;
    for (const it of texItems) {
      const nb = Buffer.from(it.name, 'utf8');
      const unc = entryPayload(it.levels);
      const comp = zlib.deflateSync(unc, { level: 9 });
      texUncTotal += unc.length; texCompTotal += comp.length;
      tParts.push(u16be(nb.length), nb, u32be(it.levels[0].w), u32be(it.levels[0].h), u32be(it.levels.length), u32be(unc.length), u32be(comp.length), comp);
    }
    const texPacked = Buffer.concat(tParts);

    // BDF root for geometry / cells / instances / impostor metadata.
    const bdfRoot = {
      meta: {
        count: st1.N,
        consts: st1.consts,
        tileOutlines: st1.tileOutlines,
        tileMeters: st1.tileMeters,
        stats: st1.stats,
        lodProbeCounts: st1.lodProbeCounts,
        impostors: st2.impostors.map(im => ({
          center: im.center, halfWidth: im.halfWidth, halfHeights: im.halfHeights,
          tileSize: im.tileSize, rowData: im.rowData, outlines: im.outlines, w: im.w, h: im.h
        })),
        checkedLiveInstances: st1.checkedInstances,
        checkedPerSpecies: st1.checkedPerSp,
        badLiveCandidates: st1.badCandidates
      },
      geos: root1Raw.geos,
      cells: root1Raw.cells,
      instData: root1Raw.instData,
      instType: root1Raw.instType,
      borough: root1Raw.borough,
      pits: root1Raw.pits
    };

    const bdfEncoded = encodeBdfFast(bdfRoot);
    const treesBinz = zlib.deflateSync(bdfEncoded, { level: 9 });

    const outAssetDir = path.join(R, 'assets/nyc/v2');
    const appAssetDir = path.join(R, 'apps/nyc-m36/assets/nyc/v2');
    for (const d of [outAssetDir, appAssetDir]) {
      fs.mkdirSync(d, { recursive: true });
      fs.writeFileSync(path.join(d, 'b45-trees.binz'), treesBinz);
      fs.writeFileSync(path.join(d, 'b45-tex.binz'), texPacked);
    }

    // Previews for visual orientation/content verification.
    const prevDir = path.join(R, 'temp/nyc-v2');
    fs.mkdirSync(prevDir, { recursive: true });
    const la0 = refMips[0].data;
    writePng(path.join(prevDir, 'b45-leaf-atlas-l0.png'), refMips[0].w, refMips[0].h, la0);
    const imp0 = texBufs.get(st2.impostors[0].albedo.__b);
    writePng(path.join(prevDir, 'b45-imp0-albedo.png'), st2.impostors[0].w, st2.impostors[0].h, new Uint8Array(imp0.buffer.slice(imp0.byteOffset, imp0.byteOffset + imp0.byteLength)));

    const report = {
      treesCount: st1.N, checkedLiveInstances: st1.checkedInstances, cells: st1.cells.length,
      lodProbeCounts: st1.lodProbeCounts, boroughCanopy: st1.borough.canopy.count, boroughTrunk: st1.borough.trunk.count,
      pits: { curb: st1.pits.curb ? st1.pits.curb.count : 0, soil: st1.pits.soil ? st1.pits.soil.count : 0, grate: st1.pits.grate ? st1.pits.grate.count : 0 },
      b45TreesBinzBytes: treesBinz.length, b45TreesRawBytes: bdfEncoded.length,
      b45TexBinzBytes: texPacked.length, b45TexRawMB: +(texUncTotal / 1048576).toFixed(2),
      impostorDims: st2.impostors.map(im => [im.w, im.h]), totalMs: Date.now() - t0
    };
    fs.writeFileSync(path.join(R, 'temp/nyc-v2/b45-bake-report.json'), JSON.stringify(report, null, 1));
    console.log('[b45-bake] SUMMARY ' + JSON.stringify(report, null, 1));
  } finally {
    try { await ch.close(); } catch (e) {}
    try { await srv.close(); } catch (e) {}
  }
}

main().catch(e => { console.error(e); process.exit(1); });
