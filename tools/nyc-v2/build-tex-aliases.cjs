'use strict';
// Build semantic texture alias table (assets/nyc/v2/tex/aliases.json) from catalog.json (t00..t30).
// Two pairs of same-size DataTextures (asphalt vs concrete; park cover layer0 vs layer1) are
// disambiguated by exact FNV-1a content match against reference module data (never by guess).
const fs = require('fs');
const path = require('path');
const zlib = require('zlib');
const { startAbServer } = require('./ab-server.cjs');
const { launchChrome, sleep } = require('./cdp.cjs');

const R = path.resolve(__dirname, '..', '..');
const refDir = path.join(R, 'temp/refnew/slop-3c90d3d');
const v2Dir = path.join(R, 'assets/nyc/v2');
const appV2Dir = path.join(R, 'apps/nyc-m36/assets/nyc/v2');
const texDir = path.join(v2Dir, 'tex');

function fnv1a1(buf) {
  let h = 0x811c9dc5;
  for (let i = 0; i < buf.length; i++) {
    h ^= buf[i];
    h = Math.imul(h, 0x01000193) >>> 0;
  }
  return ('00000000' + h.toString(16)).slice(-8);
}

function readInflated(relFile) {
  return zlib.inflateSync(fs.readFileSync(path.join(R, relFile)));
}

