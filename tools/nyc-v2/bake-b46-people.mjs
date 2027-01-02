// Batch 46 offline people baker for slop-newyork@3c90d3d:
//  1) Decodes people.webp with PIL (un-premultiplied RGBA, no colour-space conversion, matching
//     createImageBitmap(..., { premultiplyAlpha: 'none', colorSpaceConversion: 'none' }) + flipY=false)
//     into assets/nyc/v2/b46-people-tex.binz.
//  2) Runs the reference pedestrians.js PersonRig in headless Chrome (real three 0.188 modules via
//     importmap -> local three-cdn-cache) to extract:
//       - per-LOD local templates for the 32 scanned models + phone & cup props (16-bit-safe indices)
//       - precomputed MOTION clips (after prepareClip relative-rotation & sign alignment)
//       - palette / tones / PRONE_RISE / SUPINE_RISE metadata
//     into assets/nyc/v2/b46-people.binz.
//  3) Drives real reference PersonRig instances across 8 scripted scenarios (idle/act, walk/run/sprint,
//     turn/backwards, jump/land, ride, sit, ragdoll-from-trajectory, rise+blendPose) and records exact
//     inputs + expected 144-float poses + who/holding/prop/act into probes/nyc-people/p46-golden.binz
//     for deterministic AS3-vs-reference parity assertions.
import fs from 'node:fs';
import http from 'node:http';
import path from 'node:path';
import zlib from 'node:zlib';
import { spawnSync } from 'node:child_process';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';

const require = createRequire(import.meta.url);
const HERE = path.dirname(fileURLToPath(import.meta.url));
const R = path.resolve(HERE, '../..');
const REF_DIR = path.join(R, 'temp/refnew/slop-3c90d3d');
const CACHE_DIR = path.join(R, 'temp/three-cdn-cache');
const OUT_TMP = path.join(R, 'temp/nyc-v2/b46-bake-out');
fs.rmSync(OUT_TMP, { recursive: true, force: true });
fs.mkdirSync(OUT_TMP, { recursive: true });
fs.mkdirSync(path.join(R, 'probes/nyc-people'), { recursive: true});

const { launchChrome, sleep } = require(R + '/tools/nyc-v2/cdp.cjs');

// ---- Step 1: PIL decode people.webp to exact un-premultiplied RGBA ----
const webpPath = path.join(REF_DIR, 'js/people.webp').replace(/\\/g, '/');
const rawPath = path.join(OUT_TMP, 'people-rgba.raw').replace(/\\/g, '/');
const TEX_W = 2048, TEX_H = 2048;
const pyCode = 'from PIL import Image\nim = Image.open(' + JSON.stringify(webpPath) + ').convert("RGBA")\nassert im.size == (4096, 4096), im.size\nim = im.resize((' + TEX_W + ', ' + TEX_H + '), Image.Resampling.LANCZOS)\nopen(' + JSON.stringify(rawPath) + ', "wb").write(im.tobytes())\nprint("decoded", im.size)\n';
const py = spawnSync('python', ['-c', pyCode], { encoding: 'utf8', timeout: 120000 });
if (py.status !== 0) { console.error('PIL decode failed: ' + py.stderr); process.exit(1); }
const rawRgba = fs.readFileSync(rawPath);
console.log('[b46-bake] PIL decoded & Lanczos-resized people.webp to ' + TEX_W + 'x' + TEX_H + ' RGBA bytes=' + rawRgba.length);
const texHeader = Buffer.alloc(16);
texHeader.write('B46TEX1', 0, 'ascii');
texHeader.writeUInt32BE(TEX_W, 8);
texHeader.writeUInt32BE(TEX_H, 12);
const texPacked = zlib.deflateSync(Buffer.concat([texHeader, rawRgba]), { level: 9 });
for (const dir of [path.join(R, 'assets/nyc/v2'), path.join(R, 'apps/nyc-m36/assets/nyc/v2')]) {
  fs.mkdirSync(dir, { recursive: true });
  fs.writeFileSync(path.join(dir, 'b46-people-tex.binz'), texPacked);
}
console.log('[b46-bake] wrote b46-people-tex.binz bytes=' + texPacked.length);
try { fs.unlinkSync(rawPath); } catch {}

