// Pack slop-newyork@3c90d3d city/people/font/source data into assets/nyc/v2/.
// Reuses the reference's own ES module decoders (via file:// fetch polyfill in Node)
// and writes deterministic zlib-compressed BDF1 containers + lossless people NYP1.
// Also writes apps/nyc-m36/ref-pin.json and syncs native staging under
// apps/nyc-m36/assets/nyc/v2/ (which is gitignored like every apps/*/assets).
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import zlib from 'node:zlib';
import vm from 'node:vm';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const { encodeRoot, decodeBDF } = require('./bdf.cjs');

const HERE = path.dirname(fileURLToPath(import.meta.url));
const REPO = path.resolve(HERE, '../..');
const REF_PINNED = '3c90d3d6d80a60a15c422c9c4e77b3a3501fdad2';
const args = process.argv.slice(2);
const refArgIdx = args.indexOf('--ref');
const REF_DIR = path.resolve(refArgIdx >= 0 ? args[refArgIdx + 1] : path.join(REPO, 'temp', 'refnew', 'slop-3c90d3d'));
const J = (rel) => pathToFileURL(path.join(REF_DIR, 'js', rel)).href;

// Verify the reference checkout really is the pinned commit.
import { execSync } from 'node:child_process';
const head = execSync('git rev-parse HEAD', { cwd: REF_DIR, encoding: 'utf8' }).trim();
if (head !== REF_PINNED) throw new Error('Reference HEAD mismatch: ' + head + ' expected ' + REF_PINNED);

const realFetch = globalThis.fetch.bind(globalThis);
globalThis.fetch = async (input) => {
  const raw = String(input instanceof URL ? input.href : input);
  if (raw.startsWith('https://') || raw.startsWith('http://')) return realFetch(input);
  if (!raw.startsWith('file://')) throw new Error('Unexpected network fetch during pack: ' + raw);
  const p = fileURLToPath(raw);
  const b = fs.readFileSync(p);
  return { ok: true, status: 200, arrayBuffer: async () => b.buffer.slice(b.byteOffset, b.byteOffset + b.byteLength) };
};
if (globalThis.Worker) globalThis.Worker = undefined;

const sha256 = (buf) => crypto.createHash('sha256').update(buf).digest('hex');
const flatPts = (pts) => { const out = new Array(pts.length * 2); for (let i = 0; i < pts.length; i++) { out[i * 2] = pts[i].x; out[i * 2 + 1] = pts[i].z; } return out; };

console.log('[pack-v2] importing reference decoders from ' + REF_DIR);
const [nycMod, bldMod, towerMod, treeMod, parkMod, cfg] = await Promise.all([
  import(J('nyc-geodata.js')), import(J('building-geodata.js')), import(J('tower-geodata.js')),
  import(J('tree-geodata.js')), import(J('park-geodata.js')), import(J('city-config.js')),
]);

const GEO = nycMod.GEO;
const REAL_BUILDINGS = bldMod.REAL_BUILDINGS;
const TOWERS = towerMod.TOWERS;
const REAL_TREES = treeMod.REAL_TREES;
const { PARK, PARK_TERRAIN, WAY, PASSAGE_MARGIN } = parkMod;

// --- 1. geo-v2.bin: the complete GEO object verbatim (all keys, nothing dropped) ---
const geoBytes = encodeRoot(GEO);

// --- 2. buildings-v2.bin: flat ring coordinates for extruders + AABB per building ---
const buildingsPacked = REAL_BUILDINGS.map((b) => ({
  h: b.height,
  y: b.year,
  b: [b.minX, b.minZ, b.maxX, b.maxZ, b.cx, b.cz],
  p: b.polygons.map((pg) => [flatPts(pg.outer), ...pg.holes.map(flatPts)]),
}));
const buildingsBytes = encodeRoot(buildingsPacked);

// --- 3. towers-v2.bin: decoded TOWERS with flat ring arrays ---
const towersPacked = TOWERS.map((t) => ({
  x: t.x, z: t.z, material: t.material,
  slabs: t.slabs.map((s) => ({ f: s.from, t: s.to, o: s.overhang, p: [flatPts(s.polygon.outer), ...s.polygon.holes.map(flatPts)] })),
  roofs: t.roofs.map((r) => ({ shape: r.shape, f: r.from, rise: r.rise, d: r.direction, a: r.across, color: r.color, p: flatPts(r.outer) })),
}));
const towersBytes = encodeRoot(towersPacked);

// --- 4. trees-v2.bin: 70,680 real forestry tree locations, 0.5 m quantized ---
const treesBytes = encodeRoot(REAL_TREES);

