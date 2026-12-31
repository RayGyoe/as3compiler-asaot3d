'use strict';
// BDF1 ("BDF1" magic) self-describing big-endian binary container.
// AS3 reader lives in apps/nyc-m36/src/city/BdfReader.as and reads ByteArray
// directly with its default BIG_ENDIAN order (readInt/readFloat/readDouble/
// readUnsignedByte/readUTFBytes) into Vector.<int> / Vector.<Number> / Array / Object.
//
// Tags:
//   0 null | 1 false | 2 true | 3 int32 BE | 4 double BE | 5 UTF-8 string (u32 byteLen + bytes)
//   6 Array (u32 count + items)
//   7 Object (u32 count + [u32 keyByteLen + key bytes + value] ...)
//   8 Vector.<int> (u32 count + int32 BE items)
//   9 Vector.<Number> from float32 BE items (exact f32 roundtrip)
//  10 Vector.<Number> from float64 BE items
// Pure-numeric arrays choose tag 8/9/10 automatically so precision is NEVER lost
// and coordinates never become per-point JS/AS3 objects.
const MAGIC = Buffer.from('BDF1', 'ascii');

class Encoder {
  constructor() { this.chunks = []; this.total = 0; }
  raw(buf) { this.chunks.push(buf); this.total += buf.length; }
  u8(v) { const b = Buffer.alloc(1); b.writeUInt8(v, 0); this.raw(b); }
  u32(v) { const b = Buffer.alloc(4); b.writeUInt32BE(v >>> 0, 0); this.raw(b); }
  i32(v) { const b = Buffer.alloc(4); b.writeInt32BE(v | 0, 0); this.raw(b); }
  f32(v) { const b = Buffer.alloc(4); b.writeFloatBE(v, 0); this.raw(b); }
  f64(v) { const b = Buffer.alloc(8); b.writeDoubleBE(v, 0); this.raw(b); }
  strRaw(s) {
    const b = Buffer.from(String(s), 'utf8');
    this.u32(b.length); this.raw(b);
  }
  value(v) {
    if (v === null || v === undefined) { this.u8(0); return; }
    if (v === false) { this.u8(1); return; }
    if (v === true) { this.u8(2); return; }
    if (typeof v === 'number') {
      if (!Number.isFinite(v)) { this.u8(4); this.f64(v); return; }
      if (Number.isInteger(v) && Math.abs(v) <= 2147483647) { this.u8(3); this.i32(v); }
      else { this.u8(4); this.f64(v); }
      return;
    }
    if (typeof v === 'string') { this.u8(5); this.strRaw(v); return; }
    if (Array.isArray(v) || ArrayBuffer.isView(v)) {
      const n = v.length;
      let allNum = true, allInt = true, allF32 = true;
      for (let i = 0; i < n; i++) {
        const x = v[i];
        if (typeof x !== 'number' || !Number.isFinite(x)) { allNum = false; break; }
        if (!Number.isInteger(x)) allInt = false;
        if (Math.abs(x) > 2147483647) allInt = false;
        if (Math.fround(x) !== x) allF32 = false;
      }
      if (allNum && (n > 0 || ArrayBuffer.isView(v))) {
        if (allInt) {
          this.u8(8); this.u32(n);
          for (let i = 0; i < n; i++) this.i32(v[i]);
        } else if (allF32) {
          this.u8(9); this.u32(n);
          for (let i = 0; i < n; i++) this.f32(v[i]);
        } else {
          this.u8(10); this.u32(n);
          for (let i = 0; i < n; i++) this.f64(v[i]);
        }
        return;
      }
      this.u8(6); this.u32(n);
      for (let i = 0; i < n; i++) {
        const x = v[i];
        if (typeof x === 'function') this.u8(0); else this.value(x);
      }
      return;
    }
    if (typeof v === 'object') {
      const keys = Object.keys(v).filter((k) => typeof v[k] !== 'function' && v[k] !== undefined);
      this.u8(7); this.u32(keys.length);
      for (const k of keys) { this.strRaw(k); this.value(v[k]); }
      return;
    }
    throw new Error('BDF1 unsupported type ' + typeof v);
  }
  finish() { return Buffer.concat([MAGIC, ...this.chunks], this.total + 4); }
}

function encodeRoot(value) {
  const e = new Encoder();
  e.value(value);
  return e.finish();
}

function decodeBDF(buf) {
  if (buf.length < 4 || buf.toString('ascii', 0, 4) !== 'BDF1') throw new Error('bad BDF1 magic');
  let p = 4;
  function strRaw() { const n = buf.readUInt32BE(p); p += 4; const s = buf.toString('utf8', p, p + n); p += n; return s; }
  function val() {
    const t = buf[p++];
    switch (t) {
      case 0: return null;
      case 1: return false;
      case 2: return true;
      case 3: { const v = buf.readInt32BE(p); p += 4; return v; }
      case 4: { const v = buf.readDoubleBE(p); p += 8; return v; }
      case 5: return strRaw();
      case 6: { const n = buf.readUInt32BE(p); p += 4; const a = new Array(n); for (let i = 0; i < n; i++) a[i] = val(); return a; }
      case 7: {
        const n = buf.readUInt32BE(p); p += 4; const o = {};
        for (let i = 0; i < n; i++) { const k = strRaw(); o[k] = val(); }
        return o;
      }
      case 8: case 9: case 10: {
        const n = buf.readUInt32BE(p); p += 4;
        const out = new Array(n);
        for (let i = 0; i < n; i++) {
          if (t === 8) { out[i] = buf.readInt32BE(p); p += 4; }
          else if (t === 9) { out[i] = buf.readFloatBE(p); p += 4; }
          else { out[i] = buf.readDoubleBE(p); p += 8; }
        }
        return out;
      }
      default: throw new Error('bad BDF tag ' + t + ' at ' + (p - 1));
    }
  }
  const root = val();
  if (p !== buf.length) throw new Error('BDF trailing bytes: pos=' + p + ' len=' + buf.length);
  return root;
}
module.exports = { encodeRoot, decodeBDF };
