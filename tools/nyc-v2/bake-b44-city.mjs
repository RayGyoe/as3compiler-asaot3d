// Batch 44 offline baker (staged):
//   Stage 1: outer boroughs (117,731 building instances, land, bulkheads, pbr parts)
//   Stage 2: landmark boxes/world facades/pbr/crown/metlife + exclusion tables
//   Stage 3: Central Park LiDAR terrain cells, water, park PBR + wave textures
// Pulls raw typed-array bytes over CDP after each stage and releases them in-page
// so Chrome and Node peaks stay bounded.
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
const { encodeRoot } = require(R + '/tools/nyc-v2/bdf.cjs');

const BOROUGH_SRC = fs.readFileSync(path.join(R, 'temp/refnew/slop-3c90d3d/js/boroughs.js'), 'utf8');
const LL_SRC = (BOROUGH_SRC.match(/function LL\(lon, lat\) \{[\s\S]*?\n\}/) || [''])[0];
const ZL_SRC = (BOROUGH_SRC.match(/const ZONE_LIST = \[[\s\S]*?\n\];/) || [''])[0];
const LU_SRC = (BOROUGH_SRC.match(/const LU = \{[^}]*\};/) || [''])[0];
if (!LL_SRC || !ZL_SRC || !LU_SRC) throw new Error('failed to extract LL/ZONE_LIST/LU source from boroughs.js');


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
      const ks = Object.keys(v).filter(k => v[k] !== undefined && typeof v[k] !== 'function');
      u8(7); u32(ks.length);
      for (const k of ks) { str(k); val(v[k]); }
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

function encodeWaveMip(f32, count) {
  const out = new Uint8Array(count * 4);
  for (let i = 0; i < count; i++) {
    const sx = f32[i * 4], sy = f32[i * 4 + 1], b = f32[i * 4 + 2], cr = f32[i * 4 + 3];
    out[i * 4] = Math.max(0, Math.min(255, Math.round((sx * 0.1 + 0.5) * 255)));
    out[i * 4 + 1] = Math.max(0, Math.min(255, Math.round((sy * 0.1 + 0.5) * 255)));
    out[i * 4 + 2] = Math.max(0, Math.min(255, Math.round(Math.sqrt(Math.max(0, b)) / 5 * 255)));
    out[i * 4 + 3] = Math.max(0, Math.min(255, Math.round((cr / 8 + 0.5) * 255)));
  }
  return out;
}

const B64_CHARS = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
async function pullBlob(ch, key, byteLen) {
  const CHUNK = 768 * 1024;
  const parts = [];
  let got = 0;
  while (got < byteLen) {
    const end = Math.min(byteLen, got + CHUNK);
    const b64 = await ch.eval(`(() => {
      const b = window.__b44Blobs[${JSON.stringify(key)}].subarray(${got}, ${end});
      const tbl = window.__b44B64 || (window.__b44B64 = ${JSON.stringify(B64_CHARS)});
      let s = '';
      for (let i = 0; i < b.length; i += 3) {
        const a = b[i], c1 = i + 1 < b.length ? b[i + 1] : 0, c2 = i + 2 < b.length ? b[i + 2] : 0;
        const n = (a << 16) | (c1 << 8) | c2;
        s += tbl.charAt((n >> 18) & 63) + tbl.charAt((n >> 12) & 63) +
          (i + 1 < b.length ? tbl.charAt((n >> 6) & 63) : '=') +
          (i + 2 < b.length ? tbl.charAt(n & 63) : '=');
      }
      return s;
    })()`, 60000);
    parts.push(Buffer.from(b64, 'base64'));
    got = end;
  }
  return Buffer.concat(parts);
}

function collectBlobRefs(node, map) {
  if (!node || typeof node !== 'object') return;
  if (node.__b && node.__n !== undefined) { map.set(node.__b, node.__n); return; }
  if (Array.isArray(node)) { for (const x of node) collectBlobRefs(x, map); return; }
  for (const k of Object.keys(node)) collectBlobRefs(node[k], map);
}