// ---- Step 2 & 3: browser-side baking page ----
const CLEAN_BAKE_JS = `
import * as THREE from 'three/webgpu';
import { PEOPLE } from '/js/people-data.js';
import { PersonRig, PERSON_BONES, PRONE_RISE, SUPINE_RISE } from '/js/pedestrians.js';
import { Ragdoll } from '/js/ragdoll.js';

const F32 = (arr) => { const b = new Uint8Array(arr.length * 4); new Float32Array(b.buffer).set(arr); return b; };
const U32 = (arr) => { const b = new Uint8Array(arr.length * 4); new Uint32Array(b.buffer).set(arr); return b; };
const F64 = (arr) => { const b = new Uint8Array(arr.length * 8); new Float64Array(b.buffer).set(arr); return b; };

function packBin(magic, meta, blocks, offsetSetter) {
  let jsonStr = JSON.stringify(meta);
  for (let iter = 0; iter < 8; iter++) {
    const jb = new TextEncoder().encode(jsonStr);
    const base = Math.ceil((8 + jb.length) / 8) * 8;
    let cursor = 0; const offs = [];
    for (const b of blocks) { cursor += (8 - (cursor % 8)) % 8; offs.push(cursor); cursor += b.length; }
    const m = JSON.parse(jsonStr);
    offsetSetter(m, offs);
    jsonStr = JSON.stringify(m);
  }
  const jb = new TextEncoder().encode(jsonStr);
  const base = Math.ceil((8 + jb.length) / 8) * 8;
  let cursor = 0; const offs = [];
  for (const b of blocks) { cursor += (8 - (cursor % 8)) % 8; offs.push(cursor); cursor += b.length; }
  const out = new Uint8Array(base + cursor);
  for (let i = 0; i < 4; i++) out[i] = magic.charCodeAt(i);
  new DataView(out.buffer).setUint32(4, jb.length, true);
  out.set(jb, 8);
  for (let i = 0; i < blocks.length; i++) out.set(blocks[i], base + offs[i]);
  return out;
}

function templateFromRange(l, start, count, modelIndex) {
  const sub = l.index.subarray(start, start + count);
  let minV = 1e9, maxV = -1;
  for (let i = 0; i < sub.length; i++) { const v = sub[i]; if (v < minV) minV = v; if (v > maxV) maxV = v; }
  const span = maxV - minV + 1;
  const seen = new Set(sub);
  const remap = seen.size !== span ? new Map() : null;
  if (remap) { let n = 0; for (let i = 0; i < sub.length; i++) { const v = sub[i]; if (!remap.has(v)) remap.set(v, n++); } }
  const nv = remap ? remap.size : span;
  const pos = new Float32Array(nv * 4), nrm = new Float32Array(nv * 3), uv = new Float32Array(nv * 2), skin = new Float32Array(nv * 4);
  const putV = (s, j) => {
    pos[j*4] = l.position[s*4] / 32767 * 2; pos[j*4+1] = l.position[s*4+1] / 32767 * 2; pos[j*4+2] = l.position[s*4+2] / 32767 * 2; pos[j*4+3] = l.position[s*4+3];
    nrm[j*3] = l.normal[s*4] / 127; nrm[j*3+1] = l.normal[s*4+1] / 127; nrm[j*3+2] = l.normal[s*4+2] / 127;
    uv[j*2] = l.uv[s*2] / 65535; uv[j*2+1] = l.uv[s*2+1] / 65535;
    skin[j*4] = l.skin[s*4]; skin[j*4+1] = l.skin[s*4+1]; skin[j*4+2] = l.skin[s*4+2]; skin[j*4+3] = modelIndex;
  };
  if (remap) { for (const [s, j] of remap.entries()) putV(s, j); } else { for (let j = 0; j < nv; j++) putV(minV + j, j); }
  const idx = new Uint32Array(sub.length);
  for (let i = 0; i < sub.length; i++) idx[i] = remap ? remap.get(sub[i]) : (sub[i] - minV);
  return { nv, ni: idx.length, pos, nrm, uv, skin, idx };
}

function propsTemplates() {
  const sh = [0.2, 1.43, -0.015], ax = Math.sin(0.14) * 0.3, ay = -Math.cos(0.14) * 0.3, f = 1 + 0.255 / 0.3;
  const wrist = [sh[0] + ax * f, sh[1] + ay * f, sh[2]];
  const phone = new THREE.BoxGeometry(0.009, 0.15, 0.073).translate(wrist[0] + 0.03, wrist[1] - 0.1, wrist[2] + 0.03);
  const cup = new THREE.CylinderGeometry(0.041, 0.03, 0.11, 10, 1).rotateX(Math.PI / 2).translate(wrist[0] + 0.045, wrist[1] - 0.085, wrist[2] + 0.03);
  return [ [phone, 2, 32], [cup, 3, 33] ].map(([g, kind, mid]) => {
    const p = g.attributes.position, n = g.attributes.normal, u = g.attributes.uv, ix = g.index.array;
    const nv = p.count;
    const pos = new Float32Array(nv * 4), nrm = new Float32Array(nv * 3), uv = new Float32Array(nv * 2), skin = new Float32Array(nv * 4);
    for (let v = 0; v < nv; v++) {
      pos[v*4] = Math.round(p.getX(v) / 2 * 32767) / 32767 * 2; pos[v*4+1] = Math.round(p.getY(v) / 2 * 32767) / 32767 * 2; pos[v*4+2] = Math.round(p.getZ(v) / 2 * 32767) / 32767 * 2; pos[v*4+3] = kind;
      nrm[v*3] = Math.round(n.getX(v) * 127) / 127; nrm[v*3+1] = Math.round(n.getY(v) * 127) / 127; nrm[v*3+2] = Math.round(n.getZ(v) * 127) / 127;
      uv[v*2] = u.getX(v); uv[v*2+1] = u.getY(v);
      skin[v*4] = 16; skin[v*4+1] = 16; skin[v*4+2] = 0; skin[v*4+3] = mid;
    }
    const idx = new Uint32Array(ix.length); idx.set(ix);
    return { nv, ni: idx.length, pos, nrm, uv, skin, idx };
  });
}

function groundY(x, z) { return 0.22 + 0.025 * Math.sin(x * 0.13) + 0.03 * Math.cos(z * 0.09); }

async function runBake() {
  const blocks = [];
  const meta = {
    atlas: PEOPLE.atlas, tones: PEOPLE.people.map((w) => w.tone), modelNames: PEOPLE.people.map((w) => w.name),
    lod: [], motion: [],
    keys: {
      prone: { kneePole: PRONE_RISE.kneePole, poses: PRONE_RISE.poses, duration: PRONE_RISE.duration, forward: PRONE_RISE.forward },
      supine: { kneePole: SUPINE_RISE.kneePole, poses: SUPINE_RISE.poses, duration: SUPINE_RISE.duration, forward: SUPINE_RISE.forward }
    }
  };
  const props = propsTemplates();
  for (let lv = 0; lv < 3; lv++) {
    const l = PEOPLE.levels[lv];
    const tlist = [];
    for (let m = 0; m < l.ranges.length; m++) tlist.push(templateFromRange(l, l.ranges[m][0], l.ranges[m][1], m));
    for (const pr of props) tlist.push(pr);
    const row = tlist.map((t) => ({
      nv: t.nv, ni: t.ni, bIdx: [blocks.length, blocks.length + 1, blocks.length + 2, blocks.length + 3, blocks.length + 4],
      push: (blocks.push(F32(t.pos), F32(t.nrm), F32(t.uv), F32(t.skin), U32(t.idx)), 0)
    }));
    for (const r of row) delete r.push;
    meta.lod.push(row);
  }
  const sampleM = new PersonRig({ seed: 0, female: false }).motion;
  const sampleF = new PersonRig({ seed: 0, female: true }).motion;
  for (const mo of [sampleM, sampleF]) {
    const row = [];
    for (const [name, clip] of Object.entries(mo)) {
      row.push({ name, frames: clip.frames, length: clip.length, bIdx: blocks.length });
      blocks.push(F32(clip.data));
    }
    meta.motion.push(row);
  }
  const appRows = [];
  const probesApp = [];
  for (let i = 0; i < 32; i++) probesApp.push([i * 1.6180339 + 0.13, i % 2, (i % 3 !== 0), null]);
  probesApp.push([0.77, 1, true, PEOPLE.people[3].name], [1.91, 0, true, PEOPLE.people[10].name]);
  for (const [seed, female, extras, model] of probesApp) {
    const r = new PersonRig({ seed, female: !!female, extras, model });
    appRows.push([seed, female, extras ? 1 : 0, model || '', r.pose[34*4], r.pose[34*4+1], r.pose[35*4], r.pose[35*4+1], r.who, r.prop, r.holding]);
  }
  meta.appProbe = appRows;
  // Convert block index fields to b arrays once before packBin (keep b for all fixed-point iterations)
  for (const lv of meta.lod) for (const row of lv) { row.b = row.bIdx; delete row.bIdx; }
  for (const s of meta.motion) for (const c of s) { c.b = c.bIdx; delete c.bIdx; }
  const peopleFinal = packBin('B46P', meta, blocks, (m, offs) => {
    for (let lv = 0; lv < 3; lv++) for (let mm = 0; mm < 34; mm++) {
      const row = m.lod[lv][mm], b = row.b;
      row.posOff = offs[b[0]]; row.nrmOff = offs[b[1]]; row.uvOff = offs[b[2]]; row.skinOff = offs[b[3]]; row.idxOff = offs[b[4]];
    }
    for (let s = 0; s < 2; s++) for (const c of m.motion[s]) c.dataOff = offs[c.b];
  });
  await fetch('/save?name=b46-people.binz', { method: 'POST', body: peopleFinal });

  const gBlocks = [], gMeta = { strideFloats: 144, cases: [] };
  const IN_DOUBLES = 224, OUT_DOUBLES = 148;
  for (let caseId = 0; caseId < 8; caseId++) {
    const rigs = [], steps = 132, rags = [];
    for (let r = 0; r < 8; r++) {
      rigs.push({
        seed: (r * 13 + 7) * 0.618 + caseId * 0.77, scale: 0.91 + 0.02 * r, female: r % 2,
        model: (caseId === 7 && r < 3) ? PEOPLE.people[(r * 5) % 32].name : null,
        armSwing: 0.8 + 0.1 * r, stride: 0.95 + 0.02 * r, extras: (r % 3 !== 0), slouch: 0.03 * r, hips: 0.7 + 0.1 * r,
        athletic: (r === 6), jump: 5.2
      });
      rags.push(null);
    }
    const inst = rigs.map((o) => new PersonRig(o));
    const posX = rigs.map((_, r) => -120 + r * 3.1), posZ = rigs.map((_, r) => 240 - r * 2.7);
    const fixedFrom = new Float64Array(144);
    { const tmp = new PersonRig({ seed: 4.2 }); tmp.reset(0, 0, 0.5, () => 0); fixedFrom.set(tmp.pose); }
    const rootObj = new THREE.Object3D();
    const inBuf = [], outBuf = [];
    for (let s = 0; s < steps; s++) {
      const dt = 1 / 60;
      for (let r = 0; r < 8; r++) {
        const rig = inst[r];
        const rec = new Array(IN_DOUBLES).fill(0);
        rec[0] = dt; rec[1] = posX[r]; rec[2] = posZ[r]; rec[3] = 0.2 + r * 0.3; rec[4] = 0;
        rec[6] = -1; rec[7] = 0;
        for (let k = 0; k < 144; k++) rec[59 + k] = fixedFrom[k]; // fixedFrom occupies 59..202
        let mode = 0, p0 = 0, p1 = 0, p2 = 0;
        if (caseId === 0) {
          rec[1] = posX[r]; rec[2] = posZ[r]; rec[3] = 0.4 * r;
          rec[6] = r === 2 ? (Math.floor(s / 25) % 2 === 0 ? 1 : 0) : -1;
          rec[7] = r === 3 ? 1 : 0;
        } else if (caseId === 1) {
          const seg = Math.min(5, Math.floor(s / 26));
          const speeds = [0, 1.3, 2.4, 4.5, 7.0, 0];
          const v = (s % 26) < 3 ? speeds[seg] * ((s % 26) / 3) : speeds[seg];
          posX[r] += Math.sin(0.15 * r) * v * dt; posZ[r] += Math.cos(0.15 * r) * v * dt;
          rec[1] = posX[r]; rec[2] = posZ[r]; rec[3] = 0.15 * r;
        } else if (caseId === 2) {
          const h = 0.6 + s * 0.024 * (r % 2 ? 1 : -1);
          const v = (s > 40 && s < 80) ? -0.7 : 1.1 + 0.3 * Math.sin(s * 0.05);
          posX[r] += Math.sin(h) * v * dt; posZ[r] += Math.cos(h) * v * dt;
          rec[1] = posX[r]; rec[2] = posZ[r]; rec[3] = h;
          rec[6] = r < 2 ? (Math.floor(s / 30) % 3) - 1 : -1;
        } else if (caseId === 3) {
          const phase = s % 66;
          let air = 0;
          if (phase < 18) air = -0.35 * (phase / 18);
          else if (phase < 56) air = 1.15 * Math.sin(Math.PI * (phase - 18) / 38);
          const v = r % 2 ? 2.8 : 0.5;
          posX[r] += Math.sin(0.5) * v * dt; posZ[r] += Math.cos(0.5) * v * dt;
          rec[1] = posX[r]; rec[2] = posZ[r]; rec[3] = 0.5; rec[4] = air;
        } else if (caseId === 4) {
          if (s === 0) { rig.reset(posX[r], posZ[r], 0.5, groundY); }
          if (s < 12) {
            posX[r] += Math.sin(0.5) * 1.4 * dt; posZ[r] += Math.cos(0.5) * 1.4 * dt;
            rec[1] = posX[r]; rec[2] = posZ[r]; rec[3] = 0.5; mode = 0;
          } else {
            if (rags[r] == null) {
              const pts = new Float64Array(51), bind = new Float64Array(51);
              rig.ragdollPoints(pts); rig.ragdollBind(bind);
              const rag = new Ragdoll();
              rag.start(pts, bind, rig.s, 1.4, 0, 0.5);
              rag.kick(2.2, 1.1, 2.4);
              rags[r] = rag;
            }
            const rag = rags[r];
            if (s < 95) rag.step(dt, { ground: (gx, gz) => groundY(gx, gz), colliders: null, contact: () => false }, []);
            for (let k = 0; k < 51; k++) rec[8 + k] = rag.x[k];
            mode = 1;
            posX[r] = rag.pelvisX; posZ[r] = rag.pelvisZ;
          }
        } else if (caseId === 5) {
          rec[1] = posX[r]; rec[2] = posZ[r]; rec[3] = 0.8;
          if (s < 10) mode = 0;
          else if (s < 78) { mode = 2; p0 = (s - 10) / 68 * 2.8; p1 = groundY(posX[r], posZ[r]); p2 = (r % 2 === 0) ? 0 : 1; }
          else { mode = 3; p0 = Math.min(1, (s - 78) / 40); }
        } else if (caseId === 6) {
          mode = 4;
          const heading = 0.4 + s * 0.006, lean = 0.12 * Math.sin(s * 0.05 + r);
          rootObj.position.set(posX[r] + Math.sin(heading) * s * dt * 3, 0.35, posZ[r]);
          rootObj.rotation.set(0, heading, lean, 'YXZ');
          rootObj.updateMatrixWorld(true);
          rec[1] = rootObj.position.x; rec[2] = rootObj.position.y; rec[3] = rootObj.position.z;
          rec[4] = rootObj.quaternion.x; rec[5] = rootObj.quaternion.y; rec[6] = rootObj.quaternion.z; rec[7] = rootObj.quaternion.w;
          p0 = s * dt * 9; p1 = 0.15 * Math.sin(s * 0.08);
        } else {
          mode = 5;
          rootObj.position.set(posX[r], 0.5, posZ[r]);
          rootObj.rotation.set(0, 0.3 + 0.1 * Math.sin(s * 0.02), 0);
          rootObj.updateMatrixWorld(true);
          rec[1] = rootObj.position.x; rec[2] = rootObj.position.y; rec[3] = rootObj.position.z;
          rec[4] = rootObj.quaternion.x; rec[5] = rootObj.quaternion.y; rec[6] = rootObj.quaternion.z; rec[7] = rootObj.quaternion.w;
          p0 = 0.2 * Math.sin(s * 0.05); p1 = 0.1 + 0.08 * Math.cos(s * 0.04);
        }
        rec[223] = mode; // slot 5 belongs to root quaternion qy for ride/sit; keep mode in 223
        rec[215] = p0; rec[216] = p1; rec[217] = p2;

        if (mode === 0) {
          rig.talking = rec[6]; rig.waiting = rec[7] > 0.5;
          rig.update(dt, rec[1], rec[2], rec[3], groundY, null, rec[4], true);
        } else if (mode === 1) {
          const pts = new Float64Array(51); for (let k = 0; k < 51; k++) pts[k] = rec[8 + k];
          rig.fromRagdoll(pts);
        } else if (mode === 2) {
          rig.rise(p0, rec[1], rec[2], rec[3], p1, p2 === 0 ? PRONE_RISE : SUPINE_RISE);
        } else if (mode === 3) {
          rig.blendPose(fixedFrom, p0);
        } else if (mode === 4) {
          const root = new THREE.Object3D();
          root.position.set(rec[1], rec[2], rec[3]); root.quaternion.set(rec[4], rec[5], rec[6], rec[7]); root.updateMatrixWorld(true);
          rig.ride(root, p0, { seat: { y: 0.72, z: -0.05 }, bars: { y: 0.95, z: 0.42 }, gripHalf: 0.25, bracket: { y: 0.28, z: 0.04 }, crankLength: 0.17, steering: { point: { x: 0, y: 0.85, z: 0.35 }, axis: { x: 0, y: 0.4, z: 1 } } }, p1);
        } else if (mode === 5) {
          const root = new THREE.Object3D();
          root.position.set(rec[1], rec[2], rec[3]); root.quaternion.set(rec[4], rec[5], rec[6], rec[7]); root.updateMatrixWorld(true);
          const v3 = (x, y, z) => ({ x, y, z });
          rig.sit(root, { seat: v3(0, 0.52, -0.05), hands: [v3(0.28, 0.78, 0.38), v3(-0.28, 0.78, 0.38)], feet: [v3(0.22, 0.12, 0.42), v3(-0.22, 0.12, 0.42)], footPitch: 0.05, lookYaw: p0, lookPitch: p1, recline: 0.14 });
        }
        for (let k = 0; k < IN_DOUBLES; k++) inBuf.push(rec[k]);
        for (let k = 0; k < 144; k++) outBuf.push(rig.pose[k]);
        outBuf.push(rig.who, rig.holding, rig.prop, rig.act);
      }
    }
    gMeta.cases.push({ caseId, steps, rigCount: 8, rigs, inIdx: gBlocks.length, outIdx: gBlocks.length + 1 });
    gBlocks.push(F64(new Float64Array(inBuf)), F64(new Float64Array(outBuf)));
  }
  for (const c of gMeta.cases) { c.b0 = c.inIdx; c.b1 = c.outIdx; }
  const goldenBytes = packBin('B46G', gMeta, gBlocks, (m, offs) => {
    for (const c of m.cases) { c.inOff = offs[c.b0]; c.outOff = offs[c.b1]; }
  });
  await fetch('/save?name=p46-golden.binz', { method: 'POST', body: goldenBytes });
  window.__bakeDone = { goldenCases: gMeta.cases.length };
}

`;

