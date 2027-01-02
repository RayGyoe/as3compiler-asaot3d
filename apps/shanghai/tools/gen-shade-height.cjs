#!/usr/bin/env node
// Bakes an 8m city height grid for ShSunShadow's distant sunlight shade map (NYC
// NycSunShadow.updateShade algorithm, fed Shanghai footprints from city.bin).
// Format: ASCII "SHH1" | u32BE w | u32BE h | f32BE minX | f32BE minZ | f32BE cell | zlib(Uint8 height/4).
'use strict';
const fs = require('fs');
const path = require('path');
const zlib = require('zlib');
const { loadCityBin } = require('./city-bin.cjs');

const ROOT = path.resolve(__dirname, '..', '..', '..');
const cityFile = process.argv[2] || path.join(ROOT, 'assets', 'shanghai', 'city.bin');
const outFile = process.argv[3] || path.join(ROOT, 'assets', 'shanghai', 'shade.bin');
const d = loadCityBin(cityFile);

const cell = 8;
const minX = Math.floor(d.meta.rx0 / cell) * cell;
const minZ = Math.floor(d.meta.rz0 / cell) * cell;
const w = Math.ceil((d.meta.rx1 - minX) / cell);
const h = Math.ceil((d.meta.rz1 - minZ) / cell);

// Spatial grid (64m buckets) of candidate building indices.
const BCELL = 64;
const buckets = new Map();
for (let b = 0; b < d.nB; b++) {
  const st = d.bStart[b], n = d.bN[b];
  let x0 = Infinity, z0 = Infinity, x1 = -Infinity, z1 = -Infinity;
  for (let j = 0; j < n; j++) {
    const x = d.bXZ[(st + j) * 2], z = d.bXZ[(st + j) * 2 + 1];
    if (x < x0) x0 = x; if (x > x1) x1 = x;
    if (z < z0) z0 = z; if (z > z1) z1 = z;
  }
  const gx0 = Math.floor(x0 / BCELL), gx1 = Math.floor(x1 / BCELL);
  const gz0 = Math.floor(z0 / BCELL), gz1 = Math.floor(z1 / BCELL);
  for (let gz = gz0; gz <= gz1; gz++) for (let gx = gx0; gx <= gx1; gx++) {
    const k = gx + ',' + gz;
    let a = buckets.get(k);
    if (!a) { a = []; buckets.set(k, a); }
    a.push(b);
  }
}

function pointInPoly(b, px, pz) {
  const st = d.bStart[b], n = d.bN[b];
  let inside = false;
  for (let i = 0, j = n - 1; i < n; j = i++) {
    const xi = d.bXZ[(st + i) * 2], zi = d.bXZ[(st + i) * 2 + 1];
    const xj = d.bXZ[(st + j) * 2], zj = d.bXZ[(st + j) * 2 + 1];
    if ((zi > pz) !== (zj > pz) && px < (xj - xi) * (pz - zi) / ((zj - zi) || 1e-9) + xi) inside = !inside;
  }
  return inside;
}

const raw = new Uint8Array(w * h);
const offs = [-2, 2];
const t0 = Date.now();
for (let row = 0; row < h; row++) {
  const wz = intRowZ(row);
  const gz = Math.floor(wz / BCELL);
  for (let col = 0; col < w; col++) {
    const wx = minX + (col + 0.5) * cell;
    const gx = Math.floor(wx / BCELL);
    const cand = buckets.get(gx + ',' + gz);
    if (!cand || cand.length === 0) continue;
    let best = 0;
    for (let s = 0; s < 4 && best < 650; s++) {
      const px = wx + offs[s & 1], pz = wz + offs[s >> 1];
      for (let c = 0; c < cand.length; c++) {
        const b = cand[c];
        if (bH(b) <= best) continue;
        if (pointInPoly(b, px, pz)) best = bH(b);
      }
    }
    raw[row * w + col] = Math.min(255, Math.round(best / 4));
  }
}
function intRowZ(r) { return minZ + (r + 0.5) * cell; }
function bH(b) { return d.bH[b]; }

// Hand-built Blender landmark towers are excluded from OSM bH polygons; stamp their core footprints too.
const TOWERS = [
  ['shanghai_tower', 44, 632], ['swfc', 29, 492], ['jinmao', 38, 420.5],
  ['oriental_pearl', 24, 468], ['whitelan', 24, 320], ['aurora_led', 26, 185]
];
for (const [key, rad, ht] of TOWERS) {
  const li = d.lmKey.indexOf(key);
  if (li < 0) continue;
  const cx = d.lmX[li], cz = d.lmZ[li], b = Math.round(ht / 4);
  const c0 = Math.floor((cx - rad - minX) / cell), c1 = Math.ceil((cx + rad - minX) / cell);
  const r0 = Math.floor((cz - rad - minZ) / cell), r1 = Math.ceil((cz + rad - minZ) / cell);
  for (let r = r0; r <= r1; r++) for (let c = c0; c <= c1; c++) {
    if (c < 0 || c >= w || r < 0 || r >= h) continue;
    const px = minX + (c + 0.5) * cell - cx, pz = minZ + (r + 0.5) * cell - cz;
    if (px * px + pz * pz <= rad * rad && b > raw[r * w + c]) raw[r * w + c] = b;
  }
}

const comp = zlib.deflateSync(Buffer.from(raw.buffer), { level: 9 });
const hdr = Buffer.alloc(24);
hdr.write('SHH1', 0, 'ascii');
hdr.writeUInt32BE(w, 4);
hdr.writeUInt32BE(h, 8);
hdr.writeFloatBE(minX, 12);
hdr.writeFloatBE(minZ, 16);
hdr.writeFloatBE(cell, 20);
fs.writeFileSync(outFile, Buffer.concat([hdr, comp]));
let nonZero = 0, maxH = 0;
for (let i = 0; i < raw.length; i++) { if (raw[i] > 0) nonZero++; if (raw[i] * 4 > maxH) maxH = raw[i] * 4; }
console.log(`shade.bin: ${w}x${h} cell=${cell}m min=(${minX},${minZ}) nonZero=${nonZero} maxH=${maxH}m raw=${raw.length}B zlib=${comp.length}B ms=${Date.now() - t0}`);