const PRELUDE = `
(() => {
  if (window.__B44 && window.__B44.ready) return true;
  const T = window.__ab.THREE;
  const blobs = {};
  window.__b44Blobs = blobs;
  let seq = 0;
  const _v = new T.Vector3(), _n = new T.Vector3(), _nm = new T.Matrix3(), _m4 = new T.Matrix4();

  function walkGraph(root, visit) {
    const seen = new Set();
    const st = [[root, 0]];
    let n = 0;
    while (st.length) {
      const [c, d] = st.pop();
      if (!c || typeof c !== 'object' || seen.has(c)) continue;
      if (c === window || c.document || c.defaultView || c.isObject3D || typeof c.nodeType === 'number' || c.isWebGLRenderer) continue;
      seen.add(c);
      if (++n > 8000) break;
      visit(c);
      if (d >= 160) continue;
      for (const k of Object.keys(c)) {
        if (k === 'parent' || k === 'parents' || k === 'children' || k === 'data' || k === 'array' || k === 'source') continue;
        if (k === 'image' && (c.isTexture || c.isDataTexture)) continue;
        let v; try { v = c[k]; } catch (e) { continue; }
        if (v && typeof v === 'object' && !ArrayBuffer.isView(v)) st.push([v, d + 1]);
      }
    }
  }
  function putF32(arr) {
    const f = arr instanceof Float32Array ? arr : new Float32Array(arr);
    const key = 'b' + (seq++);
    blobs[key] = new Uint8Array(f.buffer, f.byteOffset, f.byteLength);
    return { __t: 'f32', __b: key, __n: f.byteLength };
  }
  function putI32(arr) {
    const f = new Float32Array(arr.length);
    for (let i = 0; i < arr.length; i++) f[i] = arr[i];
    return putF32(f);
  }
  function extractWorldGeo(o, instIdx = -1) {
    const g = o.geometry;
    if (instIdx >= 0) { o.getMatrixAt(instIdx, _m4); _m4.premultiply(o.matrixWorld); }
    else _m4.copy(o.matrixWorld);
    _nm.getNormalMatrix(_m4);
    const pa = g.attributes.position;
    if (!g.attributes.normal) g.computeVertexNormals();
    const nn = g.attributes.normal, ua = g.attributes.uv;
    const count = pa.count;
    const p = new Float32Array(count * 3), n = new Float32Array(count * 3), uv = new Float32Array(count * 2);
    for (let i = 0; i < count; i++) {
      _v.fromBufferAttribute(pa, i).applyMatrix4(_m4);
      p[i * 3] = _v.x; p[i * 3 + 1] = _v.y; p[i * 3 + 2] = _v.z;
      _n.fromBufferAttribute(nn, i).applyMatrix3(_nm).normalize();
      n[i * 3] = _n.x; n[i * 3 + 1] = _n.y; n[i * 3 + 2] = _n.z;
      if (ua) { uv[i * 2] = ua.getX(i); uv[i * 2 + 1] = ua.getY(i); }
    }
    let idx;
    if (g.index) { const ia = g.index.array; idx = new Int32Array(ia.length); for (let i = 0; i < ia.length; i++) idx[i] = ia[i]; }
    else { idx = new Int32Array(count); for (let i = 0; i < count; i++) idx[i] = i; }
    return { p, n, uv, idx };
  }
  function bboxOf(pArr) {
    let x0 = Infinity, y0 = Infinity, z0 = Infinity, x1 = -Infinity, y1 = -Infinity, z1 = -Infinity;
    for (let i = 0; i < pArr.length; i += 3) {
      const x = pArr[i], y = pArr[i + 1], z = pArr[i + 2];
      if (x < x0) x0 = x; if (x > x1) x1 = x;
      if (y < y0) y0 = y; if (y > y1) y1 = y;
      if (z < z0) z0 = z; if (z > z1) z1 = z;
    }
    return [x0, y0, z0, x1, y1, z1];
  }
  function chunkSimple(items, cellSize, maxIdx, withSurf) {
    // Global cell grouping across ALL source items first so output chunk count is
    // purely spatial (~a few dozen chunks per bucket, not per source mesh).
    const cellMap = new Map();
    for (let ii = 0; ii < items.length; ii++) {
      const it = items[ii], idx = it.geo.idx, nTri = idx.length / 3;
      for (let t = 0; t < nTri; t++) {
        const a = idx[t * 3] * 3, b = idx[t * 3 + 1] * 3, c = idx[t * 3 + 2] * 3;
        const cx = (it.geo.p[a] + it.geo.p[b] + it.geo.p[c]) / 3, cz = (it.geo.p[a + 2] + it.geo.p[b + 2] + it.geo.p[c + 2]) / 3;
        const key = Math.floor(cx / cellSize) + ',' + Math.floor(cz / cellSize);
        let arr = cellMap.get(key); if (!arr) { arr = []; cellMap.set(key, arr); }
        arr.push(ii, t);
      }
    }
    const out = [], maxTri = Math.min(18000, Math.max(1, Math.floor(maxIdx / 3)));
    for (const tris of cellMap.values()) {
      for (let s = 0; s < tris.length; s += maxTri * 2) {
        const remap = new Map(), p = [], n = [], uv = [], c = [], mm = [], mode = [], oi = [];
        const end = Math.min(tris.length, s + maxTri * 2);
        for (let q = s; q < end; q += 2) {
          const ii = tris[q], ti = tris[q + 1], it = items[ii], g = it.geo, idx = g.idx;
          const im = remap.get(ii);
          const localMap = im || new Map();
          if (!im) remap.set(ii, localMap);
          for (let k = 0; k < 3; k++) {
            const vi = idx[ti * 3 + k];
            let li = localMap.get(vi);
            if (li === undefined) {
              li = p.length / 3; localMap.set(vi, li);
              p.push(g.p[vi * 3], g.p[vi * 3 + 1], g.p[vi * 3 + 2]);
              n.push(g.n[vi * 3], g.n[vi * 3 + 1], g.n[vi * 3 + 2]);
              uv.push(g.uv[vi * 2], g.uv[vi * 2 + 1]);
              const cc4 = it.c || [0.5, 0.5, 0.5, 0.8], mm4 = it.m || [0, 0, 0, 0];
              c.push(cc4[0], cc4[1], cc4[2], cc4[3]);
              mm.push(mm4[0], mm4[1], mm4[2], mm4[3]);
              mode.push(it.mode || 0);
            }
            oi.push(li);
          }
        }
        const rec = { p: putF32(p), n: putF32(n), i: putI32(oi), uv: putF32(uv), bb: bboxOf(p) };
        if (withSurf) { rec.c = putF32(c); rec.m = putF32(mm); rec.mode = putF32(mode); }
        out.push(rec);
      }
    }
    return out;
  }
  function findUniformColor(mat) {
    let res = null;
    walkGraph(mat, o => { if (!res && o.value && o.value.isColor) res = o.value; });
    return res;
  }
  function materialPbr(m) {
    const uc = findUniformColor(m);
    const mc = m.color && (m.color.r !== 1 || m.color.g !== 1 || m.color.b !== 1) ? [m.color.r, m.color.g, m.color.b] : null;
    let col = mc || (uc ? [uc.r, uc.g, uc.b] : (m.color ? [m.color.r, m.color.g, m.color.b] : [0.5, 0.5, 0.5]));
    const rough = m.roughness !== undefined ? m.roughness : 0.6;
    const metal = m.metalness !== undefined ? m.metalness : 0.0;
    let er = 0, eg = 0, eb = 0;
    if (m.emissive && m.emissiveIntensity !== undefined && m.emissiveIntensity > 0) {
      er = m.emissive.r * m.emissiveIntensity; eg = m.emissive.g * m.emissiveIntensity; eb = m.emissive.b * m.emissiveIntensity;
    } else if (m.roughness === undefined) {
      er = col[0] * 1.2; eg = col[1] * 1.2; eb = col[2] * 1.2;
      col = col.map(v => v * 0.1);
    }
    const mode = m.alphaToCoverage ? 5 : 0;
    return { c: [col[0], col[1], col[2], rough], m: [metal, er, eg, eb], mode };
  }
  let _lmTargets = null;
  function lmTargets() {
    if (_lmTargets) return _lmTargets;
    const C = (h) => { const c = new T.Color(h); return [c.r, c.g, c.b]; };
    _lmTargets = [
      [C(0xe6e0d4), C(0xa09888), C(0x1a2634)], // marble
      [C(0x1e3e5a), C(0xc8d2dc)],               // silver curtain
      [C(0x242a32), C(0x48423c)]                // bronze curtain
    ];
    return _lmTargets;
  }
  function isLandmarkKindMat(m) {
    if (m.roughness === 0.76 && m.metalness === 0.06) {
      // Could be preWar boxLocal marble OR regular facade style; only called on landmark meshes.
    }
    const targets = lmTargets();
    const colors = [];
    walkGraph(m, o => {
      if (o.isColor) colors.push(o);
      else if (o.value && o.value.isColor) colors.push(o.value);
    });
    const match = (rgb, eps) => rgb.every((v, i) => Math.abs(v - rgb[i]) < (eps || 0.004));
    for (let k = 0; k < 3; k++) {
      for (const col of colors) {
        for (const t of targets[k]) if (Math.abs(col.r - t[0]) < 0.005 && Math.abs(col.g - t[1]) < 0.005 && Math.abs(col.b - t[2]) < 0.005) return k;
      }
    }
    // Fallback via uniform numeric seeds if present (boxLocal seed literal in some builds)
    let seedHit = -1;
    walkGraph(m, o => {
      if (seedHit < 0 && typeof o.value === 'number') {
        if (Math.abs(o.value - 30.19) < 1e-4) seedHit = 0;
        else if (Math.abs(o.value - 77.4) < 1e-4) seedHit = 1;
        else if (Math.abs(o.value - 58.2) < 1e-4) seedHit = 2;
      }
    });
    return seedHit;
  }
  function chunkByMat(items, cellSize) {
    const groups = new Map();
    for (const it of items) {
      const c = it.c || [0.5, 0.5, 0.5, 0.8], m = it.m || [0, 0, 0, 0];
      const key = c.map(v => Number(v).toFixed(4)).join(',') + '|' + m.map(v => Number(v).toFixed(4)).join(',');
      let g = groups.get(key);
      if (!g) { g = { c: [Number(c[0]), Number(c[1]), Number(c[2]), Number(c[3])], m: [Number(m[0]), Number(m[1]), Number(m[2]), Number(m[3])], items: [] }; groups.set(key, g); }
      g.items.push({ geo: it.geo });
    }
    const out = [];
    let totalV = 0;
    for (const g of groups.values()) {
      const cs = chunkSimple(g.items, cellSize, 54000, false);
      for (const ch of cs) {
        out.push({ p: ch.p, n: ch.n, i: ch.i, bb: ch.bb, c: g.c, m: g.m });
        totalV += ch.p.length / 3;
      }
    }
    console.log('[b44 chunkByMat] groups=' + groups.size + ' chunks=' + out.length + ' verts=' + totalV + ' from items=' + items.length);
    return out;
  }
  window.__B44 = { ready: true, blobs, putF32, putI32, extractWorldGeo, chunkSimple, chunkByMat, walkGraph, materialPbr, isLandmarkKindMat, findUniformColor };
  return true;
})()
`;

