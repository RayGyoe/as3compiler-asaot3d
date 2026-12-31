'use strict';
// Pure-Node BMP/PNG decode & PNG encode + image A/B metrics (MAE, PSNR, SSIM, ROI).
// Zero external dependencies. Used by tools/nyc-v2/ab-shot.cjs.
const fs = require('fs');
const zlib = require('zlib');

const CRC_TABLE = (() => {
  const t = new Uint32Array(256);
  for (let n = 0; n < 256; n++) {
    let c = n;
    for (let k = 0; k < 8; k++) c = (c & 1) ? (0xedb88320 ^ (c >>> 1)) : (c >>> 1);
    t[n] = c >>> 0;
  }
  return t;
})();
function crc32(buf) {
  let c = 0xffffffff;
  for (let i = 0; i < buf.length; i++) c = CRC_TABLE[(c ^ buf[i]) & 0xff] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
}
function pngChunk(type, data) {
  const len = Buffer.alloc(4); len.writeUInt32BE(data.length, 0);
  const td = Buffer.concat([Buffer.from(type, 'ascii'), data]);
  const crc = Buffer.alloc(4); crc.writeUInt32BE(crc32(td), 0);
  return Buffer.concat([len, td, crc]);
}
function encodePng(rgba, width, height) {
  const stride = width * 4;
  const raw = Buffer.alloc((stride + 1) * height);
  for (let y = 0; y < height; y++) {
    raw[y * (stride + 1)] = 0;
    Buffer.from(rgba.buffer, rgba.byteOffset + y * stride, stride).copy(raw, y * (stride + 1) + 1);
  }
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(width, 0); ihdr.writeUInt32BE(height, 4);
  ihdr[8] = 8; ihdr[9] = 6; ihdr[10] = 0; ihdr[11] = 0; ihdr[12] = 0;
  return Buffer.concat([
    Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]),
    pngChunk('IHDR', ihdr), pngChunk('IDAT', zlib.deflateSync(raw, { level: 6 })), pngChunk('IEND', Buffer.alloc(0)),
  ]);
}
function paeth(a, b, c) {
  const p = a + b - c, pa = Math.abs(p - a), pb = Math.abs(p - b), pc = Math.abs(p - c);
  return pa <= pb && pa <= pc ? a : (pb <= pc ? b : c);
}
function decodePng(buf) {
  if (buf.readUInt32BE(0) !== 0x89504e47) throw new Error('not PNG');
  let off = 8, w = 0, h = 0, bitDepth = 8, colorType = 6, plte = null, trns = null;
  const idat = [];
  while (off < buf.length) {
    const len = buf.readUInt32BE(off); const type = buf.toString('ascii', off + 4, off + 8);
    const d = buf.subarray(off + 8, off + 8 + len); off += 12 + len;
    if (type === 'IHDR') { w = d.readUInt32BE(0); h = d.readUInt32BE(4); bitDepth = d[8]; colorType = d[9]; }
    else if (type === 'PLTE') plte = d;
    else if (type === 'tRNS') trns = d;
    else if (type === 'IDAT') idat.push(d);
    else if (type === 'IEND') break;
  }
  if (bitDepth !== 8) throw new Error('PNG bitDepth ' + bitDepth + ' unsupported');
  const bpp = colorType === 6 ? 4 : colorType === 2 ? 3 : colorType === 4 ? 2 : colorType === 0 ? 1 : 1;
  const raw = zlib.inflateSync(Buffer.concat(idat));
  const stride = w * bpp;
  const px = Buffer.alloc(stride * h);
  for (let y = 0; y < h; y++) {
    const ft = raw[y * (stride + 1)];
    const rowStart = y * (stride + 1) + 1;
    for (let x = 0; x < stride; x++) {
      const a = x >= bpp ? px[y * stride + x - bpp] : 0;
      const b = y > 0 ? px[(y - 1) * stride + x] : 0;
      const c = x >= bpp && y > 0 ? px[(y - 1) * stride + x - bpp] : 0;
      let v = raw[rowStart + x];
      if (ft === 1) v += a; else if (ft === 2) v += b; else if (ft === 3) v += (a + b) >> 1; else if (ft === 4) v += paeth(a, b, c);
      px[y * stride + x] = v & 255;
    }
  }
  const rgba = new Uint8Array(w * h * 4);
  for (let i = 0; i < w * h; i++) {
    if (colorType === 6) { rgba[i * 4] = px[i * 4]; rgba[i * 4 + 1] = px[i * 4 + 1]; rgba[i * 4 + 2] = px[i * 4 + 2]; rgba[i * 4 + 3] = px[i * 4 + 3]; }
    else if (colorType === 2) { rgba[i * 4] = px[i * 3]; rgba[i * 4 + 1] = px[i * 3 + 1]; rgba[i * 4 + 2] = px[i * 3 + 2]; rgba[i * 4 + 3] = 255; }
    else if (colorType === 0) { rgba[i * 4] = rgba[i * 4 + 1] = rgba[i * 4 + 2] = px[i]; rgba[i * 4 + 3] = 255; }
    else if (colorType === 4) { rgba[i * 4] = rgba[i * 4 + 1] = rgba[i * 4 + 2] = px[i * 2]; rgba[i * 4 + 3] = px[i * 2 + 1]; }
    else if (colorType === 3) {
      const idx = px[i]; rgba[i * 4] = plte[idx * 3]; rgba[i * 4 + 1] = plte[idx * 3 + 1]; rgba[i * 4 + 2] = plte[idx * 3 + 2];
      rgba[i * 4 + 3] = trns && idx < trns.length ? trns[idx] : 255;
    }
  }
  return { width: w, height: h, data: rgba };
}
function readBmp(buf) {
  const dataOff = buf.readUInt32LE(10);
  const w = buf.readInt32LE(18);
  const rawH = buf.readInt32LE(22);
  const h = Math.abs(rawH);
  const bpp = buf.readUInt16LE(28);
  const comp = buf.readUInt32LE(30);
  if (comp !== 0 || (bpp !== 24 && bpp !== 32)) throw new Error('BMP unsupported bpp=' + bpp + ' comp=' + comp);
  const rowStride = Math.floor((bpp * w + 31) / 32) * 4;
  const rgba = new Uint8Array(w * h * 4);
  for (let y = 0; y < h; y++) {
    const sy = rawH > 0 ? (h - 1 - y) : y;
    const base = dataOff + sy * rowStride;
    for (let x = 0; x < w; x++) {
      const si = base + x * (bpp >> 3), di = (y * w + x) * 4;
      rgba[di] = buf[si + 2]; rgba[di + 1] = buf[si + 1]; rgba[di + 2] = buf[si]; rgba[di + 3] = bpp === 32 ? buf[si + 3] : 255;
    }
  }
  return { width: w, height: h, data: rgba };
}
function loadImage(file) {
  const b = fs.readFileSync(file);
  if (b[0] === 0x42 && b[1] === 0x4d) return readBmp(b);
  return decodePng(b);
}
function savePng(file, img) { fs.writeFileSync(file, encodePng(img.data, img.width, img.height)); }
function toRGBA(img, w, h) {
  if (img.width === w && img.height === h) return img.data;
  // center-crop or pad to target size if slight window chrome mismatch
  const out = new Uint8Array(w * h * 4);
  for (let y = 0; y < h; y++) {
    const sy = Math.min(img.height - 1, Math.max(0, y - Math.floor((h - img.height) / 2)));
    for (let x = 0; x < w; x++) {
      const sx = Math.min(img.width - 1, Math.max(0, x - Math.floor((w - img.width) / 2)));
      const si = (sy * img.width + sx) * 4, di = (y * w + x) * 4;
      out[di] = img.data[si]; out[di + 1] = img.data[si + 1]; out[di + 2] = img.data[si + 2]; out[di + 3] = 255;
    }
  }
  return out;
}
function statsOf(rgba, w, h) {
  let sum = 0, sum2 = 0;
  const hist = new Uint32Array(256);
  for (let i = 0; i < w * h; i++) {
    const l = (0.2126 * rgba[i * 4] + 0.7152 * rgba[i * 4 + 1] + 0.0722 * rgba[i * 4 + 2]);
    sum += l; sum2 += l * l;
    hist[Math.max(0, Math.min(255, Math.round(l)))]++;
  }
  const n = w * h;
  let maxBin = 0; for (let i = 0; i < 256; i++) if (hist[i] > maxBin) maxBin = hist[i];
  return { mean: sum / n, std: Math.sqrt(Math.max(0, sum2 / n - (sum / n) * (sum / n))), maxHistFrac: maxBin / n };
}
function computeMetrics(refIn, oursIn) {
  const w = Math.min(refIn.width, oursIn.width), h = Math.min(refIn.height, oursIn.height);
  const a = refIn.width === w && refIn.height === h ? refIn.data : toRGBA(refIn, w, h);
  const b = oursIn.width === w && oursIn.height === h ? oursIn.data : toRGBA(oursIn, w, h);
  let sumAbs = 0, sumSq = 0, inter = 0, varA = 0, varB = 0, nBlock = 0;
  for (let by = 0; by + 8 <= h; by += 8) {
    for (let bx = 0; bx + 8 <= w; bx += 8) {
      let ma = 0, mb = 0, maa = 0, mbb = 0, mab = 0;
      for (let y = by; y < by + 8; y++) for (let x = bx; x < bx + 8; x++) {
        const i = (y * w + x) * 4;
        const la = 0.2126 * a[i] + 0.7152 * a[i + 1] + 0.0722 * a[i + 2];
        const lb = 0.2126 * b[i] + 0.7152 * b[i + 1] + 0.0722 * b[i + 2];
        ma += la / 64; mb += lb / 64;
      }
      for (let y = by; y < by + 8; y++) for (let x = bx; x < bx + 8; x++) {
        const i = (y * w + x) * 4;
        const la = 0.2126 * a[i] + 0.7152 * a[i + 1] + 0.0722 * a[i + 2];
        const lb = 0.2126 * b[i] + 0.7152 * b[i + 1] + 0.0722 * b[i + 2];
        maa += (la - ma) * (la - ma) / 63; mbb += (lb - mb) * (lb - mb) / 63; mab += (la - ma) * (lb - mb) / 63;
      }
      const c1 = 6.5025, c2 = 58.5225;
      inter += ((2 * ma * mb + c1) * (2 * mab + c2)) / ((ma * ma + mb * mb + c1) * (maa + mbb + c2));
      nBlock++;
    }
  }
  const diff = new Uint8Array(w * h * 4);
  for (let i = 0; i < w * h; i++) {
    const dr = Math.abs(a[i * 4] - b[i * 4]), dg = Math.abs(a[i * 4 + 1] - b[i * 4 + 1]), db = Math.abs(a[i * 4 + 2] - b[i * 4 + 2]);
    sumAbs += (dr + dg + db) / 3;
    sumSq += (a[i * 4] - b[i * 4]) ** 2 + (a[i * 4 + 1] - b[i * 4 + 1]) ** 2 + (a[i * 4 + 2] - b[i * 4 + 2]) ** 2;
    const d = Math.min(255, (dr + dg + db) * 1.33);
    diff[i * 4] = d; diff[i * 4 + 1] = d * 0.25; diff[i * 4 + 2] = 255 - d; diff[i * 4 + 3] = 255;
  }
  const n = w * h;
  const mse = sumSq / (n * 3);
  const sa = statsOf(a, w, h), sb = statsOf(b, w, h);
  // four quadrant MAE
  const roi = [];
  for (const [qx, qy] of [[0, 0], [1, 0], [0, 1], [1, 1]]) {
    let s = 0, cnt = 0;
    for (let y = qy * (h >> 1); y < (qy + 1) * (h >> 1); y++) for (let x = qx * (w >> 1); x < (qx + 1) * (w >> 1); x++) {
      const i = (y * w + x) * 4;
      s += (Math.abs(a[i] - b[i]) + Math.abs(a[i + 1] - b[i + 1]) + Math.abs(a[i + 2] - b[i + 2])) / 3; cnt++;
    }
    roi.push(+(s / cnt).toFixed(3));
  }
  return {
    width: w, height: h,
    mae: +(sumAbs / n).toFixed(3), rmse: +Math.sqrt(mse).toFixed(3),
    psnr: +(mse > 0 ? 10 * Math.log10(255 * 255 / mse) : 99).toFixed(3),
    ssim: +(inter / nBlock).toFixed(4),
    roiMae: roi,
    nonFlatOk: sa.std > 8 && sb.std > 8 && sa.maxHistFrac < 0.95 && sb.maxHistFrac < 0.95,
    refStd: +sa.std.toFixed(2), oursStd: +sb.std.toFixed(2),
  };
}
function writeSideBySide(file, refIn, oursIn) {
  const w = refIn.width, h = refIn.height;
  const out = new Uint8Array(w * 2 * h * 4);
  for (let y = 0; y < h; y++) {
    out.set(refIn.data.subarray(y * w * 4, (y + 1) * w * 4), y * w * 2 * 4);
    out.set(oursIn.data.subarray(y * w * 4, (y + 1) * w * 4), (y * w * 2 + w) * 4);
  }
  fs.writeFileSync(file, encodePng(out, w * 2, h));
}
module.exports = { encodePng, decodePng, readBmp, loadImage, savePng, computeMetrics, writeSideBySide };