// --- 5. park-v2.bin: Central Park LiDAR terrain + survey layers + furniture ---
const flatWays = (list) => list.map((w) => ({ kind: w.kind, w: w.w, p: flatPts(w.pts) }));
const parkPacked = {
  wayConsts: WAY,
  passageMargin: PASSAGE_MARGIN,
  water: PARK.water.map((w) => ({ name: w.name, level: w.level, p: flatPts(w.pts) })),
  streams: PARK.streams.map(flatPts),
  ways: flatWays(PARK.ways),
  steps: PARK.steps.map(flatPts),
  layers: Object.fromEntries(['rock', 'sand', 'wood', 'shrubs', 'meadow', 'plaza', 'play', 'court', 'flowers']
    .map((k) => [k, PARK[k].map(flatPts)])),
  passages: PARK.passages.map((p) => ({ name: p.name, kind: p.kind, w: p.w, over: flatWays(p.over), rows: p.rows })),
  decks: PARK.decks.map((d) => ({ name: d.name, kind: d.kind, w: d.w, ends: d.ends, p: flatPts(d.pts) })),
  // [x0, z0, species0, x1, z1, species1, ...]; species: 0 plane, 1 locust, 2 elm, 3 conifer, -1 unknown
  trees: (() => {
    const out = new Float32Array(PARK.trees.length * 3);
    PARK.trees.forEach((t, i) => { out[i * 3] = t.x; out[i * 3 + 1] = t.z; out[i * 3 + 2] = t.species; });
    return out;
  })(),
  benches: flatPts(PARK.benches), lamps: flatPts(PARK.lamps),
  fountains: PARK.fountains, statues: PARK.statues,
  terrainPositions: PARK_TERRAIN.positions,
  terrainIndex: PARK_TERRAIN.index,
};
const parkBytes = encodeRoot(parkPacked);

// --- 6. config-v2.bin: curated city-config exports + TIME_PRESETS + LOOKS ---
const cfgKeys = [
  'AVENUES', 'ALL_AVENUES', 'CENTRAL_PARK_BOUNDS', 'MANHATTAN_COASTLINE', 'WATERFRONT_PIERS',
  'ROOSEVELT_ISLAND_POLYGON', 'GOVERNORS_ISLAND_POLYGON', 'NJ_SHORELINE_POLYGON',
  'LONG_ISLAND_POLYGONS', 'BROOKLYN_POLYGONS', 'QUEENS_POLYGONS', 'BRONX_POLYGONS',
  'WESTCHESTER_POLYGON', 'NASSAU_POLYGON', 'UPPER_MANHATTAN_POLYGON', 'BRONX_POLYGON',
  'STATEN_ISLAND_POLYGON', 'RANDALLS_ISLAND_POLYGON', 'LIBERTY_ISLAND_POLYGON', 'LIBERTY_STATUE_POS',
  'ELLIS_ISLAND_POLYGON', 'MILL_ROCK_POLYGON', 'EAST_RIVER_BRIDGES', 'OUTER_BRIDGES',
  'STREETS', 'ALL_STREETS', 'ROADS', 'NYC_LANDMARKS', 'LANDMARK_SITES', 'TELEPORT_LOCATIONS',
  'ISLAND_BOUNDS', 'BLOCKS', 'CUT_Z', 'SIGNAL_TIMING',
];
const cfgData = {};
for (const k of cfgKeys) cfgData[k] = cfg[k];
cfgData.getIslandBoundsAtZTable = cfg.ISLAND_BOUNDS; // explicit alias for schema readers

// Extract TIME_PRESETS verbatim from lighting.js (uses skyDirection + GRID_BEARING).
const lightingSrc = fs.readFileSync(path.join(REF_DIR, 'js', 'lighting.js'), 'utf8');
const tStart = lightingSrc.indexOf('const GRID_BEARING =');
const tEnd = lightingSrc.indexOf('function slerpDirection');
if (tStart < 0 || tEnd < 0) throw new Error('lighting.js TIME_PRESETS slice not found');
const sandbox = { THREE: { Vector3: class V3 { constructor(x, y, z) { this.x = x; this.y = y; this.z = z; } } }, Math };
vm.createContext(sandbox);
vm.runInContext(lightingSrc.slice(tStart, tEnd) + '\n;this.__TP = TIME_PRESETS;', sandbox);
cfgData.TIME_PRESETS = sandbox.__TP;

