#!/usr/bin/env node
// pack-sh-models.cjs -- merge Blender-exported landmark GLBs into one native-friendly
// binary mesh pack (assets/shanghai/models.bin, magic SHM1, big-endian).
//
// Why not load GLB at runtime with GLTFLoader? GLTFLoader produces MeshStandardMaterial
// on the AGAL path in asaot3d; Shanghai is pure native-shader. Here we bake all landmark
// placements into WORLD-space triangles grouped by ~20 shared material buckets so the
// runtime only adds ~20 draw calls for every landmark in the city.
//
// Usage:
//   node tools/pack-sh-models.cjs \
//     [--glb-dir ../../temp/sh-models-glb] [--city ../assets/shanghai/city.bin] \
//     [--out ../assets/shanghai/models.bin]

'use strict';

const fs = require('fs');
const path = require('path');

const ROOT = path.resolve(__dirname, '..');
const WORK = path.resolve(ROOT, '..');
const args = process.argv.slice(2);
function opt(name, def) {
  const i = args.indexOf(name);
  return i >= 0 && args[i + 1] ? path.resolve(args[i + 1]) : def;
}

const GLB_DIR = opt('--glb-dir', path.join(WORK, 'temp', 'sh-models-glb'));
const CITY_BIN = opt('--city', path.join(ROOT, 'assets', 'shanghai', 'city.bin'));
const OUT_BIN = opt('--out', path.join(ROOT, 'assets', 'shanghai', 'models.bin'));

// Blender slot material -> runtime shared bucket name.
// Bucket names are chosen deliberately so CityNativeSet.mirror keyword rules fire:
//   'bund-heritage' / name containing 'bund' or 'heritage' -> _upliftK = 1 (warm gold uplight)
//   'glass-lm' (name contains 'glass')                   -> _showK = 1 + glass probe
//   'showled-lm' (name contains 'showled')               -> _showK = 2 (full LED screen show)
//   'river-water'                                       -> _water = 1 (wave shader + mirror)
const MAT_TO_BUCKET = {
  'bund-heritage': 'bund-heritage',
  'glass-lm': 'glass-lm',
  'glass-silver': 'glass-silver',
  'glass-gold': 'glass-gold',
  'showled-lm': 'showled-lm',
  'river-water': 'river-water',
  'brick-facade': 'brick-facade',
  'lm-brick': 'red-lacquer',
  'lm-stone': 'stone-light',
  'lm-white': 'stone-light',
  'lm-stone-dark': 'stone-dark',
  'lm-silver': 'silver-metal',
  'lm-cable': 'silver-metal',
  'lm-steel': 'steel-bridge',
  'lm-asphalt': 'bridge-deck',
  'lm-bronze': 'copper-green',
  'lm-gold': 'gold-roof',
  'lm-pearl': 'pearl-pink',
  'lm-crown': 'crown-glow',
  'lm-lantern': 'lantern-red',
  'lm-red': 'red-lacquer',
  'lm-tile': 'dark-tile',
  'glass-dark': 'dark-tile',
  'lm-warm-light': 'warm-window',
};

// UV period in metres per 1.0 texture tile for textured facade buckets:
// matches CityTextures.facadePeriodU/V:
//   style 0: pU=2.6*2=5.2, pV=3.7*6=22.2
//   style 1: pU=2.4*2=4.8, pV=3.5*6=21.0
//   style 2: pU=2.7*2=5.4, pV=3.9*4=15.6
//   style 4: pU=2.9*2=5.8, pV=4.1*4=16.4
const BUCKET_UV_PERIOD = {
  'bund-heritage': [5.2, 22.2],
  'brick-facade': [4.8, 21.0],
  'glass-lm': [5.4, 15.6],
  'glass-silver': [5.8, 16.4],
  'glass-gold': [5.8, 16.4],
};

// Placement yaw overrides: aurora_led's giant LED facade sits on local +X; aim it west
// toward Huangpu so the media show faces the Bund across the river.
const YAW_OVERRIDE = {
  aurora_led: Math.atan2(0.20, -0.98),
};

