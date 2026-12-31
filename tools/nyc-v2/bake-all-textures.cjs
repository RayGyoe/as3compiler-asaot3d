'use strict';
// Complete runtime texture catalog baker (batch 33 root-fix of partial scene-graph walk).
// Enumerates renderer._textures._tracked UNION scene-material graph traversal so TSL-internal
// textures (billboard sheets, label atlases, blade atlas, ribbons, shop-interior DataArrayTexture,
// borough zone texture, leaf normal atlas) are all captured, not just the shallow 13.
// Outputs to assets/nyc/v2/tex/all/ + tex/catalog.json + tex/module-data.json (mirrored to app staging).
const fs = require('fs');
const path = require('path');
const zlib = require('zlib');
const crypto = require('crypto');
const { startAbServer } = require('./ab-server.cjs');
const { launchChrome, sleep } = require('./cdp.cjs');

const REPO = path.resolve(__dirname, '../..');
const OUT_REPO = path.join(REPO, 'assets', 'nyc', 'v2');
const OUT_APP = path.join(REPO, 'apps', 'nyc-m36', 'assets', 'nyc', 'v2');
const sha256 = (b) => crypto.createHash('sha256').update(b).digest('hex');

function writeOut(rel, buf, kind, extra = {}) {
  for (const base of [OUT_REPO, OUT_APP]) {
    const p = path.join(base, rel);
    fs.mkdirSync(path.dirname(p), { recursive: true });
    fs.writeFileSync(p, buf);
  }
  return { file: 'assets/nyc/v2/' + rel.replace(/\\/g, '/'), kind, bytes: buf.length, sha256: sha256(buf), stage: 'baked', ...extra };
}

async function pullBlob(ch, blobId, byteLength) {
  const chunks = [];
  const step = 1024 * 1024; // 1 MB raw -> 1.33 MB base64 per CDP call (3 MB raw hung)
  for (let off = 0; off < byteLength; off += step) {
    const end = Math.min(byteLength, off + step);
    const b64 = await ch.eval(`(() => { const u8 = window.__catBlobs[${JSON.stringify(blobId)}].subarray(${off}, ${end}); let s=''; for (let i=0;i<u8.length;i+=0x8000) s+=String.fromCharCode.apply(null,u8.subarray(i,i+0x8000)); return btoa(s); })()`, 60000);
    chunks.push(Buffer.from(b64, 'base64'));
  }
  return Buffer.concat(chunks);
}