const postSrc = fs.readFileSync(path.join(REF_DIR, 'js', 'post-processing.js'), 'utf8');
const pStart = postSrc.indexOf('const LOOKS = {');
const pEnd = postSrc.indexOf('const RICHNESS =');
vm.runInContext(postSrc.slice(pStart, pEnd) + '\n;this.__LOOKS = LOOKS;', sandbox);
cfgData.LOOKS = sandbox.__LOOKS;
cfgData.RICHNESS = 1.4;
cfgData.METER = { rows: 18, cols: 32, adaptation: 0.45, minAdapted: 0.6, maxAdapted: 1.8, adaptationTime: 0.6 };
cfgData.CAMERA_PRESETS = [
  { id: 'chase', name: '3rd-Person Chase', fov: 56 },
  { id: 'action', name: 'Low-Angle Action', fov: 60 },
  { id: 'pov', name: 'First-Person / Cockpit', fov: 68 },
  { id: 'centralPark', name: 'Central Park Oasis', fov: 52 },
  { id: 'fifthAve', name: '5th Ave & Empire State', fov: 48 },
  { id: 'timesSquare', name: 'Times Square Crossroads', fov: 58 },
  { id: 'chryslerGCT', name: '42nd St · Chrysler & GCT', fov: 50 },
  { id: 'observatory', name: 'Empire State 86th Deck', fov: 52 },
  { id: 'bryantPark', name: 'Bryant Park & NYPL', fov: 52 },
  { id: 'waterfront', name: 'East River & Skyline', fov: 46 },
  { id: 'drone', name: 'Auto-Director Aerial', fov: 50 },
];
const configBytes = encodeRoot(cfgData);

// --- 7. people: verbatim NYP1 (gunzipped) zlib-wrapped for ByteArray.uncompress(), plus atlas via bake step ---
const peopleNyp1Raw = zlib.gunzipSync(fs.readFileSync(path.join(REF_DIR, 'js', 'people.bin.gz')));
const peopleView = new DataView(peopleNyp1Raw.buffer, peopleNyp1Raw.byteOffset);
const peopleJsonLen = peopleView.getUint32(4, true);
const peopleHeader = JSON.parse(peopleNyp1Raw.subarray(8, 8 + peopleJsonLen).toString('utf8'));

// --- helper to write a zlib-compressed BDF file and run decode self-test ---
const OUT_REPO = path.join(REPO, 'assets', 'nyc', 'v2');
const OUT_APP = path.join(REPO, 'apps', 'nyc-m36', 'assets', 'nyc', 'v2');
for (const d of [OUT_REPO, OUT_APP, path.join(OUT_REPO, 'fonts'), path.join(OUT_APP, 'fonts')]) fs.mkdirSync(d, { recursive: true });

const files = [];
function emitBdf(name, uncompressedBuf, schemaNote) {
  const decoded = decodeBDF(uncompressedBuf); // self-test roundtrip in Node
  if (decoded === undefined) throw new Error('decode failed for ' + name);
  const compressed = zlib.deflateSync(uncompressedBuf, { level: 9 });
  for (const dir of [OUT_REPO, OUT_APP]) fs.writeFileSync(path.join(dir, name), compressed);
  files.push({ file: 'assets/nyc/v2/' + name, kind: 'bdf1-zlib', bytes: compressed.length, rawBytes: uncompressedBuf.length, sha256: sha256(compressed), rawSha256: sha256(uncompressedBuf), note: schemaNote });
}
emitBdf('geo-v2.binz', geoBytes, 'Full GEO object from nyc-geodata.bin (17+ top-level keys, verbatim).');
emitBdf('buildings-v2.binz', buildingsBytes, 'Array of {h:roofH, y:year, b:[minX,minZ,maxX,maxZ,cx,cz], p:[[outerFlat, holeFlat...], ...]}; 37,353 buildings.');
emitBdf('towers-v2.binz', towersBytes, 'Array of {x,z,material,slabs:[{f,t,o,p:[ringFlat...]}], roofs:[{shape,f,rise,d,a,color,p:ringFlat}]}; 613 towers.');
emitBdf('trees-v2.binz', treesBytes, 'Vector.<Number> length 141,360 = 70,680 trees (x,z pairs in metres).');
emitBdf('park-v2.binz', parkBytes, 'Central Park LiDAR terrain (terrainPositions float Vector + terrainIndex int Vector), survey layers, passages, decks, trees stride 3, furniture.');
emitBdf('config-v2.binz', configBytes, 'city-config data exports + TIME_PRESETS (golden/midday/twilight/midnight) + LOOKS + CAMERA_PRESETS.');

