#!/usr/bin/env node
// gen-nyc.cjs -- build asaot3d's Manhattan fixture from the slop-newyork dataset.
//
// Source of truth is mrdoob/slop-newyork (MIT), which ships two generated files:
//
//   js/building-geodata.bin.gz  NYB1: 37,353 NYC OTI building footprints, 0.5 m
//                               coordinate grid, 1 m roof heights, decade of
//                               construction. Zigzag-varint delta streams, three
//                               sections (metadata | x deltas | z deltas).
//   js/nyc-geodata.js           GEO: the street grid (numbered streets, avenues,
//                               blocks, parks, piers, Central Park), in the same
//                               world frame: 1 unit = 1 m, origin on the
//                               centreline of 5th Ave & 42nd St, x = grid east,
//                               z = grid south.
//
// This tool CLIPS both to one midtown window and writes a single JSON fixture
// for the demo. Clipping is a bbox test, not a geometric clip: a building whose
// box straddles the edge is kept whole (a half building at the edge of the world
// looks like a bug, a building hanging 20 m past the window does not).
//
// Why JSON and not a binary blob: the whole fixture lands around 400 KB, it is
// the same shape the kit's loaders already speak (JSON.parse -> typed objects),
// and a fixture a human can open is worth more here than 200 KB of bytes. If this
// ever grows past a megabyte, the same writer can emit a NYB2-style varint blob
// without touching the demo.
//
// Usage (from asaot3d/):
//   node tools/gen-nyc.cjs                       # reads ../temp/slop-newyork
//   node tools/gen-nyc.cjs --src ~/slop-newyork  # any checkout of the upstream
//
// The output is assets/nyc/city.json, committed to the repo: the demo must run
// from a bare checkout without the upstream physical present.

'use strict';

const fs = require('node:fs');
const path = require('node:path');
const zlib = require('node:zlib');

const ROOT = path.resolve(__dirname, '..');

// ---------------------------------------------------------------------------- args

function arg(name, fallback) {
  const i = process.argv.indexOf('--' + name);
  return i >= 0 && process.argv[i + 1] ? process.argv[i + 1] : fallback;
}

// --full writes the whole-island fixture (assets/nyc/island.json, batch 28):
// every building, tree, subway entrance and the complete GEO geodata, with no
// midtown window. The default stays the clipped playable city.json.
const FULL = process.argv.includes('--full');

const SRC = path.resolve(arg('src', path.join(ROOT, '..', 'temp', 'slop-newyork')));
const OUT = path.resolve(arg('out', path.join(ROOT, 'assets', 'nyc', FULL ? 'island.bin' : 'city.json')));

// Midtown window, in metres. Covers 59th St (z = -1370) down to ~29th St
// (z = +950) and 8th/9th Ave (x = -900) east to 2nd Ave (x = +900): the Empire
// State Building, Times Square, Bryant Park, Grand Central and the Chrysler
// Building all sit inside it, plus Central Park's southern tip.
const WIN = { x0: -900, x1: 900, z0: -1500, z1: 950 };

const TREE_CAP = 1400;      // fixture budget; the window holds far more
const MIN_BUILDING_AREA = 6; // m^2 -- smaller than a phone booth, skip the noise

const round1 = (v) => Math.round(v * 10) / 10;

// --------------------------------------------------------------------- building data

