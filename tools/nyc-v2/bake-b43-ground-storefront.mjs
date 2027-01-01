// Batch 43 offline texture packer: ground LEaN/crack tiles, storefront label PNG,
// 40-slice shop interior 2D atlas (8x5 cells, per-slice exact mip chain L=0..8),
// blade-sign atlas, ad lettering sheet, Central Park SDF maps t25/t26.
// Also evaluates reference billboard-ads.js letteringSheet() in headless Chrome to
// get exact measureText UV rects (t07 was baked in Chrome on this machine).
import fs from 'node:fs';
import zlib from 'node:zlib';
import { execFileSync } from 'node:child_process';

import path from 'node:path';
import { fileURLToPath } from 'node:url';
const REPO = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');
const TEXROOT = REPO + '/assets/nyc/v2/tex';
const TMP_OUT = REPO + '/temp/nyc-v2/b43-bake';
fs.mkdirSync(TMP_OUT, { recursive: true });
const ALIAS = JSON.parse(fs.readFileSync(TEXROOT + '/aliases.json', 'utf8'));
const AL = ALIAS.aliases || ALIAS;
const OUT_BINZ = TEXROOT + '/b43-ground-storefront.binz';

function readDataZ(key) {
  const entry = AL[key];
  if (!entry) throw new Error('missing alias ' + key);
  const p = REPO + '/' + entry.file;
  const comp = fs.readFileSync(p);
  const raw = zlib.inflateSync(comp);
  return { raw, w: entry.width, h: entry.height, entry };
}

function decodePng(path) {
  const b = fs.readFileSync(path);
  if (b.readUInt32BE(0) !== 0x89504e47) throw new Error('bad PNG sig');
  let pos = 8, w = 0, h = 0, ct = 0, bd = 0, interlace = 0;
  const idats = [];
  while (pos < b.length) {
    const len = b.readUInt32BE(pos);
    const type = b.toString('ascii', pos + 4, pos + 8);
    const data = b.subarray(pos + 8, pos + 8 + len);
    if (type === 'IHDR') {
      w = data.readUInt32BE(0); h = data.readUInt32BE(4);
      bd = data[8]; ct = data[9]; interlace = data[12];
    } else if (type === 'IDAT') idats.push(data);
    pos += 12 + len;
    if (type === 'IEND') break;
  }
  if (bd !== 8 || ct !== 6 || interlace !== 0) throw new Error(`unsupported PNG fmt bd=${bd} ct=${ct} il=${interlace}`);
  const raw = zlib.inflateSync(Buffer.concat(idats));
  const stride = w * 4;
  const out = Buffer.alloc(w * h * 4);
  for (let y = 0; y < h; y++) {
    const filter = raw[y * (stride + 1)];
    const rowIn = raw.subarray(y * (stride + 1) + 1, (y + 1) * (stride + 1));
    for (let x = 0; x < stride; x++) {
      const a = x >= 4 ? out[y * stride + x - 4] : 0;
      const u = y > 0 ? out[(y - 1) * stride + x] : 0;
      const c = (x >= 4 && y > 0) ? out[(y - 1) * stride + x - 4] : 0;
      let v = rowIn[x];
      if (filter === 1) v = (v + a) & 255;
      else if (filter === 2) v = (v + u) & 255;
      else if (filter === 3) v = (v + ((a + u) >> 1)) & 255;
      else if (filter === 4) {
        const p = a + u - c, pa = Math.abs(p - a), pb = Math.abs(p - u), pc = Math.abs(p - c);
        const pr = (pa <= pb && pa <= pc) ? a : (pb <= pc ? b : c);
        v = (v + pr) & 255;
      } else if (filter !== 0) throw new Error('bad PNG filter ' + filter);
      out[y * stride + x] = v;
    }
  }
  return { rgba: out, w, h };
}

function fnv1a(buf) {
  let h = 0x811c9dc5 >>> 0;
  for (let i = 0; i < buf.length; i++) {
    h ^= buf[i];
    h = Math.imul(h, 0x01000193) >>> 0;
  }
  return ('00000000' + h.toString(16)).slice(-8);
}

