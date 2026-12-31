#!/usr/bin/env node
// osm-pbf.cjs -- minimal, zero-dependency OpenStreetMap PBF reader + geometry helpers.
//
// Reads the OpenStreetMap PBF format (OSMHeader / OSMData blobs, protobuf wire format,
// zlib-compressed or raw blobs). Handles Node, DenseNodes (including keys_vals tags),
// Way and Relation primitives plus packed StringTable, and provides polygon ring
// assembly (multipolygon outer/inner stitching) and hole-bridged ear-clipping
// triangulation for flat surfaces (land with river holes, water bodies with islands).
//
// Pure Node standard library only (fs, zlib) -- no npm dependencies, matching the
// repository's AGENTS.md rule.

'use strict';

const zlib = require('node:zlib');

// --------------------------------------------------------------- protobuf wire

function readVarint(buf, st) {
  let v = 0n;
  let shift = 0n;
  let p = st.p;
  for (;;) {
    if (p >= buf.length) throw new Error('varint overrun');
    const x = buf[p++];
    v |= BigInt(x & 0x7f) << shift;
    if (!(x & 0x80)) { st.p = p; return v; }
    shift += 7n;
    if (shift > 70n) throw new Error('varint too long');
  }
}

function zigzag(v) {
  return Number((v >> 1n) ^ (-(v & 1n)));
}

function readFields(buf) {
  const st = { p: 0 };
  const out = [];
  while (st.p < buf.length) {
    const key = Number(readVarint(buf, st));
    const num = key >>> 3;
    const wt = key & 7;
    if (wt === 0) out.push([num, readVarint(buf, st)]);
    else if (wt === 2) {
      const len = Number(readVarint(buf, st));
      out.push([num, buf.subarray(st.p, st.p + len)]);
      st.p += len;
    } else if (wt === 5) {
      out.push([num, buf.readUInt32LE(st.p)]);
      st.p += 4;
    } else if (wt === 1) {
      out.push([num, buf.readDoubleLE(st.p)]);
      st.p += 8;
    } else {
      throw new Error('unsupported protobuf wire type ' + wt);
    }
  }
  return out;
}

function packedVarints(buf, zig) {
  const st = { p: 0 };
  const out = [];
  while (st.p < buf.length) {
    const v = readVarint(buf, st);
    out.push(zig ? zigzag(v) : Number(v));
  }
  return out;
}

// ------------------------------------------------------------------ PBF reader