const STAGE1 = `(async () => {
  const B = window.__B44, scene = window.__ab.scene;
  const bo = scene.getObjectByName('Boroughs');
  let firstBIdx = -1;
  for (let i = 0; i < bo.children.length; i++) {
    if (bo.children[i].isMesh && bo.children[i].name.startsWith('BoroughBuildings')) { firstBIdx = i; break; }
  }
  // Find landMat via the Palisades mesh (uses landMat in boroughs.js) and bulkMat via m !== landMat near land meshes.
  const palisades = bo.getObjectByName('Palisades');
  const landMat = palisades ? palisades.material : bo.children[0].material;
  let bulkMat = null, bulkScore = 0;
  for (const o of bo.children) {
    if (!o.isMesh || o.name.startsWith('BoroughBuildings') || o.material === landMat) continue;
    const m = o.material;
    if (m.metalness !== 0 || m.roughness < 0.82 || m.roughness > 0.88) continue;
    const pa = o.geometry.attributes.position; let minY = 1e9;
    for (let vi = 0; vi < pa.count; vi++) { const y = pa.getY(vi); if (y < minY) minY = y; }
    const cnt = 1 + Math.max(0, -minY - 3.0);
    if (cnt > bulkScore) { bulkScore = cnt; bulkMat = m; }
  }

  const outerBld = [];
  let outerBoxGeo = null;
  const bLandItems = [], bBulkItems = [], bPbrItems = [];
  let bulkCount = 0, landCount = 0, skippedInst = 0, skippedInstNames = [], skippedTrees = 0;
  for (const o of bo.children) {
    if (!o.isMesh) continue;
    if (o.name.startsWith('BoroughBuildings')) {
      if (!outerBoxGeo) { const g = o.geometry; const pa = g.attributes.position, na = g.attributes.normal, ia = g.index.array; const pp = new Float32Array(pa.count * 3), nn = new Float32Array(pa.count * 3); for (let vi = 0; vi < pa.count; vi++) { pp[vi*3]=pa.getX(vi); pp[vi*3+1]=pa.getY(vi); pp[vi*3+2]=pa.getZ(vi); nn[vi*3]=na.getX(vi); nn[vi*3+1]=na.getY(vi); nn[vi*3+2]=na.getZ(vi); } outerBoxGeo = { p: B.putF32(pp), n: B.putF32(nn), i: B.putI32(Array.from(ia)) }; }
      const N = o.count;
      const im = o.instanceMatrix.array;
      const bi = o.geometry.attributes.bInfo.array;
      const bt = o.geometry.attributes.bTint.array;
      for (let i = 0; i < N; i++) {
        const io = i * 16;
        const x = im[io + 12], y = im[io + 13], z = im[io + 14];
        const rot = Math.atan2(im[io + 8], im[io + 0]);
        outerBld.push(x, y, z, bi[i * 4], bi[i * 4 + 1], bi[i * 4 + 2], rot, bi[i * 4 + 3],
          bt[i * 4], bt[i * 4 + 1], bt[i * 4 + 2], bt[i * 4 + 3]);
      }
      continue;
    }
    if (o.name === 'BoroughIslandTrees' || o.name === 'BoroughIslandTrunks') { skippedTrees += (o.count || 0); continue; }
    const m = o.material;
    if (m === landMat) { landCount++; bLandItems.push({ geo: B.extractWorldGeo(o), c: [0,0,0,0.92], m: [0,0,0,0], mode: 1 }); continue; }
    if (m === bulkMat) { bulkCount++; bBulkItems.push({ geo: B.extractWorldGeo(o), c: [0,0,0,0.86], m: [0,0,0,0], mode: 2 }); continue; }
    if (o.isInstancedMesh) {
      const pbr = B.materialPbr(m);
      for (let k = 0; k < o.count; k++) bPbrItems.push({ geo: B.extractWorldGeo(o, k), ...pbr });
      continue;
    }
    bPbrItems.push({ geo: B.extractWorldGeo(o), ...B.materialPbr(m) });
  }
  // Verify bulkMat found by exact createBulkheadMaterial signature: roughness 0.86 metalness 0.
  const landLU = { minX: -14000, maxX: 18000, minZ: -24000, maxZ: 28000, w: 1024, h: 1664 };
  let luTex = null, zoneTex = null;
  B.walkGraph(landMat, o => { if (o.isDataTexture && o.image && o.image.data) { if (o.magFilter === 1003) zoneTex = o; else luTex = o; } });
  if (luTex) B.blobs['TEX:luBase'] = new Uint8Array(luTex.image.data.buffer, luTex.image.data.byteOffset, luTex.image.data.byteLength);
  if (zoneTex) {
    const zW = zoneTex.image.width, zH = zoneTex.image.height, zRaw = zoneTex.image.data, zRgba = new Uint8Array(zW * zH * 4);
    for (let i = 0; i < zW * zH; i++) { zRgba[i * 4] = zRaw[i]; zRgba[i * 4 + 3] = 255; }
    B.blobs['TEX:zBase'] = zRgba;
  }
  // Export zoneList params via city-config streetZ and exact source constants
  const cc = await import('/js/city-config.js');
  const outerCells = new Map();
  for (let i = 0; i < outerBld.length; i += 12) {
    const kx = Math.floor(outerBld[i] / 1600), kz = Math.floor(outerBld[i + 2] / 1600);
    const key = kx + ',' + kz;
    let arr = outerCells.get(key); if (!arr) { arr = []; outerCells.set(key, arr); }
    arr.push(i);
  }
  const outerChunks = [];
  for (const offs of outerCells.values()) {
    const xf = new Float32Array(offs.length * 4), sz = new Float32Array(offs.length * 4), col = new Float32Array(offs.length * 4);
    let x0 = Infinity, y0 = Infinity, z0 = Infinity, x1 = -Infinity, y1 = -Infinity, z1 = -Infinity;
    for (let j = 0; j < offs.length; j++) {
      const o = offs[j];
      xf[j*4] = outerBld[o]; xf[j*4+1] = outerBld[o+1]; xf[j*4+2] = outerBld[o+2]; xf[j*4+3] = outerBld[o+6];
      sz[j*4] = outerBld[o+3]; sz[j*4+1] = outerBld[o+4]; sz[j*4+2] = outerBld[o+5]; sz[j*4+3] = outerBld[o+7];
      col[j*4] = outerBld[o+8]; col[j*4+1] = outerBld[o+9]; col[j*4+2] = outerBld[o+10]; col[j*4+3] = outerBld[o+11];
      const bx = outerBld[o], by = outerBld[o+1], bz = outerBld[o+2], hh = outerBld[o+4];
      if (bx - 80 < x0) x0 = bx - 80; if (bx + 80 > x1) x1 = bx + 80;
      if (by - 2 < y0) y0 = by - 2; if (by + hh > y1) y1 = by + hh;
      if (bz - 80 < z0) z0 = bz - 80; if (bz + 80 > z1) z1 = bz + 80;
    }
    outerChunks.push({ xf: B.putF32(xf), sz: B.putF32(sz), col: B.putF32(col), count: offs.length, bb: [x0, y0, z0, x1, y1, z1] });
  }
  const root = {
    outerChunks, outerBox: outerBoxGeo,
    bLand: B.chunkSimple(bLandItems, 12000, 240000, true),
    bBulk: B.chunkSimple(bBulkItems, 12000, 240000, true),
    bPbr: B.chunkByMat(bPbrItems, 900)
  };
  const st = {
    outerCount: outerBld.length / 12, landMeshes: landCount, bulkMeshes: bulkCount,
    bulkMatRough: bulkMat ? bulkMat.roughness : null,
    luFound: !!luTex, luDims: luTex ? [luTex.image.width, luTex.image.height] : null,
    zoneFound: !!zoneTex, zoneDims: zoneTex ? [zoneTex.image.width, zoneTex.image.height] : null,
    luBlob: luTex ? 'TEX:luBase' : null, luBytes: luTex ? luTex.image.data.byteLength : 0,
    zBlob: zoneTex ? 'TEX:zBase' : null, zBytes: zoneTex ? zoneTex.image.width * zoneTex.image.height * 4 : 0,
    skippedInst, skippedInstNames: skippedInstNames.slice(0, 10),
    bLandChunks: root.bLand.length, bBulkChunks: root.bBulk.length, bPbrChunks: root.bPbr.length
  };
  return { st, root };
})()`;

