#!/usr/bin/env node
// gen-shanghai.cjs -- build the Shanghai fixtures from the Geofabrik OSM PBF extract.
//
// Source: https://download.geofabrik.de/asia/china/shanghai-latest.osm.pbf (ODbL 1.0,
// (c) OpenStreetMap contributors). Coordinates in OSM are WGS-84 (NOT GCJ-02).
//
// What this writes into asaot3d/assets/shanghai/ (all committed fixtures):
//   city.bin   SHC1 big-endian binary read by shcity.CityData.as:
//     1  header (origin lon/lat, outer region box, east/west high-detail core boxes)
//     2  land quads   (sweep-line trapezoids OUTSIDE union of river water polygons, y=0.04)
//     3  water quads  (sweep-line trapezoids INSIDE union of river water polygons, y=0.0)
//     4  park tris    (leisure=park / landuse=grass outer rings clipped & ear-clipped, y=0.08)
//     5  buildings    (ring offsets int16 * 0.1 m, height, style 0..4, detail 0/1/2, hSrc 0/1/2)
//     6  roads        (polylines with 3D elevation profile, width, class, lanes, flags)
//     7  lane graph   (junction nodes + directed right-hand lane polylines, contiguous out lists)
//     8  river route  (Huangpu navigable centerline + halfWidth, and 3 ferry crossings)
//     9  trees        (procedural plane-tree points along streets and parks, water/building free)
//    10  landmarks    (UTF key + x,z,yaw,p1,p2,p3 -- Blender landmark placement records)
//   meta.json  human-readable provenance, counts, landmark coordinates and OSM way ids.
//
// Land/water note: Huangpu River flows across region boundaries, so land is NOT a
// rectangle with interior holes. We use exact vertical trapezoidal decomposition:
// slab x-cuts at every water vertex x AND every pair of intersecting water-segment x's,
// so inside a slab boundary segments never cross and their z-order is constant.

'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { readPbf, cleanRing, ringArea, pointInRing, ringCentroid,
        stitchRings, triangulateWithHoles } = require('./osm-pbf.cjs');

const ROOT = path.resolve(__dirname, '..');
function arg(name, dflt) {
  const i = process.argv.indexOf('--' + name);
  return i >= 0 && process.argv[i + 1] ? process.argv[i + 1] : dflt;
}
const SRC = path.resolve(arg('src', path.join(ROOT, '..', 'temp', 'shanghai-latest.osm.pbf')));
const OUT_DIR = path.resolve(arg('out', path.join(ROOT, 'assets', 'shanghai')));

// ------------------------------------------------------------- projection

const LON0 = 121.4900, LAT0 = 31.2382;
const MX = 111320 * Math.cos(LAT0 * Math.PI / 180);
const MZ = 110574;
function toM(lon, lat) { return [(lon - LON0) * MX, (LAT0 - lat) * MZ]; }

function boxFromLonLat(lonMin, lonMax, latMin, latMax) {
  const a = toM(lonMin, latMax), b = toM(lonMax, latMin);
  return { x0: a[0], z0: a[1], x1: b[0], z1: b[1] };
}
const REGION = boxFromLonLat(121.402, 121.588, 31.170, 31.316);
const EAST_CORE = boxFromLonLat(121.4765, 121.5145, 31.2185, 31.2575);
const WEST_CORE = boxFromLonLat(121.4285, 121.4515, 31.2015, 31.2320);

function inBox(x, z, b) { return x >= b.x0 && x <= b.x1 && z >= b.z0 && z <= b.z1; }
function boxCenter(b) { return [(b.x0 + b.x1) * 0.5, (b.z0 + b.z1) * 0.5]; }

// ------------------------------------------------------------------ RNG