function readPbf(filePath, fs = require('node:fs')) {
  const buf = fs.readFileSync(filePath);
  const nodes = new Map();       // id -> { id, lat, lon, tags }
  const ways = new Map();        // id -> { id, tags, refs: number[] }
  const rels = new Map();        // id -> { id, tags, members: [{type, ref, role}] }
  let pos = 0;
  let blocks = 0;
  let uncompressed = 0;

  while (pos < buf.length) {
    const hlen = buf.readUInt32BE(pos); pos += 4;
    const hdr = readFields(buf.subarray(pos, pos + hlen)); pos += hlen;
    let type = '', dlen = 0;
    for (const [n, v] of hdr) {
      if (n === 1) type = v.toString('utf8');
      else if (n === 3) dlen = Number(v);
    }
    const blob = readFields(buf.subarray(pos, pos + dlen)); pos += dlen;
    let raw = null;
    for (const [n, v] of blob) {
      if (n === 1) raw = v;
      else if (n === 3) raw = zlib.inflateSync(v);
    }
    if (type !== 'OSMData' || !raw) continue;
    blocks++;
    uncompressed += raw.length;

    let strings = [], gran = 100, latOff = 0, lonOff = 0;
    const groups = [];
    for (const [n, v] of readFields(raw)) {
      if (n === 1) {
        for (const [sn, sv] of readFields(v)) if (sn === 1) strings.push(sv.toString('utf8'));
      } else if (n === 2) groups.push(v);
      else if (n === 17) gran = Number(v);
      else if (n === 19) latOff = Number(v);
      else if (n === 20) lonOff = Number(v);
    }
    const str = (i) => strings[i] || '';

    for (const g of groups) {
      for (const [fn, fv] of readFields(g)) {
        if (fn === 1) {
          // Node
          let id = 0, lat = 0, lon = 0, keys = [], vals = [];
          for (const [k, val] of readFields(fv)) {
            if (k === 1) id = Number(val);
            else if (k === 2) keys = packedVarints(val, false);
            else if (k === 3) vals = packedVarints(val, false);
            else if (k === 8) lat = zigzag(val);
            else if (k === 9) lon = zigzag(val);
          }
          const tags = {};
          for (let i = 0; i < keys.length; i++) tags[str(keys[i])] = str(vals[i]);
          nodes.set(id, { id, lat: (latOff + lat * gran) * 1e-9, lon: (lonOff + lon * gran) * 1e-9, tags });
        } else if (fn === 2) {
          // DenseNodes
          let ids = [], lats = [], lons = [], kv = [];
          for (const [k, val] of readFields(fv)) {
            if (k === 1) ids = packedVarints(val, true);
            else if (k === 8) lats = packedVarints(val, true);
            else if (k === 9) lons = packedVarints(val, true);
            else if (k === 10) kv = packedVarints(val, false);
          }
          let lid = 0, la = 0, lo = 0, ki = 0;
          for (let i = 0; i < ids.length; i++) {
            lid += ids[i]; la += lats[i]; lo += lons[i];
            const lat = (latOff + la * gran) * 1e-9;
            const lon = (lonOff + lo * gran) * 1e-9;
            let tags = null;
            if (ki < kv.length && kv[ki] !== 0) {
              tags = {};
              while (ki < kv.length && kv[ki] !== 0) {
                tags[str(kv[ki])] = str(kv[ki + 1]);
                ki += 2;
              }
            }
            ki++; // skip 0 terminator
            nodes.set(lid, { id: lid, lat, lon, tags });
          }
        } else if (fn === 3) {
          // Way
          let id = 0, keys = [], vals = [], refs = [];
          for (const [k, val] of readFields(fv)) {
            if (k === 1) id = Number(val);
            else if (k === 2) keys = packedVarints(val, false);
            else if (k === 3) vals = packedVarints(val, false);
            else if (k === 8) refs = packedVarints(val, true);
          }
          const tags = {};
          for (let i = 0; i < keys.length; i++) tags[str(keys[i])] = str(vals[i]);
          let r = 0;
          const rr = new Array(refs.length);
          for (let i = 0; i < refs.length; i++) { r += refs[i]; rr[i] = r; }
          ways.set(id, { id, tags, refs: rr });
        } else if (fn === 4) {
          // Relation
          let id = 0, keys = [], vals = [], roles = [], mrefs = [], types = [];
          for (const [k, val] of readFields(fv)) {
            if (k === 1) id = Number(val);
            else if (k === 2) keys = packedVarints(val, false);
            else if (k === 3) vals = packedVarints(val, false);
            else if (k === 8) roles = packedVarints(val, false);
            else if (k === 9) mrefs = packedVarints(val, true);
            else if (k === 10) types = packedVarints(val, false);
          }
          const tags = {};
          for (let i = 0; i < keys.length; i++) tags[str(keys[i])] = str(vals[i]);
          let mr = 0;
          const members = [];
          for (let i = 0; i < mrefs.length; i++) {
            mr += mrefs[i];
            const t = types[i] === 0 ? 'node' : (types[i] === 1 ? 'way' : 'relation');
            members.push({ type: t, ref: mr, role: str(roles[i]) || '' });
          }
          rels.set(id, { id, tags, members });
        }
      }
    }
  }
  return { nodes, ways, rels, stats: { blocks, uncompressed, nodes: nodes.size, ways: ways.size, rels: rels.size } };
}

// ------------------------------------------------------------ geometry helpers

function ringArea(pts) {
  // pts: [[x, z], ...] closed or open (last != first handled)
  let a = 0;
  const n = pts.length;
  for (let i = 0, j = n - 1; i < n; j = i++) {
    a += pts[j][0] * pts[i][1] - pts[i][0] * pts[j][1];
  }
  return a * 0.5;
}

function ringCentroid(pts) {
  let x = 0, z = 0;
  for (const p of pts) { x += p[0]; z += p[1]; }
  return [x / pts.length, z / pts.length];
}

function dist2(ax, az, bx, bz) {
  const dx = ax - bx, dz = az - bz;
  return dx * dx + dz * dz;
}

function pointInRing(x, z, ring) {
  let inside = false;
  for (let i = 0, j = ring.length - 1; i < ring.length; j = i++) {
    const xi = ring[i][0], zi = ring[i][1], xj = ring[j][0], zj = ring[j][1];
    if ((zi > z) !== (zj > z) && x < (xj - xi) * (z - zi) / (zj - zi) + xi) inside = !inside;
  }
  return inside;
}