function parseGlb(file) {
  const buf = fs.readFileSync(file);
  if (buf.readUInt32LE(0) !== 0x46546c67) throw new Error('not GLB: ' + file);
  const totalLen = buf.readUInt32LE(8);
  let off = 12;
  let json = null, bin = null;
  while (off < totalLen) {
    const clen = buf.readUInt32LE(off);
    const ctype = buf.readUInt32LE(off + 4);
    const start = off + 8;
    if (ctype === 0x4e4f534a) json = JSON.parse(buf.toString('utf8', start, start + clen));
    else if (ctype === 0x004e4942) bin = buf.subarray(start, start + clen);
    off = start + clen;
  }
  const matNames = (json.materials || []).map(m => m.name || 'default');
  const prims = [];
  for (const mesh of json.meshes || []) {
    for (const p of mesh.primitives || []) {
      if (!p.attributes || p.attributes.POSITION == null) continue;
      const posAcc = json.accessors[p.attributes.POSITION];
      const posBV = json.bufferViews[posAcc.bufferView];
      const posStride = posBV.byteStride || 12;
      const posBase = (posBV.byteOffset || 0) + (posAcc.byteOffset || 0);
      const nV = posAcc.count;
      const pos = new Float32Array(nV * 3);
      for (let i = 0; i < nV; i++) {
        const b = posBase + i * posStride;
        pos[i * 3] = bin.readFloatLE(b);
        pos[i * 3 + 1] = bin.readFloatLE(b + 4);
        pos[i * 3 + 2] = bin.readFloatLE(b + 8);
      }

      let nrm = null;
      if (p.attributes.NORMAL != null) {
        const nAcc = json.accessors[p.attributes.NORMAL];
        const nBV = json.bufferViews[nAcc.bufferView];
        const nStride = nBV.byteStride || 12;
        const nBase = (nBV.byteOffset || 0) + (nAcc.byteOffset || 0);
        nrm = new Float32Array(nV * 3);
        for (let i = 0; i < nV; i++) {
          const b = nBase + i * nStride;
          nrm[i * 3] = bin.readFloatLE(b);
          nrm[i * 3 + 1] = bin.readFloatLE(b + 4);
          nrm[i * 3 + 2] = bin.readFloatLE(b + 8);
        }
      }

      let idx = null;
      if (p.indices != null) {
        const iAcc = json.accessors[p.indices];
        const iBV = json.bufferViews[iAcc.bufferView];
        const iBase = (iBV.byteOffset || 0) + (iAcc.byteOffset || 0);
        const compBytes = iAcc.componentType === 5125 ? 4 : (iAcc.componentType === 5123 ? 2 : 1);
        const iStride = iBV.byteStride || compBytes;
        idx = new Uint32Array(iAcc.count);
        for (let k = 0; k < iAcc.count; k++) {
          const b = iBase + k * iStride;
          idx[k] = compBytes === 4 ? bin.readUInt32LE(b) : (compBytes === 2 ? bin.readUInt16LE(b) : bin[b]);
        }
      }
      prims.push({
        mat: matNames[p.material] || 'default',
        pos, nrm,
        idx: idx || null,
        nVerts: nV,
      });
    }
  }
  return prims;
}

// Read landmark placements from city.bin section 10 (same byte layout as ShData.adopt).
function readLandmarks(cityFile) {
  const b = fs.readFileSync(cityFile);
  let o = 0;
  const i32 = () => { const v = b.readInt32BE(o); o += 4; return v; };
  const u16 = () => { const v = b.readUInt16BE(o); o += 2; return v; };
  const f32 = () => { const v = b.readFloatBE(o); o += 4; return v; };
  const magic = b.toString('ascii', 0, 4);
  if (magic !== 'SHC1') throw new Error('city.bin bad magic ' + magic);
  o = 8 + 14 * 4;
  let n = i32(); o += n * 32;      // landQ
  n = i32(); o += n * 32;          // waterQ
  n = i32(); o += n * 24;          // parkT
  const nB = i32();                // buildings
  for (let i = 0; i < nB; i++) { const np = u16(); o += 15 + np * 4; }
  const nR = i32();                // roads
  for (let i = 0; i < nR; i++) { o += 8; const rnp = i32(); o += rnp * 12; }
  n = i32(); o += n * 16;          // lane graph nodes
  n = i32();                       // lane graph edges
  for (let i = 0; i < n; i++) { o += 17; const enp = i32(); o += enp * 12; }
  n = i32(); o += n * 12;          // river centerline
  n = i32(); o += n * 16;          // ferries
  n = i32(); o += n * 8;           // trees
  const nLM = i32();
  const lms = [];
  for (let i = 0; i < nLM; i++) {
    const ul = u16();
    const key = b.toString('utf8', o, o + ul); o += ul;
    lms.push({
      key,
      x: f32(), y: f32(), z: f32(), yaw: f32(), p1: f32(), p2: f32(), p3: f32(),
    });
  }
  return lms;
}

