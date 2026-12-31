'use strict';
// SUPERSEDED early 13-texture probe; kept for provenance only. Use bake-all-textures.cjs + build-tex-aliases.cjs (31 textures, tex/aliases.json).
// Offline asset baker for nyc-m36 roadmap v2 (batch 33). Runs the pinned reference
// (slop-newyork@3c90d3d, three r188 WebGPU) in headless Chrome and exports:
//   1. Prefiltered environment IBL (16 roughness slices from reference PMREM) -> RGBA16F atlas
//   2. Sky HDR 6-face cube maps per time preset (SkyMesh + clouds + twilight glow) -> RGBA16F
//   3. City height map (4m cells, R16F), per-preset distant-shade map (from reference sweepShade),
//      and static per-channel screen-light irradiance volumes
//   4. All non-runtime-render-target textures referenced by scene materials / TSL node graphs
//      (CanvasTexture -> lossless PNG; DataTexture -> raw bytes + mip metadata; people.webp ->
//       non-premultiplied RGBA8 via WebGL2 readPixels)
// All outputs go to assets/nyc/v2/{env,light,tex}/ (repo) and are staged to
// apps/nyc-m36/assets/nyc/v2/ for native app:/ loading, then recorded in manifest-v2.json.
const fs = require('fs');
const path = require('path');
const zlib = require('zlib');
const crypto = require('crypto');
const { startAbServer } = require('./ab-server.cjs');
const { launchChrome, sleep } = require('./cdp.cjs');
const { encodePng } = require('./ab-metrics.cjs');

const REPO = path.resolve(__dirname, '../..');
const REF_DIR = process.env.NYC_REF_DIR || path.join(REPO, 'temp', 'refnew', 'slop-3c90d3d');
const OUT_REPO = path.join(REPO, 'assets', 'nyc', 'v2');
const OUT_APP = path.join(REPO, 'apps', 'nyc-m36', 'assets', 'nyc', 'v2');
const sha256 = (b) => crypto.createHash('sha256').update(b).digest('hex');

function writeOut(rel, buf, kind, extra = {}) {
  const a = path.join(OUT_REPO, rel);
  const b = path.join(OUT_APP, rel);
  fs.mkdirSync(path.dirname(a), { recursive: true });
  fs.mkdirSync(path.dirname(b), { recursive: true });
  fs.writeFileSync(a, buf);
  fs.writeFileSync(b, buf);
  return { file: 'assets/nyc/v2/' + rel.replace(/\\/g, '/'), kind, bytes: buf.length, sha256: sha256(buf), stage: 'baked', ...extra };
}