function readBuildings(file) {
  const raw = fs.readFileSync(file);
  const data = raw[0] === 0x1f && raw[1] === 0x8b ? zlib.gunzipSync(raw) : raw;
  const dv = new DataView(data.buffer, data.byteOffset, data.byteLength);
  if (data.length < 12 || dv.getUint32(0, true) !== 0x3142594e) {
    throw new Error('building-geodata: bad NYB1 header');
  }
  const xStart = 12 + dv.getUint32(4, true);
  const zStart = xStart + dv.getUint32(8, true);
  if (zStart > data.length) throw new Error('building-geodata: truncated sections');

  const stream = (start, end) => {
    let cursor = start;
    return {
      uint() {
        let value = 0, shift = 0, byte;
        do {
          if (cursor >= end || shift >= 28) throw new Error('building-geodata: varint overrun');
          byte = data[cursor++];
          value |= (byte & 127) << shift;
          shift += 7;
        } while (byte & 128);
        return value;
      },
      done: () => cursor === end,
    };
  };
  const metadata = stream(12, xStart);
  const xs = stream(xStart, zStart);
  const zs = stream(zStart, data.length);
  const delta = (s) => { const v = s.uint(); return (v >>> 1) ^ -(v & 1); };

  const count = metadata.uint();
  // NYB2 header in the upstream reader also carries the rooftop count; NYB1 has
  // only the building count, and `count` is the loop bound either way.
  const out = [];
  let x = 0, z = 0;
  for (let i = 0; i < count; i++) {
    const height = metadata.uint();
    const decade = metadata.uint();
    const polygons = [];
    let minX = Infinity, maxX = -Infinity, minZ = Infinity, maxZ = -Infinity;
    const polygonCount = metadata.uint();
    for (let p = 0; p < polygonCount; p++) {
      const rings = [];
      const ringCount = metadata.uint();
      for (let r = 0; r < ringCount; r++) {
        const ring = [];
        const pointCount = metadata.uint();
        for (let n = 0; n < pointCount; n++) {
          x += delta(xs); z += delta(zs);
          const px = x * 0.5, pz = z * 0.5;
          if (px < minX) minX = px;
          if (px > maxX) maxX = px;
          if (pz < minZ) minZ = pz;
          if (pz > maxZ) maxZ = pz;
          ring.push(px, pz);
        }
        rings.push(ring);
      }
      polygons.push(rings);
    }
    if (!metadata.done() && polygons.length === 0) throw new Error('building-geodata: empty polygon');
    out.push({ height, year: decade ? (decade + 159) * 10 : 0, polygons, minX, maxX, minZ, maxZ });
  }
  if (!metadata.done() || !xs.done() || !zs.done()) throw new Error('building-geodata: stream not consumed');
  return out;
}

// ----------------------------------------------------------------------- tree data

function readTrees(file) {
  const raw = fs.readFileSync(file);
  const data = raw[0] === 0x1f && raw[1] === 0x8b ? zlib.gunzipSync(raw) : raw;
  const dv = new DataView(data.buffer, data.byteOffset, data.byteLength);
  if (data.length < 12 || dv.getUint32(0, true) !== 0x3154594e) {
    throw new Error('tree-geodata: bad NYT1 header');
  }
  const count = dv.getUint32(4, true);
  const zStart = 12 + dv.getUint32(8, true);
  const stream = (start, end) => {
    let cursor = start;
    return {
      delta() {
        let value = 0, shift = 0, byte;
        do {
          if (cursor >= end || shift >= 28) throw new Error('tree-geodata: varint overrun');
          byte = data[cursor++];
          value |= (byte & 127) << shift;
          shift += 7;
        } while (byte & 128);
        const d = (value >>> 1) ^ -(value & 1);
        return d * 0.5;
      },
    };
  };
  const xs = stream(12, zStart);
  const zs = stream(zStart, data.length);
  const out = [];
  let x = 0, z = 0;
  for (let i = 0; i < count; i++) { x += xs.delta(); z += zs.delta(); out.push(x, z); }
  return out;
}

// --------------------------------------------------------------------- GEO (streets)

function readGeo(file) {
  const src = fs.readFileSync(file, 'utf8');
  const m = src.match(/export const GEO = (\{[\s\S]*\});?\s*$/m);
  if (!m) throw new Error('nyc-geodata: GEO literal not found');
  return JSON.parse(m[1]);
}

function readSubway(file) {
  const src = fs.readFileSync(file, 'utf8');
  const m = src.match(/export const SUBWAY_ENTRANCES = (\[[\s\S]*?\]);/);
  if (!m) throw new Error('subway-geodata: SUBWAY_ENTRANCES not found');
  return JSON.parse(m[1]);
}

// ------------------------------------------------------------------------- clipping

const overlaps = (minX, maxX, minZ, maxZ) =>
  maxX >= WIN.x0 && minX <= WIN.x1 && maxZ >= WIN.z0 && minZ <= WIN.z1;
const inside = (x, z) => x >= WIN.x0 && x <= WIN.x1 && z >= WIN.z0 && z <= WIN.z1;