// Stitch open member way polylines into closed rings. Returns { closed: [...], open: [...] }.
function stitchRings(listOfPts, eps = 0.01) {
  const segs = [];
  for (const pts of listOfPts) {
    if (!pts || pts.length < 2) continue;
    const c = pts.slice();
    if (dist2(c[0][0], c[0][1], c[c.length - 1][0], c[c.length - 1][1]) < eps * eps) c.pop();
    if (c.length >= 3) segs.push(c);
    else if (c.length === 2) segs.push(c); // may bridge open ends
  }
  const used = new Uint8Array(segs.length);
  const closed = [];
  const open = [];
  const closeEnough = (a, b) => dist2(a[0], a[1], b[0], b[1]) <= 4 * eps * eps + 0.04;
  for (let i = 0; i < segs.length; i++) {
    if (used[i]) continue;
    used[i] = 1;
    let chain = segs[i].slice();
    let extended = true;
    while (extended) {
      extended = false;
      if (chain.length >= 4 && closeEnough(chain[0], chain[chain.length - 1])) break;
      for (let j = 0; j < segs.length; j++) {
        if (used[j]) continue;
        const s = segs[j];
        const first = chain[0], last = chain[chain.length - 1];
        if (closeEnough(last, s[0])) { chain = chain.concat(s.slice(1)); used[j] = 1; extended = true; break; }
        if (closeEnough(last, s[s.length - 1])) { chain = chain.concat(s.slice(0, -1).reverse()); used[j] = 1; extended = true; break; }
        if (closeEnough(first, s[s.length - 1])) { chain = s.slice(0, -1).concat(chain); used[j] = 1; extended = true; break; }
        if (closeEnough(first, s[0])) { chain = s.slice(1).reverse().concat(chain); used[j] = 1; extended = true; break; }
      }
    }
    if (chain.length >= 4 && closeEnough(chain[0], chain[chain.length - 1])) {
      chain.pop();
      closed.push(chain);
    } else if (chain.length >= 3) {
      open.push(chain);
    }
  }
  return { closed, open };
}

// Build multipolygon { outer: [ring], inner: [ring] } from a relation with type=multipolygon.
function multipolygonRings(rel, ways, nodes) {
  const outersRaw = [], innersRaw = [];
  for (const m of rel.members) {
    if (m.type !== 'way') continue;
    const w = ways.get(m.ref);
    if (!w) continue;
    const pts = [];
    for (const nid of w.refs) {
      const n = nodes.get(nid);
      if (n) pts.push([n.lon, n.lat]); // lon, lat pairs in degrees (converted by caller or kept consistent)
    }
    if (pts.length < 3) continue;
    if (m.role === 'inner') innersRaw.push(pts);
    else outersRaw.push(pts);
  }
  return { outer: stitchRings(outersRaw).closed, inner: stitchRings(innersRaw).closed };
}

// ------------------------------------------------------------------ ear clip

function cross2(ax, az, bx, bz, cx, cz) {
  return (bx - ax) * (cz - az) - (bz - az) * (cx - ax);
}

function pointInTri(px, pz, ax, az, bx, bz, cx, cz) {
  const c1 = cross2(ax, az, bx, bz, px, pz);
  const c2 = cross2(bx, bz, cx, cz, px, pz);
  const c3 = cross2(cx, cz, ax, az, px, pz);
  return c1 >= -1e-6 && c2 >= -1e-6 && c3 >= -1e-6;
}

// Ear-clip one simple CCW polygon (no holes). Returns flat array of vertex indices.
function earClipSimple(ring) {
  // ring: [[x,z], ...], no duplicate closing point
  const n = ring.length;
  const idx = [];
  for (let i = 0; i < n; i++) idx.push(i);
  if (ringArea(ring) < 0) idx.reverse();
  const out = [];
  let guard = 0;
  while (idx.length > 3 && guard++ < n * n * 4) {
    let clipped = false;
    for (let i = 0; i < idx.length; i++) {
      const ia = idx[(i + idx.length - 1) % idx.length];
      const ib = idx[i];
      const ic = idx[(i + 1) % idx.length];
      const a = ring[ia], b = ring[ib], c = ring[ic];
      if (cross2(a[0], a[1], b[0], b[1], c[0], c[1]) <= 1e-7) continue;
      let hasInside = false;
      for (let j = 0; j < idx.length; j++) {
        const ij = idx[j];
        if (ij === ia || ij === ib || ij === ic) continue;
        if (pointInTri(ring[ij][0], ring[ij][1], a[0], a[1], b[0], b[1], c[0], c[1])) { hasInside = true; break; }
      }
      if (!hasInside) {
        out.push(ia, ib, ic);
        idx.splice(i, 1);
        clipped = true;
        break;
      }
    }
    if (!clipped) {
      // Fallback for degenerate / self-touching ring: clip a fan triangle so we always terminate.
      const ia = idx[0], ib = idx[1], ic = idx[2];
      out.push(ia, ib, ic);
      idx.splice(1, 1);
    }
  }
  if (idx.length === 3) out.push(idx[0], idx[1], idx[2]);
  return out;
}