const BROWSER_BAKER = `
window.__bakerInstall = () => {
  const ab = window.__ab;
  const h = ab.__internals.h;
  const T = ab.THREE;
  const cache = {};

  function b64FromBytes(u8) {
    let s = '';
    const CH = 0x8000;
    for (let i = 0; i < u8.length; i += CH) s += String.fromCharCode.apply(null, u8.subarray(i, i + CH));
    return btoa(s);
  }
  function bytesFromB64(s) {
    const bin = atob(s);
    const out = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
    return out;
  }
  function storeBlob(name, u8) {
    cache[name] = u8;
    return u8.length;
  }
  function fnv1a(bytes) {
    let h = 0x811c9dc5;
    for (let i = 0; i < bytes.length; i++) { h ^= bytes[i]; h = Math.imul(h, 0x01000193); }
    return (h >>> 0).toString(16).padStart(8, '0');
  }

  // Direction mapping contract for IBL equirect slices (shared with GLSL later):
  //   u = theta/(2*PI) + 0.5 where theta = atan(d.z, d.x)   (u in 0..1 wraps 2PI)
  //   t = acos(clamp(d.y,-1,1)) / PI                        (t = 0 at zenith, 1 at nadir)
  // Texture pixels: row 0 of stored byte array corresponds to t in (0, 1/128) near top.
  // When readRenderTargetPixelsAsync returns bottom-up rows (row 0 = quad v=0), our
  // bake quad computes vQuad = 1 - t so quad v=1 is zenith -> readback row 0 (vQuad=0) has t=PI (nadir).
  // Therefore we REVERSE rows once after readback so stored row 0 = zenith (t=0). Clean & explicit.
  function makeFullscreenMat(colorNode) {
    const m = new T.NodeMaterial();
    m.depthTest = false; m.depthWrite = false;
    m.colorNode = colorNode;
    return m;
  }
  function makeQuadMesh(mat) {
    if (T.QuadMesh) return new T.QuadMesh(mat);
    const geo = new T.PlaneGeometry(2, 2);
    const mesh = new T.Mesh(geo, mat);
    return mesh;
  }

  return {
    cache,
    async bakeIbl(preset) {
      const tsl = await import('three/tsl');
      const r = h.renderer, ls = h.lightingSystem;
      ls.applyPreset(preset, true);
      const envTex = ls.envRenderTarget.texture;
      const TW = 256, TH = 128, SLICES = 16, COLS = 4, ROWS = 4;
      const outW = TW * COLS, outH = TH * ROWS; // 1024 x 512
      const atlas = new Uint16Array(outW * outH * 4);
      const rt = new T.RenderTarget(TW, TH, { type: T.FloatType, format: T.RGBAFormat, depthBuffer: false });
      const cam = new T.OrthographicCamera(-1, 1, 1, -1, 0, 1);
      let mat = null, quad = null;
      for (let k = 0; k < SLICES; k++) {
        const rough = k / (SLICES - 1);
        // quad v: v=1 at top -> t = 1 - vQuad so t=0 (zenith) at top of quad
        const uNode = tsl.uv().x;
        const vQuad = tsl.uv().y;
        const theta = uNode.sub(0.5).mul(Math.PI * 2);
        const tPolar = tsl.float(1).sub(vQuad).mul(Math.PI); // t parameter 0..PI (0 zenith)
        // direction: t parameter -> elevation angle from zenith = tPolar:
        const sinP = tsl.sin(tPolar), cosP = tsl.cos(tPolar);
        const dir = tsl.vec3(sinP.mul(tsl.cos(theta)), cosP, sinP.mul(tsl.sin(theta)));
        const col = tsl.pmremTexture(envTex, dir, tsl.float(rough)).rgb;
        if (!mat) { mat = makeFullscreenMat(tsl.vec4(col, 1)); quad = makeQuadMesh(mat); }
        else { mat.colorNode = tsl.vec4(col, 1); mat.needsUpdate = true; }
        const prevTarget = r.getRenderTarget();
        r.setRenderTarget(rt);
        r.render(quad, cam);
        r.setRenderTarget(prevTarget);
        const px = await r.readRenderTargetPixelsAsync(rt, 0, 0, TW, TH);
        // px row 0 = quad v=0 (bottom = nadir). Reverse rows -> row 0 = zenith.
        const halfRow = new Uint16Array(TW * 4);
        const tx = (k % COLS) * TW, ty = Math.floor(k / COLS) * TH;
        for (let y = 0; y < TH; y++) {
          const srcY = (TH - 1 - y);
          for (let x = 0; x < TW; x++) {
            const si = (srcY * TW + x) * 4;
            const di = ((ty + y) * outW + (tx + x)) * 4;
            for (let c = 0; c < 4; c++) {
              const v = px[si + c];
              atlas[di + c] = T.DataUtils.toHalfFloat(Number.isFinite(v) ? v : 0);
            }
          }
        }
      }
      // Free temporary GPU objects
      mat.dispose(); rt.dispose();
      const bytes = new Uint8Array(atlas.buffer, atlas.byteOffset, atlas.byteLength);
      const id = 'ibl-' + preset;
      storeBlob(id, bytes);
      return { blob: id, width: outW, height: outH, tileW: TW, tileH: TH, cols: COLS, rows: ROWS, slices: SLICES, format: 'rgba16f-le', byteLength: bytes.length, mapping: 'u=atan(d.z,d.x)/(2PI)+0.5; t=acos(clamp(d.y,-1,1))/PI (t=0 zenith=top row of tile)' };
    },
    pullBlob(id, offset, length) {
      const u8 = cache[id];
      const part = u8.subarray(offset, Math.min(u8.length, offset + length));
      return b64FromBytes(part);
    },
    releaseBlob(id) { delete cache[id]; },

    async bakeSky(preset, faceSize) {
      const r = h.renderer, ls = h.lightingSystem;
      ls.applyPreset(preset, true);
      const fsz = faceSize || 1024;
      const tmpScene = new T.Scene();
      const sky = ls.sky;
      const prevParent = sky.parent;
      tmpScene.add(sky);
      const cam = new T.PerspectiveCamera(90, 1, 0.1, 500000);
      cam.position.set(0, 0, 0);
      cam.up.set(0, 1, 0);
      // Explicit 6 faces with look direction and up vector; row 0 of stored face = TOP of rendered image.
      const specs = [
        { name: '+X', pos: [1, 0, 0], up: [0, -1, 0] },
        { name: '-X', pos: [-1, 0, 0], up: [0, -1, 0] },
        { name: '+Y', pos: [0, 1, 0], up: [0, 0, 1] },
        { name: '-Y', pos: [0, -1, 0], up: [0, 0, -1] },
        { name: '+Z', pos: [0, 0, 1], up: [0, -1, 0] },
        { name: '-Z', pos: [0, 0, -1], up: [0, -1, 0] },
      ];
      const perFace = new Float32Array(fsz * fsz * 4);
      const total = new Uint16Array(fsz * fsz * 6 * 4);
      const facesMeta = [];
      const rt = new T.RenderTarget(fsz, fsz, { type: T.FloatType, format: T.RGBAFormat, depthBuffer: true });
      for (let f = 0; f < 6; f++) {
        const s = specs[f];
        cam.position.set(0, 0, 0);
        cam.up.set(s.up[0], s.up[1], s.up[2]);
        cam.lookAt(s.pos[0], s.pos[1], s.pos[2]);
        cam.updateMatrixWorld(true);
        // Basis from matrixWorld: right = col0, up = col1, back = col2 -> forward = -back
        const e = cam.matrixWorld.elements;
        const right = [e[0], e[1], e[2]], upv = [e[4], e[5], e[6]], fwd = [-e[8], -e[9], -e[10]];
        r.setRenderTarget(rt);
        r.render(tmpScene, cam);
        r.setRenderTarget(null);
        const px = await r.readRenderTargetPixelsAsync(rt, 0, 0, fsz, fsz);
        // Reorder to row 0 = top (+up) by reversing rows of bottom-up readback
        const base = f * fsz * fsz * 4;
        for (let y = 0; y < fsz; y++) {
          const sy = fsz - 1 - y;
          for (let x = 0; x < fsz; x++) {
            const si = (sy * fsz + x) * 4, di = base + (y * fsz + x) * 4;
            for (let c = 0; c < 4; c++) {
              const v = px[si + c];
              total[di + c] = T.DataUtils.toHalfFloat(Number.isFinite(v) ? v : 0);
            }
          }
        }
        facesMeta.push({ index: f, name: s.name, fwd, right, up: upv });
      }
      // Put sky back into its original scene parent
      if (prevParent) prevParent.add(sky); else ls.scene.add(sky);
      rt.dispose();
      // Restore sky + main preset so subsequent baseline shots start clean
      ls.applyPreset('golden', true);
      const bytes = new Uint8Array(total.buffer, total.byteOffset, total.byteLength);
      const id = 'sky-' + preset;
      storeBlob(id, bytes);
      return { blob: id, faceSize: fsz, faces: 6, facesMeta, byteLength: bytes.length, format: 'rgba16f-le',
        mapping: 'for face f: dir_norm; dnd=fwd.dot(d); if dnd<=0 skip face; u=0.5*dot(d,right)/dnd+0.5; vRow=0.5-0.5*dot(d,up)/dnd (vRow=0 is stored row 0 = +up)' };
    },

    async bakeHeightAndShade() {
      const cl = await import('/js/city-light.js');
      const tslMats = await import('/js/tsl-materials.js');
      const r = h.renderer, ls = h.lightingSystem;
      const hm = h.heightMap;
      // R16F half-float height map (row j of data = z = minZ + (j+0.5)*cell)
      const hmHalf = new Uint16Array(hm.data.length);
      for (let i = 0; i < hm.data.length; i++) hmHalf[i] = hm.data[i] > 0 ? T.DataUtils.toHalfFloat(hm.data[i]) : 0;
      storeBlob('heightmap', new Uint8Array(hmHalf.buffer));

      const presets = {};
      for (const p of ['golden', 'midday', 'twilight', 'midnight']) {
        ls.applyPreset(p, true);
        const lightDir = ls.state.lightDir.clone();
        // Reference updateDistantShadows normalizes sun inside sweep? It passes state.lightDir as is (sunLight.position was copied lightDir).
        const out = new Uint16Array(hm.width * hm.depth);
        const gen = cl.sweepShade(hm, lightDir, out);
        while (!gen.next().done) {}
        // Convert half bits back to float32 values via fromHalfFloat -> f32 exact, then store float32 for easy upload
        const shadeF32 = new Float32Array(out.length);
        for (let i = 0; i < out.length; i++) shadeF32[i] = T.DataUtils.fromHalfFloat(out[i]);
        const id = 'shade-' + p;
        storeBlob(id, new Uint8Array(shadeF32.buffer));
        // Uniforms snapshot for this preset
        const cu = tslMats.cityUniforms;
        const cuPlain = {};
        for (const k of Object.keys(cu)) {
          const v = cu[k] && cu[k].value;
          if (v === undefined) continue;
          if (typeof v === 'number' || typeof v === 'boolean') cuPlain[k] = v;
          else if (v && typeof v.toArray === 'function') cuPlain[k] = v.toArray();
          else if (v && v.r !== undefined && v.g !== undefined) cuPlain[k] = [v.r, v.g, v.b];
        }
        presets[p] = {
          lightDir: lightDir.toArray(),
          sunColor: ls.sunLight.color.toArray(), sunIntensity: ls.sunLight.intensity,
          hemiSky: ls.hemiLight.color.toArray(), hemiGround: ls.hemiLight.groundColor.toArray(), hemiIntensity: ls.hemiLight.intensity,
          envIntensity: ls.scene.environmentIntensity,
          fogColor: ls.scene.fog.color.toArray(), fogDensity: ls.scene.fog.density,
          fogHeight: ls.uFogHeight.value,
          hazeSunColor: ls.uHazeSunColor.value.toArray(), hazeSunDir: ls.uHazeSunDir.value.toArray(),
          uSkyExposure: ls.uSkyExposure.value, uNightFactor: ls.uNightFactor.value,
          glowZenith: ls.uGlowZenith.value.toArray(), glowHorizon: ls.uGlowHorizon.value.toArray(),
          cityUniforms: cuPlain, shadeBlob: id
        };
      }
      ls.applyPreset('golden', true);
      return { heightMap: { width: hm.width, depth: hm.depth, minX: hm.minX, minZ: hm.minZ, cell: hm.cell }, presets };
    },

    // Static per-channel screen light cast vectors (port of createScreenLight's CPU loop verbatim).
    // Returns per-channel RGBA16F data in a 2D layout of (w * channels) x (h * d):
    //   texel (x + c*w, y + z*h) holds [dirX, dirY, dirZ, meanFlux] for channel c at cell (x,y,z).
    // Shader sums over channels c weighted by current screen channel RGB radiance (channelLight).
    async bakeScreenCast() {
      const map = h.heightMap, screens = h.screens, channels = 12;
      const CELL = 4, REACH = 110, MARGIN = 60, TOP = 80, PATCH = 9;
      const patches = [];
      for (const s of screens) {
        const right = s.corners[1].clone().sub(s.corners[0]), down = s.corners[2].clone().sub(s.corners[0]);
        const nx = Math.ceil(right.length() / PATCH), ny = Math.ceil(down.length() / PATCH);
        const area = right.length() * down.length() / (nx * ny);
        for (let i = 0; i < nx; i++) for (let j = 0; j < ny; j++) {
          const c = s.corners[0].clone().addScaledVector(right, (i + 0.5) / nx).addScaledVector(down, (j + 0.5) / ny);
          patches.push({ x: c.x, y: c.y, z: c.z, nx: s.normal.x, ny: s.normal.y, nz: s.normal.z, area, channel: s.channel });
        }
      }
      let minX = Infinity, minZ = Infinity, maxX = -Infinity, maxZ = -Infinity;
      for (const p of patches) { minX = Math.min(minX, p.x); maxX = Math.max(maxX, p.x); minZ = Math.min(minZ, p.z); maxZ = Math.max(maxZ, p.z); }
      const min = [minX - MARGIN, 0, minZ - MARGIN];
      const w = Math.ceil((maxX + MARGIN - min[0]) / CELL), d = Math.ceil((maxZ + MARGIN - min[2]) / CELL), hgt = Math.ceil(TOP / CELL);
      const stride = channels * 4;
      const light = new Float32Array(w * hgt * d * stride);
      const inside = new Uint8Array(w * hgt * d);
      for (let k = 0; k < d; k++) for (let i = 0; i < w; i++) {
        const x = min[0] + (i + 0.5) * CELL, z = min[2] + (k + 0.5) * CELL;
        const top = map.at(x, z);
        const near = patches.filter((p) => (p.x - x) * p.nx + (p.z - z) * p.nz < 0 && (p.x - x) ** 2 + (p.z - z) ** 2 < REACH ** 2);
        for (let j = 0; j < hgt; j++) {
          const y = (j + 0.5) * CELL, cell = i + w * (j + hgt * k);
          if (y < top) { inside[cell] = 1; continue; }
          const o = cell * stride;
          for (const p of near) {
            const dx = p.x - x, dy = p.y - y, dz = p.z - z;
            const d2 = dx * dx + dy * dy + dz * dz, dist = Math.sqrt(d2);
            const facing = -(dx * p.nx + dy * p.ny + dz * p.nz) / dist;
            const flux = facing * p.area / (d2 + p.area / Math.PI) * (1 - (dist / REACH) ** 4);
            if (flux < 0.002) continue;
            const steps = Math.floor(dist / 6);
            let blocked = false;
            for (let s = 1; s < steps && !blocked; s++) { const t = s / steps; blocked = map.at(x + dx * t, z + dz * t) > y + dy * t; }
            if (blocked) continue;
            const a = flux * 0.25, b = flux * 0.5 / dist, c = o + p.channel * 4;
            light[c] += dx * b; light[c + 1] += dy * b; light[c + 2] += dz * b; light[c + 3] += a;
          }
        }
      }
      for (let k = 1; k < d - 1; k++) for (let j = 0; j < hgt; j++) for (let i = 1; i < w - 1; i++) {
        const cell = i + w * (j + hgt * k);
        if (!inside[cell]) continue;
        const open = [cell - 1, cell + 1, cell - w * hgt, cell + w * hgt].filter((n) => !inside[n]);
        for (const n of open) for (let c = 0; c < stride; c++) light[cell * stride + c] += light[n * stride + c] / open.length;
      }
      // Reference order inside cell z: index = i + w*(j + hgt*k) -> texel (i + c*w, j + k*hgt)
      const outW = w * channels, outH = hgt * d;
      const half = new Uint16Array(outW * outH * 4);
      for (let k = 0; k < d; k++) for (let j = 0; j < hgt; j++) for (let i = 0; i < w; i++) {
        const cell = i + w * (j + hgt * k);
        for (let c = 0; c < channels; c++) {
          const src = cell * stride + c * 4, dst = (j + k * hgt) * outW + (i + c * w);
          for (let q = 0; q < 4; q++) half[dst * 4 + q] = T.DataUtils.toHalfFloat(light[src + q]);
        }
      }
      const bytes = new Uint8Array(half.buffer);
      storeBlob('screencast', bytes);
      // Also export channelLight radiance values at elapsed=0 for batch 40: evaluate TSL node via renderer? Skip here; shader uses live channel uniforms in batch 40.
      return { blob: 'screencast', cell: CELL, w, h: hgt, d, channels, outW, outH, min, size: [w * CELL, hgt * CELL, d * CELL], byteLength: bytes.length, mapping: 'texel (x + c*w, y + z*h) = [dirX,dirY,dirZ,mean] for channel c (premultiplied later by channel RGB)' };
    },

    listStaticTextures() {
      const seen = new Map(), visited = new Set();
      const SKIP = new Set(['matrixWorld', 'matrix', 'projectionMatrix', 'matrixWorldInverse', 'position', 'normal', 'uv', 'parent', 'children']);
      function walk(v, depth) {
        if (!v || typeof v !== 'object' || visited.has(v) || depth > 28) return;
        if (v.isTexture) { if (!seen.has(v.uuid)) seen.set(v.uuid, v); return; }
        if (v.isNode || v.isMaterial || v.constructor === Object || Array.isArray(v)) {
          if (v.isObject3D || v.isRenderer) return;
          visited.add(v);
          const keys = Object.keys(v);
          if (keys.length > 300) return;
          for (const k of keys) {
            if (SKIP.has(k) || k === 'renderer' || k === 'builder') continue;
            let val; try { val = v[k]; } catch (e) { continue; }
            if (val && typeof val === 'object') walk(val, depth + 1);
          }
        }
      }
      ab.scene.traverse((o) => {
        if (!o.material) return;
        const ms = Array.isArray(o.material) ? o.material : [o.material];
        for (const m of ms) walk(m, 0);
      });
      const list = [];
      const keep = new Map();
      for (const [uuid, t] of seen) {
        if (t.isRenderTargetTexture || t.isFramebufferTexture) continue;
        const im = t.image;
        if (!im) continue;
        const kind = t.isData3DTexture ? 'Data3D' : t.isDataTexture ? 'Data' : t.isDataArrayTexture ? 'DataArray' : (im instanceof HTMLCanvasElement ? 'Canvas' : 'Bitmap');
        if (kind === 'Data3D' || kind === 'DataArray') continue; // runtime volumes (light/shadow) - handled by shaders
        const w = im.width || 0, hh = im.height || 0;
        if (!w || !hh) continue;
        const hash = kind === 'Canvas'
          ? (() => { const c = document.createElement('canvas'); c.width = 16; c.height = 16; const x = c.getContext('2d'); x.drawImage(im, 0, 0, 16, 16); return fnv1a(x.getImageData(0, 0, 16, 16).data) + '-' + w + 'x' + hh; })()
          : (kind === 'Bitmap' ? (w + 'x' + hh + '-people') : fnv1a(new Uint8Array(im.data.buffer, im.data.byteOffset, im.data.byteLength)) + '-' + w + 'x' + hh);
        list.push({ uuid, kind, hash, w, h: hh, format: t.format, type: t.type, colorSpace: t.colorSpace, flipY: t.flipY,
          wrapS: t.wrapS, wrapT: t.wrapT, minFilter: t.minFilter, magFilter: t.magFilter,
          mips: Array.isArray(t.mipmaps) ? t.mipmaps.map((m) => ({ w: m.width, h: m.height, byteLength: m.data.byteLength })) : null,
          dataByteOffset: im.data ? (im.data.byteOffset || 0) : 0, dataByteLength: im.data ? im.data.byteLength : 0, dataCtor: im.data ? im.data.constructor.name : null,
          channel: t.channel || 0, name: t.name || '' });
        keep.set(uuid, t);
      }
      // Assign deterministic order sorted by hash
      list.sort((a, b) => a.hash.localeCompare(b.hash));
      cache.__texRefs = keep;
      return list.map((x, i) => ({ ...x, texId: 'tex' + i }));
    },

    async exportTexturePixels(uuid, kind) {
      // Look up texture across scene & graph again (fresh map)
      const visited = new Set(); let found = null;
      function walk(v, depth) {
        if (found || !v || typeof v !== 'object' || visited.has(v) || depth > 28) return;
        if (v.isTexture) { if (v.uuid === uuid) found = v; return; }
        if (v.isNode || v.isMaterial || v.constructor === Object || Array.isArray(v)) {
          if (v.isObject3D || v.isRenderer) return;
          visited.add(v);
          for (const k of Object.keys(v)) { if (k === 'parent' || k === 'children') continue; let val; try { val = v[k]; } catch (e) { continue; } if (val && typeof val === 'object') walk(val, depth + 1); }
        }
      }
      ab.scene.traverse((o) => { if (!o.material || found) return; (Array.isArray(o.material) ? o.material : [o.material]).forEach((m) => walk(m, 0)); });
      if (!found) throw new Error('texture not found ' + uuid);
      const t = found, im = t.image;
      if (kind === 'Canvas') {
        // PNG data URL from canvas (lossless RGBA unpremultiplied encoding)
        return { mode: 'png-url', pngDataUrl: im.toDataURL('image/png') };
      }
      if (kind === 'Bitmap') {
        // Non-premultiplied RGBA8 via WebGL2 readPixels of a texture-backed FBO.
        // ImageBitmap drawn to texImage2D with UNPACK_PREMULTIPLY_ALPHA_WEBGL=false and
        // UNPACK_FLIP_Y_WEBGL=false -> texture row 0 = top of image. WebGL FBO readPixels
        // reads bottom row first -> reverse rows so output row 0 = TOP of image (row0='top').
        const w = im.width, hh = im.height;
        const glc = document.createElement('canvas'); glc.width = 4; glc.height = 4;
        const gl = glc.getContext('webgl2');
        if (!gl) throw new Error('no webgl2 for non-premult decode');
        gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false);
        gl.pixelStorei(gl.UNPACK_COLORSPACE_CONVERSION_WEBGL, gl.NONE);
        gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false);
        const tx = gl.createTexture(); gl.bindTexture(gl.TEXTURE_2D, tx);
        gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, im);
        const fbo = gl.createFramebuffer(); gl.bindFramebuffer(gl.FRAMEBUFFER, fbo);
        gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, tx, 0);
        const raw = new Uint8Array(w * hh * 4);
        // read into temp and flip rows
        gl.readPixels(0, 0, w, hh, gl.RGBA, gl.UNSIGNED_BYTE, raw);
        const out = new Uint8Array(w * hh * 4), rowBytes = w * 4;
        for (let y = 0; y < hh; y++) out.set(raw.subarray((hh - 1 - y) * rowBytes, (hh - y) * rowBytes), y * rowBytes);
        storeBlob('texbmp', out);
        gl.bindFramebuffer(gl.FRAMEBUFFER, null);
        gl.deleteFramebuffer(fbo); gl.deleteTexture(tx);
        return { mode: 'blob', blob: 'texbmp', byteLength: out.length, rowOrder: 'row0-is-top-of-image' };
      }
      // DataTexture: concatenate image.data + optional mipmaps
      const parts = [];
      parts.push({ label: 'level0', bytes: new Uint8Array(im.data.buffer, im.data.byteOffset, im.data.byteLength) });
      if (Array.isArray(t.mipmaps)) for (let i = 0; i < t.mipmaps.length; i++) {
        const m = t.mipmaps[i]; if (m && m.data) parts.push({ label: 'mip' + i, w: m.width, h: m.height, bytes: new Uint8Array(m.data.buffer, m.data.byteOffset, m.data.byteLength) });
      }
      let totalLen = parts.reduce((s, p) => s + p.bytes.length, 0);
      const all = new Uint8Array(totalLen);
      let off = 0; for (const p of parts) { all.set(p.bytes, off); off += p.bytes.length; }
      storeBlob('texdata', all);
      return { mode: 'blob', blob: 'texdata', byteLength: all.length, levels: parts.map((p) => ({ label: p.label, w: p.w || im.width, h: p.h || im.height, bytes: p.bytes.length })), rowOrder: 'DataTexture native (flipY=' + t.flipY + ')' };
    }
  };
};
`;

