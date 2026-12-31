'use strict';
// SUPERSEDED early 13-texture probe; kept for provenance only. Use bake-all-textures.cjs + build-tex-aliases.cjs (31 textures, tex/aliases.json).
// Export non-render-target DataArrayTextures (e.g. shop interior layer stack) for native/WebGL2 sampler2DArray.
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

async function run() {
  const srv = await startAbServer({ refDir: path.join(REPO, 'temp/refnew/slop-3c90d3d'), cacheDir: path.join(REPO, 'temp/three-cdn-cache') });
  const ch = await launchChrome({ width: 1440, height: 900 });
  try {
    await ch.send('Page.navigate', { url: srv.url + '/?msaa=0' });
    for (let i = 0; i < 300; i++) {
      if (await ch.eval('!!(window.__ab && window.__ab.scene)').catch(() => false)) break;
      await sleep(500);
    }
    await ch.eval(`(() => {
      const ab = window.__ab;
      const found = new Map(), visited = new Set();
      const SKIP = new Set(['matrixWorld', 'matrix', 'projectionMatrix', 'matrixWorldInverse', 'position', 'normal', 'uv', 'parent', 'children', 'renderer', 'builder']);
      function walk(v, depth, pathStr) {
        if (!v || typeof v !== 'object' || visited.has(v) || depth > 22) return;
        if (v.isDataArrayTexture) {
          if (!found.has(v.uuid)) found.set(v.uuid, { t: v, owners: [] });
          const o = found.get(v.uuid);
          if (o.owners.length < 8 && !o.owners.includes(pathStr)) o.owners.push(pathStr);
          return;
        }
        if (v.isNode || v.isMaterial || v.constructor === Object || Array.isArray(v)) {
          if (v.isObject3D || v.isRenderer) return;
          visited.add(v);
          const ks = Object.keys(v);
          if (ks.length > 300) return;
          for (const k of ks) {
            if (SKIP.has(k)) continue;
            let val; try { val = v[k]; } catch (e) { continue; }
            if (val && typeof val === 'object') walk(val, depth + 1, pathStr + '.' + k);
          }
        }
      }
      let mi = 0;
      ab.scene.traverse((o) => {
        if (!o.material) return;
        mi++;
        const ms = Array.isArray(o.material) ? o.material : [o.material];
        ms.forEach((m, k) => walk(m, 0, (m.name || m.type) + '@' + (o.name || o.type || 'mesh' + mi) + (ms.length > 1 ? '[' + k + ']' : '')));
      });
      function b64(u8) { let s = ''; for (let i = 0; i < u8.length; i += 0x8000) s += String.fromCharCode.apply(null, u8.subarray(i, i + 0x8000)); return btoa(s); }
      window.__arrList = [];
      const all = [];
      for (const { t, owners } of found.values()) {
        if (t.isRenderTargetTexture) continue;
        const im = t.image || {};
        const w = im.width || 0, h = im.height || 0, depth = im.depth || t.depth || 0;
        const bytes = im.data ? im.data.byteLength : 0;
        if (!w || !h || !depth || !bytes) continue;
        const rec = { w, h, depth, type: t.type, format: t.format, colorSpace: t.colorSpace, flipY: t.flipY,
          wrapS: t.wrapS, wrapT: t.wrapT, wrapR: t.wrapR, minFilter: t.minFilter, magFilter: t.magFilter,
          generateMipmaps: !!t.generateMipmaps, mipmapsCount: Array.isArray(t.mipmaps) ? t.mipmaps.length : 0,
          ctor: im.data.constructor.name, byteLength: bytes, owners };
        window.__arrList.push({ key: all.length, bytesU8: new Uint8Array(im.data.buffer, im.data.byteOffset, bytes) });
        all.push(rec);
      }
      window.__arrRecords = all;
      return all.map((r, i) => ({ ...r, bytesU8: undefined }));
    })()`, 60000).then(async (list) => {
      const written = [];
      for (let i = 0; i < list.length; i++) {
        const meta = list[i];
        const chunks = [];
        const total = meta.byteLength;
        const stepBytes = 3 * 1024 * 1024;
        for (let off = 0; off < total; off += stepBytes) {
          const b64s = await ch.eval(`(() => { const u8 = window.__arrList[${i}].bytesU8.subarray(${off}, ${Math.min(total, off + stepBytes)}); let s=''; for (let j=0;j<u8.length;j+=0x8000) s+=String.fromCharCode.apply(null,u8.subarray(j,j+0x8000)); return btoa(s); })()`);
          chunks.push(Buffer.from(b64s, 'base64'));
        }
        const raw = Buffer.concat(chunks);
        if (raw.length !== total) throw new Error('DataArray byte length mismatch for index ' + i);
        const rel = `tex/array-${meta.w}x${meta.h}x${meta.depth}-${i}.rgba.z`;
        const z = zlib.deflateSync(raw, { level: 9 });
        const entry = { file: 'assets/nyc/v2/' + rel, kind: 'data-array-rgba-zlib', bytes: z.length, rawBytes: raw.length, sha256: sha256(z), stage: 'baked', arrayIndex: i, ...meta };
        for (const base of [OUT_REPO, OUT_APP]) {
          const fp = path.join(base, rel);
          fs.mkdirSync(path.dirname(fp), { recursive: true });
          fs.writeFileSync(fp, z);
        }
        written.push(entry);
        console.log(`DataArray #${i} ${meta.w}x${meta.h}x${meta.depth} ${meta.ctor} cs=${meta.colorSpace} rawMB=${(raw.length / 1048576).toFixed(2)} zKB=${Math.round(z.length / 1024)} owners=${meta.owners.slice(0, 2).join(' | ').slice(0, 120)}`);
      }
      // Add canonical semantic names where identifiable (shop-interiors 512x256)
      const arrManifestRel = 'assets/nyc/v2/tex/data-arrays.json';
      const arrBuf = Buffer.from(JSON.stringify(written, null, 2) + '\n');
      for (const base of [OUT_REPO, OUT_APP]) fs.writeFileSync(path.join(base, 'tex', 'data-arrays.json'), arrBuf);

      for (const base of [OUT_REPO, OUT_APP]) {
        const mp = path.join(base, 'manifest-v2.json');
        const m = JSON.parse(fs.readFileSync(mp, 'utf8'));
        const newFiles = written.concat([{ file: arrManifestRel, kind: 'data-array-manifest-json', bytes: arrBuf.length, sha256: sha256(arrBuf), stage: 'baked' }]);
        const nf = new Set(newFiles.map((x) => x.file));
        m.files = (m.files || []).filter((f) => !nf.has(f.file));
        m.files.push(...newFiles);
        fs.writeFileSync(mp, JSON.stringify(m, null, 2) + '\n');
        const bp = path.join(base, 'baked-manifest.json');
        const bm = JSON.parse(fs.readFileSync(bp, 'utf8'));
        bm.files = (bm.files || []).filter((f) => !nf.has(f.file));
        bm.files.push(...newFiles);
        fs.writeFileSync(bp, JSON.stringify(bm, null, 2) + '\n');
      }
      console.log('DataArray export complete: ' + written.length + ' textures');
    });
  } finally {
    await ch.close();
    await srv.close();
  }
}
run().catch((e) => { console.error(e); process.exit(1); });
