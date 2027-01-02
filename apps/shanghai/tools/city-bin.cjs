#!/usr/bin/env node
// Shared Node reader for assets/shanghai/city.bin (SHC1, big-endian, matches ShData.adopt).
'use strict';
const fs = require('fs');

function loadCityBin(file) {
  const buf = fs.readFileSync(file);
  let o = 0;
  const i32 = () => { const v = buf.readInt32BE(o); o += 4; return v; };
  const u16 = () => { const v = buf.readUInt16BE(o); o += 2; return v; };
  const i16 = () => { const v = buf.readInt16BE(o); o += 2; return v; };
  const u8 = () => buf[o++];
  const f32 = () => { const v = buf.readFloatBE(o); o += 4; return v; };
  const utf = (n) => { const s = buf.toString('utf8', o, o + n); o += n; return s; };

  if (utf(4) !== 'SHC1') throw new Error('bad magic');
  const ver = i32();
  if (ver !== 1) throw new Error('bad version ' + ver);
  const meta = { lon0: f32(), lat0: f32(), rx0: f32(), rz0: f32(), rx1: f32(), rz1: f32(),
    ex0: f32(), ez0: f32(), ex1: f32(), ez1: f32(), wx0: f32(), wz0: f32(), wx1: f32(), wz1: f32() };

  let n = i32();
  const landQ = new Float64Array(n * 8);
  for (let i = 0; i < n * 8; i++) landQ[i] = f32();
  n = i32();
  const waterQ = new Float64Array(n * 8);
  for (let i = 0; i < n * 8; i++) waterQ[i] = f32();
  n = i32();
  const parkT = new Float64Array(n * 6);
  for (let i = 0; i < n * 6; i++) parkT[i] = f32();

  const nB = i32();
  const bN = new Int32Array(nB), bStyle = new Uint8Array(nB), bDetail = new Uint8Array(nB), bHSrc = new Uint8Array(nB);
  const bH = new Float64Array(nB), bCX = new Float64Array(nB), bCZ = new Float64Array(nB);
  const bStart = new Int32Array(nB);
  const bXZ = [];
  for (let i = 0; i < nB; i++) {
    const np = u16();
    bN[i] = np; bStyle[i] = u8(); bDetail[i] = u8(); bHSrc[i] = u8();
    bH[i] = f32(); bCX[i] = f32(); bCZ[i] = f32();
    bStart[i] = bXZ.length >> 1;
    for (let j = 0; j < np; j++) bXZ.push(bCX[i] + i16() * 0.1, bCZ[i] + i16() * 0.1);
  }

  const nR = i32();
  const rHC = new Uint8Array(nR), rLanes = new Uint8Array(nR), rFlags = new Uint16Array(nR);
  const rW = new Float64Array(nR), rStart = new Int32Array(nR), rCnt = new Int32Array(nR);
  const rXYZ = [];
  for (let i = 0; i < nR; i++) {
    rHC[i] = u8(); rLanes[i] = u8(); rFlags[i] = u16(); rW[i] = f32();
    const rnp = i32(); rStart[i] = rXYZ.length / 3; rCnt[i] = rnp;
    for (let j = 0; j < rnp * 3; j++) rXYZ.push(f32());
  }

  const nGN = i32();
  const gX = new Float64Array(nGN), gZ = new Float64Array(nGN), gOutStart = new Int32Array(nGN), gOutCount = new Int32Array(nGN);
  for (let i = 0; i < nGN; i++) { gX[i] = f32(); gZ[i] = f32(); gOutStart[i] = i32(); gOutCount[i] = i32(); }
  const nGE = i32();
  const eFrom = new Int32Array(nGE), eTo = new Int32Array(nGE), eSpeed = new Float64Array(nGE), eAllowBus = new Uint8Array(nGE);
  const eStart = new Int32Array(nGE), eCnt = new Int32Array(nGE);
  const ePts = [], eCum = [];
  for (let i = 0; i < nGE; i++) {
    eFrom[i] = i32(); eTo[i] = i32(); const elen = f32(); eSpeed[i] = f32(); eAllowBus[i] = u8();
    const enp = i32(); eStart[i] = ePts.length / 3; eCnt[i] = enp;
    let runLen = 0, ox = 0, oy = 0, oz = 0;
    for (let k = 0; k < enp; k++) {
      const cx = f32(), cy = f32(), cz = f32();
      if (k > 0) runLen += Math.hypot(cx - ox, cy - oy, cz - oz);
      ox = cx; oy = cy; oz = cz; ePts.push(cx, cy, cz); eCum.push(runLen);
      if (k === 0) ePts[eStart[i] * 3 + 1] = cy;
    }
    void elen;
  }

  const nRR = i32();
  const rrXW = new Float64Array(nRR), rrZ = new Float64Array(nRR), rrHW = new Float64Array(nRR);
  for (let i = 0; i < nRR; i++) { rrXW[i] = f32(); rrZ[i] = f32(); rrHW[i] = f32(); }
  const nF = i32();
  const ferryQ = new Float64Array(nF * 4);
  for (let i = 0; i < nF * 4; i++) ferryQ[i] = f32();

  const nTrees = i32();
  const treeX = new Float64Array(nTrees), treeZ = new Float64Array(nTrees);
  for (let i = 0; i < nTrees; i++) { treeX[i] = f32(); treeZ[i] = f32(); }

  const nLM = i32();
  const lmKey = [], lmX = [], lmY = [], lmZ = [], lmYaw = [], lmP1 = [], lmP2 = [], lmP3 = [];
  for (let i = 0; i < nLM; i++) {
    const ulen = u16();
    lmKey.push(utf(ulen));
    lmX.push(f32()); lmY.push(f32()); lmZ.push(f32()); lmYaw.push(f32());
    lmP1.push(f32()); lmP2.push(f32()); lmP3.push(f32());
  }

  return { meta, landQ, waterQ, parkT, nB, bN, bStyle, bDetail, bHSrc, bH, bCX, bCZ, bStart, bXZ: Float64Array.from(bXZ),
    nR, rHC, rLanes, rFlags, rW, rStart, rCnt, rXYZ: Float64Array.from(rXYZ),
    nGN, gX, gZ, gOutStart, gOutCount, nGE, eFrom, eTo, eSpeed, eAllowBus, eStart, eCnt,
    ePts: Float64Array.from(ePts), eCum: Float64Array.from(eCum),
    nRR, rrX: rrXW, rrZ, rrHW, nF, ferryQ, nTrees, treeX, treeZ,
    nLM, lmKey, lmX, lmY, lmZ, lmYaw, lmP1, lmP2, lmP3 };
}

module.exports = { loadCityBin };

if (require.main === module) {
  const d = loadCityBin(process.argv[2] || 'assets/shanghai/city.bin');
  console.log('nB=' + d.nB, 'nR=' + d.nR, 'nGE=' + d.nGE, 'nTrees=' + d.nTrees, 'landmarks=' + d.nLM);
  for (let i = 0; i < d.nLM; i++) console.log(d.lmKey[i], d.lmX[i].toFixed(1), d.lmY[i].toFixed(1), d.lmZ[i].toFixed(1), 'P=', d.lmP1[i], d.lmP2[i], d.lmP3[i]);
}