const STAGE2 = `(async () => {
  const B = window.__B44, ab = window.__ab, scene = ab.scene, T = ab.THREE;
  const cc = await import('/js/city-config.js');
  const plMod = await import('/js/park-landmarks.js');
  const colliders = (ab.landmarkColliders || []).map(c => ({
    minX: c.minX, maxX: c.maxX, minY: c.minY === undefined ? -20 : c.minY, maxY: c.maxY === undefined ? 2000 : c.maxY,
    minZ: c.minZ, maxZ: c.maxZ
  }));
  const landmarkReserves = [['One Times Square'], ['One World Trade Center']].map(([name]) => {
    const t = cc.LANDMARK_SITES[name];
    return t ? { x: t.x, z: t.z, x0: t.x - t.w / 2 - 3, x1: t.x + t.w / 2 + 3, z0: t.z - t.d / 2 - 3, z1: t.z + t.d / 2 + 3, height: 100000 } : null;
  }).filter(Boolean);
  const parkModels = (plMod.PARK_MODELS || []).map(m => ({ x: m.x, z: m.z, name: m.name || '' }));

  const lm = scene.getObjectByName('ManhattanLandmarks');
  lm.updateMatrixWorld(true);
  const lmBoxXf = [[], [], []], lmBoxAttr = [[], [], []];
  const lmWorldItems = [[], [], []], lmPbrItems = [], crownItems = [], metSignItems = [];
  let skippedBasic = 0, boxInstMeshes = 0, boxFallback = 0, unknownKinds = [];
  let metSignInfo = null;
  lm.traverse(o => {
    if (!o.isMesh) return;
    const m = o.material;
    if (m.map && m.roughness === undefined) {
      if (m.map.image && m.map.image.width) {
        metSignItems.push({ geo: B.extractWorldGeo(o), c: [1,1,1,0.6], m: [0,0,0,0], mode: 4 });
        const canvas = m.map.image, ctx = canvas.getContext('2d');
        const id = ctx.getImageData(0, 0, canvas.width, canvas.height);
        B.blobs['TEX:metBase'] = new Uint8Array(id.data.buffer.slice(0));
        metSignInfo = [canvas.width, canvas.height];
      }
      return;
    }
    if (o.isInstancedMesh && o.geometry.attributes.box) {
      boxInstMeshes++;
      let kind = B.isLandmarkKindMat(m);
      if (kind < 0) { boxFallback++; kind = 1; }
      const bx = o.geometry.attributes.box.array, im = o.instanceMatrix.array, N = o.count;
      for (let i = 0; i < N; i++) {
        const io = i * 16, bo4 = i * 4;
        const px = im[io + 12], py = im[io + 13], pz = im[io + 14];
        const sx = Math.hypot(im[io], im[io + 1], im[io + 2]);
        const sy = Math.hypot(im[io + 4], im[io + 5], im[io + 6]);
        const sz = Math.hypot(im[io + 8], im[io + 9], im[io + 10]);
        const w = bx[bo4] > 0 ? bx[bo4] : sx, h = bx[bo4 + 1] > 0 ? bx[bo4 + 1] : sy, d = bx[bo4 + 2] > 0 ? bx[bo4 + 2] : sz;
        lmBoxXf[kind].push(px, py, pz, 0);
        lmBoxAttr[kind].push(w, h, d, bx[bo4 + 3]);
      }
      return;
    }
    if (o.isInstancedMesh) { metaSkip(o, 'inst-nonbox'); return; }
    const kind = B.isLandmarkKindMat(m);
    if (kind >= 0) { lmWorldItems[kind].push({ geo: B.extractWorldGeo(o) }); return; }
    unknownKinds.push({ name: o.name, r: m.roughness, m: m.metalness, v: o.geometry.attributes.position.count });
    if (m.roughness === undefined) {
      const isRedBeacon = m.color && m.color.r > 0.7 && m.color.g < 0.05;
      if (!isRedBeacon) { skippedBasic++; return; }
    }
    if (Math.abs((m.roughness || 0) - 0.11) < 1e-4 && Math.abs((m.metalness || 0) - 0.86) < 1e-4) {
      crownItems.push({ geo: B.extractWorldGeo(o), c: [1,1,1,0.11], m: [0.86,0,0,0], mode: 3 });
      return;
    }
    lmPbrItems.push({ geo: B.extractWorldGeo(o), ...B.materialPbr(m) });
  });
  function metaSkip(o, why) { skippedBasic++; }

  const root = {
    landmarkColliders: colliders, landmarkReserves, parkModels,
    parkBounds: [cc.CENTRAL_PARK_BOUNDS.minX, cc.CENTRAL_PARK_BOUNDS.minZ, cc.CENTRAL_PARK_BOUNDS.maxX, cc.CENTRAL_PARK_BOUNDS.maxZ],
    harbourY: cc.ISLAND_BOUNDS.waterLevel !== undefined ? cc.ISLAND_BOUNDS.waterLevel : -2.2,
    lmBoxXf: lmBoxXf.map(a => B.putF32(a)),
    lmBoxAttr: lmBoxAttr.map(a => B.putF32(a)),
    lmWorldMarble: B.chunkSimple(lmWorldItems[0].map(g => ({ geo: g.geo })), 900, 120000, false),
    lmWorldSilver: B.chunkSimple(lmWorldItems[1].map(g => ({ geo: g.geo })), 900, 120000, false),
    lmWorldBronze: B.chunkSimple(lmWorldItems[2].map(g => ({ geo: g.geo })), 900, 120000, false),
    lmPbr: B.chunkByMat(lmPbrItems, 900),
    chryslerCrown: B.chunkSimple(crownItems, 2000, 120000, true),
    metSign: B.chunkSimple(metSignItems, 2000, 120000, true)
  };
  const st = {
    colliders: colliders.length, landmarkReserves: landmarkReserves.length, parkModels: parkModels.length,
    lmBoxXf: lmBoxXf.map(a => a.length / 4), lmWorldMeshes: lmWorldItems.map(a => a.length),
    boxInstMeshes, boxFallback, skippedBasic, metSignInfo,
    lmPbrChunks: root.lmPbr.length, crownChunks: root.chryslerCrown.length, metSignChunks: root.metSign.length,
    worldChunkCounts: [root.lmWorldMarble.length, root.lmWorldSilver.length, root.lmWorldBronze.length]
  };
  return { st, root, metBlob: metSignInfo ? 'TEX:metBase' : null };
})()`;