class BucketBuf {
  constructor(name) {
    this.name = name;
    this.pos = [];
    this.nrm = [];
    this.uv = [];
    this.nVerts = 0;
  }
  pushVert(px, py, pz, nx, ny, nz, u, v) {
    this.pos.push(px, py, pz);
    this.nrm.push(nx, ny, nz);
    this.uv.push(u, v);
    this.nVerts++;
  }
}

function main() {
  const t0 = Date.now();
  const lms = readLandmarks(CITY_BIN);
  const modelCache = new Map();
  const buckets = new Map();
  const order = [];
  let flipped = 0, totalTris = 0, missingSlots = 0;

  function getBucket(name) {
    let b = buckets.get(name);
    if (!b) { b = new BucketBuf(name); buckets.set(name, b); order.push(name); }
    return b;
  }

  for (const l of lms) {
    if (!fs.existsSync(path.join(GLB_DIR, l.key + '.glb'))) {
      console.warn('MISSING GLB for landmark key ' + l.key + ' (skipped)');
      continue;
    }
    if (!modelCache.has(l.key)) modelCache.set(l.key, parseGlb(path.join(GLB_DIR, l.key + '.glb')));
    const prims = modelCache.get(l.key);
    const yaw = YAW_OVERRIDE[l.key] != null ? YAW_OVERRIDE[l.key] : l.yaw;
    const cy = Math.cos(yaw), sy = Math.sin(yaw);
    // World transform: local +X -> (cos yaw, -sin yaw), local +Z -> (sin yaw, cos yaw)
    const tx = (x, y, z) => [l.x + x * cy + z * sy, l.y + y, l.z - x * sy + z * cy];
    const tn = (nx, ny, nz) => [nx * cy + nz * sy, ny, -nx * sy + nz * cy];

    let lmTris = 0;
    for (const pr of prims) {
      const bName = MAT_TO_BUCKET[pr.mat] || 'stone-light';
      if (!MAT_TO_BUCKET[pr.mat]) {
        missingSlots++;
        console.warn('Unmapped material slot ' + pr.mat + ' in ' + l.key + ' -> stone-light');
      }
      const uvPer = BUCKET_UV_PERIOD[bName] || null;
      const bucket = getBucket(bName);
      const triCount = pr.idx ? (pr.idx.length / 3) : (pr.nVerts / 3);

      for (let ti = 0; ti < triCount; ti++) {
        const i0 = pr.idx ? pr.idx[ti * 3] : ti * 3;
        const i1 = pr.idx ? pr.idx[ti * 3 + 1] : ti * 3 + 1;
        const i2 = pr.idx ? pr.idx[ti * 3 + 2] : ti * 3 + 2;
        const orderIdx = [i0, i1, i2];
        const P = orderIdx.map(i => [pr.pos[i * 3], pr.pos[i * 3 + 1], pr.pos[i * 3 + 2]]);

        const ux = P[1][0] - P[0][0], uy = P[1][1] - P[0][1], uz = P[1][2] - P[0][2];
        const vx = P[2][0] - P[0][0], vy = P[2][1] - P[0][1], vz = P[2][2] - P[0][2];
        const gx = uy * vz - uz * vy, gy = uz * vx - ux * vz, gz = ux * vy - uy * vx;
        const gl = Math.hypot(gx, gy, gz);
        if (gl < 1e-8) continue; // degenerate triangle

        if (pr.nrm) {
          const mx = pr.nrm[i0 * 3] + pr.nrm[i1 * 3] + pr.nrm[i2 * 3];
          const my = pr.nrm[i0 * 3 + 1] + pr.nrm[i1 * 3 + 1] + pr.nrm[i2 * 3 + 1];
          const mz = pr.nrm[i0 * 3 + 2] + pr.nrm[i1 * 3 + 2] + pr.nrm[i2 * 3 + 2];
          if (gx * mx + gy * my + gz * mz < 0) {
            // Flip winding so triangle is CCW when seen from its visible normal side
            orderIdx[1] = i2; orderIdx[2] = i1;
            const tmpP = P[1]; P[1] = P[2]; P[2] = tmpP;
            flipped++;
          }
        }

        for (let c = 0; c < 3; c++) {
          const vi = orderIdx[c];
          let nx, ny, nz;
          if (pr.nrm) { nx = pr.nrm[vi * 3]; ny = pr.nrm[vi * 3 + 1]; nz = pr.nrm[vi * 3 + 2]; }
          else { nx = gx / gl; ny = gy / gl; nz = gz / gl; }
          const wp = tx(P[c][0], P[c][1], P[c][2]);
          const wn = tn(nx, ny, nz);
          const wnl = Math.hypot(wn[0], wn[1], wn[2]) || 1;

          let u = P[c][0] * 0.05, v = P[c][2] * 0.05;
          if (uvPer) {
            const lx = P[c][0], ly = P[c][1], lz = P[c][2];
            const pU = uvPer[0], pV = uvPer[1];
            // Choose wall projection plane from geometric face normal in LOCAL space
            if (Math.abs(gx) >= Math.abs(gz)) {
              u = ((gx >= 0 ? lz : -lz)) / pU;
            } else {
              u = ((gz >= 0 ? -lx : lx)) / pU;
            }
            v = ly / pV;
          }
          bucket.pushVert(wp[0], wp[1], wp[2], wn[0] / wnl, wn[1] / wnl, wn[2] / wnl, u, v);
        }
        totalTris++;
        lmTris++;
      }
    }
    console.log('placed ' + l.key.padEnd(18) + ' tris=' + lmTris);
  }

  // Serialize SHM1: magic, ver=1, nBuckets, per bucket: UTF name, i32 nChunks,
  // per chunk: i32 nVerts, f32[3*n] pos, f32[3*n] nrm, f32[2*n] uv (sequential indices implied).
  const parts = [];
  function pushU32(v) { const b = Buffer.alloc(4); b.writeUInt32BE(v >>> 0); parts.push(b); }
  function pushI32(v) { const b = Buffer.alloc(4); b.writeInt32BE(v | 0); parts.push(b); }
  function pushUtf(s) {
    const strB = Buffer.from(s, 'utf8');
    const u = Buffer.alloc(2); u.writeUInt16BE(strB.length); parts.push(u, strB);
  }

  const nonEmpty = order.filter(n => buckets.get(n).nVerts > 0);
  parts.push(Buffer.from('SHM1', 'ascii'));
  pushI32(1);
  pushI32(nonEmpty.length);
  let totalVerts = 0, totalChunks = 0;
  for (const name of nonEmpty) {
    const bk = buckets.get(name);
    pushUtf(name);
    const chunkList = [];
    for (let start = 0; start < bk.nVerts; start += 60000) {
      chunkList.push(Math.min(60000, bk.nVerts - start));
    }
    pushI32(chunkList.length);
    for (let c = 0; c < chunkList.length; c++) {
      const nv = chunkList[c];
      const vStart = c * 60000;
      pushI32(nv);
      for (let arr of [bk.pos, bk.nrm, bk.uv]) {
        const stride = arr === bk.uv ? 2 : 3;
        const fbuf = Buffer.alloc(nv * stride * 4);
        for (let k = 0; k < nv * stride; k++) fbuf.writeFloatBE(arr[vStart * stride + k], k * 4);
        parts.push(fbuf);
      }
      totalVerts += nv;
      totalChunks++;
    }
    console.log('bucket ' + name.padEnd(16) + ' verts=' + bk.nVerts + ' chunks=' + chunkList.length);
  }

  fs.mkdirSync(path.dirname(OUT_BIN), { recursive: true });
  const out = Buffer.concat(parts);
  fs.writeFileSync(OUT_BIN, out);
  console.log('SHM1 written: ' + OUT_BIN + ' size=' + (out.length / 1048576).toFixed(2) + ' MB' +
    ' buckets=' + nonEmpty.length + ' chunks=' + totalChunks + ' verts=' + totalVerts +
    ' tris=' + (totalVerts / 3) + ' windingFlipped=' + flipped + ' unmappedSlots=' + missingSlots +
    ' in ' + (Date.now() - t0) + ' ms');
}

main();
