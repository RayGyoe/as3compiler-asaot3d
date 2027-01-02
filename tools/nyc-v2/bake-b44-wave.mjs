// Bake batch 44's LEAN water wave texture directly from reference getWaterWaveTexture
// (tsl-materials.js:3161) in Node -- deterministic mulberry32 + FFT, bit-identical to the
// browser's HalfFloat DataTexture mip chain, packed into B44TEX1 bWaterWave as RGBA8 mips.
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';

const R = 'C:/Users/rayle/Desktop/as3compiler-aot/asaot3d';
const J = path.join(R, 'temp/refnew/slop-3c90d3d/js');

function extractFn(src, name) {
  const i = src.indexOf('function ' + name + '(');
  if (i < 0) throw new Error('function not found: ' + name);
  let depth = 0, p = src.indexOf('{', i);
  for (let j = p; j < src.length; j++) {
    if (src[j] === '{') depth++;
    else if (src[j] === '}') { depth--; if (depth === 0) return src.slice(i, j + 1); }
  }
  throw new Error('unbalanced fn: ' + name);
}

const randSrc = fs.readFileSync(path.join(J, 'random.js'), 'utf8');
const mulberrySrc = extractFn(randSrc, 'mulberry32');
const tsl = fs.readFileSync(path.join(J, 'tsl-materials.js'), 'utf8');
const fftSrc = extractFn(tsl, 'fft2DInverse');
const waveSrc = extractFn(tsl, 'getWaterWaveTexture');

// IEEE-754 binary32 -> binary16 round-to-nearest-even, and binary16 -> binary32.
const _f32 = new Float32Array(1), _u32 = new Uint32Array(_f32.buffer);
function toHalf(v) {
  _f32[0] = v;
  const x = _u32[0];
  const sign = (x >>> 16) & 0x8000;
  let exp = ((x >>> 23) & 0xff) - 127 + 15;
  let mant = x & 0x7fffff;
  if (exp <= 0) {
    if (exp < -10) return sign;
    mant = (mant | 0x800000) >>> (1 - exp);
    return sign | ((mant + 0x1000) >>> 13);
  }
  if (exp >= 31) return sign | 0x7c00 | (mant ? 0x200 : 0);
  mant += 0x1000;
  if (mant & 0x800000) { mant = 0; exp++; if (exp >= 31) return sign | 0x7c00; }
  return sign | (exp << 10) | (mant >>> 13);
}
function fromHalf(h) {
  const s = (h & 0x8000) ? -1 : 1;
  const e = (h >>> 10) & 0x1f, m = h & 0x3ff;
  if (e === 0) return s * Math.pow(2, -14) * (m / 1024);
  if (e === 31) return m ? NaN : s * Infinity;
  return s * Math.pow(2, e - 15) * (1 + m / 1024);
}

class FakeDataTexture { constructor(data, w, h) { this.data = data; this.image = { data, width: w, height: h }; } }
const ctx = { THREE: { DataUtils: { toHalfFloat: toHalf }, DataTexture: FakeDataTexture, RGBAFormat: 1, HalfFloatType: 2, RepeatWrapping: 1, LinearFilter: 1, LinearMipmapLinearFilter: 1 }, Math, Float32Array, Float64Array };
vm.createContext(ctx);
vm.runInContext(`${mulberrySrc}\nlet _waterWaveTexture = null;\n${fftSrc}\n${waveSrc}\nthis.__wave = getWaterWaveTexture();`, ctx);
const tex = ctx.__wave;
const mipSrc = tex.mipmaps; // each { data: Uint16Array halfs, width, height }

function encodeWaveMip(f32, count) {
  const out = new Uint8Array(count * 4);
  for (let i = 0; i < count; i++) {
    const sx = f32[i * 4], sy = f32[i * 4 + 1], b = f32[i * 4 + 2], cr = f32[i * 4 + 3];
    out[i * 4] = Math.max(0, Math.min(255, Math.round((sx * 0.1 + 0.5) * 255)));
    out[i * 4 + 1] = Math.max(0, Math.min(255, Math.round((sy * 0.1 + 0.5) * 255)));
    out[i * 4 + 2] = Math.max(0, Math.min(255, Math.round(Math.sqrt(Math.max(0, b)) / 5 * 255)));
    out[i * 4 + 3] = Math.max(0, Math.min(255, Math.round((cr / 8 + 0.5) * 255)));
  }
  return out;
}

const waveLevels = mipSrc.map(mp => {
  const n = mp.width * mp.height, f = new Float32Array(n * 4);
  for (let i = 0; i < n * 4; i++) f[i] = fromHalf(mp.data[i]);
  return { w: mp.width, h: mp.height, data: encodeWaveMip(f, n) };
});

// Read existing B44TEX1 (big-endian headers, per-level header immediately before its bytes).
function readU32(b, o) { return b.readUInt32BE(o); }
function readU16(b, o) { return b.readUInt16BE(o); }
const buf = fs.readFileSync(path.join(R, 'assets/nyc/v2/b44-tex.bin'));
if (buf.subarray(0, 8).toString('binary') !== 'B44TEX1\0') throw new Error('bad B44TEX1 magic');
const count = readU32(buf, 8);
let off = 12;
const items = [];
for (let i = 0; i < count; i++) {
  const nl = readU16(buf, off); off += 2;
  const name = buf.subarray(off, off + nl).toString('utf8'); off += nl;
  const w = readU32(buf, off), h = readU32(buf, off + 4), mc = readU32(buf, off + 8); off += 12;
  const levels = [];
  for (let m = 0; m < mc; m++) {
    const lw = readU32(buf, off), lh = readU32(buf, off + 4), bl = readU32(buf, off + 8); off += 12;
    levels.push({ w: lw, h: lh, data: buf.subarray(off, off + bl) });
    off += bl;
  }
  if (name !== 'bWaterWave') items.push({ name, levels });
}
items.push({ name: 'bWaterWave', levels: waveLevels });

const u32be = v => { const b = Buffer.alloc(4); b.writeUInt32BE(v >>> 0); return b; };
const u16be = v => { const b = Buffer.alloc(2); b.writeUInt16BE(v & 0xffff); return b; };
const chunks = [Buffer.from('B44TEX1\0', 'binary'), u32be(items.length)];
for (const it of items) {
  const nb = Buffer.from(it.name, 'utf8');
  chunks.push(u16be(nb.length), nb, u32be(it.levels[0].w), u32be(it.levels[0].h), u32be(it.levels.length));
  for (const lv of it.levels) chunks.push(u32be(lv.w), u32be(lv.h), u32be(lv.data.length), Buffer.from(lv.data.buffer, lv.data.byteOffset, lv.data.byteLength));
}
const out = Buffer.concat(chunks);
fs.writeFileSync(path.join(R, 'assets/nyc/v2/b44-tex.bin'), out);
fs.writeFileSync(path.join(R, 'apps/nyc-m36/assets/nyc/v2/b44-tex.bin'), out);
console.log('bWaterWave baked: ' + waveLevels.length + ' levels (top ' + waveLevels[0].w + 'x' + waveLevels[0].h + '), b44-tex.bin=' + out.length + ' bytes, items=' + items.map(x => x.name).join(','));