(async () => {
  const cat = JSON.parse(fs.readFileSync(path.join(texDir, 'catalog.json'), 'utf8'));
  const byId = {};
  for (const e of cat.textures) byId[e.catalogId || e.id] = e;
  if (Object.keys(byId).length !== 31) throw new Error('expected 31 catalog entries, got ' + Object.keys(byId).length);

  // Local FNV-1a of level-0 raw bytes
  const localFnv = {};
  for (const id of ['t16', 't18', 't29', 't25', 't26']) {
    const e = byId[id];
    const raw = readInflated(e.file);
    const lvl0 = e.bytesPerTexel ? raw.subarray(0, e.w * e.h * e.bytesPerTexel) : raw;
    localFnv[id] = fnv1a1(lvl0);
  }

  // Browser side: exact reference data FNV-1a + sign rects measureText + formulas
  const srv = await startAbServer({ refDir, cacheDir: path.join(R, 'temp/three-cdn-cache') });
  const idxHtml = fs.readFileSync(path.join(refDir, 'index.html'), 'utf8');
  const imMatch = idxHtml.match(/<script\s+type="importmap"[^>]*>[\s\S]*?<\/script>/);
  if (!imMatch) throw new Error('importmap script tag missing in ref index.html');
  const imTag = imMatch[0].replace(/https:\/\/cdn\.jsdelivr\.net\/npm\/three@0\.188\.0/g, '/three');

  const cdp = await launchChrome({ width: 800, height: 600, headless: true });
  let browserInfo;
  try {
    await cdp.send('Page.navigate', { url: srv.url + '/favicon.ico' });
    await sleep(300);
    const html = '<!doctype html><html><head><meta charset="utf-8">' + imTag + '</head><body></body></html>';
    await cdp.send('Page.setDocumentContent', { frameId: (await cdp.send('Page.getFrameTree')).frameTree.frame.id, html });
    await sleep(300);
    const expr = `(async () => {
      await document.fonts.ready;
      const fnv = (u8) => {
        let h = 0x811c9dc5;
        for (let i = 0; i < u8.length; i++) { h ^= u8[i]; h = Math.imul(h, 0x01000193) >>> 0; }
        return ('00000000' + h.toString(16)).slice(-8);
      };
      const gt = await import('/js/ground-textures.js');
      const pf = await import('/js/park-fields.js');
      const maps = pf.createParkGroundMaps();
      const mapData = (m) => (m.image && m.image.data) ? m.image.data : m.layers.data;
      const mapMeta = (m) => ({ w: m.width || (m.image && m.image.width) || (m.layers && m.layers[0].width), h: m.height || (m.image && m.image.height), keys: Object.keys(m), hasImage: !!(m.image && m.image.data), hasLayers: !!m.layers });
      const SIGNS = ['STATEN ISLAND FERRY', 'CHELSEA PIERS', 'PIER 17', 'CIRCLE LINE'];
      const canvas = document.createElement('canvas');
      canvas.width = 1024; canvas.height = 512;
      const ctx = canvas.getContext('2d');
      ctx.textAlign = 'center'; ctx.textBaseline = 'middle';
      const signRects = {};
      SIGNS.forEach((text, i) => {
        let size = 96;
        ctx.font = '800 ' + size + 'px Inter, Arial, sans-serif';
        let w = ctx.measureText(text).width;
        if (w > 960) {
          size = Math.floor((size * 960) / w);
          ctx.font = '800 ' + size + 'px Inter, Arial, sans-serif';
          w = ctx.measureText(text).width;
        }
        const ww = w + 24;
        signRects[text] = { u0: (512 - ww / 2) / 1024, u1: (512 + ww / 2) / 1024, v0: 1 - (i + 1) / 4, v1: 1 - i / 4, aspect: ww / 128 };
      });
      const m0 = maps[0], m1 = maps[1];
      // createParkGroundMaps returns Texture[] or {textures,layers}? Handle Texture[] directly:
      const texData = (t) => t && t.image && t.image.data;
      const d0 = texData(m0), d1 = texData(m1);
      const src = gt.getAsphaltTexture ? gt.getAsphaltTexture().image.data : null;
      return {
        asphalt: fnv(gt.getAsphaltTexture().image.data),
        concrete: fnv(gt.getConcreteTexture().image.data),
        crack: fnv(gt.getCrackTexture().image.data),
        park0: d0 ? fnv(d0) : null,
        park1: d1 ? fnv(d1) : null,
        parkMapMeta: maps.map((m) => ({ isTexture: !!m.isTexture, keys: Object.keys(m).slice(0, 12), w: m.image && m.image.width, h: m.image && m.image.height, dataLen: texData(m) ? texData(m).length : null })),
        parkGroundUVSrc: pf.parkGroundUV.toString(),
        parkCoverRange: pf.COVER_RANGE,
        signRects
      };
    })()`;
    browserInfo = await cdp.eval(expr, 90000);
    console.log('browser FNV result: ' + JSON.stringify(browserInfo, null, 1));
    if (!browserInfo.park0 && browserInfo.parkMapMeta) {
      throw new Error('park map data not direct Texture[]; inspect parkMapMeta');
    }
  } finally {
    await cdp.close();
    await srv.close();
  }

  const matchOne = (targetHash, candidates) => {
    const found = candidates.filter((id) => localFnv[id] === targetHash);
    if (found.length !== 1) throw new Error('FNV match count != 1 for ' + targetHash + ': ' + JSON.stringify(found) + ' local=' + JSON.stringify(localFnv));
    return found[0];
  };
  const asphaltId = matchOne(browserInfo.asphalt, ['t16', 't18']);
  const concreteId = matchOne(browserInfo.concrete, ['t16', 't18']);
  const crackId = matchOne(browserInfo.crack, ['t29']);
  const park0Id = matchOne(browserInfo.park0, ['t25', 't26']);
  const park1Id = matchOne(browserInfo.park1, ['t25', 't26']);
  console.log('exact FNV assignments:', { asphaltId, concreteId, crackId, park0Id, park1Id });

  // Tree atlas: t17 vs t19 by name (TreeLeafAtlas vs TreeLeafNormals)
  const treeLeafAtlasId = Object.keys(byId).find((id) => byId[id].name === 'TreeLeafAtlas');
  const treeLeafNormalId = Object.keys(byId).find((id) => byId[id].name === 'TreeLeafNormals');
  if (!treeLeafAtlasId || !treeLeafNormalId) throw new Error('tree atlas names missing');
  const noiseId = 't24';
  if (byId[noiseId].w !== 256 || byId[noiseId].wrapS !== 1000) throw new Error('noiseTable t24 expectation mismatch');

  const COMMON = [
    'width', 'height', 'depth', 'kind', 'fmt', 'type', 'cs', 'flipY',
    'wrapS', 'wrapT', 'wrapR', 'minFilter', 'magFilter', 'anisotropy',
    'generateMipmaps', 'premultiplyAlpha', 'bytesPerTexel', 'mipChain', 'rowOrder',
  ];
  const entryFor = (catalogId, semantic, extra) => {
    const e = byId[catalogId];
    const out = { catalogId, semantic, file: e.file, sha256: e.sha256, manifestKind: e.kindLabel || e.kind, name: e.name || '' };
    for (const k of COMMON) if (e[k] !== undefined && e[k] !== null) out[k] = e[k];
    if (out.width === undefined) { out.width = e.w; out.height = e.h; }
    out.w = out.w || e.w; out.h = out.h || e.h;
    if (Object.keys(extra || {}).length) Object.assign(out, extra);
    return out;
  };

  const storefrontSignRowUV = 'u = uInRow; v = 1 - (row + vInRow) / 32  (vInRow 0..1 top-to-bottom of row band)';
  const bladeCellUV = 'u = (bladeIndex + uInCell) / 32; v = vInCell (32 cells x 128 px in a 4096x192 canvas)';

  const aliases = {
    peopleAtlas: entryFor('t00', 'Pedestrian 4096x4096 clothing atlas (Bitmap drawImage RGBA readback, non-premultiplied)', {
      note: 'Reused previously verified non-premultiplied RGBA zlib export (catalog t00 points directly to it). Alpha holds dye-mask; RGB keeps undyed color values where alpha=0. Do not premultiply before GPU upload.',
      dyeMaskInAlpha: true, row0IsTop: true,
    }),
    asphaltSurface: entryFor(asphaltId, 'Worn asphalt micro-surface tile (ground-textures.js surfaceTile packing)', {
      tileMeters: 1.5, fnv1aVerified: true,
      channels: 'R = 127.5 + (sx/limit)*127 + 0.5; G = 127.5 + (sy/limit)*127 + 0.5; B = tone*255; A = clamp((sx^2+sy^2)/limit^2*255, 0..255) (normal xy slopes + tone + slope^2, NOT plain RGB albedo)',
      tileConstantSource: 'ground-textures.js ASPHALT_TILE = 1.5',
    }),
    concreteSurface: entryFor(concreteId, 'Weathered concrete micro-surface tile (same surfaceTile channel packing as asphalt)', {
      tileMeters: 1.5, fnv1aVerified: true, channels: 'same R,G normal-slope packing, B tone, A slope^2', tileConstantSource: 'ground-textures.js CONCRETE_TILE = 1.5',
    }),
    crackSurface: entryFor(crackId, 'Crack patterns tile (ground-textures.js getCrackTexture)', {
      tileMeters: 3.0, fnv1aVerified: true,
      channels: 'R = fatigue (alligator) crack distance over CRACK_RANGE; G = long wandering slab crack distance; B = chunk shade; A = slow breakup noise',
      tileConstantSource: 'ground-textures.js CRACK_TILE = 3.0',
    }),
    dfgLut: entryFor('t20', 'three.js r188 DFG_LUT environment BRDF lookup table (16x16 RG16F)', {
      channels: 'RG half-float pairs per texel (dataCtor Uint16Array, 2 uint16 per texel = 4 bytes/texel). fmt=1030 (RGFormat), type=1016 (HalfFloatType). Sample .rg',
      threeSource: 'three@0.188.0 DFG_LUT (same GPU data exported from live renderer)',
    }),
    noiseTable: entryFor(noiseId, 'tsl-materials.js 256x256 RGBA8 seeded lattice noise table (RepeatWrapping, bilinear)', {
      source: 'tsl-materials.js noiseTable (t() wraps repeat, tileSize based uv)',
    }),
    waterWaveIFFT: entryFor('t23', 'Water IFFT wave spectrum precomputed RGBA16F 256x256 with 9 custom mip levels', {
      channels: 'R = sx (slope x), G = sy (slope y), B = sx^2 + sy^2 (slope variance), A = h (wave height), HalfFloat uint16',
      mipRule: 'IMPORTANT: image.data occupies offset 0 AND mipmap[0] is duplicated at byteOffset 524288. Always upload from mipChain[m].byteOffset (mipChain[0].byteOffset = 524288), never from 0 for mip0.',
      wrap: 'RepeatWrapping S/T, anisotropy 8, LinearMipmapLinearFilter',
    }),
    treeLeafAtlas: entryFor(treeLeafAtlasId, 'Foliage leaf-card alpha/color atlas (TreeLeafAtlas) with coverage-corrected custom mips', {
      mipRule: 'Use catalog mipChain byteOffsets (or first w*h*4 level-0 block from parts label image.data when mipChain absent). generateMipmaps=false because custom mip levels live in image.mipmaps.',
      colorSpace: 'check cs field (sRGB)',
    }),
    treeLeafNormals: entryFor(treeLeafNormalId, 'Foliage leaf tilt/lean normal atlas (TreeLeafNormals, 1024x1024 RGBA8)', {
      source: 'createTreeLeafAtlas normals map; tilt attribute (not tangent-space XYZ normal in all channels - follow tsl-materials leaf material)',
    }),
    boroughLandUse: entryFor('t21', 'landUseTexture 1024x1664 RGBA8 land-use / ground cover classification', {
      uvBoundsMeters: { minX: -14000, maxX: 18000, minZ: -24000, maxZ: 28000 },
      source: 'boroughs.js getLandUseTexture (LU minX=-14000 maxX=18000 minZ=-24000 maxZ=28000); sample LinearMipmapLinear per catalog minFilter',
    }),
    boroughZones: entryFor('t22', 'ZONE_LIST land-use zone classification 1024x1664 R8 (fmt=1028 RedFormat, 1 byte/texel)', {
      uvBoundsMeters: { minX: -14000, maxX: 18000, minZ: -24000, maxZ: 28000 },
      channels: 'single R8 byte (RedFormat) storing zone index; magFilter=1006 (LinearFilter per catalog field - check nearest sampling in shader if zone IDs must not interpolate)',
    }),
    parkCoverRoadPathDirtRock: entryFor(park0Id, 'Park ground cover map layer 0 (channels: road, path, dirt, rock)', {
      fnv1aVerified: true, texelMeters: 1.5,
      channels: { r: 'road', g: 'path', b: 'dirt', a: 'rock' },
      parkGroundUVFunctionSource: browserInfo.parkGroundUVSrc,
    }),
    parkCoverPlazaMeadowWoodCourt: entryFor(park1Id, 'Park ground cover map layer 1 (channels: plaza, meadow, wood, court)', {
      fnv1aVerified: true, texelMeters: 1.5,
      channels: { r: 'plaza', g: 'meadow', b: 'wood', a: 'court' },
      parkGroundUVFunctionSource: browserInfo.parkGroundUVSrc,
    }),
    shopInteriorsArray: entryFor('t30', 'Storefront interior DataArrayTexture 512x256x40 RGBA8 (sRGB) - walls / window / floor per trade', {
      layerLayout: {
        walls: 'layers 0..15: layer i = trade TRADES[i] walls (16 trades, see tex/module-data or shop-interiors TRADES order)',
        window: 'layers 16..31: layer 16+i = trade i window',
        floor: 'layers 32..39: 8 layers, each packs TWO trades vertically: for k in 0..7, layer 32+k top half (y in 0..height/2) = trade 2k floor, bottom half (y in height/2..height) = trade 2k+1 floor',
      },
      premultipliedNote: 'In baker: semi-transparent pixels (0<a<255) had RGB multiplied by (a/255)^(1/2.2); opaque pixels (a=255) and fully transparent pixels untouched. colorSpace=sRGB.',
      uploadNote: 'DataArrayTexture raw layer-major bytes: layer z starts at z*w*h*4 bytes. Upload to RGBA8 texture2DArray (or 40-slice 2D atlas when array sampling unavailable). wrapS=RepeatWrapping, wrapT=ClampToEdgeWrapping.',
      tradeCount: 16,
    }),
    subwayEntranceAtlas: entryFor('t01', 'Subway entrance tile/sign atlas (1024x1024 canvas)', { usage: 'city subway entrance signage' }),
    carDecals: entryFor('t02', 'Vehicle decal atlas 512x1024 (taxi doors/checkers/plates, bus details)', { source: 'vehicle decals module' }),
    newsRibbon: entryFor('t03', 'News ticker / marquee ribbon 4096x128 canvas (TS R7 / Times Square ribbon)', {}),
    metlifeSign: entryFor('t04', 'METLIFE rooftop neon sign 512x128 canvas', {}),
    heliLivery: entryFor('t05', 'Helicopter livery/decal atlas 2048x1536', {}),
    bladeSignAtlas: entryFor('t06', 'Storefront blade-sign atlas 4096x192 = 32 cells of 128x192', {
      cellCount: 32, cellWidth: 128, cellHeight: 192, uvRule: bladeCellUV,
      storefronts: 'STOREFRONTS array (32 entries [name, blade, line]) stored in module-data.json',
      colorSpaceNote: 'White alpha glyph shapes (cs empty = NoColorSpace); tint in shader',
    }),
    billboardAdsSheet: entryFor('t07', 'Times Square billboard ad sheet 2048x2048 canvas', {
      placementData: 'billboardAds SPOTS / SPOT_SECONDS from tex/module-data.json (billboard-ads.js UV rects)',
    }),
    dominoSugarsSign: entryFor('t08', 'DOMINO SUGARS neon sign canvas 1024x256 (confirmed visually on contact sheet tile 3,1)', { colorSpace: 'srgb' }),
    pepsiColaSign: entryFor('t09', 'Pepsi-Cola script neon sign canvas 1024x256 (confirmed visually on contact sheet tile 0,2)', { colorSpace: 'srgb' }),
    smokeCloud: entryFor('t10', 'Steam / smoke / cloud puff 256x256 RGBA DataTexture (precomputed 3D billow bake)', {
      channels: 'R = local 3D billow illumination, G = vertical hemisphere self-shadow, B = inner core vapor density, A = silhouette opacity (NOT plain albedo)',
    }),
    foodCartMenu: entryFor('t11', 'Street food-cart menu sign 512x256 canvas', {}),
    storefrontLabels: entryFor('t12', 'Storefront fascia label canvas 640x2560 = 32 rows of 80 px (STOREFRONTS[i][0] name row i)', {
      rowCount: 32, rowHeightPx: 80, uvRule: storefrontSignRowUV,
      formulaSource: 'tsl-materials.js: store label UV = vec2(uv.x, 1 - (row + v)/32) - confirm vInRow orientation from line 708 when porting material',
    }),
    ferryPierSigns: entryFor('t13', 'Waterfront pier sign atlas 1024x512 = 4 rows of 128 px (Ferry / Chelsea Piers / Pier 17 / Circle Line)', {
      signRects: browserInfo.signRects, rows: ['STATEN ISLAND FERRY', 'CHELSEA PIERS', 'PIER 17', 'CIRCLE LINE'],
      netRule: 'Reference shares this material with netting panels where uv.x >= 1.5 (isNet = step(1.5, uv.x)); letter UVs use u0..u1 within 0..1',
    }),
    streetBladeSample: entryFor('t14', 'Street blade sign sample label 256x64 ("5TH AVE · 42 ST" green street blade texture)', {}),
  };

  const aliasedIds = new Set(Object.values(aliases).map((a) => a.catalogId));
  const internalIds = Object.keys(byId).filter((id) => !aliasedIds.has(id));
  const outDoc = {
    version: 1,
    generatedAt: new Date().toISOString(),
    refCommit: '3c90d3d6d80a60a15c422c9c4e77b3a3501fdad2',
    catalog: 'assets/nyc/v2/tex/catalog.json',
    moduleData: 'assets/nyc/v2/tex/module-data.json',
    notes: [
      'Semantic names map to exact catalogId/file/sha256 plus UV/format/mip metadata for batches 35-45.',
      'Raw DataTexture bytes: level 0 at offset 0 unless mipChain overrides; DataArray layers contiguous layer-major w*h*4 bytes each.',
      'Canvas PNGs: decoded canvas top-left origin; upload with the recorded flipY and colorSpace (cs).',
      'Conventions in asaot3d: sampler v=1 is first bitmap row (R149 memory) - shaders/mesh UVs must apply explicit v mapping from recorded flipY/rowOrder rather than assuming.',
    ],
    conventions: {
      threeConstants: { NearestFilter: 1003, LinearFilter: 1006, NearestMipmapLinearFilter: 1004, LinearMipmapNearestFilter: 1005, LinearMipmapLinearFilter: 1008, RepeatWrapping: 1000, ClampToEdgeWrapping: 1001, MirroredRepeatWrapping: 33648, RGBAFormat: 1023, RedFormat: 1028, RGFormat: 1030, UnsignedByteType: 1009, HalfFloatType: 1016, FloatType: 1015 },
      surfaceTileUvNote: 'ground surface tiles are sampled with world-space tiling (tileMeters), flipY=false native rows, wrap RepeatWrapping (check wrapS per alias entry)',
    },
    fnvVerification: { localFnv, referenceHashes: browserInfo },
    aliases,
    remainingCatalogIds: internalIds.map((id) => ({ catalogId: id, w: byId[id].w, h: byId[id].h, depth: byId[id].depth, kind: byId[id].kind, fmt: byId[id].fmt, type: byId[id].type, file: byId[id].file, sha256: byId[id].sha256, owners: (byId[id].owners || []).slice(0, 3), note: 'Unaliased catalog texture (kernel/detail/auxiliary); full metadata in catalog.json' })),
  };

  // Validate all aliased files exist and sha256 matches manifest entries
  const crypto = require('crypto');
  for (const a of Object.values(aliases)) {
    const abs = path.join(R, a.file);
    if (!fs.existsSync(abs)) throw new Error('alias file missing: ' + a.file);
    const sha = crypto.createHash('sha256').update(fs.readFileSync(abs)).digest('hex');
    if (sha !== a.sha256) throw new Error('alias sha mismatch: ' + a.catalogId);
  }

  fs.writeFileSync(path.join(texDir, 'aliases.json'), JSON.stringify(outDoc, null, 2) + '\n', 'utf8');
  const appTexDir = path.join(appV2Dir, 'tex');
  fs.mkdirSync(appTexDir, { recursive: true });
  fs.writeFileSync(path.join(appTexDir, 'aliases.json'), JSON.stringify(outDoc, null, 2) + '\n', 'utf8');

  // Register in manifest-v2.json
  const mfPath = path.join(v2Dir, 'manifest-v2.json');
  const mf = JSON.parse(fs.readFileSync(mfPath, 'utf8'));
  mf.files = mf.files.filter((f) => f.file !== 'assets/nyc/v2/tex/aliases.json');
  const aBuf = fs.readFileSync(path.join(texDir, 'aliases.json'));
  mf.files.push({
    file: 'assets/nyc/v2/tex/aliases.json',
    kind: 'json',
    bytes: aBuf.length,
    sha256: crypto.createHash('sha256').update(aBuf).digest('hex'),
    note: 'Semantic texture alias table mapping stable material names to catalog entries + UV/format/mip rules.',
  });
  mf.texAliases = 'assets/nyc/v2/tex/aliases.json';
  fs.writeFileSync(mfPath, JSON.stringify(mf, null, 2) + '\n', 'utf8');
  fs.writeFileSync(path.join(appV2Dir, 'manifest-v2.json'), fs.readFileSync(mfPath), 'utf8');

  console.log('ALIASES_OK count=' + Object.keys(aliases).length + ' remainingCatalogIds=' + internalIds.join(','));
})().catch((e) => { console.error(e); process.exit(1); });