// 2x2 box downsample from one level buffer (w x h) to nw = max(1, w>>1), nh = max(1, h>>1)
function boxDownsample(src, w, h, nw, nh) {
  const dst = Buffer.alloc(nw * nh * 4);
  for (let y = 0; y < nh; y++) {
    const y0 = Math.min(y * 2, h - 1), y1 = Math.min(y * 2 + 1, h - 1);
    for (let x = 0; x < nw; x++) {
      const x0 = Math.min(x * 2, w - 1), x1 = Math.min(x * 2 + 1, w - 1);
      const i00 = (y0 * w + x0) * 4, i10 = (y0 * w + x1) * 4;
      const i01 = (y1 * w + x0) * 4, i11 = (y1 * w + x1) * 4;
      const o = (y * nw + x) * 4;
      for (let c = 0; c < 4; c++) {
        dst[o + c] = (src[i00 + c] + src[i10 + c] + src[i01 + c] + src[i11 + c] + 2) >> 2;
      }
    }
  }
  return dst;
}

function fullMipChain(rgba, w, h) {
  const levels = [{ w, h, data: rgba }];
  const count = Math.floor(Math.log2(Math.max(w, h))) + 1;
  while (levels.length < count) {
    const prev = levels[levels.length - 1];
    const nw = Math.max(1, prev.w >> 1), nh = Math.max(1, prev.h >> 1);
    levels.push({ w: nw, h: nh, data: boxDownsample(prev.data, prev.w, prev.h, nw, nh) });
  }
  return levels;
}

// Build 40-slice atlas (8 cols x 5 rows, 512x256 cells) with per-slice exact mips L=0..8.
function buildInteriorAtlas(raw) {
  const SW = 512, SH = 256, COLS = 8, ROWS = 5, MW = SW * COLS, MH = SH * ROWS;
  if (raw.length !== SW * SH * 40 * 4) throw new Error('t30 size mismatch ' + raw.length);
  const sliceLevels = []; // [slice][level] -> {w,h,data}
  for (let s = 0; s < 40; s++) {
    const base = Buffer.alloc(SW * SH * 4);
    raw.copy(base, 0, s * SW * SH * 4, (s + 1) * SW * SH * 4);
    const lv = [{ w: SW, h: SH, data: base }];
    for (let L = 1; L <= 8; L++) {
      const nw = SW >> L, nh = SH >> L;
      lv.push({ w: nw, h: nh, data: boxDownsample(lv[L - 1].data, lv[L - 1].w, lv[L - 1].h, nw, nh) });
    }
    sliceLevels.push(lv);
  }
  const atlas = [];
  for (let L = 0; L <= 8; L++) {
    const cw = SW >> L, ch = SH >> L;
    const aw = cw * COLS, ah = ch * ROWS;
    const out = Buffer.alloc(aw * ah * 4);
    for (let s = 0; s < 40; s++) {
      const col = s % COLS, row = Math.floor(s / COLS);
      const sl = sliceLevels[s][L].data;
      for (let y = 0; y < ch; y++) {
        const srcOff = y * cw * 4;
        const dstOff = ((row * ch + y) * aw + col * cw) * 4;
        sl.copy(out, dstOff, srcOff, srcOff + cw * 4);
      }
    }
    atlas.push({ w: aw, h: ah, data: out });
  }
  return { levels: atlas, w: MW, h: MH };
}