function segIntersect(p1, p2, p3, p4) {
  const d1 = cross2(p3[0], p3[1], p4[0], p4[1], p1[0], p1[1]);
  const d2 = cross2(p3[0], p3[1], p4[0], p4[1], p2[0], p2[1]);
  const d3 = cross2(p1[0], p1[1], p2[0], p2[1], p3[0], p3[1]);
  const d4 = cross2(p1[0], p1[1], p2[0], p2[1], p4[0], p4[1]);
  return ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0));
}

// Bridge holes (CW relative to outer CCW) into outer CCW polygon, then ear-clip.
// Returns array of rings ([[x,z],...]) forming triangles: [t0p0, t0p1, t0p2, t1p0, ...].
function triangulateWithHoles(outer, holes) {
  // Normalize outer CCW, holes CW
  if (ringArea(outer) < 0) outer = outer.slice().reverse();
  const normHoles = holes
    .filter(h => h.length >= 3)
    .map(h => ringArea(h) > 0 ? h.slice().reverse() : h.slice());
  // Sort holes by max x descending so rightmost holes are bridged first (Eberly bridge order)
  normHoles.sort((a, b) => Math.max(...b.map(p => p[0])) - Math.max(...a.map(p => p[0])));

  let poly = outer.slice();
  for (const hole of normHoles) {
    // Rightmost vertex of hole
    let hi = 0;
    for (let i = 1; i < hole.length; i++) if (hole[i][0] > hole[hi][0]) hi = i;
    const M = hole[hi];
    // Find closest visible vertex on poly
    let bestIdx = -1, bestD = Infinity;
    const polySegs = [];
    for (let i = 0; i < poly.length; i++) {
      polySegs.push([i, poly[i], poly[(i + 1) % poly.length]]);
    }
    for (let i = 0; i < poly.length; i++) {
      const P = poly[i];
      const d = dist2(M[0], M[1], P[0], P[1]);
      if (d >= bestD) continue;
      // Segment M->P must not cross any hole edge or any poly edge (except incident at P)
      let blocked = false;
      for (const h of normHoles) {
        for (let k = 0; k < h.length; k++) {
          const a = h[k], b = h[(k + 1) % h.length];
          if (segIntersect(M, P, a, b)) { blocked = true; break; }
        }
        if (blocked) break;
      }
      if (blocked) continue;
      for (const [si, a, b] of polySegs) {
        if (si === i || (si + 1) % poly.length === i) continue;
        if (segIntersect(M, P, a, b)) { blocked = true; break; }
      }
      if (!blocked) { bestD = d; bestIdx = i; }
    }
    if (bestIdx < 0) {
      // Fallback: bridge straight to nearest vertex (may create small overlap in pathological shapes)
      bestD = Infinity;
      for (let i = 0; i < poly.length; i++) {
        const d = dist2(M[0], M[1], poly[i][0], poly[i][1]);
        if (d < bestD) { bestD = d; bestIdx = i; }
      }
    }
    const P = poly[bestIdx];
    // Insert hole chain starting at hi walking around hole (CW as stored) back to hi, then back to P
    const chain = [P];
    for (let k = 0; k <= hole.length; k++) chain.push(hole[(hi + k) % hole.length]);
    chain.push(P);
    // Replace poly[bestIdx] with chain (P at start of chain + chain including trailing P then rest of poly)
    const merged = [];
    for (let i = 0; i < poly.length; i++) {
      if (i !== bestIdx) merged.push(poly[i]);
      else {
        for (const c of chain) merged.push(c);
      }
    }
    poly = merged;
  }
  const tris = earClipSimple(poly);
  const out = [];
  for (let i = 0; i < tris.length; i += 3) {
    out.push(poly[tris[i]], poly[tris[i + 1]], poly[tris[i + 2]]);
  }
  return out;
}

// Rotate ring to start at a consistent vertex; ensure CCW or CW orientation as requested.
function cleanRing(ring, minArea = 1) {
  let r = ring.slice();
  if (r.length > 2 && dist2(r[0][0], r[0][1], r[r.length - 1][0], r[r.length - 1][1]) < 1e-6) r.pop();
  // Remove consecutive duplicates
  const out = [];
  for (const p of r) {
    if (!out.length || dist2(p[0], p[1], out[out.length - 1][0], out[out.length - 1][1]) > 1e-6) out.push(p);
  }
  if (out.length < 3 || Math.abs(ringArea(out)) < minArea) return null;
  return out;
}

module.exports = {
  readPbf, ringArea, ringCentroid, pointInRing, stitchRings, multipolygonRings,
  triangulateWithHoles, cleanRing, dist2, cross2
};