const MODULE_JS = CLEAN_BAKE_JS + '\nrunBake().catch(e => { window.__bakeErr = String(e && e.stack || e); });\n';

const MIME = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.mjs': 'text/javascript; charset=utf-8', '.json': 'application/json', '.webp': 'image/webp', '.gz': 'application/gzip' };
const server = http.createServer(async (req, res) => {
  try {
    const u = new URL(req.url, 'http://127.0.0.1');
    let p = decodeURIComponent(u.pathname);
    if (p === '/bake.html') {
      res.writeHead(200, { 'Content-Type': MIME['.html'] });
      res.end('<!doctype html><html><head><meta charset="utf-8"><script type="importmap">' +
        JSON.stringify({ imports: { 'three': '/three/build/three.webgpu.js', 'three/webgpu': '/three/build/three.webgpu.js', 'three/tsl': '/three/build/three.tsl.js' } }) +
        '</script></head><body><script type="module" src="/bake-module.js"></script></body></html>');
      return;
    }
    if (p === '/bake-module.js') { res.writeHead(200, { 'Content-Type': MIME['.js'] }); res.end(MODULE_JS); return; }
    if (req.method === 'POST' && p === '/save') {
      const name = u.searchParams.get('name');
      const chunks = [];
      req.on('data', (d) => chunks.push(d));
      req.on('end', () => {
        const buf = Buffer.concat(chunks);
        fs.writeFileSync(path.join(OUT_TMP, path.basename(name)), buf);
        res.writeHead(200, { 'Content-Type': 'application/json' });
        res.end(JSON.stringify({ saved: name, bytes: buf.length }));
      });
      return;
    }
    if (p.startsWith('/three/')) {
      const rel = p.slice('/three/'.length).replace(/\.\./g, '');
      const f = path.join(CACHE_DIR, rel);
      if (fs.existsSync(f) && fs.statSync(f).isFile()) { res.writeHead(200, { 'Content-Type': MIME['.js'] }); fs.createReadStream(f).pipe(res); return; }
      res.writeHead(404); res.end('no three file ' + f); return;
    }
    const rel = p.replace(/^\/+/, '');
    if (rel.includes('..')) { res.writeHead(403); res.end(); return; }
    const f = path.join(REF_DIR, rel);
    if (!fs.existsSync(f) || !fs.statSync(f).isFile()) { res.writeHead(404); res.end('404 ' + p); return; }
    res.writeHead(200, { 'Content-Type': MIME[path.extname(f).toLowerCase()] || 'application/octet-stream', 'Access-Control-Allow-Origin': '*' });
    fs.createReadStream(f).pipe(res);
  } catch (e) { res.writeHead(500); res.end(String(e)); }
});
await new Promise((r) => server.listen(0, '127.0.0.1', r));
const port = server.address().port;
const ch = await launchChrome({ width: 800, height: 600, headless: true, extraArgs: ['--user-data-dir=' + OUT_TMP + '/chrome-' + Date.now()] });
try {
  await ch.send('Page.navigate', { url: 'http://127.0.0.1:' + port + '/bake.html' });
  const t0 = Date.now();
  while (Date.now() - t0 < 240000) {
    await sleep(1000);
    const st = await ch.eval('JSON.stringify({ done: window.__bakeDone || null, err: window.__bakeErr || null })').catch(() => 'null');
    if (st && st !== 'null') {
      const j = JSON.parse(st);
      if (j.err) throw new Error('bake page error: ' + j.err);
      if (j.done) { console.log('[b46-bake] page done: ' + JSON.stringify(j.done)); break; }
    }

  }
  const done = await ch.eval('window.__bakeDone ? true : false');
  if (!done) throw new Error('bake did not finish; console=' + JSON.stringify(ch.consoleLines.slice(-10)));
} finally {
  await ch.close();
  server.close();
}