function packBinz(items) {
  const parts = [];
  const header = [];
  const nameBufs = items.map(it => Buffer.from(it.name, 'utf8'));
  // Fixed header size computed once (names + counts + mip descriptors)
  let headerBytes = 12;
  for (let i = 0; i < items.length; i++) {
    headerBytes += 4 + nameBufs[i].length + 12 + items[i].levels.length * 12;
  }
  const hbuf = Buffer.alloc(headerBytes);
  hbuf.write('B43TEX1\0', 0, 'ascii');
  hbuf.writeUInt32LE(items.length, 8);
  let off = 12;
  for (let i = 0; i < items.length; i++) {
    const it = items[i], nb = nameBufs[i];
    hbuf.writeUInt32LE(nb.length, off); off += 4;
    nb.copy(hbuf, off); off += nb.length;
    hbuf.writeUInt32LE(it.w, off); off += 4;
    hbuf.writeUInt32LE(it.h, off); off += 4;
    hbuf.writeUInt32LE(it.levels.length, off); off += 4;
    for (const lv of it.levels) {
      hbuf.writeUInt32LE(lv.w, off); off += 4;
      hbuf.writeUInt32LE(lv.h, off); off += 4;
      hbuf.writeUInt32LE(lv.data.length, off); off += 4;
      parts.push(lv.data);
    }
  }
  if (off !== headerBytes) throw new Error('header offset mismatch');
  const payload = Buffer.concat([hbuf, ...parts]);
  const comp = zlib.deflateSync(payload, { level: 9 });
  fs.writeFileSync(OUT_BINZ, comp);
  try { fs.copyFileSync(OUT_BINZ, OUT_BINZ.replace('/apps/nyc-m36/assets/', '/assets/')); } catch (e) { console.warn('root assets copy failed', e.message); }
  try { fs.copyFileSync(OUT_BINZ, OUT_BINZ.replace('/apps/nyc-m36/assets/', '/assets/')); } catch (e) { console.warn('root assets copy failed', e.message); }
  console.log('wrote', OUT_BINZ, 'compressed MB=', (comp.length / 1048576).toFixed(2), 'raw MB=', (payload.length / 1048576).toFixed(2));
}

// --- reference letteringSheet() in headless Chrome ---
function getLetteringPlaces() {
  const REF = REPO + '/temp/refnew/slop-3c90d3d/js/billboard-ads.js';
  const src = fs.readFileSync(REF, 'utf8');
  const lStart = src.indexOf('const LETTERING = {');
  const lEnd = src.indexOf('\n};', lStart) + 3;
  if (lStart < 0 || lEnd < 3) throw new Error('LETTERING block not found');
  const letteringCode = src.slice(lStart, lEnd);
  const html = `<!doctype html><html><body><pre id="out"></pre><script>
const SHEET = 2048;
const SANS = '"Helvetica Neue", Helvetica, Inter, Arial, sans-serif';
const SERIF = 'Didot, "Bodoni MT", "Playfair Display", Georgia, serif';
const SCRIPT = '"Snell Roundhand", "Brush Script MT", "Segoe Script", Georgia, serif';
const HEAVY = 'Impact, "Arial Black", Inter, "Helvetica Neue", Arial, sans-serif';
${letteringCode}
const canvas = document.createElement('canvas');
canvas.width = canvas.height = SHEET;
const ctx = canvas.getContext('2d');
ctx.fillStyle = '#000';
ctx.fillRect(0, 0, SHEET, SHEET);
ctx.fillStyle = '#ffffff';
ctx.textBaseline = 'middle';
const PAD = 8;
const places = {};
let x = 0, y = 0, rowHeight = 0;
for (const [name, [text, font, height, spacing]] of Object.entries(LETTERING).sort((a, b) => b[1][2] - a[1][2])) {
  let size = height * 0.74;
  const measure = () => {
    ctx.font = font.replace('#', size + 'px');
    if ('letterSpacing' in ctx) ctx.letterSpacing = (spacing * size) + 'px';
    return Math.ceil(ctx.measureText(text).width + size * 0.3);
  };
  let width = measure();
  if (width > SHEET - 2 * PAD) {
    size *= (SHEET - 2 * PAD) / width;
    width = measure();
  }
  if (x + width + 2 * PAD > SHEET) { x = 0; y += rowHeight; rowHeight = 0; }
  ctx.fillText(text, x + PAD + size * 0.12, y + PAD + height * 0.52);
  places[name] = { x: x + PAD, y: y + PAD, width, height };
  x += width + 2 * PAD;
  rowHeight = Math.max(rowHeight, height + 2 * PAD);
}
document.getElementById('out').textContent = JSON.stringify({ places, dataURL: canvas.toDataURL('image/png') });
</script></body></html>`;
  const htmlPath = TMP_OUT + '/b43-lettering.html';
  fs.writeFileSync(htmlPath, html);
  const chrome = ['C:/Program Files/Google/Chrome/Application/chrome.exe', 'C:/Program Files (x86)/Google/Chrome/Application/chrome.exe'].find(p => fs.existsSync(p));
  const dom = execFileSync(chrome, ['--headless=new', '--disable-gpu', '--no-sandbox', '--dump-dom', 'file:///' + htmlPath.replace(/\\/g, '/')], { encoding: 'utf8', timeout: 30000 });
  const m = dom.match(/<pre id="out">([\s\S]*?)<\/pre>/);
  if (!m) throw new Error('lettering dump-dom missing pre');
  const json = JSON.parse(m[1].replace(/&quot;/g, '"').replace(/&amp;/g, '&'));
  // Also compare re-rendered lettering sheet vs baked t07 to confirm 1:1 pixel match.
  const t07 = decodePng(TEXROOT + '/all/t07-Canvas-2048x2048.png');
  const freshRaw = Buffer.from(json.dataURL.split(',')[1], 'base64');
  fs.writeFileSync(TMP_OUT + '/b43-lettering-fresh.png', freshRaw);
  const fresh = decodePng(TMP_OUT + '/b43-lettering-fresh.png');
  let diffPixels = 0, sumDiff = 0;
  for (let i = 0; i < t07.rgba.length; i += 4) {
    const d = Math.abs(t07.rgba[i] - fresh.rgba[i]);
    if (d > 2) diffPixels++;
    sumDiff += d;
  }
  console.log('lettering sheet vs t07 check: diffPixels(R)>2 =', diffPixels, 'meanDiffR=', (sumDiff / (2048 * 2048)).toFixed(4));
  fs.writeFileSync(TMP_OUT + '/b43-lettering-places.json', JSON.stringify(json.places, null, 2));
  return json.places;
}

