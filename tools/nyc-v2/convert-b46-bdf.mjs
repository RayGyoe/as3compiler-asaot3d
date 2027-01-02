// Convert the browser-baked B46P / B46G containers into standard BDF1 (.binz) so AS3 uses BdfReader directly.
import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const R = path.resolve(HERE, '../..');

export function encodeBdf(root) {
  const chunks = [Buffer.from('BDF1', 'ascii')];
  function u8(v) { chunks.push(Buffer.from([v])); }
  function u32(v) { const b = Buffer.alloc(4); b.writeUInt32BE(v >>> 0); chunks.push(b); }
  function str(s) { const b = Buffer.from(String(s), 'utf8'); u32(b.length); chunks.push(b); }
  function val(v) {
    if (v === null || v === undefined) { u8(0); return; }
    if (v === false) { u8(1); return; }
    if (v === true) { u8(2); return; }
    if (typeof v === 'number') {
      if (!Number.isFinite(v) || !Number.isInteger(v) || Math.abs(v) > 2147483647) { u8(4); const b = Buffer.alloc(8); b.writeDoubleBE(v); chunks.push(b); }
      else { u8(3); const b = Buffer.alloc(4); b.writeInt32BE(v | 0); chunks.push(b); }
      return;
    }
    if (typeof v === 'string') { u8(5); str(v); return; }
    if (v instanceof Float32Array) {
      u8(9); u32(v.length);
      const b = Buffer.allocUnsafe(v.length * 4);
      for (let i = 0; i < v.length; i++) b.writeFloatBE(v[i], i * 4);
      chunks.push(b); return;
    }
    if (v instanceof Float64Array) {
      u8(10); u32(v.length);
      const b = Buffer.allocUnsafe(v.length * 8);
      for (let i = 0; i < v.length; i++) b.writeDoubleBE(v[i], i * 8);
      chunks.push(b); return;
    }
    if (v instanceof Int32Array) {
      u8(8); u32(v.length);
      const b = Buffer.allocUnsafe(v.length * 4);
      for (let i = 0; i < v.length; i++) b.writeInt32BE(v[i], i * 4);
      chunks.push(b); return;
    }
    if (Array.isArray(v)) { u8(6); u32(v.length); for (const x of v) val(x); return; }
    if (typeof v === 'object') {
      const keys = Object.keys(v);
      u8(7); u32(keys.length);
      for (const k of keys) { str(k); val(v[k]); }
      return;
    }
    throw new Error('unsupported bdf type ' + typeof v);
  }
  val(root);
  return Buffer.concat(chunks);
}

function readPack(buf, magic) {
  if (buf.toString('ascii', 0, 4) !== magic) throw new Error('bad magic for ' + magic);
  const hl = buf.readUInt32LE(4);
  const meta = JSON.parse(buf.toString('utf8', 8, 8 + hl));
  const base = Math.ceil((8 + hl) / 8) * 8;
  return { meta, at(off, len) { return buf.subarray(base + off, base + off + len); } };
}
function f32(buf, off, byteLen) {
  const ab = buf.buffer.slice(buf.byteOffset + off, buf.byteOffset + off + byteLen);
  return new Float32Array(ab);
}
function f64(buf, off) {
  const ab = buf.buffer.slice(buf.byteOffset + off, buf.byteOffset + off + Math.min(0, 0));
  void ab; return null;
}