function polygonArea(ring) {
  let a = 0;
  for (let i = 0, j = ring.length - 2; i < ring.length; j = i, i += 2) {
    a += ring[j] * ring[i + 1] - ring[i] * ring[j + 1];
  }
  return Math.abs(a) * 0.5;
}

function bboxOf(ring) {
  let minX = Infinity, maxX = -Infinity, minZ = Infinity, maxZ = -Infinity;
  for (let i = 0; i < ring.length; i += 2) {
    const x = ring[i], z = ring[i + 1];
    if (x < minX) minX = x;
    if (x > maxX) maxX = x;
    if (z < minZ) minZ = z;
    if (z > maxZ) maxZ = z;
  }
  return { minX, maxX, minZ, maxZ };
}

// A numbered street / avenue run is one straight [x0,x1] at a fixed z (streets)
// or [z0,z1] at a fixed x (avenues); clipping to the window is a scalar clamp.
function clipRun(a0, a1, lo, hi) {
  const s = Math.max(Math.min(a0, a1), lo);
  const e = Math.min(Math.max(a0, a1), hi);
  return e - s > 4 ? [s, e] : null;
}

// Sutherland-Hodgman against the clipped window rectangle.
//
// Blocks and park outlines are CITY-WIDE closed polygons (a block face runs the
// length of Manhattan, Central Park's ring wraps the whole park), so a bbox
// overlap test lets a polygon that merely touches the window contribute the rest
// of its 6 km outline -- measured: the first fixture had sidewalk slabs out to
// z = -5505 and a green slab covering everything north of 59th St. Cutting the
// ring at the window edge is the only correct answer; a border that stops
// mid-block is invisible under fog, a block that never ends is not.
function clipPolygon(ring, rect) {
  const planes = [
    (p) => p[0] >= rect.x0, (p) => p[0] <= rect.x1,
    (p) => p[1] >= rect.z0, (p) => p[1] <= rect.z1,
  ];
  const cut = [
    (a, b) => lerpAtX(a, b, rect.x0), (a, b) => lerpAtX(a, b, rect.x1),
    (a, b) => lerpAtZ(a, b, rect.z0), (a, b) => lerpAtZ(a, b, rect.z1),
  ];
  let pts = [];
  for (let i = 0; i < ring.length; i += 2) pts.push([ring[i], ring[i + 1]]);
  if (!pts.length) return [];

  for (let p = 0; p < 4; p++) {
    const keep = planes[p];
    const out = [];
    for (let i = 0; i < pts.length; i++) {
      const cur = pts[i];
      const prev = pts[(i + pts.length - 1) % pts.length];
      const curIn = keep(cur);
      const prevIn = keep(prev);
      if (curIn) {
        if (!prevIn) out.push(cut[p](prev, cur));
        out.push(cur);
      } else if (prevIn) {
        out.push(cut[p](prev, cur));
      }
    }
    pts = out;
    if (!pts.length) return [];
  }

  const flat = [];
  for (const [x, z] of pts) flat.push(round1(x), round1(z));
  return flat;
}

function lerpAtX(a, b, x) {
  const t = (x - a[0]) / (b[0] - a[0]);
  return [x, a[1] + (b[1] - a[1]) * t];
}

function lerpAtZ(a, b, z) {
  const t = (z - a[1]) / (b[1] - a[1]);
  return [a[0] + (b[0] - a[0]) * t, z];
}

// ------------------------------------------------------------------------ island