async function run() {
  const t0 = Date.now();
  const srv = await startAbServer({ refDir: path.join(REPO, 'temp/refnew/slop-3c90d3d'), cacheDir: path.join(REPO, 'temp/three-cdn-cache') });
  const ch = await launchChrome({ width: 1440, height: 900 });
  const entries = [];
  try {
    await ch.send('Page.navigate', { url: srv.url + '/?msaa=0' });
    for (let i = 0; i < 300; i++) {
      if (await ch.eval('!!(window.__ab && window.__ab.scene)').catch(() => false)) break;
      await sleep(500);
    }
    await ch.eval('window.__ab.prepare()', 60000);
    await ch.eval('window.__ab.renderFrames(8)', 180000);

    // Build catalog list in browser with owner meshes and full sampler params.
    const list = await ch.eval(`(() => {
      const ab = window.__ab;
      const ownersByUuid = new Map();
      // Per-material iterative walk (no global visited across materials so every owner mesh is credited).
      const SKIP = new Set(['matrixWorld', 'matrix', 'projectionMatrix', 'matrixWorldInverse', 'parent', 'children', 'renderer', 'builder']);
      function findInRoot(root, cb) {
        const vis = new Set(), st = [{ v: root, p: '', d: 0 }];
        while (st.length) {
          const { v, p, d } = st.pop();
          if (!v || typeof v !== 'object' || vis.has(v) || d > 60) continue;
          vis.add(v);
          if (v.isTexture) { cb(v, p); continue; }
          if (v.isVector3 || v.isVector2 || v.isVector4 || v.isColor || v.isMatrix3 || v.isMatrix4 || v.isQuaternion || v.isEuler || v.isPlane || v.isBox3 || ArrayBuffer.isView(v)) continue;
          if (v.isObject3D || v.isRenderer || v.isCamera) continue;
          const ks = Object.keys(v);
          if (ks.length > 600) continue;
          for (const k of ks) {
            if (SKIP.has(k)) continue;
            let val; try { val = v[k]; } catch (e) { continue; }
            if (val && typeof val === 'object') st.push({ v: val, p: p + '.' + k, d: d + 1 });
          }
        }
      }
      let mi = 0;
      ab.scene.traverse((o) => {
        if (!o.material) return;
        mi++;
        const mlabel = (o.name || o.type || 'Mesh') + '#' + mi;
        const ms = Array.isArray(o.material) ? o.material : [o.material];
        ms.forEach((m, idx) => {
          findInRoot(m, (t, p) => {
            if (!ownersByUuid.has(t.uuid)) ownersByUuid.set(t.uuid, new Set());
            const set = ownersByUuid.get(t.uuid);
            if (set.size < 10) set.add(mlabel + ':' + (m.name || m.type) + (p.split('.').slice(-3).join('.')));
          });
        });
      });
      // Include _tracked textures (union)
      const tracked = []; for (const w of (ab.renderer._textures._tracked || [])) { const x = (w && typeof w.deref === 'function') ? w.deref() : w; if (x && x.isTexture) tracked.push(x); }
      const allTex = new Map();
      for (const t of tracked) allTex.set(t.uuid, t);
      for (const t of ownersByUuid.keys()) {
        // also add any material-only texture by fetching from owner map via small walk
      }
      ab.scene.traverse((o) => {
        if (!o.material) return;
        const ms = Array.isArray(o.material) ? o.material : [o.material];
        ms.forEach((m) => findInRoot(m, (t) => allTex.set(t.uuid, t)));
      });

      const items = [];
      let skipped = { rt: 0, depth: 0, vol3d: 0, heightShadeR16: 0, nullImage: 0, cube: 0 };
      for (const t of allTex.values()) {
        if (t.isRenderTargetTexture || t.isFramebufferTexture) { skipped.rt++; continue; }
        if (t.isDepthTexture || t.format === 1026 || t.format === 1032) { skipped.depth++; continue; }
        if (t.isData3DTexture) { skipped.vol3d++; continue; }
        if (t.isCubeTexture) { skipped.cube++; continue; }
        const im = t.image;
        if (!im) { skipped.nullImage++; continue; }
        const w = im.width || 0, h = im.height || 0, depth = im.depth || t.depth || 0;
        if (!w || !h) { skipped.nullImage++; continue; }
        // Height map / distant shade R16F 1248x3501 already exported losslessly under light/.
        if (t.format === 1028 && t.type === 1016 && w === 1248 && h === 3501) { skipped.heightShadeR16++; continue; }
        const kind = t.isDataArrayTexture ? 'DataArray' : t.isDataTexture ? 'Data' : (im instanceof HTMLCanvasElement ? 'Canvas' : (typeof ImageBitmap !== 'undefined' && im instanceof ImageBitmap ? 'Bitmap' : 'Other'));
        if (kind === 'Other') { const ck = 'Other:' + (im && im.constructor && im.constructor.name); skipped[ck] = (skipped[ck] || 0) + 1; continue; }
        items.push({ uuid: t.uuid, kind, w, h, depth: depth || (kind === 'DataArray' ? 0 : undefined),
          fmt: t.format, type: t.type, cs: t.colorSpace, flipY: t.flipY,
          wrapS: t.wrapS, wrapT: t.wrapT, wrapR: t.wrapR, minFilter: t.minFilter, magFilter: t.magFilter,
          anisotropy: t.anisotropy, generateMipmaps: !!t.generateMipmaps, premultiplyAlpha: !!t.premultiplyAlpha,
          name: t.name || '', repeat: t.repeat ? [t.repeat.x, t.repeat.y] : [1, 1], offset: t.offset ? [t.offset.x, t.offset.y] : [0, 0],
          dataCtor: im.data ? im.data.constructor.name : null,
          dataByteLength: im.data ? im.data.byteLength : 0, bytesPerTexel: im.data && w && h ? (im.data.byteLength / (w * h * (im.depth || t.depth || 1))) : 0,
          mipsMeta: Array.isArray(t.mipmaps) ? t.mipmaps.map(m => ({ w: m.width, h: m.height, len: m.data ? m.data.byteLength : 0 })) : [],
          owners: Array.from(ownersByUuid.get(t.uuid) || []).slice(0, 6) });
      }
      // Stable deterministic order: kind, then dimensions, then uuid
      items.sort((a, b) => (a.kind + a.h + ':' + a.w + ':' + a.depth + ':' + a.uuid).localeCompare(b.kind + b.h + ':' + b.w + ':' + b.depth + ':' + b.uuid));
      items.forEach((it, i) => { it.id = 't' + String(i).padStart(2, '0'); });

      // Export helpers on window for per-item Node pull
      window.__catBlobs = {};
      window.__catExportOne = async (id) => {
        const it = items.find(x => x.id === id);
        const t = allTex.get(it.uuid), im = t.image;
        if (it.kind === 'Canvas') {
          const dataUrl = im.toDataURL('image/png');
          // Lossless verification: decode PNG and compare with getImageData
          const img = new Image();
          await new Promise((res, rej) => { img.onload = res; img.onerror = rej; img.src = dataUrl; });
          const c1 = document.createElement('canvas'); c1.width = im.width; c1.height = im.height;
          const x1 = c1.getContext('2d'); x1.drawImage(img, 0, 0);
          const got = x1.getImageData(0, 0, im.width, im.height).data;
          const ref = im.getContext('2d').getImageData(0, 0, im.width, im.height).data;
          let maxDiff = 0, diffCount = 0;
          for (let i = 0; i < ref.length; i++) { const d = Math.abs(ref[i] - got[i]); if (d > 0) { diffCount++; if (d > maxDiff) maxDiff = d; } }
          const bin = atob(dataUrl.split(',')[1]); const pb = new Uint8Array(bin.length); for (let i = 0; i < bin.length; i++) pb[i] = bin.charCodeAt(i); window.__catBlobs.png = pb;
          return { mode: 'png', blob: 'png', byteLength: pb.length, maxDiff, diffCount };
        }
        if (it.kind === 'Bitmap') {
          const w = it.w, hh = it.h;
          const glc = document.createElement('canvas'); glc.width = 4; glc.height = 4;
          const gl = glc.getContext('webgl2');
          gl.pixelStorei(gl.UNPACK_PREMULTIPLY_ALPHA_WEBGL, false);
          gl.pixelStorei(gl.UNPACK_COLORSPACE_CONVERSION_WEBGL, gl.NONE);
          gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, false);
          const tx = gl.createTexture(); gl.bindTexture(gl.TEXTURE_2D, tx);
          gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, im);
          const fbo = gl.createFramebuffer(); gl.bindFramebuffer(gl.FRAMEBUFFER, fbo);
          gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, tx, 0);
          const tmp = new Uint8Array(w * hh * 4), out = new Uint8Array(w * hh * 4), rb = w * 4;
          gl.readPixels(0, 0, w, hh, gl.RGBA, gl.UNSIGNED_BYTE, tmp);
          for (let y = 0; y < hh; y++) out.set(tmp.subarray((hh - 1 - y) * rb, (hh - y) * rb), y * rb);
          gl.bindFramebuffer(gl.FRAMEBUFFER, null);
          gl.deleteFramebuffer(fbo); gl.deleteTexture(tx);
          window.__catBlobs.bmp = out;
          let a0RgbNonZero = 0, alphaLt255NonZeroRgb = 0;
          for (let i = 0; i < out.length; i += 4) { if (out[i] + out[i+1] + out[i+2] > 0) { if (out[i+3] === 0) a0RgbNonZero++; if (out[i+3] < 255) alphaLt255NonZeroRgb++; } }
          return { mode: 'blob', blob: 'bmp', byteLength: out.length, a0RgbNonZero, alphaLt255NonZeroRgb, rowOrder: 'row0-is-top-of-image' };
        }
        if (it.kind === 'DataArray') {
          const all = new Uint8Array(im.data.buffer, im.data.byteOffset, im.data.byteLength);
          window.__catBlobs.arr = all;
          return { mode: 'blob', blob: 'arr', byteLength: all.length, rowOrder: 'DataArray layer-major native rows (flipY=' + t.flipY + ')' };
        }
        // DataTexture: image.data + t.mipmaps, and compute exact GPU mip chain byte offsets.
        const parts = [];
        parts.push({ label: 'image.data', bytes: new Uint8Array(im.data.buffer, im.data.byteOffset, im.data.byteLength) });
        if (Array.isArray(t.mipmaps)) for (let k = 0; k < t.mipmaps.length; k++) {
          const m = t.mipmaps[k]; if (m && m.data) parts.push({ label: 'mipmap[' + k + ']', bytes: new Uint8Array(m.data.buffer, m.data.byteOffset, m.data.byteLength), w: m.width, h: m.height });
        }
        const offsets = []; let off = 0;
        for (const p of parts) { offsets.push({ label: p.label, w: p.w || it.w, h: p.h || it.h, byteOffset: off, byteLength: p.bytes.length }); off += p.bytes.length; }
        let mipChain;
        if (!t.generateMipmaps && Array.isArray(t.mipmaps) && t.mipmaps.length > 0) {
          mipChain = offsets.slice(1).map((o, k) => ({ mipLevel: k, w: o.w, h: o.h, byteOffset: o.byteOffset, byteLength: o.byteLength }));
        } else {
          mipChain = [{ mipLevel: 0, w: it.w, h: it.h, byteOffset: 0, byteLength: parts[0].bytes.length }];
        }
        const all = new Uint8Array(off);
        let cur = 0; for (const p of parts) { all.set(p.bytes, cur); cur += p.bytes.length; }
        window.__catBlobs.dt = all;
        return { mode: 'blob', blob: 'dt', byteLength: all.length, parts: offsets, mipChain, rowOrder: 'DataTexture native rows (flipY=' + t.flipY + ')' };
      };

      return { items, skipped };
    })()`, 180000);

    console.log(`catalog candidates = ${list.items.length}, skipped = ${JSON.stringify(list.skipped)}`);
    fs.writeFileSync(path.join(REPO, "temp", "nyc-v2", "all-tex-candidates.json"), JSON.stringify(list, null, 2));
    for (const it of list.items) console.log("candidate " + it.id + " " + it.kind + " " + it.w + "x" + it.h + "x" + (it.depth||0) + " ctor=" + it.dataCtor + " name=" + it.name);
    for (let i = 0; i < list.items.length; i++) {
      const it = list.items[i];
      if (it.kind === "Bitmap") {
        const baseM = JSON.parse(fs.readFileSync(path.join(OUT_REPO, "manifest-v2.json"), "utf8"));
        const ex = (baseM.files || []).find(f => typeof f.file === "string" && f.file.includes("people.bytes.z"));
        if (!ex) throw new Error("canonical people Bitmap file not found in manifest-v2.json");
        const reuse = { ...ex, catalogId: it.id, name: it.name, w: it.w, h: it.h, depth: 0, kindLabel: "Bitmap", cs: it.cs, flipY: it.flipY, repeat: it.repeat, offset: it.offset, owners: it.owners, rowOrder: "row0-is-top-of-image" };
        entries.push(reuse);
        console.log("reused existing verified people Bitmap -> " + ex.file);
        continue;
      }
      console.log("exporting " + it.id + " ...");
      let r;
      try {
        r = await ch.eval(`window.__catExportOne(${JSON.stringify(it.id)})`, 45000);
      } catch (e) {
        console.log("export threw for " + it.id + ": " + e.message + "; probing main thread 1+1...");
        const alive = await ch.eval("1+1", 8000).then(v => "alive=" + v).catch(ee => "HUNG: " + ee.message);
        console.log("main thread probe: " + alive);
        console.log("page console tail: " + ch.consoleLines.slice(-15).join(" || "));
        throw e;
      }
      let f;
      try {
      const extra = { ...it, rowOrder: r.rowOrder || 'PNG canvas top-left origin (decode = canvas getImageData row0 top)' };
      if (it.uuid) delete extra.uuid; // keep uuid short only? keep uuid for cross-ref actually:
      extra.uuid = it.uuid;
      if (r.mode === 'png') {
        const png = await pullBlob(ch, r.blob, r.byteLength);
        extra.maxChannelDiffVsCanvas = r.maxDiff;
        extra.differingChannelCount = r.diffCount;
        f = writeOut(`tex/all/${it.id}-${it.kind}-${it.w}x${it.h}.png`, png, 'png-canvas-texture', extra);
      } else {
        const raw = await pullBlob(ch, r.blob, r.byteLength);
        if (raw.length !== r.byteLength) throw new Error('blob length mismatch on ' + it.id);
        extra.parts = r.parts || null;
        extra.mipChain = r.mipChain || null;
        if (r.a0RgbNonZero !== undefined) { extra.alpha0NonZeroRgbPixels = r.a0RgbNonZero; extra.alphaLt255NonZeroRgbPixels = r.alphaLt255NonZeroRgb; }
        const z = zlib.deflateSync(raw, { level: 9 });
        f = writeOut(`tex/all/${it.id}-${it.kind}-${it.w}x${it.h}${it.depth ? 'x' + it.depth : ''}.bytes.z`, z, it.kind === 'DataArray' ? 'data-array-zlib' : it.kind === 'Bitmap' ? 'bitmap-nonpremul-rgba-zlib' : 'data-texture-zlib', extra);
      }
      entries.push(f);
      } catch (itemErr) {
        fs.appendFileSync(path.join(REPO, "temp", "nyc-v2", "bake-item-error.log"), it.id + " FAILED: " + String(itemErr && itemErr.stack || itemErr) + "\n", "utf8");
        throw itemErr;
      }
      console.log(`[${i + 1}/${list.items.length}] ${it.id} ${it.kind} ${it.w}x${it.h}${it.depth ? 'x' + it.depth : ''} cs=${it.cs} outKB=${Math.round(f.bytes / 1024)}${r.maxDiff !== undefined ? ' maxDiff=' + r.maxDiff : ''} name="${it.name}" owners=${(it.owners || []).slice(0, 2).join(' | ').slice(0, 110)}`);
    }

    // Module data (UV/layout constants, storefront specs, spot placements, ground tiling sizes).
    const modData = await ch.eval(`(async () => {
      const clean = (v, depth) => {
        if (v == null || typeof v === 'number' || typeof v === 'string' || typeof v === 'boolean') return v;
        if (depth > 8) return undefined;
        if (v.isTexture || v.isNode || (typeof v === 'function')) return undefined;
        if (Array.isArray(v)) return v.map(x => clean(x, depth + 1)).filter(x => x !== undefined);
        if (typeof v === 'object' && v.constructor === Object) {
          const o = {}; for (const [k, val] of Object.entries(v)) { const c = clean(val, depth + 1); if (c !== undefined) o[k] = c; } return o;
        }
        if (v && typeof v === 'object' && v.isVector2) return [v.x, v.y];
        if (v && typeof v === 'object' && v.isVector3) return [v.x, v.y, v.z];
        return undefined;
      };
      const out = {};
      const ba = await import('/js/billboard-ads.js');
      out.billboardAds = { SPOTS: clean(ba.SPOTS, 0), SPOT_SECONDS: clean(ba.SPOT_SECONDS, 0) };
      const gt = await import('/js/ground-textures.js');
      out.groundTextures = { ASPHALT_TILE: clean(gt.ASPHALT_TILE, 0), CONCRETE_TILE: clean(gt.CONCRETE_TILE, 0), CRACK_RANGE: clean(gt.CRACK_RANGE, 0), CRACK_TILE: clean(gt.CRACK_TILE, 0), SLOPE_RANGE: clean(gt.SLOPE_RANGE, 0) };
      const tm = await import('/js/tsl-materials.js');
      out.STOREFRONTS = clean(tm.STOREFRONTS, 0);
      out.WALL_KINDS = clean(tm.WALL_KINDS, 0);
      return out;
    })()`, 120000);

    const entriesByFile = new Map(entries.map((e) => [e.file, e]));
    const catalogRel = 'assets/nyc/v2/tex/catalog.json';
    const moduleRel = 'assets/nyc/v2/tex/module-data.json';
    const catalogBuf = Buffer.from(JSON.stringify({ count: entries.length, skipped: list.skipped, textures: entries }, null, 2) + '\n', 'utf8');
    const moduleBuf = Buffer.from(JSON.stringify(modData, null, 2) + '\n', 'utf8');
    const catEntry = { file: catalogRel, kind: 'texture-catalog-json', bytes: catalogBuf.length, sha256: sha256(catalogBuf), stage: 'baked' };
    const modEntry = { file: moduleRel, kind: 'texture-module-data-json', bytes: moduleBuf.length, sha256: sha256(moduleBuf), stage: 'baked' };
    for (const base of [OUT_REPO, OUT_APP]) {
      fs.writeFileSync(path.join(base, 'tex', 'catalog.json'), catalogBuf);
      fs.writeFileSync(path.join(base, 'tex', 'module-data.json'), moduleBuf);
      const mp = path.join(base, 'manifest-v2.json');
      const m = JSON.parse(fs.readFileSync(mp, 'utf8'));
      const allNew = [...entries, catEntry, modEntry];
      const nf = new Set(allNew.map((x) => x.file));
      m.files = (m.files || []).filter((f) => !nf.has(f.file));
      m.files.push(...allNew);
      m.textureCatalog = catalogRel;
      m.textureModuleData = moduleRel;
      fs.writeFileSync(mp, JSON.stringify(m, null, 2) + '\n');
    }
    console.log(`ALL-TEXTURES DONE: ${entries.length} textures in ${((Date.now() - t0) / 1000).toFixed(1)}s`);
  } finally {
    await ch.close();
    await srv.close();
  }
}
run().catch((e) => { fs.writeSync(2, String((e && e.stack) || e) + "\n"); process.exitCode = 1; });