// people NYP1 verbatim zlib (AS3: ByteArray.endian = LITTLE_ENDIAN after uncompress)
const peopleZ = zlib.deflateSync(peopleNyp1Raw, { level: 9 });
for (const dir of [OUT_REPO, OUT_APP]) fs.writeFileSync(path.join(dir, 'people-nyp1.binz'), peopleZ);
files.push({ file: 'assets/nyc/v2/people-nyp1.binz', kind: 'nyp1-zlib-little-endian', bytes: peopleZ.length, rawBytes: peopleNyp1Raw.length, sha256: sha256(peopleZ), rawSha256: sha256(peopleNyp1Raw), note: 'NYP1 container after ByteArray.uncompress(); ByteArray.endian must be LITTLE_ENDIAN. people.webp decoded in bake step.' });

// Fonts (OFL) + people license
const FONT_DIR = path.join(REPO, 'temp', 'refnew', 'fonts');
const fontNames = ['BarlowSemiCondensed-Medium.ttf', 'BarlowSemiCondensed-MediumItalic.ttf', 'BarlowSemiCondensed-SemiBold.ttf', 'BarlowSemiCondensed-Bold.ttf', 'OFL.txt'];
for (const fn of fontNames) {
  const src = fs.existsSync(path.join(FONT_DIR, fn)) ? path.join(FONT_DIR, fn) : path.join(REF_DIR, 'temp/refnew/fonts', fn);
  if (!fs.existsSync(src)) throw new Error('Missing Barlow font file ' + fn + ' — download Google Fonts OFL TTFs into temp/refnew/fonts/ first.');
  const b = fs.readFileSync(src);
  for (const dir of [path.join(OUT_REPO, 'fonts'), path.join(OUT_APP, 'fonts')]) fs.writeFileSync(path.join(dir, fn), b);
  files.push({ file: 'assets/nyc/v2/fonts/' + fn, kind: fn.endsWith('.ttf') ? 'font-ttf' : 'license', bytes: b.length, sha256: sha256(b), note: 'Barlow Semi Condensed (SIL Open Font License 1.1, Google Fonts).' });
}
const pLic = fs.readFileSync(path.join(REF_DIR, 'js', 'people-LICENSE.txt'));
for (const dir of [OUT_REPO, OUT_APP]) fs.writeFileSync(path.join(dir, 'people-LICENSE.txt'), pLic);
files.push({ file: 'assets/nyc/v2/people-LICENSE.txt', kind: 'license', bytes: pLic.length, sha256: sha256(pLic), note: 'Microsoft Rocketbox + rocketbox-threejs MIT license (dual notice).' });

// Versioned vendor slice: three@0.188.0 TSL/GLSL reference modules + MIT LICENSE
const threeSrcRoot = path.join(REPO, 'temp', 'refnew', 'three-0.188-src');
const VENDOR_DIR = path.join(REPO, 'tools', 'vendor', 'three-0.188-ref');
const vendorFiles = [
  'addons/tsl/display/GTAONode.js', 'addons/tsl/display/SSRNode.js', 'addons/tsl/display/BloomNode.js',
  'addons/tsl/display/FSR1Node.js', 'addons/tsl/display/DenoiseNode.js', 'addons/tsl/display/ReprojectedBeautyNode.js',
  'ToneMappingFunctions.js', 'lights_physical_pars_fragment.js', 'bsdfs.js', 'envmap_physical_pars_fragment.js',
  'PMREMUtils.js', 'PMREMNode.js',
];
// Only vendor files we actually cached under three-0.188-src (map flat cached names if present)
let vendored = 0;
function copyVendorRel(rel) {
  const src = path.join(threeSrcRoot, rel);
  if (!fs.existsSync(src)) return;
  const dst = path.join(VENDOR_DIR, rel);
  fs.mkdirSync(path.dirname(dst), { recursive: true });
  fs.copyFileSync(src, dst); vendored++;
}
if (fs.existsSync(threeSrcRoot)) {
  const walk = (d) => {
    for (const e of fs.readdirSync(d, { withFileTypes: true })) {
      const p = path.join(d, e.name);
      if (e.isDirectory()) walk(p);
      else copyVendorRel(path.relative(threeSrcRoot, p).replace(/\\/g, '/'));
    }
  };
  walk(threeSrcRoot);
}
// Fetch three LICENSE if not in cache: MIT text lives in reference node_modules / three repo; write canonical MIT header from three's package? Better download from pinned three@0.188.0 jsDelivr once.
fs.mkdirSync(VENDOR_DIR, { recursive: true });
const threeLicPath = path.join(VENDOR_DIR, 'LICENSE');
if (!fs.existsSync(threeLicPath)) {
  const resp = await fetch('https://cdn.jsdelivr.net/npm/three@0.188.0/LICENSE');
  if (resp.ok) fs.writeFileSync(threeLicPath, Buffer.from(await resp.arrayBuffer()));
}
// Reference slop-newyork LICENSE alongside (for reference algorithm translations)
const refLicDst = path.join(VENDOR_DIR, 'LICENSE-slop-newyork');
fs.copyFileSync(path.join(REF_DIR, 'LICENSE'), refLicDst);