const STAGE3 = `(async () => {
  const B = window.__B44, scene = window.__ab.scene, T = window.__ab.THREE;
  const cp = scene.getObjectByName('CentralPark');
  const parkTerrain = [], parkWaterItems = [], parkPbrItems = [];
  let waveTex = null;
  function findWaveIn(node) {
    if (waveTex || !node || typeof node !== 'object') return;
    if (node.isDataTexture && node.image && node.image.width === 256 && node.image.data instanceof Uint16Array) { waveTex = node; return; }
    const seen = new Set([window, document]);
    const stack = [node];
    let steps = 0;
    while (stack.length && !waveTex && steps++ < 200000) {
      const c = stack.pop();
      if (!c || typeof c !== 'object' || seen.has(c)) continue;
      seen.add(c);
      if (c.isDataTexture && c.image && c.image.width === 256 && c.image.data instanceof Uint16Array) { waveTex = c; return; }
      if (typeof c.nodeType === 'number' || c.isObject3D || c === window || c.defaultView) continue;
      for (const k of Object.getOwnPropertyNames(c)) {
        if (k === 'parent' || k === 'children' || k === 'image' || k === 'source') continue;
        try { const v = c[k]; if (v && typeof v === 'object' && !ArrayBuffer.isView(v)) stack.push(v); } catch (e) {}
      }
    }
  }
  cp.updateMatrixWorld(true);
  cp.traverse(o => {
    if (!o.isMesh) return;
    if (o.name === 'CentralParkTerrain') {
      const g = B.extractWorldGeo(o);
      let tx0=Infinity, ty0=Infinity, tz0=Infinity, tx1=-Infinity, ty1=-Infinity, tz1=-Infinity; for (let vi=0; vi<g.p.length; vi+=3) { const vx=g.p[vi], vy=g.p[vi+1], vz=g.p[vi+2]; if(vx<tx0)tx0=vx; if(vx>tx1)tx1=vx; if(vy<ty0)ty0=vy; if(vy>ty1)ty1=vy; if(vz<tz0)tz0=vz; if(vz>tz1)tz1=vz; } parkTerrain.push({ p: B.putF32(g.p), n: B.putF32(g.n), i: B.putI32(g.idx), bb: [tx0, ty0, tz0, tx1, ty1, tz1] });
      return;
    }
    const m = o.material;
    if (m.normalNode) findWaveIn(m.normalNode);
    if (m.roughness !== undefined && Math.abs(m.roughness - 0.25) < 1e-4 && m.color && m.color.r === 1 && m.color.g === 1 && m.color.b === 1) {
      parkWaterItems.push({ geo: B.extractWorldGeo(o) });
      return;
    }
    parkPbrItems.push({ geo: B.extractWorldGeo(o), ...B.materialPbr(m) });
  });
  const root = {
    parkTerrain,
    parkWater: B.chunkSimple(parkWaterItems, 700, 54000, false),
    parkPbr: B.chunkByMat(parkPbrItems, 700)
  };
  const waveKeys = [], waveDims = [];
  if (waveTex && waveTex.mipmaps && waveTex.mipmaps.length) {
    for (let i = 0; i < waveTex.mipmaps.length; i++) {
      const mp = waveTex.mipmaps[i], cnt = mp.width * mp.height, f = new Float32Array(cnt * 4);
      for (let j = 0; j < cnt * 4; j++) f[j] = T.DataUtils.fromHalfFloat(mp.data[j]);
      waveKeys.push(B.putF32(f).__b);
      waveDims.push([mp.width, mp.height]);
    }
  }
  const st = {
    parkTerrainMeshes: parkTerrain.length, parkWaterChunks: root.parkWater.length, parkPbrChunks: root.parkPbr.length,
    waveFound: !!waveTex, waveDims, waveKeys
  };
  return { st, root };
})()`;

