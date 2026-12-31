'use strict';
// SUPERSEDED early 13-texture probe; kept for provenance only. Use bake-all-textures.cjs + build-tex-aliases.cjs (31 textures, tex/aliases.json).
// Batch 33 addendum: label the 13 static textures (tex0..tex12) with their owning materials,
// sampler parameters and exported UV-rect/tiling tables so AS3 shaders reference named assets.
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { startAbServer } = require('./ab-server.cjs');
const { launchChrome } = require('./cdp.cjs');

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
      await new Promise((r) => setTimeout(r, 500));
    }
    const out = await ch.eval(`(async () => {
      const ab = window.__ab;
      const seen = new Map(), visited = new Set();
      const SKIP = new Set(['matrixWorld', 'matrix', 'projectionMatrix', 'matrixWorldInverse', 'position', 'normal', 'uv', 'parent', 'children']);
      function walk(v, depth, pathStr, owners) {
        if (!v || typeof v !== 'object' || visited.has(v) || depth > 20) return;
        if (v.isTexture) {
          if (!seen.has(v.uuid)) seen.set(v.uuid, { t: v, owners: [] });
          const o = seen.get(v.uuid);
          if (o.owners.length < 12 && !o.owners.includes(pathStr)) o.owners.push(pathStr);
          return;
        }
        if (v.isNode || v.isMaterial || v.constructor === Object || Array.isArray(v)) {
          if (v.isObject3D || v.isRenderer) return;
          visited.add(v);
          const keys = Object.keys(v);
          if (keys.length > 300) return;
          for (const k of keys) {
            if (SKIP.has(k) || k === 'renderer' || k === 'builder') continue;
            let val; try { val = v[k]; } catch (e) { continue; }
            if (val && typeof val === 'object') walk(val, depth + 1, pathStr + '.' + k, owners);
          }
        }
      }
      let meshIdx = 0;
      ab.scene.traverse((o) => {
        if (!o.material) return;
        meshIdx++;
        const ms = Array.isArray(o.material) ? o.material : [o.material];
        ms.forEach((m, mi) => {
          const mname = (m.name || m.type || 'mat') + '@' + (o.name || o.type || ('mesh' + meshIdx));
          walk(m, 0, mname + (ms.length > 1 ? '[' + mi + ']' : ''), null);
        });
      });
      function fnv1a(bytes) {
        let h = 0x811c9dc5;
        for (let i = 0; i < bytes.length; i++) { h ^= bytes[i]; h = Math.imul(h, 0x01000193); }
        return (h >>> 0).toString(16).padStart(8, '0');
      }
      const list = [];
      for (const { t, owners } of seen.values()) {
        if (t.isRenderTargetTexture || t.isFramebufferTexture) continue;
        const im = t.image;
        if (!im) continue;
        const kind = t.isData3DTexture ? 'Data3D' : t.isDataTexture ? 'Data' : t.isDataArrayTexture ? 'DataArray' : (im instanceof HTMLCanvasElement ? 'Canvas' : 'Bitmap');
        if (kind === 'Data3D' || kind === 'DataArray') continue;
        const w = im.width || 0, hh = im.height || 0;
        if (!w || !hh) continue;
        const hash = kind === 'Canvas'
          ? (() => { const c = document.createElement('canvas'); c.width = 16; c.height = 16; const x = c.getContext('2d'); x.drawImage(im, 0, 0, 16, 16); return fnv1a(x.getImageData(0, 0, 16, 16).data) + '-' + w + 'x' + hh; })()
          : (kind === 'Bitmap' ? (w + 'x' + hh + '-people') : fnv1a(new Uint8Array(im.data.buffer, im.data.byteOffset, im.data.byteLength)) + '-' + w + 'x' + hh);
        list.push({ uuid: t.uuid, hash, name: t.name || '', kind, w, h: hh, colorSpace: t.colorSpace, flipY: t.flipY,
          wrapS: t.wrapS, wrapT: t.wrapT, minFilter: t.minFilter, magFilter: t.magFilter,
          repeat: t.repeat ? [t.repeat.x, t.repeat.y] : [1, 1], offset: t.offset ? [t.offset.x, t.offset.y] : [0, 0],
          owners: owners.slice(0, 8) });
      }
      list.sort((a, b) => a.hash.localeCompare(b.hash));
      list.forEach((x, i) => { x.texId = 'tex' + i; });

      // Module-exported UV tables / atlas rect metadata (billboards, ground tiling, labels).
      const moduleHints = {};
      for (const mod of ['billboard-ads.js', 'ground-textures.js', 'tsl-materials.js']) {
        try {
          const m = await import('/js/' + mod);
          const info = { exports: Object.keys(m), tables: {} };
          for (const k of Object.keys(m)) {
            const v = m[k];
            if (typeof v === 'number' || typeof v === 'string') { info.tables[k] = v; continue; }
            if (!v || typeof v !== 'object') continue;
            if (Array.isArray(v) && v.length > 0 && v.length < 2000) {
              const s0 = JSON.stringify(v[0]);
              if (s0.length < 400) info.tables[k] = { length: v.length, sample: v.slice(0, 3) };
            } else if (!v.isTexture && !v.isNode && !v.isMaterial && v.constructor === Object && Object.keys(v).length < 400) {
              // small plain object: keep numeric/string entries, summarize arrays of rects
              const compact = {};
              for (const [kk, vv] of Object.entries(v)) {
                if (typeof vv === 'number' || typeof vv === 'string' || typeof vv === 'boolean') compact[kk] = vv;
                else if (Array.isArray(vv) && vv.length < 500) compact[kk + '_len'] = vv.length;
              }
              if (Object.keys(compact).length > 0) info.tables[k] = compact;
            }
          }
          moduleHints[mod] = info;
        } catch (e) { moduleHints[mod] = { error: String(e && e.message || e) }; }
      }
      return { textures: list, moduleHints };
    })()`, 120000);

    fs.mkdirSync(path.join(OUT_REPO, 'tex'), { recursive: true });
    const rel = 'assets/nyc/v2/tex/identity.json';
    const buf = Buffer.from(JSON.stringify(out, null, 2) + '\n', 'utf8');
    for (const base of [OUT_REPO, OUT_APP]) fs.writeFileSync(path.join(base, 'tex', 'identity.json'), buf);

    for (const base of [OUT_REPO, OUT_APP]) {
      const mp = path.join(base, 'manifest-v2.json');
      const m = JSON.parse(fs.readFileSync(mp, 'utf8'));
      m.files = (m.files || []).filter((f) => f.file !== rel);
      m.files.push({ file: rel, kind: 'tex-identity-json', bytes: buf.length, sha256: sha256(buf), stage: 'baked' });
      m.texIdentity = rel;
      fs.writeFileSync(mp, JSON.stringify(m, null, 2) + '\n');
      const bp = path.join(base, 'baked-manifest.json');
      const bm = JSON.parse(fs.readFileSync(bp, 'utf8'));
      bm.files = (bm.files || []).filter((f) => f.file !== rel);
      bm.files.push({ file: rel, kind: 'tex-identity-json', bytes: buf.length, sha256: sha256(buf), stage: 'baked' });
      fs.writeFileSync(bp, JSON.stringify(bm, null, 2) + '\n');
    }
    console.log('tex/identity.json written (' + buf.length + ' B)');
    for (const t of out.textures) {
      console.log(`${t.texId} [${t.hash.slice(0, 8)}] ${t.kind} ${t.w}x${t.h} name="${t.name}" owners=${t.owners.slice(0, 3).join(' | ').slice(0, 180)}`);
    }
    for (const [mod, info] of Object.entries(out.moduleHints)) {
      console.log('module ' + mod + ' exports: ' + (info.exports || []).join(', '));
    }
  } finally {
    await ch.close();
    await srv.close();
  }
}
run().catch((e) => { console.error(e); process.exit(1); });