const manifest = {
  version: 'nyc-v2-1',
  generatedAt: new Date().toISOString(),
  format: { bdf: 'BDF1 big-endian (see tools/nyc-v2/bdf.cjs and src/city/BdfReader.as)', compression: 'zlib via ByteArray.uncompress()', magic: 'BDF1' },
  reference: { repo: 'mrdoob/slop-newyork', commit: REF_PINNED, three: '0.188.0' },
  counts: {
    buildings: buildingsPacked.length, towers: towersPacked.length, trees: REAL_TREES.length / 2,
    streets: GEO.streets.length, avenues: GEO.avenues.length, roads: GEO.roads.length, blocks: GEO.blocks.length,
    parks: GEO.parks.length, piers: GEO.piers.length, parkTrees: PARK.trees.length,
    parkTerrainVertices: PARK_TERRAIN.positions.length / 3, parkTerrainTriangles: PARK_TERRAIN.index.length / 3,
    peopleModels: peopleHeader.people ? peopleHeader.people.length : null,
    peopleLods: peopleHeader.levels ? peopleHeader.levels.length : null,
    peopleClips: peopleHeader.clips ? peopleHeader.clips.map((c) => Object.keys(c)) : null,
    geoTopKeys: Object.keys(GEO),
  },
  peopleHeaderSummary: { keys: Object.keys(peopleHeader), bones: peopleHeader.bones || null, clipBones: peopleHeader.clipBones || null },
  vendoredThreeModules: vendored,
  files,
};
fs.writeFileSync(path.join(OUT_REPO, 'manifest-v2.json'), JSON.stringify(manifest, null, 2));
fs.writeFileSync(path.join(OUT_APP, 'manifest-v2.json'), JSON.stringify(manifest, null, 2));

// Pin manifest in app repo + source sha256 of every reference js/css/index.html file
const srcHashes = {};
const hashDir = (relDir) => {
  const abs = path.join(REF_DIR, relDir);
  for (const e of fs.readdirSync(abs, { withFileTypes: true })) {
    if (e.isDirectory()) hashDir(relDir + '/' + e.name);
    else {
      const b = fs.readFileSync(path.join(abs, e.name));
      srcHashes[relDir + '/' + e.name] = { bytes: b.length, sha256: sha256(b) };
    }
  }
};
hashDir('js'); hashDir('css');
srcHashes['index.html'] = { bytes: fs.statSync(path.join(REF_DIR, 'index.html')).size, sha256: sha256(fs.readFileSync(path.join(REF_DIR, 'index.html'))) };
const pinDoc = {
  repo: 'mrdoob/slop-newyork',
  commit: REF_PINNED,
  three: '0.188.0',
  threeImportMap: {
    three: 'https://cdn.jsdelivr.net/npm/three@0.188.0/build/three.webgpu.js',
    'three/webgpu': 'https://cdn.jsdelivr.net/npm/three@0.188.0/build/three.webgpu.js',
    'three/tsl': 'https://cdn.jsdelivr.net/npm/three@0.188.0/build/three.tsl.js',
    'three/addons/': 'https://cdn.jsdelivr.net/npm/three@0.188.0/examples/jsm/',
  },
  refDirRelativeToRepo: 'temp/refnew/slop-3c90d3d',
  sourceSha256: srcHashes,
  outputs: manifest.files,
};
fs.writeFileSync(path.join(REPO, 'apps', 'nyc-m36', 'ref-pin.json'), JSON.stringify(pinDoc, null, 2));

console.log('[pack-v2] done. Counts:', JSON.stringify(manifest.counts));
let totalRaw = 0, totalZip = 0;
for (const f of manifest.files) { totalRaw += f.rawBytes || f.bytes; totalZip += f.bytes; }
console.log('[pack-v2] total payload ' + (totalZip / 1048576).toFixed(2) + ' MB on disk (raw ' + (totalRaw / 1048576).toFixed(2) + ' MB), files=' + manifest.files.length);