// Batch 28: the unclipped island fixture, as a BIG-ENDIAN binary blob.
//
// Why binary and not JSON: the 6.3 MB JSON took 29 s to load in the AOT
// runtime (measured: NycM36 island ms(load 28904, build 335)), almost all of it
// JSON.parse over ~500k numbers, which froze the first frame. The binary is
// the same data in ~3.6 MB and parses with a straight ByteArray loop in well
// under a second. ByteArray.readFloat is big-endian in this runtime (D41), so
// every float is written BE here.
//
// Layout ("NYI1" = magic):
//   window x0,z0,x1,z1                        4 f32
//   buildings: count i32; each h f32, year i32, shellCount i32;
//     each shell outerRing, holeCount i32, each holeRing
//   trees: count i32, then x,z f32 pairs
//   subway: count i32, then x,z f32 pairs
//   landRings: count i32, each ring (manhattan, upper, islands..., boroughs...)
//   blocks: count i32, each outer ring
//   parks: ringCount i32, each ring
//   centralPark: outline ring, lawnCount i32 + rings, waterCount i32 + rings,
//     driveCount i32 + each {w f32, transverse i32, pts ring},
//     siteCount i32 + each {x,z,w,d,ang f32, name u16str}
//   piers: ringCount i32, each ring
//   landmarks: count i32; each x,z,w,d,h f32 + ring + name u16str
//   bridges: count i32; each a.x,a.z,mid.x,mid.z,dir.x,dir.z f32 + name u16str
//   avenues: count i32; each x f32, segCount i32, each {z0,z1,w f32, lanes,dir i32}
//   streets: count i32; each n i32, z f32, runCount i32, each {x0,x1,dir,w f32}
//   ring = pointCount i32, then x,z f32 pairs
const ISLAND_ISLANDS = ['roosevelt', 'randalls', 'governors', 'liberty', 'millRock', 'ellis'];
const ISLAND_BOROUGHS = ['brooklyn', 'queens', 'bronx', 'statenIsland', 'newJersey'];