async function pullBlobB64(ch, blobId, byteLength) {
  const parts = [];
  const CHUNK = 3 * 1024 * 1024; // base64 chars per pull (~4 MB raw)
  for (let off = 0; off < byteLength; off += (CHUNK * 3) / 4) {
    const rawBytes = Math.min(byteLength - off, (CHUNK * 3) / 4);
    const b64 = await ch.eval(`window.__baker.pullBlob(${JSON.stringify(blobId)}, ${off}, ${rawBytes})`);
    parts.push(Buffer.from(b64, 'base64'));
  }
  await ch.eval(`window.__baker.releaseBlob(${JSON.stringify(blobId)})`);
  return Buffer.concat(parts);
}

async function run() {
  const args = process.argv.slice(2);
  const stagesArg = (args[args.indexOf('--stages') + 1] || 'all');
  const stages = stagesArg === 'all' ? new Set(['ibl', 'sky', 'lightmaps', 'textures']) : new Set(stagesArg.split(','));
  const onlyTexIndex = args.includes('--tex-only') ? Number(args[args.indexOf('--tex-only') + 1]) : null;

  const srv = await startAbServer({ refDir: REF_DIR, cacheDir: path.join(REPO, 'temp', 'three-cdn-cache') });
  const ch = await launchChrome({ width: 1440, height: 900, headless: true });
  const t0 = Date.now();
  const bmPath = path.join(OUT_REPO, 'baked-manifest.json');
  const prevBm = fs.existsSync(bmPath) ? JSON.parse(fs.readFileSync(bmPath, 'utf8')) : {};
  let bakedFiles = (prevBm.files || []).filter((f) => {
    const kindStage = f.kind || '';
    if (kindStage.startsWith('rgba16f-ibl') && stages.has('ibl')) return false;
    if (kindStage.startsWith('rgba16f-skycube') && stages.has('sky')) return false;
    if ((kindStage.startsWith('r16f-heightmap') || kindStage.startsWith('f32-shade') || kindStage.startsWith('rgba16f-screenlight')) && stages.has('lightmaps')) return false;
    if ((kindStage.startsWith('png-canvas-texture') || kindStage.startsWith('raw-texture-bytes')) && stages.has('textures') && onlyTexIndex === null) return false;
    return fs.existsSync(path.join(REPO, f.file));
  });
  const manifestExtra = { generatedAt: new Date().toISOString(), env: prevBm.env || {}, sky: prevBm.sky || {}, light: prevBm.light || {}, screenCast: prevBm.screenCast || null, textures: prevBm.textures || [] };
  if (stages.has('textures') && onlyTexIndex === null) manifestExtra.textures = [];
  try {
    await ch.send('Page.navigate', { url: srv.url + '/?msaa=0' });
    let ok = false;
    for (let i = 0; i < 120; i++) { await sleep(1000); if (await ch.eval('!!window.__ab').catch(() => false)) { ok = true; break; } }
    if (!ok) throw new Error('reference __ab never became ready');
    await sleep(2500);
    await ch.eval('window.__ab.prepare()');
    await ch.eval(BROWSER_BAKER + '\nwindow.__baker = window.__bakerInstall(); true;');
    console.log('[bake] page ready in ' + ((Date.now() - t0) / 1000).toFixed(1) + 's');

    if (stages.has('lightmaps')) {
      const info = await ch.eval('window.__baker.bakeHeightAndShade()', 180000);
      bakedFiles.push(writeOut('light/heightmap.r16f.z', zlib.deflateSync(await pullBlobB64(ch, 'heightmap', info.heightMap.width * info.heightMap.depth * 2), { level: 9 }), 'r16f-heightmap-zlib', { width: info.heightMap.width, height: info.heightMap.depth, minX: info.heightMap.minX, minZ: info.heightMap.minZ, cell: info.heightMap.cell, row0IsMinZ: true }));
      for (const p of Object.keys(info.presets)) {
        const raw = await pullBlobB64(ch, 'shade-' + p, info.heightMap.width * info.heightMap.depth * 4);
        bakedFiles.push(writeOut('light/shade-' + p + '.f32.z', zlib.deflateSync(raw, { level: 9 }), 'f32-shade-zlib', { preset: p, width: info.heightMap.width, height: info.heightMap.depth }));
        delete info.presets[p].shadeBlob;
      }
      manifestExtra.light = info;
      const cast = await ch.eval('window.__baker.bakeScreenCast()', 180000);
      const castRaw = await pullBlobB64(ch, 'screencast', cast.byteLength);
      delete cast.blob; delete cast.byteLength;
      bakedFiles.push(writeOut('light/screen-cast.rgba16f.z', zlib.deflateSync(castRaw, { level: 9 }), 'rgba16f-screenlight-cast-zlib', cast));
      manifestExtra.screenCast = { ...cast, file: 'assets/nyc/v2/light/screen-cast.rgba16f.z' };
      console.log('[bake] heightmap + 4 shade maps + screen-cast done (' + ((Date.now() - t0) / 1000).toFixed(1) + 's)');
    }

    if (stages.has('ibl')) {
      manifestExtra.env = {};
      for (const p of ['golden', 'midday', 'twilight', 'midnight']) {
        const r = await ch.eval(`window.__baker.bakeIbl(${JSON.stringify(p)})`, 180000);
        const raw = await pullBlobB64(ch, r.blob, r.byteLength);
        const f = writeOut('env/ibl-' + p + '.rgba16f.z', zlib.deflateSync(raw, { level: 9 }), 'rgba16f-ibl-atlas-zlib', { preset: p, width: r.width, height: r.height, tileW: r.tileW, tileH: r.tileH, cols: r.cols, rows: r.rows, slices: r.slices });
        delete f.note; bakedFiles.push(f);
        manifestExtra.env[p] = { ...f, mapping: r.mapping };
        console.log('[bake] IBL ' + p + ' compressed MB=' + (f.bytes / 1048576).toFixed(2));
      }
    }

    if (stages.has('sky')) {
      manifestExtra.sky = {};
      for (const p of ['golden', 'midday', 'twilight', 'midnight']) {
        const r = await ch.eval(`window.__baker.bakeSky(${JSON.stringify(p)}, 1024)`, 300000);
        const raw = await pullBlobB64(ch, r.blob, r.byteLength);
        const z = zlib.deflateSync(raw, { level: 6 }); // level 6 keeps time modest on 200 MB raw
        const f = writeOut('env/sky-' + p + '.rgba16f.z', z, 'rgba16f-skycube-6faces-zlib', { preset: p, faceSize: r.faceSize, faces: 6, facesMeta: r.facesMeta });
        bakedFiles.push(f);
        manifestExtra.sky[p] = { file: f.file, width: r.faceSize, height: r.faceSize * 6, faceSize: r.faceSize, bytes: f.bytes, mapping: r.mapping, facesMeta: r.facesMeta };
        console.log('[bake] Sky cube ' + p + ' compressed MB=' + (f.bytes / 1048576).toFixed(2) + ' (' + ((Date.now() - t0) / 1000).toFixed(1) + 's)');
      }
    }

    if (stages.has('textures')) {
      const list = await ch.eval('window.__baker.listStaticTextures()', 120000);
      fs.writeFileSync(path.join(REPO, 'temp', 'nyc-v2', 'texture-list.json'), JSON.stringify(list, null, 2));
      console.log('[bake] textures to export: ' + list.length);
      for (let idx = 0; idx < list.length; idx++) {
        if (onlyTexIndex !== null && idx !== onlyTexIndex) continue;
        const item = list[idx];
        const ex = await ch.eval(`window.__baker.exportTexturePixels(${JSON.stringify(item.uuid)}, ${JSON.stringify(item.kind)})`, 120000);
        if (ex.mode === 'png-url') {
          const b64 = ex.pngDataUrl.split(',')[1];
          const png = Buffer.from(b64, 'base64');
          const name = 'tex-' + item.texId + '-' + item.hash + '.png';
          const f = writeOut('tex/' + name, png, 'png-canvas-texture', { texId: item.texId, width: item.w, height: item.h, colorSpace: item.colorSpace, flipY: item.flipY, wrapS: item.wrapS, wrapT: item.wrapT, minFilter: item.minFilter, magFilter: item.magFilter, channel: item.channel });
          bakedFiles.push(f); manifestExtra.textures.push(f);
          console.log('[bake] ' + item.texId + ' ' + item.kind + ' ' + item.w + 'x' + item.h + ' PNG KB=' + Math.round(f.bytes / 1024));
        } else {
          const raw = await pullBlobB64(ch, ex.blob, ex.byteLength);
          // DataTexture raw RGBA bytes -> zlib .rgba8.z (or f16/bytes tagged by dataCtor)
          const ext = item.dataCtor === 'Uint16Array' ? '.u16' : (item.dataCtor === 'Float32Array' ? '.f32' : '.bytes');
          const name = 'tex-' + item.texId + '-' + item.hash + ext + '.z';
          const f = writeOut('tex/' + name, zlib.deflateSync(raw, { level: 9 }), 'raw-texture-bytes-zlib', { texId: item.texId, width: item.w, height: item.h, colorSpace: item.colorSpace, flipY: item.flipY, format: item.format, glType: item.type, dataCtor: item.dataCtor, levels: ex.levels || null, rowOrder: ex.rowOrder, wrapS: item.wrapS, wrapT: item.wrapT, minFilter: item.minFilter, magFilter: item.magFilter });
          bakedFiles.push(f); manifestExtra.textures.push(f);
          console.log('[bake] ' + item.texId + ' ' + item.kind + ' ' + item.w + 'x' + item.h + ' zKB=' + Math.round(f.bytes / 1024));
        }
      }
    }

    // Merge into manifest-v2.json and write baked-manifest.json alongside
    const byFile = new Map(bakedFiles.map((f) => [f.file, f]));
    for (const f of (stages.size ? bakedFiles : [])) byFile.set(f.file, f);
    bakedFiles = [...byFile.values()]; // (bakedFiles already filtered above + new pushed)
    manifestExtra.files = bakedFiles;
    fs.writeFileSync(path.join(OUT_REPO, 'baked-manifest.json'), JSON.stringify(manifestExtra, null, 2));
    fs.writeFileSync(path.join(OUT_APP, 'baked-manifest.json'), JSON.stringify(manifestExtra, null, 2));
    for (const dir of [OUT_REPO, OUT_APP]) {
      const mp = path.join(dir, 'manifest-v2.json');
      const m = JSON.parse(fs.readFileSync(mp, 'utf8'));
      m.files = (m.files || []).filter((f) => f.stage !== 'baked');
      m.files.push(...bakedFiles);
      fs.writeFileSync(mp, JSON.stringify(m, null, 2));
    }
    const totalBaked = bakedFiles.reduce((s, f) => s + f.bytes, 0);
    console.log('[bake] ALL DONE in ' + ((Date.now() - t0) / 1000).toFixed(1) + 's, baked files=' + bakedFiles.length + ' total ' + (totalBaked / 1048576).toFixed(2) + ' MB');
  } catch (e) {
    console.error('[bake] FAILED:', e);
    console.log('browser console tail:\n' + ch.consoleLines.slice(-30).join('\n'));
    process.exitCode = 1;
  } finally {
    await ch.close();
    await srv.close();
  }
}

if (require.main === module) run();