// Main
const items = [];
const addSimple = (name, key, dataKey) => {
  const src = dataKey ? readDataZ(key) : decodePng(REPO + '/' + AL[key].file);
  if (src.rgba ? src.rgba.length !== src.w * src.h * 4 : src.raw.length !== src.w * src.h * 4) throw new Error('byte len mismatch ' + key);
  const rgba = src.rgba || src.raw;
  const levels = fullMipChain(rgba, src.w, src.h);
  items.push({ name, w: src.w, h: src.h, levels });
  console.log(`packed ${name}: ${src.w}x${src.h} mips=${levels.length} fnv1a(L0)=${fnv1a(rgba)}`);
};
addSimple('asphalt', 'asphaltSurface', true);
addSimple('concrete', 'concreteSurface', true);
addSimple('crack', 'crackSurface', true);
addSimple('parkA', 'parkCoverRoadPathDirtRock', true);
addSimple('parkB', 'parkCoverPlazaMeadowWoodCourt', true);
addSimple('shopLabel', 'storefrontLabels', false);
addSimple('bladeAtlas', 'bladeSignAtlas', false);
addSimple('adSheet', 'billboardAdsSheet', false);
{
  const t30 = readDataZ('shopInteriorsArray');
  const ia = buildInteriorAtlas(t30.raw);
  items.push({ name: 'shopAtlas', w: ia.w, h: ia.h, levels: ia.levels });
  console.log(`packed shopAtlas: ${ia.w}x${ia.h} mips=${ia.levels.length}`);
}
packBinz(items);
const places = getLetteringPlaces();
console.log('lettering places keys:', Object.keys(places).join(','));

// Mirror into native app asset folder if present locally (apps/*/assets is gitignored).
const mirrorDir = REPO + '/apps/nyc-m36/assets/nyc/v2/tex';
if (fs.existsSync(mirrorDir)) fs.copyFileSync(OUT_BINZ, mirrorDir + '/b43-ground-storefront.binz');