function writeIsland(all, geo, trees, subway) {
  const buildings = [];
  let droppedSlivers = 0;
  let bp = 0;
  for (const b of all) {
    const shells = [];
    for (const rings of b.polygons) {
      const outer = rings[0];
      if (outer.length < 6 || polygonArea(outer) < MIN_BUILDING_AREA) { droppedSlivers++; continue; }
      const holes = rings.slice(1).filter((h) => h.length >= 6 && polygonArea(h) >= MIN_BUILDING_AREA);
      shells.push([outer, holes]);
      bp += outer.length / 2;
    }
    if (!shells.length) continue;
    buildings.push({ h: round1(b.height > 0 ? b.height : 12), y: b.year, s: shells });
  }

  const chunks = [];
  let size = 0;
  const push = (b) => { chunks.push(b); size += b.length; };
  const f32 = (v) => { const b = Buffer.allocUnsafe(4); b.writeFloatBE(v, 0); push(b); };
  const i32 = (v) => { const b = Buffer.allocUnsafe(4); b.writeInt32BE(v | 0, 0); push(b); };
  const ring = (r) => { i32(r.length / 2); for (let k = 0; k < r.length; k++) f32(r[k]); };
  // Batch 29: a UTF-8 name after each landmark / bridge record (u16 BE length,
  // then the bytes -- the same shape ByteArray.readUTF expects).
  const str = (s) => {
    const bytes = Buffer.from(s, 'utf8');
    const h = Buffer.allocUnsafe(2);
    h.writeUInt16BE(bytes.length, 0);
    push(h);
    push(bytes);
  };
  const ringOf = (r) => ring(r); // flat [x,z,...]
  const objRing = (o) => ring(o.ring);

  push(Buffer.from('NYI1', 'latin1'));
  f32(WIN.x0); f32(WIN.z0); f32(WIN.x1); f32(WIN.z1);

  i32(buildings.length);
  for (const b of buildings) {
    f32(b.h); i32(b.y || 0); i32(b.s.length);
    for (const sh of b.s) { ring(sh[0]); i32(sh[1].length); for (const h of sh[1]) ring(h); }
  }
  i32(trees.length / 2);
  for (let k = 0; k < trees.length; k++) f32(round1(trees[k]));
  i32(subway.length);
  for (const [x, z] of subway) { f32(round1(x)); f32(round1(z)); }

  const land = [];
  land.push(geo.manhattan || []);
  land.push(geo.upperManhattan || []);
  for (const k of ISLAND_ISLANDS) if (geo.islands && geo.islands[k]) land.push(geo.islands[k]);
  for (const k of ISLAND_BOROUGHS) if (geo.boroughs && geo.boroughs[k]) for (const r of geo.boroughs[k]) land.push(r);
  i32(land.length);
  for (const r of land) ring(r);

  const blocks = (geo.blocks || []).map((b) => b[0]);
  i32(blocks.length);
  for (const r of blocks) ringOf(r);

  const parkRings = [];
  for (const p of geo.parks || []) for (const r of p.rings) parkRings.push(r);
  i32(parkRings.length);
  for (const r of parkRings) ring(r);

  const cp = geo.centralPark || {};
  ring(cp.outline || []);
  const lawns = (cp.lawns || []).map((l) => l.ring);
  i32(lawns.length);
  for (const r of lawns) ring(r);
  const waters = (cp.water || []).map((w) => w.ring);
  i32(waters.length);
  for (const r of waters) ring(r);
  // Batch 30: loop drives & transverses, and the named park sites (bridges,
  // fountains, castles), for CityPark.
  const drives = cp.drives || [];
  i32(drives.length);
  for (const d of drives) { f32(d.w || 8.5); i32(d.transverse ? 1 : 0); ring(d.pts || []); }
  const sites = cp.sites || [];
  i32(sites.length);
  for (const s of sites) { f32(s.x); f32(s.z); f32(s.w || 0); f32(s.d || 0); f32(s.ang || 0); str(s.name); }

  const piers = (geo.piers || []).map((p) => p.ring);
  i32(piers.length);
  for (const r of piers) ring(r);

  const lmNames = Object.keys(geo.landmarks || {});
  const lms = lmNames.map((k) => geo.landmarks[k]);
  i32(lms.length);
  for (let k = 0; k < lms.length; k++) {
    const l = lms[k];
    f32(l.x); f32(l.z); f32(l.w); f32(l.d); f32(l.h); ring(l.ring || []); str(lmNames[k]);
  }
  const brNames = Object.keys(geo.bridges || {});
  const brs = brNames.map((k) => geo.bridges[k]);
  i32(brs.length);
  for (let k = 0; k < brs.length; k++) {
    const b = brs[k];
    f32(b.a[0]); f32(b.a[1]); f32(b.mid[0]); f32(b.mid[1]); f32(b.dir[0]); f32(b.dir[1]); str(brNames[k]);
  }

  // Batch 31: the full Manhattan avenue / street runs (all 22 avenues and 132
  // numbered streets, clipped by the park in the source) so CityOuter can paint
  // lane lines and crosswalks and place signals / lamps / hydrants outside the
  // playable window without a second JSON fixture.
  const avenues = geo.avenues || [];
  i32(avenues.length);
  for (let k = 0; k < avenues.length; k++) {
    const a = avenues[k];
    f32(a.x);
    const segs = a.segs || [];
    i32(segs.length);
    for (const s of segs) {
      f32(s.z0); f32(s.z1); f32(s.w || 12); i32(s.lanes || 1); i32(s.dir || 0);
    }
  }
  const streets = geo.streets || [];
  i32(streets.length);
  for (let k = 0; k < streets.length; k++) {
    const s = streets[k];
    i32(s.n || 0); f32(s.z);
    const runs = s.segs || [];
    i32(runs.length);
    for (const r of runs) { f32(r[0]); f32(r[1]); i32(r[2] || 0); f32(r[3] || 10); }
  }

  fs.mkdirSync(path.dirname(OUT), { recursive: true });
  fs.writeFileSync(OUT, Buffer.concat(chunks));
  console.log(`gen-nyc: ${path.relative(ROOT, OUT)}  (island, no window, NYI1)`);
  console.log(`  buildings   ${buildings.length} (${bp} ring points, dropped ${droppedSlivers} slivers)`);
  console.log(`  trees       ${trees.length / 2}   subway ${subway.length}`);
  console.log(`  land rings  ${land.length}   blocks ${blocks.length}   parks ${parkRings.length}   piers ${piers.length}   landmarks ${lms.length}   bridges ${brs.length}   avenues ${avenues.length}   streets ${streets.length}   cp drives ${(cp.drives || []).length}   cp sites ${(cp.sites || []).length}`);
  console.log(`  bin         ${(size / 1048576).toFixed(2)} MB`);
}

// ----------------------------------------------------------------------------- main