function mulberry32(seed) {
  let a = seed >>> 0;
  return function () {
    a = (a + 0x6D2B79F5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}
function hashInt(x) {
  let h = (x ^ 0x9E3779B9) >>> 0;
  h = Math.imul(h ^ (h >>> 16), 0x85EBCA6B) >>> 0;
  h = Math.imul(h ^ (h >>> 13), 0xC2B2AE35) >>> 0;
  return (h ^ (h >>> 16)) >>> 0;
}

// --------------------------------------------------------------- Writer

class BEWriter {
  constructor() { this.chunks = []; }
  raw(buf) { this.chunks.push(buf); return this; }
  bytes(str) { return this.raw(Buffer.from(str, 'ascii')); }
  u8(v) { const b = Buffer.allocUnsafe(1); b.writeUInt8(v & 0xff, 0); return this.raw(b); }
  i8(v) { const b = Buffer.allocUnsafe(1); b.writeInt8(v, 0); return this.raw(b); }
  u16(v) { const b = Buffer.allocUnsafe(2); b.writeUInt16BE(v & 0xffff, 0); return this.raw(b); }
  i16(v) { const b = Buffer.allocUnsafe(2); b.writeInt16BE(Math.max(-32768, Math.min(32767, Math.round(v))), 0); return this.raw(b); }
  i32(v) { const b = Buffer.allocUnsafe(4); b.writeInt32BE(v | 0, 0); return this.raw(b); }
  f32(v) { const b = Buffer.allocUnsafe(4); b.writeFloatBE(Number(v), 0); return this.raw(b); }
  f32Arr(arr) { const b = Buffer.allocUnsafe(arr.length * 4); for (let i = 0; i < arr.length; i++) b.writeFloatBE(arr[i], i * 4); return this.raw(b); }
  utf(s) { const b = Buffer.from(s, 'utf8'); this.u16(b.length); return this.raw(b); }
  finish() { return Buffer.concat(this.chunks); }
}

// ------------------------------------------------------ polygon helpers

function wayPointsM(w, nodes) {
  const out = [];
  for (const id of w.refs) {
    const n = nodes.get(id);
    if (n) out.push(toM(n.lon, n.lat));
  }
  return out;
}

function simplifyRing(pts, minDist) {
  if (pts.length < 3) return [];
  const r = cleanRing(pts, 1);
  if (!r) return [];
  let out = [];
  const md2 = minDist * minDist;
  for (let i = 0; i < r.length; i++) {
    const p = r[i], prev = out[out.length - 1];
    if (!prev || (p[0] - prev[0]) * (p[0] - prev[0]) + (p[1] - prev[1]) * (p[1] - prev[1]) >= md2) out.push(p);
  }
  if (out.length > 3) {
    const d2 = (out[0][0] - out[out.length - 1][0]) ** 2 + (out[0][1] - out[out.length - 1][1]) ** 2;
    if (d2 < md2) out.pop();
  }
  // Collinear vertex removal
  const c = [];
  for (let i = 0; i < out.length; i++) {
    const a = out[(i + out.length - 1) % out.length], b = out[i], d = out[(i + 1) % out.length];
    const ux = b[0] - a[0], uz = b[1] - a[1], vx = d[0] - b[0], vz = d[1] - b[1];
    const cross = Math.abs(ux * vz - uz * vx);
    const len = Math.sqrt(ux * ux + uz * uz) + Math.sqrt(vx * vx + vz * vz);
    if (cross > 0.035 * len || len < 1e-6) c.push(b);
  }
  return c.length >= 3 ? c : [];
}

// Sutherland-Hodgman clip against axis-aligned rectangle (convex clip window).
function clipRingRect(ring, x0, z0, x1, z1) {
  let poly = ring.slice();
  const edges = [
    (p) => p[0] >= x0, (a, b) => [x0, a[1] + (b[1] - a[1]) * (x0 - a[0]) / (b[0] - a[0])],
    (p) => p[0] <= x1, (a, b) => [x1, a[1] + (b[1] - a[1]) * (x1 - a[0]) / (b[0] - a[0])],
    (p) => p[1] >= z0, (a, b) => [a[0] + (b[0] - a[0]) * (z0 - a[1]) / (b[1] - a[1]), z0],
    (p) => p[1] <= z1, (a, b) => [a[0] + (b[0] - a[0]) * (z1 - a[1]) / (b[1] - a[1]), z1]
  ];
  for (let e = 0; e < 4; e += 2) {
    const inside = edges[e], inter = edges[e + 1];
    const next = [];
    for (let i = 0; i < poly.length; i++) {
      const cur = poly[i], prv = poly[(i + poly.length - 1) % poly.length];
      const cin = inside(cur), pin = inside(prv);
      if (cin !== pin) next.push(inter(prv, cur));
      if (cin) next.push(cur);
    }
    poly = next;
    if (poly.length < 3) return [];
  }
  return poly;
}

// Exact union of closed water rings via vertical trapezoidal decomposition.
// Returns { water: [quad...], land: [quad...], areaErr } where each quad is [x0,z0a, x1,z0b, x1,z1b, x0,z1a].
function trapezoidDecompose(box, rings) {
  const segs = [];
  for (let r = 0; r < rings.length; r++) {
    const ring = rings[r];
    for (let i = 0; i < ring.length; i++) {
      const a = ring[i], b = ring[(i + 1) % ring.length];
      if (Math.hypot(a[0] - b[0], a[1] - b[1]) < 1e-6) continue;
      if (Math.max(a[0], b[0]) <= box.x0 || Math.min(a[0], b[0]) >= box.x1) continue;
      if (Math.max(a[1], b[1]) <= box.z0 || Math.min(a[1], b[1]) >= box.z1) continue;
      segs.push({ a, b, poly: r, id: segs.length });
    }
  }
  const xs = [box.x0, box.x1];
  for (const s of segs) if (s.a[0] > box.x0 && s.a[0] < box.x1) xs.push(s.a[0]);
  // Include intersections between water segments so boundary z-order never swaps inside a slab
  const buckets = new Map();
  for (const s of segs) {
    const x0 = Math.max(box.x0, Math.min(s.a[0], s.b[0])), x1 = Math.min(box.x1, Math.max(s.a[0], s.b[0]));
    for (let k = Math.floor(x0 / 200); k <= Math.floor(x1 / 200); k++) {
      let arr = buckets.get(k); if (!arr) { arr = []; buckets.set(k, arr); }
      arr.push(s);
    }
  }
  const tested = new Set();
  for (const arr of buckets.values()) {
    for (let i = 0; i < arr.length; i++) {
      const s = arr[i];
      for (let j = i + 1; j < arr.length; j++) {
        const t = arr[j];
        if (s.poly === t.poly && Math.abs(s.id - t.id) <= 1) continue;
        const key = s.id < t.id ? s.id + '_' + t.id : t.id + '_' + s.id;
        if (tested.has(key)) continue;
        tested.add(key);
        if (Math.max(s.a[0], s.b[0]) < Math.min(t.a[0], t.b[0]) || Math.min(s.a[0], s.b[0]) > Math.max(t.a[0], t.b[0])) continue;
        const p1 = s.a, p2 = s.b, p3 = t.a, p4 = t.b;
        const den = (p1[0] - p2[0]) * (p3[1] - p4[1]) - (p1[1] - p2[1]) * (p3[0] - p4[0]);
        if (Math.abs(den) < 1e-12) continue;
        const u = ((p1[0] - p3[0]) * (p3[1] - p4[1]) - (p1[1] - p3[1]) * (p3[0] - p4[0])) / den;
        const v = ((p1[0] - p3[0]) * (p1[1] - p2[1]) - (p1[1] - p3[1]) * (p1[0] - p2[0])) / den;
        if (u > 1e-6 && u < 1 - 1e-6 && v > 1e-6 && v < 1 - 1e-6) {
          const ix = p1[0] + u * (p2[0] - p1[0]);
          if (ix > box.x0 + 1e-4 && ix < box.x1 - 1e-4) xs.push(ix);
        }
      }
    }
  }
  xs.sort((a, b) => a - b);
  const cuts = [];
  for (const x of xs) if (!cuts.length || x - cuts[cuts.length - 1] > 0.02) cuts.push(x);
  if (cuts[cuts.length - 1] < box.x1) cuts.push(box.x1);

  function zAt(seg, x) {
    const t = (x - seg.a[0]) / (seg.b[0] - seg.a[0]);
    return seg.a[1] + t * (seg.b[1] - seg.a[1]);
  }

  // Return water union components for slab [xa, xb] with exact left/right boundary segments.
  function slabIntervals(xa, xb) {
    const xm = (xa + xb) * 0.5;
    const byPoly = new Map();
    for (const s of segs) {
      if (Math.min(s.a[0], s.b[0]) < xb - 1e-7 && Math.max(s.a[0], s.b[0]) > xa + 1e-7) {
        let arr = byPoly.get(s.poly);
        if (!arr) { arr = []; byPoly.set(s.poly, arr); }
        arr.push(s);
      }
    }
    const intervals = [];
    for (const list of byPoly.values()) {
      const cross = [];
      for (const s of list) {
        const z = zAt(s, xm);
        if (z >= box.z0 - 1e-4 && z <= box.z1 + 1e-4) cross.push({ z, seg: s });
      }
      cross.sort((a, b) => a.z - b.z);
      for (let i = 0; i + 1 < cross.length; i += 2) {
        const lo = cross[i], hi = cross[i + 1];
        if (hi.z - lo.z < 0.01) continue;
        intervals.push({ segL: lo.seg, segR: hi.seg, sL: zAt(lo.seg, xm), sR: zAt(hi.seg, xm) });
      }
    }
    if (!intervals.length) return [];
    intervals.sort((a, b) => a.sL - b.sL);
    const comps = [];
    for (const iv of intervals) {
      if (!comps.length || iv.sL > comps[comps.length - 1].sR + 0.05) {
        comps.push({ sL: iv.sL, sR: iv.sR, candL: [iv.segL], candR: [iv.segR] });
      } else {
        const c = comps[comps.length - 1];
        c.candL.push(iv.segL); c.candR.push(iv.segR);
        if (iv.sR > c.sR) c.sR = iv.sR;
      }
    }
    return comps.map(c => {
      let leftSeg = c.candL[0], bestL = zAt(leftSeg, xm);
      for (const s of c.candL) { const z = zAt(s, xm); if (z < bestL) { bestL = z; leftSeg = s; } }
      let rightSeg = c.candR[0], bestR = zAt(rightSeg, xm);
      for (const s of c.candR) { const z = zAt(s, xm); if (z > bestR) { bestR = z; rightSeg = s; } }
      return { leftSeg, rightSeg };
    }).sort((a, b) => zAt(a.leftSeg, xm) - zAt(b.leftSeg, xm));
  }

  // Raw intervals in canonical linear-edge form: each has left value/segment and right value/segment.
  const wRaw = [], lRaw = [];
  for (let i = 0; i + 1 < cuts.length; i++) {
    const xa = cuts[i], xb = cuts[i + 1];
    if (xb - xa < 1e-4) continue;
    const comps = slabIntervals(xa, xb);
    const wComps = [];
    for (const c of comps) {
      const la = zAt(c.leftSeg, xa), lb = zAt(c.leftSeg, xb);
      const ra = Math.min(box.z1, zAt(c.rightSeg, xa)), rb = Math.min(box.z1, zAt(c.rightSeg, xb));
      const laC = Math.max(box.z0, la), lbC = Math.max(box.z0, lb);
      if (ra - laC < 0.03 && rb - lbC < 0.03) continue;
      wRaw.push({ xa, xb, la: laC, lb: lbC, ra, rb, lseg: c.leftSeg, rseg: c.rightSeg });
      wComps.push({ la: laC, lb: lbC, ra, rb, lseg: c.leftSeg, rseg: c.rightSeg });
    }
    let prevLa = box.z0, prevLb = box.z0, prevRseg = null;
    for (let k = 0; k <= wComps.length; k++) {
      const nx = k < wComps.length ? wComps[k] : null;
      const endA = nx ? nx.la : box.z1, endB = nx ? nx.lb : box.z1;
      const nextLseg = nx ? nx.lseg : null;
      if (endA - prevLa > 0.03 || endB - prevLb > 0.03) {
        lRaw.push({ xa, xb, la: prevLa, lb: prevLb, ra: endA, rb: endB, lseg: prevRseg, rseg: nextLseg });
      }
      if (nx) { prevLa = nx.ra; prevLb = nx.rb; prevRseg = nx.rseg; }
    }
  }

  // Merge consecutive intervals sharing the same linear boundary segments (or both null constants).
  function mergeRuns(raw) {
    const out = [];
    for (const r of raw) {
      const last = out[out.length - 1];
      if (last && Math.abs(last.xb - r.xa) < 1e-5 && last.lseg === r.lseg && last.rseg === r.rseg) {
        last.xb = r.xb; last.lb = r.lb; last.rb = r.rb;
      } else out.push(Object.assign({}, r));
    }
    const quads = [];
    for (const r of out) {
      if (r.ra - r.la < 0.03 && r.rb - r.lb < 0.03) continue;
      // Quad corners: A=(xa,la), B=(xb,lb), C=(xb,rb), D=(xa,ra)
      quads.push([r.xa, r.la, r.xb, r.lb, r.xb, r.rb, r.xa, r.ra]);
    }
    return quads;
  }
  function quadArea(q) {
    // A, B, C, D convex trapezoid: triangles (A,B,C) and (A,C,D) signed area sum
    const cr1 = (q[2] - q[0]) * (q[5] - q[1]) - (q[3] - q[1]) * (q[4] - q[0]);
    const cr2 = (q[4] - q[0]) * (q[7] - q[1]) - (q[5] - q[1]) * (q[6] - q[0]);
    return Math.abs(cr1) * 0.5 + Math.abs(cr2) * 0.5;
  }
  const wOut = mergeRuns(wRaw), lOut = mergeRuns(lRaw);
  let wArea = 0, lArea = 0;
  for (const q of wOut) wArea += quadArea(q);
  for (const q of lOut) lArea += quadArea(q);
  const totalArea = (box.x1 - box.x0) * (box.z1 - box.z0);
  return { water: wOut, land: lOut, waterArea: wArea, landArea: lArea, regionArea: totalArea,
           areaErr: Math.abs(wArea + lArea - totalArea) / totalArea };
}

// --------------------------------------------------------------- main

const t0 = Date.now();
console.log('gen-shanghai: reading', SRC);
const osm = readPbf(SRC);
const { nodes, ways, rels } = osm;
console.log('gen-shanghai: parsed', JSON.stringify(osm.stats), 'in', Date.now() - t0, 'ms');

// 1. Water polygons intersecting REGION (exclude ponds/small lakes, keep river reaches + big lakes)
const waterRings = [];
for (const [id, w] of ways) {
  const t = w.tags;
  if (t.natural !== 'water' && t.waterway !== 'riverbank') continue;
  if (t.water === 'pond' || t.water === 'lake' || t.water === 'reservoir') continue;
  const pts = wayPointsM(w, nodes);
  const r = simplifyRing(pts, 0.5);
  if (!r) continue;
  if (Math.abs(ringArea(r)) < 150000) continue; // < 0.15 km^2
  let minX = Infinity, maxX = -Infinity, minZ = Infinity, maxZ = -Infinity;
  for (const p of r) { if (p[0] < minX) minX = p[0]; if (p[0] > maxX) maxX = p[0]; if (p[1] < minZ) minZ = p[1]; if (p[1] > maxZ) maxZ = p[1]; }
  if (maxX < REGION.x0 || minX > REGION.x1 || maxZ < REGION.z0 || minZ > REGION.z1) continue;
  waterRings.push(r);
}
console.log('gen-shanghai: water rings in region', waterRings.length);

function isWater(x, z) {
  for (const r of waterRings) if (pointInRing(x, z, r)) return true;
  return false;
}

function polylineLength(pts) {
  let L = 0;
  for (let i = 1; i < pts.length; i++) L += Math.hypot(pts[i][0] - pts[i - 1][0], pts[i][1] - pts[i - 1][1]);
  return L;
}
const BRIDGE_INFO = {};
(function computeBridgeInfo() {
  // Waibaidu: highway way 27498117 across Suzhou Creek near confluence
  const ww = ways.get(27498117);
  if (ww) {
    const pts = wayPointsM(ww, nodes);
    const p0 = pts[0], p1 = pts[pts.length - 1];
    let cx = 0, cz = 0;
    for (const p of pts) { cx += p[0]; cz += p[1]; }
    cx /= pts.length; cz /= pts.length;
    const yaw = Math.atan2(-(p1[1] - p0[1]), p1[0] - p0[0]);
    BRIDGE_INFO.waibaidu = { cx, cz, yaw, span: Math.max(105, polylineLength(pts) * 0.82), modelLen: Math.max(118, polylineLength(pts) + 12), width: 22.0, deckY: 5.4, trussH: 13.5 };
  }
  // Nanpu: reuse first crossing info computed later in resolveNanpu via lookup of highway ways
  let bestW = null, bestSpanWater = 0;
  for (const w of ways.values()) {
    if (w.tags.name !== '南浦大桥' || !w.tags.highway || w.tags.bridge !== 'yes') continue;
    const pts = wayPointsM(w, nodes);
    let wCnt = 0; for (const p of pts) if (isWater(p[0], p[1])) wCnt++;
    if (wCnt > bestSpanWater) { bestSpanWater = wCnt; bestW = w; }
  }
  if (bestW) {
    const pts = wayPointsM(bestW, nodes);
    let inW = false, firstW = null, lastW = null;
    for (let i = 0; i + 1 < pts.length; i++) {
      const a = pts[i], b = pts[i + 1];
      const steps = Math.max(1, Math.ceil(Math.hypot(b[0] - a[0], b[1] - a[1]) / 2));
      for (let k = 0; k <= steps; k++) {
        const x = a[0] + (b[0] - a[0]) * k / steps, z = a[1] + (b[1] - a[1]) * k / steps;
        if (isWater(x, z)) { if (!inW) { inW = true; firstW = [x, z]; } lastW = [x, z]; }
      }
    }
    if (firstW && lastW) {
      const cx = (firstW[0] + lastW[0]) * 0.5, cz = (firstW[1] + lastW[1]) * 0.5;
      const yaw = Math.atan2(-(pts[pts.length - 1][1] - pts[0][1]), pts[pts.length - 1][0] - pts[0][0]);
      BRIDGE_INFO.nanpu = { cx, cz, yaw, span: 940, modelLen: 940, width: 30.5, deckY: 30.0, pylonTopAboveDeck: 108.0 };
    }
  }
})();

// Compute elevation profile ys along polyline pts (shared by roads[] and lane graph)
function computeProfileY(pts, hc, bridge, tunnel) {
  const nP = pts.length;
  const ys = new Array(nP).fill(0);
  if (nP < 2) return ys;
  const arc = [0];
  for (let i = 1; i < nP; i++) arc.push(arc[i - 1] + Math.hypot(pts[i][0] - pts[i - 1][0], pts[i][1] - pts[i - 1][1]));
  const totalL = arc[nP - 1];
  // Override for named bridge corridors: match segment proximity to bridge axis around bridge center
  for (const key of Object.keys(BRIDGE_INFO)) {
    const b = BRIDGE_INFO[key];
    const bx = Math.cos(b.yaw), bz = -Math.sin(b.yaw);
    // For each sample point compute local along-bridge coordinate (lx) and cross coordinate (lz)
    const lxArr = [], lzArr = [];
    for (let i = 0; i < nP; i++) {
      const dx = pts[i][0] - b.cx, dz = pts[i][1] - b.cz;
      lxArr.push(dx * bx + dz * bz); // since local X unit=(cos yaw, -sin yaw), local Z unit=(sin yaw, cos yaw): dot with X is dx*bx + dz*bz
      lzArr.push(dx * Math.sin(b.yaw) + dz * Math.cos(b.yaw));
    }
    // Find samples whose cross distance < 26 m and along distance < modelLen*0.5 + 160 (approaches included)
    let anyNear = false;
    for (let i = 0; i < nP; i++) if (Math.abs(lzArr[i]) < 26 && Math.abs(lxArr[i]) < b.modelLen * 0.5 + 160) anyNear = true;
    if (anyNear) {
      const halfSpan = b.modelLen * 0.5;
      for (let i = 0; i < nP; i++) {
        if (Math.abs(lzArr[i]) > 30) continue;
        const ax = Math.abs(lxArr[i]);
        if (ax > halfSpan + 170) continue;
        // Bridge deck flat at b.deckY on span, ramping linearly/smoothly down to 0 over 160 m beyond halfSpan
        const over = Math.max(0, ax - halfSpan);
        const u = Math.max(0, 1 - over / 170);
        const smooth = u * u * (3 - 2 * u);
        ys[i] = b.deckY * smooth;
      }
      return ys;
    }
  }
  if (tunnel) {
    for (let i = 0; i < nP; i++) {
      const dEnd = Math.min(arc[i], totalL - arc[i]);
      const k = Math.min(1, dEnd / 135);
      ys[i] = -12 * (k * k * (3 - 2 * k));
    }
    return ys;
  }
  const isViaduct = bridge && (hc === 0 || hc === 1);
  const targetDeckY = isViaduct ? 16.0 : (bridge ? 5.8 : 0);
  if (targetDeckY > 0) {
    const base = [];
    for (let i = 0; i < nP; i++) base.push(isViaduct || isWater(pts[i][0], pts[i][1]) ? 1 : 0);
    for (let i = 0; i < nP; i++) {
      let reach = base[i];
      if (!reach) {
        let bestD = 1e9;
        for (let j = 0; j < nP; j++) if (base[j]) bestD = Math.min(bestD, Math.abs(arc[j] - arc[i]));
        const ramp = isViaduct ? 85 : 65;
        reach = bestD < 1e9 ? Math.max(0, 1 - bestD / ramp) : 0;
      }
      ys[i] = Math.round(targetDeckY * (reach * reach * (3 - 2 * reach)) * 100) / 100;
    }
  }
  return ys;
}



const decomp = trapezoidDecompose(REGION, waterRings);
console.log('gen-shanghai: land quads', decomp.land.length, 'water quads', decomp.water.length,
            'areaErr', (decomp.areaErr * 100).toFixed(4) + '%',
            'land+water km2', ((decomp.landArea + decomp.waterArea) / 1e6).toFixed(2), 'expected', (decomp.regionArea / 1e6).toFixed(2));
if (decomp.areaErr > 0.005) throw new Error('trapezoid area conservation failed: ' + decomp.areaErr);

// 2. Landmark definitions (verified OSM way/node ids from our probe)
const LM_DEFS = [
  // Landmark local frame convention (shared with Python Blender builders and pack-sh-models.cjs):
  //   local +X = front facade normal (for Bund heritage: pointing east/riverward)
  //   local Z  = frontage span, width  = p1
  //   local X  = depth span,    depth  = p2   (front face at local x = +p2/2, back at -p2/2)
  //   local Y  = height,        height = p3   (y = 0 at ground)
  { key: 'shanghai_tower', way: 165792123, h: 632 },
  { key: 'swfc', way: 10691100, h: 492 },
  { key: 'jinmao', way: 376075961, h: 420.5 },
  { key: 'oriental_pearl', node: 5344385171, h: 468, clearCircle: 66, faceDir: [0.86, 0.5] },
  { key: 'waibaidu', way: 27498117, bridgeSpan: true },
  { key: 'bund_customs', way: 178407318, h: 79, faceDir: 'east', clearPad: [16, 22] },
  { key: 'bund_peace', way: 177998983, h: 65, faceDir: 'east', clearPad: [8, 10] }, // 沙逊大厦（和平饭店北楼，铜绿金字塔顶主体）
  { key: 'bund_peace_south', way: 177998982, h: 46, faceDir: 'east', skipModel: true, clearPad: [4, 6] }, // 和平南楼：保留轮廓，按石材立面程序化拉伸
  { key: 'bund_hsbc', way: 178407325, h: 50, faceDir: 'east', clearPad: [8, 8] },
  { key: 'bund_boc', way: 177995050, h: 67, faceDir: 'east', clearPad: [6, 6] },
  { key: 'bund_jardine', way: 177930855, h: 46, faceDir: 'east', skipModel: true, clearPad: [5, 5] },
  { key: 'bund_gpo', way: 177930858, h: 50, faceDir: 'east', skipModel: true, clearPad: [5, 5] },
  { key: 'aurora_led', way: 164970992, h: 185 },
  { key: 'whitelan', way: 442978949, h: 320 },
  { key: 'jingan_temple', near: [121.44058, 31.22546], h: 58, faceDir: [0, 1], clearRect: [320, 280] },
  { key: 'wukang', way: 293434151, h: 28, faceDir: [-0.76, 0.65], clearCircle: 62 },
  { key: 'huxinting', way: 228035340, h: 18, clearCircle: 52 },
  { key: 'pearl_ring', way: 48876367, h: 9, skipClear: true, skipModel: true } // 明珠环廊由场景程序化环形天桥渲染
];

function findRingContaining(x, z) {
  let best = null, bestArea = Infinity;
  for (const w of ways.values()) {
    if (!w.tags.building || w.tags.building === 'no') continue;
    const pts = simplifyRing(wayPointsM(w, nodes), 0.5);
    if (!pts || pts.length < 3) continue;
    if (pointInRing(x, z, pts)) {
      const a = Math.abs(ringArea(pts));
      if (a < bestArea) { bestArea = a; best = pts; }
    }
  }
  return best;
}

// Principal eigenvector of ring -> orthogonal frame (major along tangent, normal perpendicular)
function ringFrame(ring) {
  const n = ring.length;
  let mx = 0, mz = 0;
  for (const p of ring) { mx += p[0]; mz += p[1]; }
  mx /= n; mz /= n;
  let sxx = 0, szz = 0, sxz = 0;
  for (const p of ring) { const dx = p[0] - mx, dz = p[1] - mz; sxx += dx * dx; szz += dz * dz; sxz += dx * dz; }
  const ang = 0.5 * Math.atan2(2 * sxz, sxx - szz);
  const ux = Math.cos(ang), uz = Math.sin(ang);
  return { cx: mx, cz: mz, tx: ux, tz: uz };
}

// Compute extents of ring along a world direction (dx, dz)
function extentsAlong(ring, ux, uz, mx, mz) {
  let minL = Infinity, maxL = -Infinity;
  for (const p of ring) {
    const t = (p[0] - mx) * ux + (p[1] - mz) * uz;
    if (t < minL) minL = t; if (t > maxL) maxL = t;
  }
  return maxL - minL;
}

const landmarks = [];
const reservedRings = [];
const excludedWayIds = new Set();

if (BRIDGE_INFO.nanpu) {
  const b = BRIDGE_INFO.nanpu;
  landmarks.push({ key: 'nanpu', x: b.cx, z: b.cz, yaw: b.yaw, y: b.deckY, p1: b.modelLen, p2: b.width, p3: b.pylonTopAboveDeck, bridgeFrame: true });
  reservedRings.push({ kind: 'bridgeStrip', cx: b.cx, cz: b.cz, yaw: b.yaw, halfL: b.modelLen * 0.5 + 10, halfW: b.width * 0.5 + 8, modelKey: 'nanpu' });
  console.log('gen-shanghai: Nanpu center', b.cx.toFixed(1), b.cz.toFixed(1), 'yaw', b.yaw.toFixed(4), 'deckY', b.deckY);
}

for (const def of LM_DEFS) {
  if (def.key === 'nanpu') continue;
  let x = 0, z = 0, yaw = 0, frontage = 50, depth = 40, p3 = def.h || 50;
  if (def.way && ways.has(def.way)) {
    const w = ways.get(def.way);
    const ring = simplifyRing(wayPointsM(w, nodes), 0.5);
    const f = ringFrame(ring);
    x = f.cx; z = f.cz;
    excludedWayIds.add(def.way);
    if (def.bridgeSpan) {
      const bi = BRIDGE_INFO.waibaidu;
      x = bi.cx; z = bi.cz;
      reservedRings.push({ kind: 'bridgeStrip', cx: x, cz: z, yaw: bi.yaw, halfL: bi.modelLen * 0.5 + 6, halfW: bi.width * 0.5 + 5, modelKey: def.key });
      landmarks.push({ key: def.key, x, z, yaw: bi.yaw, y: bi.deckY, p1: bi.modelLen, p2: bi.width, p3: bi.trussH, bridgeFrame: true, skipModel: !!def.skipModel });
      continue;
    }
    // Front direction (+X local):
    let fx = 0, fz = 1;
    if (def.faceDir === 'east') { fx = 1; fz = 0; }
    else if (Array.isArray(def.faceDir)) {
      const l = Math.hypot(def.faceDir[0], def.faceDir[1]); fx = def.faceDir[0] / l; fz = def.faceDir[1] / l;
    } else {
      // Principal axis: pick direction with positive x (or positive z if x ~ 0)
      fx = f.tx; fz = f.tz;
      if (fx < 0) { fx = -fx; fz = -fz; }
    }
    yaw = Math.atan2(-fz, fx); // local +X -> (cos yaw, -sin yaw) = (fx, fz)
    // Local Z unit vector from inverse mapping: local Z -> (sin yaw, cos yaw) = (-fz, fx)
    const zx = -fz, zz = fx;
    frontage = extentsAlong(ring, zx, zz, x, z);
    depth = extentsAlong(ring, fx, fz, x, z);
    frontage = Math.max(12, Math.min(280, frontage));
    depth = Math.max(12, Math.min(280, depth));
    if (!def.skipClear) {
      if (def.clearRect) {
        reservedRings.push({ kind: 'rect', cx: x, cz: z, yaw, halfL: def.clearRect[0] * 0.5, halfW: def.clearRect[1] * 0.5, modelKey: def.key });
      } else if (def.clearCircle) {
        reservedRings.push({ kind: 'circle', cx: x, cz: z, r: def.clearCircle, modelKey: def.key });
      } else if (def.clearPad) {
        // Clear rect in local frame: halfZ (frontage) vs halfX (depth): our 'rect' uses lx along local X, lz along local Z
        reservedRings.push({ kind: 'rect', cx: x, cz: z, yaw, halfL: depth * 0.5 + def.clearPad[0], halfW: frontage * 0.5 + def.clearPad[1], modelKey: def.key });
      } else {
        reservedRings.push({ kind: 'ring', pts: ring.map(p => [x + (p[0] - x) * 1.12, z + (p[1] - z) * 1.12]), modelKey: def.key });
      }
    }
  } else if (def.node && nodes.has(def.node)) {
    const n = nodes.get(def.node);
    const m = toM(n.lon, n.lat);
    x = m[0]; z = m[1];
    const fx = def.faceDir ? def.faceDir[0] : 1, fz = def.faceDir ? def.faceDir[1] : 0;
    yaw = Math.atan2(-fz, fx);
    if (def.clearCircle) reservedRings.push({ kind: 'circle', cx: x, cz: z, r: def.clearCircle, modelKey: def.key });
  } else if (def.near) {
    const m = toM(def.near[0], def.near[1]);
    x = m[0]; z = m[1];
    const fx = def.faceDir[0], fz = def.faceDir[1];
    yaw = Math.atan2(-fz, fx);
    if (def.clearRect) {
      // For temple clearRect [frontageWidth, depthWidth] -> local Z span frontageWidth, local X span depthWidth
      reservedRings.push({ kind: 'rect', cx: x, cz: z, yaw, halfL: def.clearRect[1] * 0.5, halfW: def.clearRect[0] * 0.5, modelKey: def.key });
    }
    frontage = def.clearRect ? def.clearRect[0] : 60;
    depth = def.clearRect ? def.clearRect[1] : 60;
  }
  landmarks.push({ key: def.key, x, z, yaw, y: 0, p1: frontage, p2: depth, p3, skipModel: !!def.skipModel, bridgeFrame: !!def.bridgeFrame });
}
console.log('gen-shanghai: landmarks\n  ' + landmarks.map(l => l.key + '@(' + l.x.toFixed(0) + ',' + l.z.toFixed(0) + ') yaw=' + l.yaw.toFixed(3) + ' frontage(LZ)=' + l.p1.toFixed(1) + ' depth(LX)=' + l.p2.toFixed(1) + ' p3=' + l.p3.toFixed(1) + (l.skipModel ? ' [generic-keep]' : '')).join('\n  '));

function inReserved(x, z, area, ring) {
  // Test both building centre AND footprint extent: previously only the centre point
  // was tested, so a 60 m wide tower just outside a temple/pond boundary poked its body
  // straight into the courtyard and hid the landmark.
  const pad = 4.0;
  for (const r of reservedRings) {
    if (r.kind === 'ring') {
      if (pointInRing(x, z, r.pts)) return true;
      if (ring) { for (const p of ring) if (pointInRing(p[0], p[1], r.pts)) return true; }
    } else if (r.kind === 'circle') {
      const rr = r.r + pad;
      if ((x - r.cx) ** 2 + (z - r.cz) ** 2 < rr * rr) return true;
      if (ring) {
        for (const p of ring) if ((p[0] - r.cx) ** 2 + (p[1] - r.cz) ** 2 < rr * rr) return true;
      }
    } else if (r.kind === 'rect' || r.kind === 'bridgeStrip') {
      const c = Math.cos(r.yaw), s = Math.sin(r.yaw);
      const toLocal = (px, pz) => { const dx = px - r.cx, dz = pz - r.cz; return [dx * c - dz * s, dx * s + dz * c]; };
      const [clx, clz] = toLocal(x, z);
      if (Math.abs(clx) < r.halfL + pad && Math.abs(clz) < r.halfW + pad) return true;
      if (ring && ring.length) {
        let minX = Infinity, maxX = -Infinity, minZ = Infinity, maxZ = -Infinity;
        for (const p of ring) { const q = toLocal(p[0], p[1]); if (q[0] < minX) minX = q[0]; if (q[0] > maxX) maxX = q[0]; if (q[1] < minZ) minZ = q[1]; if (q[1] > maxZ) maxZ = q[1]; }
        if (minX < r.halfL + pad && maxX > -r.halfL - pad && minZ < r.halfW + pad && maxZ > -r.halfW - pad) return true;
      }
    }
  }
  return false;
}

// 3. Parks (ear-clip outer rings clipped to REGION, min area 800 m^2)
const parkTris = [];
const parkRingsForTrees = [];
for (const [id, w] of ways) {
  const t = w.tags;
  if (t.leisure !== 'park' && t.landuse !== 'grass') continue;
  const pts = wayPointsM(w, nodes);
  const r = simplifyRing(pts, 1.0);
  if (!r) continue;
  let minX = Infinity, maxX = -Infinity, minZ = Infinity, maxZ = -Infinity;
  for (const p of r) { minX = Math.min(minX, p[0]); maxX = Math.max(maxX, p[0]); minZ = Math.min(minZ, p[1]); maxZ = Math.max(maxZ, p[1]); }
  if (maxX < REGION.x0 || minX > REGION.x1 || maxZ < REGION.z0 || minZ > REGION.z1) continue;
  const clipped = clipRingRect(r, REGION.x0, REGION.z0, REGION.x1, REGION.z1);
  if (clipped.length < 3 || Math.abs(ringArea(clipped)) < 800) continue;
  const tris = triangulateWithHoles(clipped, []);
  for (let k = 0; k + 2 < tris.length; k += 3) {
    const a = tris[k], b = tris[k + 1], c = tris[k + 2];
    const cross = Math.abs((b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0]));
    if (cross < 1e-4) continue;
    parkTris.push([a[0], a[1], b[0], b[1], c[0], c[1]]);
  }
  parkRingsForTrees.push(clipped);
}
console.log('gen-shanghai: park tris', parkTris.length);

// 4. Buildings
const bldGrid = new Map(); // 60 m grid -> building records for height prior and tree rejection
const buildings = [];
let hTagCnt = 0, hLvCnt = 0, hEstCnt = 0, detailECnt = 0, detailWCnt = 0;
let reservedSkipped = 0;

function ringBBox(ring) {
  let x0 = Infinity, x1 = -Infinity, z0 = Infinity, z1 = -Infinity;
  for (const p of ring) { x0 = Math.min(x0, p[0]); x1 = Math.max(x1, p[0]); z0 = Math.min(z0, p[1]); z1 = Math.max(z1, p[1]); }
  return { x0, z0, x1, z1, w: x1 - x0, d: z1 - z0, cx: (x0 + x1) * 0.5, cz: (z0 + z1) * 0.5 };
}

const rawBlds = [];
for (const [id, w] of ways) {
  const t = w.tags;
  if (!t.building || t.building === 'no') continue;
  if (t['building:part']) continue;
  const pts0 = wayPointsM(w, nodes);
  if (pts0.length < 3) continue;
  const bb0 = ringBBox(pts0);
  if (bb0.x1 < REGION.x0 || bb0.x0 > REGION.x1 || bb0.z1 < REGION.z0 || bb0.z0 > REGION.z1) continue;
  const eCore = inBox(bb0.cx, bb0.cz, EAST_CORE);
  const wCore = inBox(bb0.cx, bb0.cz, WEST_CORE);
  const minArea = (eCore || wCore) ? 14 : 45;
  if (Math.abs(ringArea(simplifyRing(pts0, 0.5) || [])) < minArea) continue;
  const detail = eCore ? 2 : (wCore ? 1 : 0);
  const ring = simplifyRing(pts0, detail > 0 ? 0.6 : 1.4);
  if (ring.length < 3) continue;
  if (ring.length > 56) {
    const dec = [];
    for (let i = 0; i < 56; i++) dec.push(ring[Math.floor(i * ring.length / 56)]);
    ring.length = 0; for (const p of dec) ring.push(p);
  }
  if (excludedWayIds.has(id) || inReserved(bb0.cx, bb0.cz, Math.abs(ringArea(ring)), ring)) {
    reservedSkipped++;
    continue;
  }
  // Compute ring area-weighted or vertex centroid for ring offset base
  let cx = 0, cz = 0;
  for (const p of ring) { cx += p[0]; cz += p[1]; }
  cx /= ring.length; cz /= ring.length;
  const rb = ringBBox(ring);
  const area = Math.abs(ringArea(ring));

  let h = 0, hSrc = 0;
  if (t.height && !isNaN(parseFloat(t.height))) { h = parseFloat(t.height); hSrc = 2; hTagCnt++; }
  else if (t['building:levels'] && !isNaN(parseFloat(t['building:levels']))) {
    const lv = parseFloat(t['building:levels']);
    const res = t.building === 'residential' || t.building === 'apartments' || t.building === 'dormitory';
    h = lv * (res ? 3.05 : 3.75) + 2.5; hSrc = 1; hLvCnt++;
  }
  rawBlds.push({ id, ring, cx, cz, h, hSrc, detail, eCore, wCore, area, bb: rb, tags: t });
}

// Spatial grid of height-known buildings for neighbourhood median prior
const knownGrid = new Map();
for (const b of rawBlds) {
  if (b.hSrc === 0) continue;
  const k = Math.floor(b.cx / 120) + '_' + Math.floor(b.cz / 120);
  let arr = knownGrid.get(k); if (!arr) { arr = []; knownGrid.set(k, arr); }
  arr.push(b.h);
}

const estRng = mulberry32(20261230);
function estHeight(b) {
  const cx = b.cx, cz = b.cz;
  const gx = Math.floor(cx / 120), gz = Math.floor(cz / 120);
  const nb = [];
  for (let dx = -1; dx <= 1; dx++) for (let dz = -1; dz <= 1; dz++) {
    const arr = knownGrid.get((gx + dx) + '_' + (gz + dz));
    if (arr) for (const h of arr) nb.push(h);
  }
  nb.sort((a, c) => a - c);
  const med = nb.length ? nb[Math.floor(nb.length / 2)] : 24;
  const r1 = estRng(), r2 = estRng();
  const area = b.area;
  // Bund heritage strip
  if (cx > -750 && cx < -360 && cz > -1280 && cz < 360) return 22 + r1 * 20;
  // Lujiazui CBD: keep the foreground riverfront quadrant in the Bund sightline to the
  // three supertalls lower (mostly 45-85 m podiums/retail), so 632/492/420 m towers read
  // as a soaring skyline instead of hiding behind a wall of 150 m infill.
  if (cx > 460 && cx < 1680 && cz > -820 && cz < 620) {
    if (cx < 1140 && cz > -210 && cz < 230) return area < 400 ? (16 + r1 * 16) : (48 + r1 * 34);
    if (area < 400) return 16 + r1 * 22;
    if (r2 < 0.12) return 95 + r1 * 45;
    if (r2 < 0.45) return 42 + r1 * 42;
    return 20 + r1 * 26;
  }
  // North Bund / White Magnolia CBD pocket
  if (cx > 120 && cx < 650 && cz > -1850 && cz < -1080) {
    if (area < 350) return 18 + r1 * 20;
    return 48 + r1 * 75;
  }
  // West core historic Wukang lilong belt
  if (cx > -5600 && cx < -4950 && cz > 2650 && cz < 3750) {
    if (area < 320) return 9 + r1 * 6;
    return 18 + r1 * 14;
  }
  // Jing'an / Nanjing West Rd commercial strip
  if (cx > -5200 && cx < -4000 && cz > 1250 && cz < 2050) {
    if (area < 400) return 18 + r1 * 25;
    return Math.max(40, med * 0.55) + r1 * 90;
  }
  // General residential vs commercial
  const t = b.tags.building;
  if (area < 110) return 7 + r1 * 7;
  if (t === 'residential' || t === 'apartments' || t === 'dormitory') {
    const base = b.eCore || b.wCore ? (22 + r1 * 48) : (38 + r1 * 60);
    return base * 0.7 + Math.min(base * 1.3, med) * 0.3;
  }
  if (t === 'commercial' || t === 'office' || t === 'retail') {
    return Math.min(150, Math.max(24, med * 0.9 + r1 * 40));
  }
  const base = b.eCore || b.wCore ? (20 + r1 * 38) : (24 + r1 * 46);
  return Math.max(8, base * 0.65 + med * 0.35);
}

for (const b of rawBlds) {
  if (b.hSrc === 0) { b.h = estHeight(b); hEstCnt++; }
  b.h = Math.max(4, Math.min(632, b.h));
  // Style 0 stone/masonry, 1 red brick, 2 blue-teal glass, 3 dark bronze glass, 4 silver glass
  const sHash = (hashInt(b.id) % 1000) / 1000;
  let style = 0;
  if (b.detail === 1 && b.cx > -5600 && b.cx < -4950 && b.cz > 2650 && b.cz < 3750) {
    style = sHash < 0.72 ? 1 : 0; // 武康路/里弄红砖为主
  } else if (b.h >= 58 || (b.cx > 460 && b.cx < 1680 && b.area > 300)) {
    style = sHash < 0.5 ? 2 : (sHash < 0.78 ? 4 : 3);
  } else if (b.cx > -750 && b.cx < -360 && b.cz > -1280 && b.cz < 360) {
    style = sHash < 0.85 ? 0 : 1; // Bund masonry
  } else {
    style = sHash < 0.24 ? 1 : (sHash < 0.48 ? 0 : (sHash < 0.76 ? 4 : 2));
  }
  b.style = style;
  const ccx = b.cx, ccz = b.cz;
  // Ensure positive shoelace so addWall outward normals face outward
  let ring = b.ring;
  if (ringArea(ring) < 0) ring = ring.slice().reverse();
  const offsets = [];
  let ok = true;
  for (const p of ring) {
    const dx = (p[0] - ccx) * 10, dz = (p[1] - ccz) * 10;
    if (Math.abs(dx) > 32000 || Math.abs(dz) > 32000) { ok = false; break; }
    offsets.push(Math.round(dx), Math.round(dz));
  }
  if (!ok) continue;
  buildings.push({ h: b.h, style, detail: b.detail, hSrc: b.hSrc, cx: ccx, cz: ccz, n: ring.length, offsets });
  if (b.detail === 2) detailECnt++; else if (b.detail === 1) detailWCnt++;
}
console.log('gen-shanghai: buildings kept', buildings.length, '(east core', detailECnt, 'west core', detailWCnt,
            'outer', buildings.length - detailECnt - detailWCnt, ') reserved skipped', reservedSkipped,
            'height tag/levels/est', hTagCnt, hLvCnt, hEstCnt);

// Building bbox grid for tree overlap tests
function bldBlocksPoint(x, z, pad) {
  for (const b of buildings) {
    if (Math.abs(x - b.cx) > 80 || Math.abs(z - b.cz) > 80) continue;
    // Reconstruct quick ring from offsets only on nearby candidates
    const pts = [];
    for (let i = 0; i < b.n; i++) pts.push([b.cx + b.offsets[i * 2] * 0.1, b.cz + b.offsets[i * 2 + 1] * 0.1]);
    if (pointInRing(x, z, pts)) return true;
    // bbox padding check
    let minX = Infinity, maxX = -Infinity, minZ = Infinity, maxZ = -Infinity;
    for (const p of pts) { minX = Math.min(minX, p[0]); maxX = Math.max(maxX, p[0]); minZ = Math.min(minZ, p[1]); maxZ = Math.max(maxZ, p[1]); }
    if (pad > 0 && x > minX - pad && x < maxX + pad && z > minZ - pad && z < maxZ + pad) return true;
  }
  return false;
}


// 5. Roads with elevation profile
const HW_CLASS = {
  motorway: 0, motorway_link: 0, trunk: 1, trunk_link: 1, primary: 2, primary_link: 2,
  secondary: 3, secondary_link: 3, tertiary: 4, tertiary_link: 4,
  unclassified: 5, residential: 5, living_street: 7, pedestrian: 7,
  service: 6, footway: 7, cycleway: 7, path: 7, steps: 8, track: 6
};
const HW_WIDTH = [22, 22, 24, 18, 14, 11, 7, 6, 4];
const HW_LANES = [4, 4, 4, 3, 2, 2, 1, 0, 0];
const HW_SPEED = [24, 22, 18, 15, 13, 11, 9, 4, 3]; // m/s (~90, 80, 65, 54, 47, 40, 32, 14, 11 km/h)

const roads = [];
for (const [id, w] of ways) {
  const t = w.tags;
  const hw = t.highway;
  if (!hw || HW_CLASS[hw] === undefined) continue;
  const hc = HW_CLASS[hw];
  const bridge = (t.bridge && t.bridge !== 'no') ? 1 : 0;
  const tunnel = (t.tunnel && t.tunnel !== 'no') ? 1 : 0;
  const oneway = (t.oneway === 'yes' || t.oneway === '1' || t.junction === 'roundabout') ? 1 : (t.oneway === '-1' ? -1 : 0);
  let pts = wayPointsM(w, nodes);
  if (pts.length < 2) continue;
  // Bounding overlap with REGION
  const rb = ringBBox(pts);
  if (rb.x1 < REGION.x0 || rb.x0 > REGION.x1 || rb.z1 < REGION.z0 || rb.z0 > REGION.z1) continue;
  // Keep footways/service paths only near the two cores to bound geometry size
  let coreDetail = 0;
  for (const p of pts) { if (inBox(p[0], p[1], EAST_CORE) || inBox(p[0], p[1], WEST_CORE)) { coreDetail = 1; break; } }
  if (!coreDetail && hc > 3) continue;
  if (oneway === -1) { pts = pts.slice().reverse(); }
  // Simplify consecutive tiny points
  const simp = [];
  for (const p of pts) {
    if (!simp.length || Math.hypot(p[0] - simp[simp.length - 1][0], p[1] - simp[simp.length - 1][1]) >= 0.8) simp.push(p);
  }
  if (simp.length < 2) continue;
  let lanes = parseInt(t.lanes, 10);
  if (isNaN(lanes) || lanes <= 0) lanes = HW_LANES[hc] || 2;
  lanes = Math.min(8, Math.max(1, lanes));
  let width = HW_WIDTH[hc] * (lanes / Math.max(1, HW_LANES[hc] || 2));
  if (hc >= 7) width = HW_WIDTH[hc];
  width = Math.max(3.5, Math.min(44, width));
  let speed = HW_SPEED[hc];
  if (t.maxspeed) { const ms = parseFloat(t.maxspeed); if (!isNaN(ms)) speed = Math.min(30, Math.max(4, ms / 3.6)); }

  // Elevation profile y:
  // - tunnels: interpolate down to -12 m along tunnel polyline (approaches share tunnel way or layer=-1 ways)
  // - bridge roads over Suzhou Creek / water: bridge deck ~ +5.5 m over water with 55 m ramps on land ends;
  //   motorway bridge viaducts (延安高架 etc.) stay at +16 m along continuous bridge stretches with 90 m ramps.
  const ys = computeProfileY(simp, hc, bridge, tunnel);
  roads.push({ hc, lanes, bridge, tunnel, oneway, coreDetail, width, speed, pts: simp, ys,
               osmRefs: w.refs, id: w.id, bridgeName: t.name || '' });
}
console.log('gen-shanghai: roads kept', roads.length, 'bridge ways', roads.filter(r => r.bridge).length, 'tunnel ways', roads.filter(r => r.tunnel).length);

// 6. Right-hand lane graph from shared OSM node IDs (classes 0..5, core service/footways excluded)
// Build directed edges from A -> B at shared junction nodes. Reconstruct with elevation from the road polyline.
const nodeUseCount = new Map();
for (const r of roads) {
  if (r.hc > 5) continue;
  // Map original OSM node ids to polyline vertex positions
  // Simplification may drop nodes, so build direct way-level segments from ORIGINAL node sequence with positions.
}
// Build graph directly from original ways (unsimplified positions) for topological fidelity, filtered to REGION & graph classes:
const gNodeIds = new Map(); // osmNodeId -> gNodeIndex
const gNodes = [];          // { x, z }
const useCount = new Map();
const graphWays = [];
for (const [id, w] of ways) {
  const t = w.tags;
  if (!t.highway || HW_CLASS[t.highway] === undefined || HW_CLASS[t.highway] > 5) continue;
  const hc = HW_CLASS[t.highway];
  const bridge = (t.bridge && t.bridge !== 'no') ? 1 : 0;
  const tunnel = (t.tunnel && t.tunnel !== 'no') ? 1 : 0;
  let oneway = (t.oneway === 'yes' || t.oneway === '1' || t.junction === 'roundabout') ? 1 : (t.oneway === '-1' ? -1 : 0);
  let refs = w.refs.filter(nid => nodes.has(nid));
  if (refs.length < 2) continue;
  const p0 = nodes.get(refs[0]), p1 = nodes.get(refs[refs.length - 1]);
  const m0 = toM(p0.lon, p0.lat), m1 = toM(p1.lon, p1.lat);
  // Keep edges overlapping REGION
  if (Math.min(m0[0], m1[0]) > REGION.x1 || Math.max(m0[0], m1[0]) < REGION.x0 || Math.min(m0[1], m1[1]) > REGION.z1 || Math.max(m0[1], m1[1]) < REGION.z0) continue;
  if (oneway === -1) { refs = refs.slice().reverse(); oneway = 1; }
  const ptsAll = refs.map(nid => { const n = nodes.get(nid); return toM(n.lon, n.lat); });
  let core = false;
  for (const p of ptsAll) if (inBox(p[0], p[1], EAST_CORE) || inBox(p[0], p[1], WEST_CORE)) { core = true; break; }
  if (hc === 5 && !core) {
    // Outside cores keep only local connector residential roads that join major roads? Keep all class<=4 + core residential
    continue;
  }
  for (let i = 0; i < refs.length; i++) useCount.set(refs[i], (useCount.get(refs[i]) || 0) + 1);
  let lanes = parseInt(t.lanes, 10);
  if (isNaN(lanes) || lanes <= 0) lanes = HW_LANES[hc] || 2;
  lanes = Math.min(6, Math.max(1, lanes));
  let width = HW_WIDTH[hc] * (lanes / Math.max(1, HW_LANES[hc] || 2));
  width = Math.max(5, Math.min(36, width));
  let speed = HW_SPEED[hc];
  if (t.maxspeed) { const ms = parseFloat(t.maxspeed); if (!isNaN(ms)) speed = Math.min(28, Math.max(4, ms / 3.6)); }
  graphWays.push({ id, hc, bridge, tunnel, oneway, refs, pts: ptsAll, width, speed, core });
}

function gNodeIndex(osmId, pt) {
  let idx = gNodeIds.get(osmId);
  if (idx === undefined) {
    idx = gNodes.length;
    gNodeIds.set(osmId, idx);
    gNodes.push({ x: pt[0], z: pt[1], osmId });
  }
  return idx;
}

// Directed edges collected then sorted by fromNode
const rawEdges = [];
for (const gw of graphWays) {
  // Junction indices along way: index 0, last, and refs with useCount>=2
  const cuts = [0];
  for (let i = 1; i < gw.refs.length - 1; i++) if ((useCount.get(gw.refs[i]) || 0) >= 2) cuts.push(i);
  cuts.push(gw.refs.length - 1);
  for (let k = 0; k + 1 < cuts.length; k++) {
    const i0 = cuts[k], i1 = cuts[k + 1];
    if (i1 - i0 < 1) continue;
    const sub = gw.pts.slice(i0, i1 + 1);
    let len = 0;
    for (let i = 1; i < sub.length; i++) len += Math.hypot(sub[i][0] - sub[i - 1][0], sub[i][1] - sub[i - 1][1]);
    if (len < 2.5) continue;
    const na = gNodeIndex(gw.refs[i0], sub[0]), nb = gNodeIndex(gw.refs[i1], sub[sub.length - 1]);
    if (na === nb) continue;

    const ys = computeProfileY(sub, gw.hc, gw.bridge, gw.tunnel);
    // Right-lane offset: travel along sub, right vector in (x,z) is (-dz, dx) normalized
    function offsetPoly(pts, rightOffset) {
      const out = [];
      for (let i = 0; i < pts.length; i++) {
        const pPrev = pts[Math.max(0, i - 1)], pNext = pts[Math.min(pts.length - 1, i + 1)];
        const dx = pNext[0] - pPrev[0], dz = pNext[1] - pPrev[1];
        const l = Math.hypot(dx, dz) || 1;
        // Right-hand perpendicular: facing (dx,dz), right = (-dz, dx)
        out.push([pts[i][0] + (-dz / l) * rightOffset, ys[i], pts[i][1] + (dx / l) * rightOffset]);
      }
      return out;
    }
    const laneOff = Math.min(gw.width * 0.24, 7.5);
    const allowBus = gw.hc <= 4 ? 1 : 0;
    // Forward A -> B (unless oneway == -1 already reversed above)
    const fPts = offsetPoly(sub, laneOff);
    rawEdges.push({ from: na, to: nb, pts: fPts, len, speed: gw.speed, allowBus });
    // Backward B -> A unless oneway
    if (!gw.oneway) {
      const bSub = sub.slice().reverse(), bYs = ys.slice().reverse();
      const bPts = [];
      for (let i = 0; i < bSub.length; i++) {
        const pPrev = bSub[Math.max(0, i - 1)], pNext = bSub[Math.min(bSub.length - 1, i + 1)];
        const dx = pNext[0] - pPrev[0], dz = pNext[1] - pPrev[1];
        const l = Math.hypot(dx, dz) || 1;
        bPts.push([bSub[i][0] + (-dz / l) * laneOff, bYs[i], bSub[i][1] + (dx / l) * laneOff]);
      }
      rawEdges.push({ from: nb, to: na, pts: bPts, len, speed: gw.speed, allowBus });
    }
  }
}
rawEdges.sort((a, b) => a.from - b.from || a.to - b.to);
const nodeOut = gNodes.map(() => ({ start: 0, count: 0 }));
for (let i = 0; i < rawEdges.length; i++) {
  const e = rawEdges[i];
  if (nodeOut[e.from].count === 0) nodeOut[e.from].start = i;
  nodeOut[e.from].count++;
}
// Filter dead-end directed edges that have no outgoing continuation (avoid traffic spawning at dead end traps? keep them, cars U-turn at node)
console.log('gen-shanghai: lane graph nodes', gNodes.length, 'directed edges', rawEdges.length);

// 7. Huangpu navigable route centerline via cross-section tracking from south seed to north
// Seed near (121.495, 31.195) river center, walk north (z decreasing)
const riverRoute = [];
(function buildRiverRoute() {
  const seed = toM(121.4955, 31.192);
  let cx = seed[0];
  // For z from seed[1] decreasing to north boundary z (lat 31.285)
  const zStart = seed[1];
  const zEnd = toM(121.52, 31.285)[1];
  const stepZ = 70;
  const raw = [];
  for (let z = zStart; z >= zEnd; z -= stepZ) {
    // Collect water intervals crossing horizontal line z
    const cross = [];
    for (const ring of waterRings) {
      for (let i = 0, j = ring.length - 1; i < ring.length; j = i++) {
        const a = ring[j], b = ring[i];
        if ((a[1] > z) !== (b[1] > z)) {
          cross.push({ z: a[1] + (z - a[1]) * (b[1] - a[1]) / (b[1] - a[1]), x: a[0] + (z - a[1]) * (b[0] - a[0]) / (b[1] - a[1]) });
        }
      }
    }
    cross.sort((a, b) => a.x - b.x);
    let best = null, bestScore = Infinity;
    for (let i = 0; i + 1 < cross.length; i += 2) {
      const x0 = cross[i].x, x1 = cross[i + 1].x;
      const w = x1 - x0, m = (x0 + x1) * 0.5;
      if (w < 180 || w > 1600) continue;
      // Prefer intervals containing previous cx and similar width
      const dist = Math.abs(m - cx);
      if (dist > 450) continue;
      const score = dist + Math.abs(w - 480) * 0.15;
      if (score < bestScore) { bestScore = score; best = { x: m, z, hw: w * 0.5, x0, x1 }; }
    }
    if (best) { raw.push(best); cx = best.x; }
  }
  // Smooth centerline
  const sm = [];
  for (let i = 0; i < raw.length; i++) {
    let sx = 0, sz = 0, shw = 0, n = 0;
    for (let k = Math.max(0, i - 2); k <= Math.min(raw.length - 1, i + 2); k++) { sx += raw[k].x; sz += raw[k].z; shw += raw[k].hw; n++; }
    sm.push({ x: sx / n, z: sz / n, hw: shw / n });
  }
  // Resample at 25 m arc length along smooth polyline
  if (sm.length > 2) {
    const cum = [0];
    for (let i = 1; i < sm.length; i++) cum.push(cum[i - 1] + Math.hypot(sm[i].x - sm[i - 1].x, sm[i].z - sm[i - 1].z));
    const total = cum[cum.length - 1];
    for (let s = 0; s <= total; s += 25) {
      let idx = 0;
      while (idx + 1 < cum.length - 1 && cum[idx + 1] < s) idx++;
      const span = cum[idx + 1] - cum[idx] || 1;
      const u = (s - cum[idx]) / span;
      riverRoute.push({
        x: sm[idx].x + (sm[idx + 1].x - sm[idx].x) * u,
        z: sm[idx].z + (sm[idx + 1].z - sm[idx].z) * u,
        hw: sm[idx].hw + (sm[idx + 1].hw - sm[idx].hw) * u
      });
    }
  }
})();
console.log('gen-shanghai: river route pts', riverRoute.length, 'first', riverRoute[0], 'last', riverRoute[riverRoute.length - 1]);

// Ferry crossings at 3 stations (Bund -> Lujiazui / 金陵东路-东昌路 / 公平路-泰东路 style)
const ferries = [];
(function buildFerries() {
  // Choose route indices ~ 30%, 48%, 66% of route
  const targetZs = [260, -80, 640]; // 金陵东路/中山东二路、南京东路外滩段、十六铺码头
  for (const tzTarget of targetZs) {
    let idx = 0, bestDZ = Infinity;
    for (let i = 0; i < riverRoute.length; i++) { const dz = Math.abs(riverRoute[i].z - tzTarget); if (dz < bestDZ) { bestDZ = dz; idx = i; } }
    const r = riverRoute[idx];
    if (!r) continue;
    const prev = riverRoute[Math.max(0, idx - 4)], next = riverRoute[Math.min(riverRoute.length - 1, idx + 4)];
    let tx = next.x - prev.x, tz = next.z - prev.z;
    const tl = Math.hypot(tx, tz) || 1; tx /= tl; tz /= tl;
    const nx = -tz, nz = tx; // normal direction
    // Exact ray-segment intersections along (r.x + nx*t, r.z + nz*t), find crossings bracketing t=0
    const hits = [];
    for (const ring of waterRings) {
      for (let i = 0; i < ring.length; i++) {
        const a = ring[i], b = ring[(i + 1) % ring.length];
        const ex = b[0] - a[0], ez = b[1] - a[1];
        const den = nx * ez - nz * ex;
        if (Math.abs(den) < 1e-9) continue;
        const ox = a[0] - r.x, oz = a[1] - r.z;
        const t = (ox * ez - oz * ex) / den;
        const u = (ox * nz - oz * nx) / den;
        if (u >= 0 && u <= 1 && t > -2500 && t < 2500) hits.push(t);
      }
    }
    hits.sort((x, y) => x - y);
    let tIn = null, tOut = null;
    for (const t of hits) { if (t < 0 && (tIn === null || t > tIn)) tIn = t; if (t > 0 && (tOut === null || t < tOut)) tOut = t; }
    if (tIn !== null && tOut !== null && tOut - tIn > 180) {
      const d0 = tIn - 8, d1 = tOut + 8;
      // Ensure order ax (westmost, smaller x) -> bx (east)
      let p0x = r.x + nx * d0, p0z = r.z + nz * d0;
      let p1x = r.x + nx * d1, p1z = r.z + nz * d1;
      if (p1x < p0x) { const sx = p0x, sz = p0z; p0x = p1x; p0z = p1z; p1x = sx; p1z = sz; }
      ferries.push({ ax: p0x, az: p0z, bx: p1x, bz: p1z });
    }
  }
})();
console.log('gen-shanghai: ferry crossings', JSON.stringify(ferries));

// 8. Street trees (procedural 悬铃木 along roads + inside parks, outside buildings/water/bridges)
const trees = [];
(function plantTrees() {
  const seen = new Set();
  function addTree(x, z) {
    if (x < REGION.x0 + 50 || x > REGION.x1 - 50 || z < REGION.z0 + 50 || z > REGION.z1 - 50) return;
    if (isWater(x, z)) return;
    if (inReserved(x, z, 0)) return;
    const key = Math.round(x / 4) + '_' + Math.round(z / 4);
    if (seen.has(key)) return;
    seen.add(key);
    trees.push([x, z]);
  }
  // Roadside trees in East/West cores and along primary/secondary arterials near them
  for (const r of roads) {
    if (r.bridge || r.tunnel || r.hc === 0) continue;
    if (r.hc > 4 && !r.coreDetail) continue;
    let carry = 0;
    const spacing = r.hc <= 2 ? 11 : (r.hc === 7 ? 13 : 9.5);
    for (let i = 0; i + 1 < r.pts.length; i++) {
      const a = r.pts[i], b = r.pts[i + 1];
      const segL = Math.hypot(b[0] - a[0], b[1] - a[1]);
      if (segL < 1e-4) continue;
      const dx = (b[0] - a[0]) / segL, dz = (b[1] - a[1]) / segL;
      const nx = -dz, nz = dx;
      const off = r.width * 0.5 + 2.4;
      let s = carry;
      while (s < segL) {
        const t = s / segL;
        const px = a[0] + (b[0] - a[0]) * t, pz = a[1] + (b[1] - a[1]) * t;
        for (const side of [-1, 1]) {
          const tx = px + nx * off * side, tz = pz + nz * off * side;
          const inFocus = inBox(tx, tz, EAST_CORE) || inBox(tx, tz, WEST_CORE)
            || (tx > -3500 && tx < 1500 && tz > -1800 && tz < 2600 && r.hc <= 3);
          if (inFocus && !bldBlocksPoint(tx, tz, 1.2)) addTree(tx, tz);
        }
        s += spacing;
      }
      carry = s - segL;
    }
  }
  // Park interior trees (light scatter so canopy is not solid carpet)
  const prng = mulberry32(99117);
  for (const pr of parkRingsForTrees) {
    const bb = ringBBox(pr);
    const count = Math.min(420, Math.floor(Math.abs(ringArea(pr)) / 380));
    let placed = 0, tries = 0;
    while (placed < count && tries++ < count * 8) {
      const x = bb.x0 + prng() * bb.w, z = bb.z0 + prng() * bb.d;
      if (!pointInRing(x, z, pr) || bldBlocksPoint(x, z, 1)) continue;
      addTree(x, z); placed++;
    }
  }
})();
// Deterministic thinning if trees exceed budget 34,000
if (trees.length > 34000) {
  const trng = mulberry32(4242);
  const keepP = 34000 / trees.length;
  const thinned = trees.filter(() => trng() < keepP);
  trees.length = 0; for (const t of thinned) trees.push(t);
}
console.log('gen-shanghai: trees', trees.length);

// ------------------------------------------------------------------ write

fs.mkdirSync(OUT_DIR, { recursive: true });
const w = new BEWriter();
w.bytes('SHC1').i32(1);
w.f32(LON0).f32(LAT0);
w.f32(REGION.x0).f32(REGION.z0).f32(REGION.x1).f32(REGION.z1);
w.f32(EAST_CORE.x0).f32(EAST_CORE.z0).f32(EAST_CORE.x1).f32(EAST_CORE.z1);
w.f32(WEST_CORE.x0).f32(WEST_CORE.z0).f32(WEST_CORE.x1).f32(WEST_CORE.z1);

// 2 land quads, 3 water quads (8 floats each)
w.i32(decomp.land.length);
for (const q of decomp.land) w.f32Arr(q);
w.i32(decomp.water.length);
for (const q of decomp.water) w.f32Arr(q);

// 4 parks: flat array of 6-float tris
w.i32(parkTris.length);
for (const t of parkTris) w.f32Arr(t);

// 5 buildings
w.i32(buildings.length);
for (const b of buildings) {
  w.i16(b.n).i8(b.style).i8(b.detail).i8(b.hSrc).f32(b.h).f32(b.cx).f32(b.cz);
  for (let i = 0; i < b.n * 2; i++) w.i16(b.offsets[i]);
}

// 6 roads
w.i32(roads.length);
for (const r of roads) {
  w.i8(r.hc).i8(r.lanes).u16((r.bridge) | (r.tunnel << 1) | (r.oneway ? 4 : 0) | (r.coreDetail << 3) | (r.hc >= 7 ? 16 : 0));
  w.f32(r.width).i32(r.pts.length);
  for (let i = 0; i < r.pts.length; i++) w.f32(r.pts[i][0]).f32(r.ys[i]).f32(r.pts[i][1]);
}

// 7 lane graph: nodes then directed edges
w.i32(gNodes.length);
for (let i = 0; i < gNodes.length; i++) {
  w.f32(gNodes[i].x).f32(gNodes[i].z).i32(nodeOut[i].start).i32(nodeOut[i].count);
}
w.i32(rawEdges.length);
for (const e of rawEdges) {
  w.i32(e.from).i32(e.to).f32(e.len).f32(e.speed).i8(e.allowBus).i32(e.pts.length);
  for (const p of e.pts) w.f32(p[0]).f32(p[1]).f32(p[2]);
}

// 8 river route & ferries
w.i32(riverRoute.length);
for (const r of riverRoute) w.f32(r.x).f32(r.z).f32(r.hw);
w.i32(ferries.length);
for (const f of ferries) w.f32(f.ax).f32(f.az).f32(f.bx).f32(f.bz);

// 9 trees
w.i32(trees.length);
for (const t of trees) w.f32(t[0]).f32(t[1]);

// 10 landmarks: UTF key + 6 float32 (x, z, yaw, p1, p2, p3)
// Encoding: for building landmarks p1 = frontage along local Z, p2 = depth along local X, p3 = height.
// For bridge landmarks (bridgeFrame=true) key still identifies bridge; p1 = span along local X, p2 = deck width along local Z.
const modelLms = landmarks.filter(l => !l.skipModel);
w.i32(modelLms.length);
for (const l of modelLms) {
  w.utf(l.key).f32(l.x).f32(l.y || 0).f32(l.z).f32(l.yaw).f32(l.p1).f32(l.p2).f32(l.p3);
}

// 11 roof triangles grouped by style 0..4 (pre-ear-clipped offline; each tri = 6 float32 world x,z)
const roofByStyle = [[], [], [], [], []];
let roofTriCount = 0;
for (let i = 0; i < buildings.length; i++) {
  const b = buildings[i];
  const ring = [];
  for (let k = 0; k < b.n; k++) ring.push([b.cx + b.offsets[k * 2] * 0.1, b.cz + b.offsets[k * 2 + 1] * 0.1]);
  const tris = triangulateWithHoles(ring, []);
  for (let k = 0; k + 2 < tris.length; k += 3) {
    const a = tris[k], c = tris[k + 1], d = tris[k + 2];
    const cross = Math.abs((c[0] - a[0]) * (d[1] - a[1]) - (c[1] - a[1]) * (d[0] - a[0]));
    if (cross < 0.02) continue;
    roofByStyle[b.style].push(a[0], a[1], c[0], c[1], d[0], d[1], b.h);
    roofTriCount++;
  }
}
for (let st = 0; st < 5; st++) {
  const arr = roofByStyle[st];
  w.i32(arr.length / 7);
  w.f32Arr(arr);
}
console.log('gen-shanghai: roof triangles', roofTriCount);

const outBuf = w.finish();
const binPath = path.join(OUT_DIR, 'city.bin');
fs.writeFileSync(binPath, outBuf);

const meta = {
  generator: 'tools/gen-shanghai.cjs',
  generatedAt: new Date().toISOString(),
  license: 'ODbL 1.0 — © OpenStreetMap contributors. Source: Geofabrik Shanghai extract.',
  coordinateSystem: 'WGS-84 (OSM native, no GCJ-02 offset); local metres: origin lon/lat below, +x east, +z south, +y up',
  origin: { lon: LON0, lat: LAT0 },
  boxes: { REGION, EAST_CORE, WEST_CORE },
  levelsY: { water: 0.0, land: 0.04, road: 0.06, sidewalk: 0.14 },
  stats: {
    buildings: buildings.length, eastCoreBuildings: detailECnt, westCoreBuildings: detailWCnt,
    outerBuildings: buildings.length - detailECnt - detailWCnt, reservedSkipped,
    heightSource: { tag: hTagCnt, levels: hLvCnt, estimated: hEstCnt },
    roads: roads.length, laneGraphNodes: gNodes.length, laneGraphEdges: rawEdges.length,
    landQuads: decomp.land.length, waterQuads: decomp.water.length, waterKm2: +(decomp.waterArea / 1e6).toFixed(2),
    landKm2: +(decomp.landArea / 1e6).toFixed(2), areaConservationErr: +decomp.areaErr.toFixed(6),
    parkTriangles: parkTris.length, riverRoutePoints: riverRoute.length, ferries: ferries.length, trees: trees.length
  },
  landmarks: landmarks.map(l => ({ key: l.key, skipModel: !!l.skipModel, bridgeFrame: !!l.bridgeFrame, x: +l.x.toFixed(1), y: +(l.y || 0).toFixed(2), z: +l.z.toFixed(1), yaw: +l.yaw.toFixed(4),
    L: +l.p1.toFixed(1), W: +l.p2.toFixed(1), p3: +l.p3.toFixed(1) })),
  ferries: ferries.map(f => ({ ax: +f.ax.toFixed(1), az: +f.az.toFixed(1), bx: +f.bx.toFixed(1), bz: +f.bz.toFixed(1) }))
};
fs.writeFileSync(path.join(OUT_DIR, 'meta.json'), JSON.stringify(meta, null, 2) + '\n', 'utf8');
console.log('gen-shanghai: wrote', binPath, (outBuf.length / 1048576).toFixed(2) + ' MB in', Date.now() - t0, 'ms total');