const tmpDir = path.join(R, 'temp/nyc-v2/b46-bake-out');
const pp = readPack(fs.readFileSync(path.join(tmpDir, 'b46-people.binz')), 'B46P');
const m = pp.meta;
const lod = m.lod.map((row) => row.map((t) => ({
  nv: t.nv, ni: t.ni,
  pos: f32(pp.meta && fs.readFileSync(path.join(tmpDir, 'b46-people.binz')), t.posOff, t.nv * 16),
  nrm: f32(fs.readFileSync(path.join(tmpDir, 'b46-people.binz')), t.nrmOff, t.nv * 12),
  uv: f32(fs.readFileSync(path.join(tmpDir, 'b46-people.binz')), t.uvOff, t.nv * 8),
  skin: f32(fs.readFileSync(path.join(tmpDir, 'b46-people.binz')), t.skinOff, t.nv * 16),
  idx: (() => { const u = new Uint32Array(f32(fs.readFileSync(path.join(tmpDir, 'b46-people.binz')), t.idxOff, t.ni * 4).buffer); return new Int32Array(u); })()
})));
// Avoid re-reading file in loops: redo cleanly with buffer in memory
const rawP = fs.readFileSync(path.join(tmpDir, 'b46-people.binz'));
const p2 = readPack(rawP, 'B46P');
const lodClean = p2.meta.lod.map((row) => row.map((t) => ({
  nv: t.nv, ni: t.ni,
  pos: f32(rawP, t.posOff, t.nv * 16),
  nrm: f32(rawP, t.nrmOff, t.nv * 12),
  uv: f32(rawP, t.uvOff, t.nv * 8),
  skin: f32(rawP, t.skinOff, t.nv * 16),
  idx: new Int32Array(new Uint32Array(f32(rawP, t.idxOff, t.ni * 4).buffer))
})));
void lod; void f64;
const motion = p2.meta.motion.map((sexRow) => sexRow.map((c) => ({
  name: c.name, frames: c.frames, length: c.length, data: f32(rawP, c.dataOff, c.frames * 8 * 4)
})));
const peopleRoot = {
  kind: 'b46-people-v1',
  atlas: p2.meta.atlas,
  tones: p2.meta.tones,
  modelNames: p2.meta.modelNames,
  keys: p2.meta.keys,
  appProbe: p2.meta.appProbe,
  motion,
  lod: lodClean
};
const bdfPeople = encodeBdf(peopleRoot);
const packedPeople = zlib.deflateSync(bdfPeople, { level: 9 });
for (const d of [path.join(R, 'assets/nyc/v2'), path.join(R, 'apps/nyc-m36/assets/nyc/v2')]) {
  fs.writeFileSync(path.join(d, 'b46-people.binz'), packedPeople);
}
console.log('[b46-bdf] b46-people.binz BDF1 packed bytes=' + packedPeople.length + ' uncompressed=' + bdfPeople.length);

const rawG = fs.readFileSync(path.join(tmpDir, 'p46-golden.binz'));
const g2 = readPack(rawG, 'B46G');
function toF64(buf, off, byteLen) {
  return new Float64Array(buf.buffer.slice(buf.byteOffset + off, buf.byteOffset + off + byteLen));
}
const cases = g2.meta.cases.map((c) => ({
  caseId: c.caseId, steps: c.steps, rigCount: c.rigCount, rigs: c.rigs,
  input: toF64(rawG, c.inOff, c.steps * c.rigCount * 224 * 8),
  expected: toF64(rawG, c.outOff, c.steps * c.rigCount * 148 * 8)
}));
const goldRoot = { kind: 'b46-golden-v1', inStride: 224, outStride: 148, poseFloats: 144, cases };
const bdfGold = encodeBdf(goldRoot);
const packedGold = zlib.deflateSync(bdfGold, { level: 9 });
fs.mkdirSync(path.join(R, 'probes/nyc-people'), { recursive: true });
fs.writeFileSync(path.join(R, 'probes/nyc-people/p46-golden.binz'), packedGold);
console.log('[b46-bdf] p46-golden.binz BDF1 packed bytes=' + packedGold.length + ' uncompressed=' + bdfGold.length);

// Convert people texture RGBA -> BGRA byte order for native fmtId 0 (Web swaps back once at upload)
import { spawnSync } from 'node:child_process';
const py2 = spawnSync('python', ['-c', [
  'import zlib,struct',
  'p=' + JSON.stringify(path.join(R, 'assets/nyc/v2/b46-people-tex.binz')),
  'raw=zlib.decompress(open(p,"rb").read())',
  'w,h=struct.unpack(">II",raw[8:16])',
  'px=bytearray(raw[16:])',
  'out=bytearray(len(px))',
  'out[0::4]=px[2::4]; out[1::4]=px[1::4]; out[2::4]=px[0::4]; out[3::4]=px[3::4]',
  'packed=zlib.compress(b"B46TEX1"+struct.pack(">II",w,h)+bytes(out),9)',
  'for d in [' + JSON.stringify(path.join(R, 'assets/nyc/v2/b46-people-tex.binz')) + ',' + JSON.stringify(path.join(R, 'apps/nyc-m36/assets/nyc/v2/b46-people-tex.binz')) + ']: open(d,"wb").write(packed)',
  'print("bgra tex packed bytes=",len(packed))'
].join('\n')], { encoding: 'utf8' });
if (py2.status !== 0) throw new Error('bgra tex convert failed: ' + py2.stderr);
console.log(py2.stdout.trim());