function main() {
  const buildingFile = path.join(SRC, 'js', 'building-geodata.bin.gz');
  const geoFile = path.join(SRC, 'js', 'nyc-geodata.js');
  const treeFile = path.join(SRC, 'js', 'tree-geodata.bin.gz');
  const subwayFile = path.join(SRC, 'js', 'subway-geodata.js');
  for (const f of [buildingFile, geoFile, treeFile, subwayFile]) {
    if (!fs.existsSync(f)) {
      console.error(`gen-nyc: missing ${f}\n` +
        `  pass --src <path to a mrdoob/slop-newyork checkout> (default: ../temp/slop-newyork)`);
      process.exit(1);
    }
  }

  const all = readBuildings(buildingFile);
  const geo = readGeo(geoFile);
  const trees = readTrees(treeFile);
  const subway = readSubway(subwayFile);

  if (FULL) { writeIsland(all, geo, trees, subway); return; }

  // ---- buildings: keep the whole footprint, drop slivers and degenerate rings.
  // Height 0 in the source means "not surveyed"; 12 m is a 4-storey walk-up,
  // which is what the surrounding blocks look like.
  const buildings = [];
  let droppedSlivers = 0;
  for (const b of all) {
    if (!overlaps(b.minX, b.maxX, b.minZ, b.maxZ)) continue;
    const shells = [];
    for (const rings of b.polygons) {
      const outer = rings[0];
      if (outer.length < 6 || polygonArea(outer) < MIN_BUILDING_AREA) { droppedSlivers++; continue; }
      const holes = rings.slice(1).filter((h) => h.length >= 6 && polygonArea(h) >= MIN_BUILDING_AREA);
      shells.push({ outer, holes });
    }
    if (!shells.length) continue;
    const height = b.height > 0 ? b.height : 12;
    buildings.push({
      h: round1(height),
      y: b.year,
      // Flat [x0,z0,...] rings; shells[0].outer is the roof outline, holes are
      // courtyards. Extra shells are separate masses of the same building (a
      // podium + tower), extruded at the same height because the source has one
      // height per building.
      s: shells.map((sh) => [sh.outer.map(round1), sh.holes.map((h) => h.map(round1))]),
    });
  }

  // ---- street grid. A cross-street's z is a scalar, so the window test is one
  // compare: without it every numbered street in Manhattan (z down to -7284)
  // ships, and the lane paint is quietly 5x larger than the city it sits in.
  const streets = [];
  for (const st of geo.streets) {
    if (st.z < WIN.z0 - 60 || st.z > WIN.z1 + 60) continue;
    const segs = [];
    for (const [x0, x1, dir, w] of st.segs) {
      const run = clipRun(x0, x1, WIN.x0 - 60, WIN.x1 + 60);
      if (run) segs.push([round1(run[0]), round1(run[1]), dir, round1(w)]);
    }
    if (segs.length) streets.push({ n: st.n, z: round1(st.z), segs });
  }

  const avenues = [];
  for (const av of geo.avenues) {
    const segs = [];
    for (const s of av.segs) {
      const run = clipRun(s.z0, s.z1, WIN.z0 - 60, WIN.z1 + 60);
      if (run) segs.push([round1(run[0]), round1(run[1]), round1(s.w), s.lanes || 2, s.dir || 0]);
    }
    if (segs.length) avenues.push({ name: av.label, x: round1(av.x), segs });
  }

  // ---- sidewalk blocks (raised curb islands). Only the outline is needed: the
  // demo draws them as slabs, and the buildings already carry the lots.
  const blocks = [];
  for (const [flat] of geo.blocks) {
    if (flat.length < 6) continue;
    const bb = bboxOf(flat);
    if (!overlaps(bb.minX, bb.maxX, bb.minZ, bb.maxZ)) continue;
    if (polygonArea(flat) < 40) continue;
    const clipped = clipPolygon(flat, WIN);
    if (clipped.length < 6 || polygonArea(clipped) < 40) continue;
    blocks.push(clipped);
  }

  // ---- parks (their outlines are drawn as green slabs; Central Park's tip is
  // the only one that reaches into the window besides the small pocket parks)
  const parks = [];
  for (const p of geo.parks) {
    for (const ring of p.rings) {
      const bb = bboxOf(ring);
      if (!overlaps(bb.minX, bb.maxX, bb.minZ, bb.maxZ)) continue;
      const clipped = clipPolygon(ring, WIN);
      if (clipped.length < 6 || polygonArea(clipped) < 200) continue;
      parks.push({ name: p.name, ring: clipped });
    }
  }
  if (geo.centralPark && geo.centralPark.outline) {
    const ring = geo.centralPark.outline;
    const bb = bboxOf(ring);
    if (overlaps(bb.minX, bb.maxX, bb.minZ, bb.maxZ)) {
      const clipped = clipPolygon(ring, WIN);
      // The source ships Central Park twice -- as a set of polygon features in
      // geo.parks AND as this outline -- and the tip's outline is byte-identical
      // to one of those features. Both would be drawn as a green slab at the same
      // height, i.e. a 830 x 100 m z-fighting stripe.
      const key = clipped.join(',');
      const seen = parks.some((p) => p.ring.join(',') === key);
      if (clipped.length >= 6 && !seen) parks.push({ name: 'Central Park', ring: clipped });
    }
  }

  // ---- trees: the whole window holds thousands; keep a deterministic stride so
  // the fixture stays small and the placement keeps its even coverage.
  const inWindow = [];
  for (let i = 0; i < trees.length; i += 2) {
    if (inside(trees[i], trees[i + 1])) inWindow.push(trees[i], trees[i + 1]);
  }
  const stride = Math.max(1, Math.ceil(inWindow.length / 2 / TREE_CAP));
  const kept = [];
  for (let i = 0, n = 0; i < inWindow.length; i += 2, n++) {
    if (n % stride) continue;
    kept.push(round1(inWindow[i]), round1(inWindow[i + 1]));
  }

  // ---- subway entrances
  const entrances = [];
  for (const [x, z] of subway) if (inside(x, z)) entrances.push(round1(x), round1(z));

  const fixture = {
    meta: {
      generator: 'asaot3d/tools/gen-nyc.cjs',
      source: 'mrdoob/slop-newyork (MIT) -- NYC OTI footprints, NYC street centerline, NYC Parks trees, MTA subway entrances',
      units: 'metres; 1 unit = 1 m, origin at the centreline of 5th Ave & 42nd St, x = grid east, z = grid south',
      window: [WIN.x0, WIN.z0, WIN.x1, WIN.z1],
      counts: {
        buildings: buildings.length,
        blocks: blocks.length,
        streets: streets.length,
        avenues: avenues.length,
        parks: parks.length,
        trees: kept.length / 2,
        subway: entrances.length / 2,
      },
    },
    buildings,
    blocks,
    streets,
    avenues,
    parks,
    trees: kept,
    subway: entrances,
  };

  fs.mkdirSync(path.dirname(OUT), { recursive: true });
  const json = JSON.stringify(fixture);
  fs.writeFileSync(OUT, json);

  const c = fixture.meta.counts;
  const ringPoints = buildings.reduce((n, b) =>
    n + b.s.reduce((m, [outer, holes]) => m + outer.length / 2 + holes.reduce((k, h) => k + h.length / 2, 0), 0), 0);
  console.log(`gen-nyc: ${path.relative(ROOT, OUT)}`);
  console.log(`  window      x ${WIN.x0}..${WIN.x1}  z ${WIN.z0}..${WIN.z1}  (${((WIN.x1 - WIN.x0) / 1000).toFixed(1)} x ${((WIN.z1 - WIN.z0) / 1000).toFixed(1)} km)`);
  console.log(`  buildings   ${c.buildings} (${ringPoints} ring points, dropped ${droppedSlivers} slivers)`);
  console.log(`  blocks      ${c.blocks}`);
  console.log(`  street runs ${streets.reduce((n, s) => n + s.segs.length, 0)} numbered + ${avenues.reduce((n, a) => n + a.segs.length, 0)} avenue`);
  console.log(`  parks       ${c.parks}`);
  console.log(`  trees       ${c.trees} (of ${inWindow.length / 2} in window, stride ${stride})`);
  console.log(`  subway      ${c.subway} entrances`);
  console.log(`  json        ${(json.length / 1024).toFixed(0)} KB`);
}

main();