const STAGE4 = `(async () => {
  const B = window.__B44, ab = window.__ab, scene = ab.scene, T = ab.THREE;
  const sb = scene.getObjectByName('SurveyedBuildings');
  const matOrder = new Map();
  sb.traverse(o => { if (o.isMesh && o.name !== 'SurveyedStorefrontChunk' && !matOrder.has(o.material.uuid)) matOrder.set(o.material.uuid, matOrder.size); });

  // Group items per style with custom attributes preserved (position, normal, box, facadeWall).
  const styleItems = Array.from({ length: 6 }, () => []);
  const shopItems = [];
  sb.traverse(o => {
    if (!o.isMesh) return;
    const g = o.geometry;
    if (o.name === 'SurveyedStorefrontChunk') {
      const idx = g.index ? g.index.array : null;
      shopItems.push({ geo: g, idx: idx ? Int32Array.from(idx) : null });
      return;
    }
    const st = matOrder.get(o.material.uuid);
    styleItems[st].push({ geo: g });
  });
  // Spatial chunker preserving custom per-vertex arrays (box4, wall4 or shopWall4/shop4).
  function bboxOf(pArr) {
    let x0 = Infinity, y0 = Infinity, z0 = Infinity, x1 = -Infinity, y1 = -Infinity, z1 = -Infinity;
    for (let i = 0; i < pArr.length; i += 3) {
      const x = pArr[i], y = pArr[i + 1], z = pArr[i + 2];
      if (x < x0) x0 = x; if (x > x1) x1 = x;
      if (y < y0) y0 = y; if (y > y1) y1 = y;
      if (z < z0) z0 = z; if (z > z1) z1 = z;
    }
    return [x0, y0, z0, x1, y1, z1];
  }
  function chunkFacade(items, isShop) {
    const cellMap = new Map();
    for (let ii = 0; ii < items.length; ii++) {
      const g = items[ii].geo, pa = g.attributes.position;
      let idx = g.index ? g.index.array : null;
      const nIdx = idx ? idx.length : pa.count;
      const nTri = nIdx / 3;
      for (let t = 0; t < nTri; t++) {
        const i0 = idx ? idx[t * 3] : t * 3, i1 = idx ? idx[t * 3 + 1] : t * 3 + 1, i2 = idx ? idx[t * 3 + 2] : t * 3 + 2;
        const cx = (pa.getX(i0) + pa.getX(i1) + pa.getX(i2)) / 3, cz = (pa.getZ(i0) + pa.getZ(i1) + pa.getZ(i2)) / 3;
        const key = Math.floor(cx / 1800) + ',' + Math.floor(cz / 1800);
        let arr = cellMap.get(key); if (!arr) { arr = []; cellMap.set(key, arr); }
        arr.push(ii, t);
      }
    }
    const out = [], maxTri = 18000;
    for (const tris of cellMap.values()) {
      for (let s = 0; s < tris.length; s += maxTri * 2) {
        const remap = new Map(), p = [], n = [], w1 = [], w2 = [], oi = [];
        const end = Math.min(tris.length, s + maxTri * 2);
        for (let q = s; q < end; q += 2) {
          const ii = tris[q], ti = tris[q + 1], g = items[ii].geo, idx = g.index ? g.index.array : null;
          let localMap = remap.get(ii); if (!localMap) { localMap = new Map(); remap.set(ii, localMap); }
          const pa = g.attributes.position, na = g.attributes.normal;
          const ba = isShop ? g.attributes.shopWall : g.attributes.box, bb = isShop ? g.attributes.shop : g.attributes.facadeWall;
          for (let k = 0; k < 3; k++) {
            const vi = idx ? idx[ti * 3 + k] : ti * 3 + k;
            let li = localMap.get(vi);
            if (li === undefined) {
              li = p.length / 3; localMap.set(vi, li);
              p.push(pa.getX(vi), pa.getY(vi), pa.getZ(vi));
              n.push(na.getX(vi), na.getY(vi), na.getZ(vi));
              w1.push(ba.getX(vi), ba.getY(vi), ba.getZ(vi), isShop ? 0 : ba.getW(vi));
              w2.push(bb.getX(vi), bb.getY(vi), bb.getZ(vi), bb.itemSize >= 4 ? bb.getW(vi) : 0);
            }
            oi.push(li);
          }
        }
        out.push({ p: B.putF32(p), n: B.putF32(n), i: B.putI32(oi), w1: B.putF32(w1), w2: B.putF32(w2), bb: bboxOf(p) });
      }
    }
    return out;
  }
  const sbStyles = [];
  for (let s = 0; s < 6; s++) sbStyles.push(chunkFacade(styleItems[s], false));
  const sbShop = chunkFacade(shopItems, true);
  const towerRoofItems = [];
  const tr = scene.getObjectByName('TowerRoofs');
  if (tr) tr.traverse(o => { if (o.isMesh) towerRoofItems.push({ geo: B.extractWorldGeo(o), ...B.materialPbr(o.material) }); });

  // Fire escape placements from exact cityBlocks.allBlocks detail.fireEscapes.
  const feList = [];
  if (ab.cityBlocks && ab.cityBlocks.allBlocks) {
    for (const b of ab.cityBlocks.allBlocks) {
      if (!b.fireEscapes) continue;
      for (const fe of b.fireEscapes) feList.push(fe.x, fe.y, fe.z, fe.storey, fe.landings, fe.climb, fe.width, fe.seed, fe.facing);
    }
  }
  const feMod = await import('/js/fire-escapes.js');
  function shapeToObj(g) {
    return {
      p: B.putF32(g.attributes.position.array),
      n: B.putF32(g.attributes.normal.array),
      part: B.putF32(g.attributes.escapePart.array),
      bars: B.putF32(g.attributes.escapeBars.array),
      i: B.putI32(g.index.array)
    };
  }
  const landShape = shapeToObj(feMod.landingGeometry());
  const wholeShape = shapeToObj(feMod.escapeGeometry());

  function rawGeo(g) {
    const pa = g.attributes.position, na = g.attributes.normal, ua = g.attributes.uv;
    const n = pa.count, p = new Float32Array(n * 3), nn = new Float32Array(n * 3), uv = new Float32Array(n * 2);
    for (let i = 0; i < n; i++) { p[i*3]=pa.getX(i); p[i*3+1]=pa.getY(i); p[i*3+2]=pa.getZ(i); if (na) { nn[i*3]=na.getX(i); nn[i*3+1]=na.getY(i); nn[i*3+2]=na.getZ(i); } if (ua) { uv[i*2]=ua.getX(i); uv[i*2+1]=ua.getY(i); } }
    let idx = []; if (g.index) { const ia = g.index.array; for (let i = 0; i < ia.length; i++) idx.push(ia[i]); } else { for (let i = 0; i < n; i++) idx.push(i); }
    return { p: B.putF32(p), n: B.putF32(nn), uv: B.putF32(uv), i: B.putI32(idx) };
  }
  let legsBaseGeo = null;
  const cbg = ab.cityBlocks && ab.cityBlocks.group;
  if (cbg) for (const c of cbg.children) {
    if (c.isInstancedMesh && c.geometry.attributes.position.count === 320 && Math.abs(c.material.roughness - 0.45) < 0.01) legsBaseGeo = c.geometry;
  }
  const barrelGeo = new T.CylinderGeometry(1.65, 1.75, 3.6, 12);
  const coneGeo = new T.ConeGeometry(1.9, 1.5, 12);
  const unitGeo = new T.BoxGeometry(1, 1, 1);
  const wtParts = [rawGeo(unitGeo), rawGeo(barrelGeo), rawGeo(coneGeo), legsBaseGeo ? rawGeo(legsBaseGeo) : rawGeo(unitGeo)];

  const wtArr = [], hvacArr = [], cornArr = [], shedArr = [];
  if (ab.cityBlocks && ab.cityBlocks.allBlocks) {
    for (const b of ab.cityBlocks.allBlocks) {
      if (b.waterTowers) for (const w of b.waterTowers) wtArr.push(w.x, w.y, w.z, w.ry || 0);
      if (b.hvacUnits) for (const u of b.hvacUnits) hvacArr.push(u.x, u.y, u.z, u.w, u.h, u.d, u.ry || 0);
      if (b.cornices) for (const c of b.cornices) cornArr.push(c.x, c.y - c.h * 0.6, c.z, c.w, c.h, c.d, c.ry || 0);
      if (b.scaffoldSheds) for (const sd of b.scaffoldSheds) shedArr.push(sd.x, sd.y + 3.6, sd.z, sd.w, 0.85, sd.d, sd.ry || 0);
    }
  }

  const root = {
    wtParts, wtAll: B.putF32(wtArr), hvacAll: B.putF32(hvacArr), corniceAll: B.putF32(cornArr), shedAll: B.putF32(shedArr),
    sbStyles, sbShop, towerRoofs: B.chunkByMat(towerRoofItems, 2500),
    fePlacements: B.putF32(feList), feLand: landShape, feWhole: wholeShape
  };
  const st = {
    sbMatCount: matOrder.size, sbStyleChunks: sbStyles.map(a => a.length),
    sbShopChunks: sbShop.length, sbShopQuads: shopItems.reduce((acc, x) => acc + x.geo.attributes.position.count / 4, 0),
    towerRoofChunks: root.towerRoofs.length, fePlacements: feList.length / 9,
    feLandVerts: feMod.landingGeometry().attributes.position.count, feWholeVerts: feMod.escapeGeometry().attributes.position.count, wtCount: wtArr.length / 4, hvacCount: hvacArr.length / 7, corniceCount: cornArr.length / 7, shedCount: shedArr.length / 7
  };
  return { st, root };
})()`;