// Fix compression + write outputs
const peopleRaw = fs.readFileSync(path.join(OUT_TMP, 'b46-people.binz'));
const peoplePacked = zlib.deflateSync(peopleRaw, { level: 9 });
for (const dir of [path.join(R, 'assets/nyc/v2'), path.join(R, 'apps/nyc-m36/assets/nyc/v2')]) {
  fs.writeFileSync(path.join(dir, 'b46-people.binz'), peoplePacked);
}
const goldenRaw = fs.readFileSync(path.join(OUT_TMP, 'p46-golden.binz'));
const goldenPacked = zlib.deflateSync(goldenRaw, { level: 9 });
fs.writeFileSync(path.join(R, 'probes/nyc-people/p46-golden.binz'), goldenPacked);

// Validate magic strings and header lengths offline
for (const [label, raw, magic] of [['people', peopleRaw, 'B46P'], ['golden', goldenRaw, 'B46G']]) {
  if (raw.toString('ascii', 0, 4) !== magic) throw new Error(label + ' bad magic ' + raw.toString('ascii', 0, 4));
  const hl = raw.readUInt32LE(4);
  const hdr = JSON.parse(raw.subarray(8, 8 + hl).toString('utf8'));
  console.log('[b46-bake] ' + label + ' raw=' + raw.length + ' jsonLen=' + hl + (label === 'people' ? ' lod0 templates=' + hdr.lod[0].length + ' motion sex0 clips=' + hdr.motion[0].length : ' cases=' + hdr.cases.length));
}
console.log('[b46-bake] PACKED people=' + peoplePacked.length + ' (b46-people.binz), tex=' + texPacked.length + ' (b46-people-tex.binz), golden=' + goldenPacked.length + ' (probes/nyc-people/p46-golden.binz)');