async function main() {
  const refDir = path.join(R, 'temp/refnew/slop-3c90d3d');
  const cacheDir = path.join(R, 'temp/three-cdn-cache');
  const srv = await startAbServer({ refDir, cacheDir });
  const ch = await launchChrome({ width: 1440, height: 900 });
  const t0 = Date.now();
  const rawBlobs = new Map();
  async function runStage(name, expr, stExtrasFn = null) {
    const ts = Date.now();
    const r = await ch.eval(expr, 180000);
    const refs = new Map();
    collectBlobRefs(r.root, refs);
    const extra = stExtrasFn ? (stExtrasFn(r.st, r) || []) : [];
    for (const eb of extra) if (eb && eb.key && eb.n > 0) refs.set(eb.key, eb.n);
    for (const [k, n] of refs) rawBlobs.set(k, await pullBlob(ch, k, n));
    await ch.eval('(() => { const ks = ' + JSON.stringify(Array.from(refs.keys())) + '; for (const k of ks) delete window.__b44Blobs[k]; return 1; })()', 30000);
    console.log('[b44-bake] ' + name + ' done in ' + ((Date.now() - ts) / 1000).toFixed(1) + 's, blobs=' + refs.size);
    return { st: r.st, root: r.root, metBlob: r.metBlob || null };
  }

  try {
    await ch.send('Page.navigate', { url: srv.url + '/?msaa=0' });
    let ok = false;
    for (let i = 0; i < 360; i++) {
      if (await ch.eval('!!(window.__ab && window.__ab.scene)').catch(() => false)) { ok = true; break; }
      await sleep(500);
    }
    if (!ok) throw new Error('reference scene never became ready');
    await ch.eval('window.__ab.prepare()', 60000);
    await ch.eval(PRELUDE, 60000);

    const s1 = await runStage('stage1-boroughs', STAGE1, st => [
      { key: st.luBlob, n: st.luBytes }, { key: st.zBlob, n: st.zBytes }
    ]);
    const s2r = await runStage('stage2-landmarks', STAGE2, (st, r) =>
      r.metBlob && st.metSignInfo ? [{ key: r.metBlob, n: st.metSignInfo[0] * st.metSignInfo[1] * 4 }] : []);
    const s3r = await runStage('stage3-park', STAGE3);
    const s4r = await runStage('stage4-surveyed-fe', STAGE4);

    // Zones list computed in Node from exact source snippets.
    const ccStreetZSrc = fs.readFileSync(path.join(R, 'temp/refnew/slop-3c90d3d/js/city-config.js'), 'utf8');
    const stzMatch = ccStreetZSrc.match(/function streetZ\([^)]*\)\s*\{[\s\S]*?\n\}/);
    if (!stzMatch) throw new Error('streetZ source not found in city-config.js');
    // streetZ depends on constants — get streetZ directly from Chrome instead:
    const zr = await ch.eval(`(async () => { const cc = await import('/js/city-config.js'); const mk = new Function('streetZ', ${JSON.stringify(LL_SRC)} + '\\n' + ${JSON.stringify(ZL_SRC)} + '\\n' + ${JSON.stringify(LU_SRC)} + '; ZONE_LIST.forEach(z => { const a = z.angle * Math.PI / 180; z.cos = Math.cos(a); z.sin = Math.sin(a); z.ox = z.o.x; z.oz = z.o.z; }); return { LU, zones: ZONE_LIST.map(z => [z.cos, z.sin, z.ox, z.oz, z.pu, z.pv, z.su, z.sv]) };'); return mk(cc.streetZ); })()`, 60000);

    function materialize(node) {
      if (!node || typeof node !== 'object') return node;
      if (node.__b) {
        const buf = rawBlobs.get(node.__b);
        if (!buf) throw new Error('missing blob ' + node.__b);
        const ab = buf.buffer.slice(buf.byteOffset, buf.byteOffset + buf.byteLength);
        return node.__t === 'i32' ? new Int32Array(ab) : new Float32Array(ab);
      }
      if (Array.isArray(node)) return node.map(materialize);
      const o = {};
      for (const k of Object.keys(node)) o[k] = materialize(node[k]);
      return o;
    }

    const bdfRoot = materialize(Object.assign({}, s1.root, s2r.root, s3r.root, s4r.root));
    bdfRoot.meta = {
      landLU: zr.LU, zones: zr.zones, parkBounds: s2r.root.parkBounds, harbourY: s2r.root.harbourY,
      stats: { s1: s1.st, s2: s2r.st, s3: s3r.st, s4: s4r.st }
    };
    const bdfEncoded = encodeBdfFast(bdfRoot);
    const b44binz = zlib.deflateSync(bdfEncoded, { level: 9 });

    // Texture container B44TEX1 (uncompressed RGBA8 mip chain, explicit dims per mip).
    const luBase = rawBlobs.get(s1.st.luBlob), zBase = rawBlobs.get(s1.st.zBlob);
    const luLevels = buildRgba8Mips(new Uint8Array(luBase.buffer, luBase.byteOffset, luBase.byteLength), s1.st.luDims[0], s1.st.luDims[1]);
    const zLevels = [{ w: s1.st.zoneDims[0], h: s1.st.zoneDims[1], data: new Uint8Array(zBase.buffer, zBase.byteOffset, zBase.byteLength) }];
    const texItems = [
      { name: 'bLandUse', levels: luLevels },
      { name: 'bZone', levels: zLevels }
    ];
    if ((s3r.st.waveKeys || []).length) {
      const wLevels = [];
      for (let i = 0; i < s3r.st.waveKeys.length; i++) {
        const buf = rawBlobs.get(s3r.st.waveKeys[i]);
        const f32 = new Float32Array(buf.buffer, buf.byteOffset, buf.byteLength / 4);
        const [w, h] = s3r.st.waveDims[i];
        wLevels.push({ w, h, data: encodeWaveMip(f32, w * h) });
      }
      texItems.push({ name: 'bWaterWave', levels: wLevels });
    }
    if (s2r.st.metSignInfo && rawBlobs.get(s2r.metBlob)) {
      const mb = rawBlobs.get(s2r.metBlob);
      texItems.push({ name: 'bMetLife', levels: [{ w: s2r.st.metSignInfo[0], h: s2r.st.metSignInfo[1], data: new Uint8Array(mb.buffer, mb.byteOffset, mb.byteLength) }] });
    }
    const tChunks = [Buffer.from('B44TEX1\0', 'binary'), u32be(texItems.length)];
    for (const it of texItems) {
      const nb = Buffer.from(it.name, 'utf8');
      tChunks.push(u16be(nb.length), nb, u32be(it.levels[0].w), u32be(it.levels[0].h), u32be(it.levels.length));
      for (const lv of it.levels) tChunks.push(u32be(lv.w), u32be(lv.h), u32be(lv.data.length), Buffer.from(lv.data.buffer, lv.data.byteOffset, lv.data.byteLength));
    }
    const texRaw = Buffer.concat(tChunks);

    const outAssetDir = path.join(R, 'assets/nyc/v2');
    const appAssetDir = path.join(R, 'apps/nyc-m36/assets/nyc/v2');
    fs.mkdirSync(outAssetDir, { recursive: true });
    fs.mkdirSync(appAssetDir, { recursive: true });
    fs.writeFileSync(path.join(outAssetDir, 'b44-city.binz'), b44binz);
    fs.writeFileSync(path.join(appAssetDir, 'b44-city.binz'), b44binz);
    fs.writeFileSync(path.join(outAssetDir, 'b44-tex.bin'), texRaw);
    fs.writeFileSync(path.join(appAssetDir, 'b44-tex.bin'), texRaw);
    const report = { s1: s1.st, s2: s2r.st, s3: s3r.st, lu: zr.LU, zones: zr.zones, b44CityBinzBytes: b44binz.length, b44CityRawBytes: bdfEncoded.length, b44TexBytes: texRaw.length, totalMs: Date.now() - t0 };
    fs.writeFileSync('C:/Users/rayle/Desktop/as3compiler-aot/as3compiler/temp/p40/b44-bake-report.json', JSON.stringify(report, null, 1));
    console.log('[b44-bake] s4 ' + JSON.stringify(s4r.st));
    console.log('[b44-bake] SUMMARY ' + JSON.stringify({
      cityMB: +(b44binz.length / 1048576).toFixed(2), rawMB: +(bdfEncoded.length / 1048576).toFixed(2), texMB: +(texRaw.length / 1048576).toFixed(3),
      s1: s1.st, s2: s2r.st, s3: s3r.st
    }, null, 1));
  } finally {
    try { await ch.close(); } catch (e) {}
    try { srv.close(); } catch (e) {}
  }
}

main().catch(e => { console.error(e); process.exit(1); });
