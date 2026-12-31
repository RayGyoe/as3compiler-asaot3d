package {
import city.NycShaderLib;
import city.NycTables;
import flash.display.BitmapData;
import flash.display.Sprite;
import flash.display.Stage3D;
import flash.events.Event;
import flash.display3D.Context3D;
import flash.display3D.Context3DMipFilter;
import flash.display3D.Context3DRenderMode;
import flash.display3D.Context3DTextureFilter;
import flash.display3D.Context3DVertexBufferFormat;
import flash.display3D.Context3DWrapMode;
import flash.display3D.Context3DNative;
import flash.display3D.IndexBuffer3D;
import flash.display3D.NativeProgram3D;
import flash.display3D.VertexBuffer3D;
import flash.display3D.textures.Texture;
import flash.utils.ByteArray;

// Batch 35 runtime verification of NycTables + NycShaderLib on real GPUs.
// Runs identically on native D3D12 (tables loaded via file:/// URLLoader) and
// browser WebGL2 (tables loaded via ./assets/ HTTP fetch + ByteArray.uncompress).
// All float-precision assertions encode min(err/tol, 1)*200 into the red byte and
// pass iff R < 200 (avoids backbuffer 8-bit clamping/rounding of raw floats).
public class TablesProbe extends Sprite {
  private var c:Context3D;
  private var c3n:Context3DNative;
  private var vb:VertexBuffer3D;
  private var ib:IndexBuffer3D;
  private var t:NycTables;
  private var pass:int = 0;
  private var fail:int = 0;
  private var progs:Object = {};
  private var seed:int = 0x2545f491;
  private var noiseBytes:ByteArray;

  // Loop-current values read by synchronous setup closures (no loop var capture).
  private var fA:Number = 0, fB:Number = 0, fC:Number = 0;
  private var v4A:Array = null, v4B:Array = null, v3A:Array = null, v3B:Array = null;
  private var c0:Array = null, c1:Array = null, c2:Array = null, c3:Array = null;

  private static const VS:String =
    "#version 300 es\n" +
    "layout(location=0) in vec2 aPos;\n" +
    "out vec2 vUV;\n" +
    "void main() { vUV = aPos * 0.5 + 0.5; gl_Position = vec4(aPos, 0.0, 1.0); }\n";

  private static const ENC:String =
    "float encErr(float err, float tol) { return min(err / tol, 1.0) * (200.0 / 255.0); }\n";

  public function TablesProbe() {
    super();
    trace("TablesProbe ctor base=" + ProbePaths.BASE_URL);
    addEventListener(Event.ADDED_TO_STAGE, onAdded);
  }

  private function onAdded(e:Event):void {
    removeEventListener(Event.ADDED_TO_STAGE, onAdded);
    addEventListener(Event.ENTER_FRAME, onEnter);
  }

  private var s3d:Stage3D;
  private var requested:Boolean = false;
  private var waitFrames:int = 0;
  private var done:Boolean = false;

  private function onEnter(e:Event):void {
    if (done) return;
    if (stage == null || stage.stage3Ds.length == 0) return;
    if (s3d == null) s3d = stage.stage3Ds[0];
    if (s3d.context3D == null) {
      if (!requested) { requested = true; s3d.requestContext3D(Context3DRenderMode.AUTO); }
      if (++waitFrames > 600) { trace("TABLES-PROBE-DONE pass=0 fail=1 (context3D timeout)"); done = true; }
      return;
    }
    c = s3d.context3D;
    c.configureBackBuffer(64, 64, 0, false);
    done = true;
    removeEventListener(Event.ENTER_FRAME, onEnter);
    c3n = Context3DNative.fromContext(c);
    vb = c.createVertexBuffer(3, 2);
    vb.uploadFromVector(Vector.<Number>([-1, -1, 3, -1, -1, 3]), 0, 3);
    ib = c.createIndexBuffer(3);
    ib.uploadFromVector(Vector.<uint>([0, 1, 2]), 0, 3);

    try {
      NycTables.loadFromBase(c, ProbePaths.BASE_URL, onTablesReady, onTablesError, true);
    } catch (err:Error) {
      trace("FAIL tables sync error: " + err.message);
      trace("TABLES-PROBE-DONE pass=" + pass + " fail=" + (fail + 1));
    }
  }

  private function onTablesError(err:Error):void {
    trace("FAIL tables load error: " + err.message);
    trace("TABLES-PROBE-DONE pass=" + pass + " fail=" + (fail + 1));
  }

  private function check(cond:Boolean, msg:String):void {
    if (cond) { pass++; trace("PASS " + msg); }
    else { fail++; trace("FAIL " + msg); }
  }

  private function nextNoiseByte():uint {
    seed ^= (seed << 13);
    seed ^= (seed >>> 17);
    seed ^= (seed << 5);
    return uint((seed >>> 24) & 0xFF);
  }

  private static function halfToFloat(h:uint):Number {
    var s:Number = (h & 0x8000) ? -1.0 : 1.0;
    var e:int = (h >> 10) & 0x1F;
    var m:uint = h & 0x3FF;
    if (e == 0) return s * Math.pow(2, -14) * (m / 1024.0);
    if (e == 31) return s * 1e30;
    return s * Math.pow(2, e - 15) * (1.0 + m / 1024.0);
  }

  private function setSamplers(wrap:String, filter:String, mip:String):void {
    for (var u:int = 0; u < 8; u++) c3n.setSamplerStateAtStage(1, u, wrap, filter, mip);
  }

  private function prog(key:String, fsBody:String):NativeProgram3D {
    if (progs[key] != null) return progs[key] as NativeProgram3D;
    var p:NativeProgram3D = c3n.uploadProgram(VS, fsBody);
    if (!p.ok) trace("SHADER COMPILE ERROR [" + key + "]: " + p.infoLog);
    progs[key] = p;
    return p;
  }

  private function renderCenterColor(p:NativeProgram3D, tex:Texture):int {
    c3n.setBackBuffer();
    c.clear(0, 0, 0, 1);
    c.setVertexBufferAt(0, vb, 0, Context3DVertexBufferFormat.FLOAT_2);
    c3n.useProgram(p);
    if (tex != null) c3n.bindTexture(p, "uTex", tex);
    c3n.drawTriangles(p, ib, 0, 1);
    return readBackRedGreenBlue();
  }

  // renderCenterColor with setup callback executed after useProgram/bindTexture and before draw
  private function renderWithSetup(p:NativeProgram3D, tex:Texture, wrap:String, filter:String, mip:String, setup:Function):int {
    c3n.setBackBuffer();
    c.clear(0, 0, 0, 1);
    c.setVertexBufferAt(0, vb, 0, Context3DVertexBufferFormat.FLOAT_2);
    c3n.useProgram(p);
    if (tex != null) c3n.bindTexture(p, "uTex", tex);
    setSamplers(wrap, filter, mip);
    if (setup != null) setup(p);
    c3n.drawTriangles(p, ib, 0, 1);
    return readBackRedGreenBlue();
  }

  private function readBackRedGreenBlue():int {
    var bb:BitmapData = new BitmapData(64, 64, false, 0);
    c.drawToBitmapData(bb);
    var px:int = bb.getPixel(32, 32);
    bb.dispose();
    return px;
  }

  private function drawEnc(key:String, fsBody:String, lib:String, tex:Texture, wrap:String, filter:String, mip:String, setup:Function):int {
    var src:String = "#version 300 es\nprecision highp float;\nuniform sampler2D uTex;\n" + lib + ENC + fsBody;
    var p:NativeProgram3D = prog(key, src);
    if (!p.ok) { fail++; return 0xFFFF; }
    return renderWithSetup(p, tex, wrap, filter, mip, setup);
  }

  private function redOf(px:int):int { return (px >> 16) & 0xFF; }

  private function onTablesReady(tables:NycTables):void {
    this.t = tables;
    trace("TABLES-LOADED hm=" + t.hmW + "x" + t.hmH);
    try {
      runChecks();
    } catch (e:Error) {
      trace("FAIL uncaught check exception: " + e.message + " stack=" + e.getStackTrace());
      fail++;
    }
    c3n.setBackBuffer();
    trace("TABLES-SUMMARY pass=" + pass + " fail=" + fail);
    trace("TABLES-PROBE-DONE pass=" + pass + " fail=" + fail);
  }

  private function readHalfAt(ba:ByteArray, byteOffset:uint):Number {
    ba.position = byteOffset;
    return halfToFloat(ba.readUnsignedShort());
  }

  private function readF32At(ba:ByteArray, byteOffset:uint):Number {
    ba.position = byteOffset;
    return ba.readFloat();
  }

  private static function expected4(v0:Number, v1:Number, v2:Number, v3:Number):Array { return [v0, v1, v2, v3]; }

  private function runChecks():void {
    var REPEAT:String = Context3DWrapMode.REPEAT, CLAMP:String = Context3DWrapMode.CLAMP;
    var NEAR:String = Context3DTextureFilter.NEAREST, LIN:String = Context3DTextureFilter.LINEAR;
    var MIPN:String = Context3DMipFilter.MIPNEAREST;

    // 1) Manifest + cross-check metadata
    var cc:Object = t.manifest.crossChecks;
    check(t.noiseTable != null && t.waterWave != null && t.heightMap != null && t.dfgLut != null && t.pmremSynth != null && t.pmremGolden != null, "all 6 batch-35 GPU table textures created");
    check(t.hmW == 1248 && t.hmH == 3501 && t.hmMinX == -2242 && t.hmMinZ == -7316 && t.hmCell == 4, "heightmap metadata dimensions/min/cell match reference pin");
    check(int(cc.waterAllMipsExactHalfWords) == 349524 && int(cc.noiseM0ExactBytes) == 262144 && Boolean(cc.dfgExactBytesVsThreeDataAndT20) && int(cc.heightmapF32ToR16fExactCells) == int(cc.heightmapTotalCells), "manifest offline cross-checks all exact (water 349524 half words, noise 262144 B, DFG three DATA, height 4369248 cells)");
    var mf:Array = t.manifest.files as Array;
    var nNoiseMips:int = 0, nWaterMips:int = 0, nHmBytes:int = 0;
    for (var fi:int = 0; fi < mf.length; fi++) {
      var fo:Object = mf[fi];
      if (fo.name == "noiseTableRGBA16FMips") nNoiseMips = (fo.mipLevels as Array).length;
      if (fo.name == "waterWaveRGBA16FMips") nWaterMips = (fo.mipLevels as Array).length;
      if (fo.name == "heightmapF32") nHmBytes = int(fo.rawBytes);
    }
    var truthN:int = (t.manifest.pmremTruth.points as Array).length;
    trace("TABLES-SECTIONS manifestFiles=" + mf.length + " noiseMipLevels=" + nNoiseMips + " waterMipLevels=" + nWaterMips + " heightRawBytes=" + nHmBytes + " pmremTruthPoints=" + truthN);
    check(mf.length == 5 && nNoiseMips == 9 && nWaterMips == 9 && nHmBytes == 1248 * 3501 * 4 && truthN == 240, "manifest sections/mip chain lengths/raw byte lengths/240 truth records exact");

    // 2) Octahedral normal roundtrip over 26 directions (error < 1e-3)
    var dirs:Array = [
      [1,0,0],[-1,0,0],[0,1,0],[0,-1,0],[0,0,1],[0,0,-1],
      [1,1,0],[-1,1,0],[1,-1,0],[-1,-1,0],[1,0,1],[-1,0,1],[1,0,-1],[-1,0,-1],[0,1,1],[0,1,-1],[0,-1,1],[0,-1,-1],
      [1,2,3],[-3,1,2],[2,-3,1],[-2,-3,-1],[0.001,-0.002,-1],[0.0004,0.0007,-1],[1,1,1],[-1,-1,-1]
    ];
    var octWorstR:int = 0;
    var fsOct:String = "uniform vec3 uDir; layout(location=0) out vec4 o0;\nvoid main(){ vec3 u = normalize(uDir); vec2 p = packNormalOct(u); vec3 r = unpackNormalOct(p); float e = max(abs(r.x-u.x), max(abs(r.y-u.y), abs(r.z-u.z))); o0 = vec4(encErr(e, 0.001), 0.0, 0.0, 1.0); }";
    for (var di:int = 0; di < dirs.length; di++) {
      var d:Array = dirs[di];
      var len:Number = Math.sqrt(d[0]*d[0]+d[1]*d[1]+d[2]*d[2]);
      fA = d[0]/len; fB = d[1]/len; fC = d[2]/len;
      var px:int = drawEnc("oct", fsOct, NycShaderLib.COMMON, null, CLAMP, NEAR, MIPN, function(p:NativeProgram3D):void {
        c3n.setUniform4f(p, "uDir", fA, fB, fC, 0);
      });
      var rr:int = redOf(px);
      if (rr > octWorstR) octWorstR = rr;
    }
    check(octWorstR < 200, "packNormalOct/unpackNormalOct 26 directions max error < 1e-3 (worst enc byte " + octWorstR + "/200)");

    // 3) Noise lattice exact values + tableNoiseFine vs CPU PRNG
    seed = 0x2545f491;
    noiseBytes = new ByteArray();
    for (var nb:int = 0; nb < 256 * 256 * 4; nb++) noiseBytes.writeByte(nextNoiseByte());
    var latCells:Array = [[0,0],[1,0],[0,1],[5,7],[255,255],[256,0],[-3,17],[128,254]];
    var latOk:Boolean = true, latWorst:int = 0;
    for (var lc:int = 0; lc < latCells.length; lc++) {
      var lx:int = int(latCells[lc][0]), ly:int = int(latCells[lc][1]);
      var wx:int = ((lx % 256) + 256) % 256, wy:int = ((ly % 256) + 256) % 256;
      var o:uint = uint((wy * 256 + wx) * 4);
      v4A = expected4(Number(noiseBytes[o]) / 255.0, Number(noiseBytes[o + 1]) / 255.0, Number(noiseBytes[o + 2]) / 255.0, Number(noiseBytes[o + 3]) / 255.0);
      fA = lx; fB = ly;
      var fsCell:String = "uniform vec2 uCell; uniform vec4 uExp; layout(location=0) out vec4 o0;\nvoid main(){ vec4 v = tableCell(uTex, uCell); float e = max(abs(v.x-uExp.x), max(abs(v.y-uExp.y), max(abs(v.z-uExp.z), abs(v.w-uExp.w)))); o0 = vec4(encErr(e, 0.0005), 0, 0, 1); }";
      var pCell:int = drawEnc("cell", fsCell, NycShaderLib.COMMON, t.noiseTable, REPEAT, NEAR, MIPN, function(p:NativeProgram3D):void {
        c3n.setUniform4f(p, "uCell", fA, fB, 0, 0);
        c3n.setUniform4f(p, "uExp", v4A[0], v4A[1], v4A[2], v4A[3]);
      });
      var cr:int = redOf(pCell);
      if (cr > latWorst) latWorst = cr;
      if (cr >= 200) latOk = false;
    }
    check(latOk, "tableCell exact PRNG lattice values (8 cells incl. wrap + negative indices, err < 5e-4, worst=" + latWorst + ")");

    var finePts:Array = [[12.3,45.7],[-13.25,88.1],[255.9,254.4],[300.2,-7.8],[1.5,2.5]];
    var fineOk:Boolean = true, fineWorst:int = 0;
    for (var fp:int = 0; fp < finePts.length; fp++) {
      var fx0:Number = finePts[fp][0], fy0:Number = finePts[fp][1];
      var ix:int = Math.floor(fx0), iy:int = Math.floor(fy0);
      var ufx:Number = fx0 - ix, ufy:Number = fy0 - iy;
      var ux:Number = ufx * ufx * (3 - 2 * ufx), uy:Number = ufy * ufy * (3 - 2 * ufy);
      var expF:Array = [0,0,0,0];
      for (var ch:int = 0; ch < 4; ch++) {
        var a00:Number = noiseByteAt(ix, iy, ch), a10:Number = noiseByteAt(ix + 1, iy, ch);
        var a01:Number = noiseByteAt(ix, iy + 1, ch), a11:Number = noiseByteAt(ix + 1, iy + 1, ch);
        var v0:Number = a00 * (1 - ux) + a10 * ux, v1:Number = a01 * (1 - ux) + a11 * ux;
        expF[ch] = v0 * (1 - uy) + v1 * uy;
      }
      v4A = expF; fA = fx0; fB = fy0;
      var fsFine:String = "uniform vec2 uP; uniform vec4 uExp; layout(location=0) out vec4 o0;\nvoid main(){ vec4 v = tableNoiseFine(uTex, uP); float e = max(abs(v.x-uExp.x), max(abs(v.y-uExp.y), max(abs(v.z-uExp.z), abs(v.w-uExp.w)))); o0 = vec4(encErr(e, 0.001), 0, 0, 1); }";
      var pxF:int = drawEnc("fine", fsFine, NycShaderLib.COMMON, t.noiseTable, REPEAT, NEAR, MIPN, function(p3:NativeProgram3D):void {
        c3n.setUniform4f(p3, "uP", fA, fB, 0, 0);
        c3n.setUniform4f(p3, "uExp", v4A[0], v4A[1], v4A[2], v4A[3]);
      });
      var fr:int = redOf(pxF);
      if (fr > fineWorst) fineWorst = fr;
      if (fr >= 200) fineOk = false;
    }
    check(fineOk, "tableNoiseFine 4-tap full-precision interpolation matches CPU (5 positions, err < 1e-3, worst=" + fineWorst + ")");

    // tableNoise single-fetch hardware bilinear (LINEAR filter, smoothstep weights, 1/256 fixed-point sampler tolerance)
    var tnoiseOk:Boolean = true;
    for (var tn:int = 0; tn < finePts.length; tn++) {
      var tx0:Number = finePts[tn][0], ty0:Number = finePts[tn][1];
      var tix:int = Math.floor(tx0), tiy:int = Math.floor(ty0);
      var tuf:Number = tx0 - tix, tvf:Number = ty0 - tiy;
      var tux:Number = tuf * tuf * (3 - 2 * tuf), tuy:Number = tvf * tvf * (3 - 2 * tvf);
      // quantize bilinear weights to 1/256 fixed-point step (D3D hardware sampler weight quantization)
      var wqx:Number = Math.round(tux * 256) / 256, wqy:Number = Math.round(tuy * 256) / 256;
      var te:Array = [0,0,0,0];
      for (var tc:int = 0; tc < 4; tc++) {
        var b00:Number = noiseByteAt(tix, tiy, tc), b10:Number = noiseByteAt(tix + 1, tiy, tc);
        var b01:Number = noiseByteAt(tix, tiy + 1, tc), b11:Number = noiseByteAt(tix + 1, tiy + 1, tc);
        var w0:Number = b00 * (1 - wqx) + b10 * wqx, w1:Number = b01 * (1 - wqx) + b11 * wqx;
        te[tc] = w0 * (1 - wqy) + w1 * wqy;
      }
      v4A = te; fA = tx0; fB = ty0;
      var fsTN:String = "uniform vec2 uP; uniform vec4 uExp; layout(location=0) out vec4 o0;\nvoid main(){ vec4 v = tableNoise(uTex, uP); float e = max(abs(v.x-uExp.x), max(abs(v.y-uExp.y), max(abs(v.z-uExp.z), abs(v.w-uExp.w)))); o0 = vec4(encErr(e, 0.003), 0, 0, 1); }";
      var pxTN:int = drawEnc("tableNoiseHW", fsTN, NycShaderLib.COMMON, t.noiseTable, REPEAT, LIN, MIPN, function(pn:NativeProgram3D):void {
        c3n.setUniform4f(pn, "uP", fA, fB, 0, 0);
        c3n.setUniform4f(pn, "uExp", v4A[0], v4A[1], v4A[2], v4A[3]);
      });
      if (redOf(pxTN) >= 200) tnoiseOk = false;
    }
    check(tnoiseOk, "tableNoise single textureLod HW bilinear (LINEAR) matches CPU fixed-point-weight reference (5 points, err < 0.003)");

    // 4) Custom mip chain levels on noise and water wave (texelFetch per level)
    var noiseMips:Array = null, waterMips:Array = null;
    for (var mi:int = 0; mi < (t.manifest.files as Array).length; mi++) {
      var fm:Object = t.manifest.files[mi];
      if (fm.name == "noiseTableRGBA16FMips") noiseMips = fm.mipLevels;
      if (fm.name == "waterWaveRGBA16FMips") waterMips = fm.mipLevels;
    }
    var mipChecks:Array = [[noiseMips, 1], [noiseMips, 4], [noiseMips, 8], [waterMips, 1], [waterMips, 3], [waterMips, 5], [waterMips, 8]];
    var mipOk:Boolean = true, mipWorst:int = 0;
    for (var mc:int = 0; mc < mipChecks.length; mc++) {
      var mlv:int = int(mipChecks[mc][1]);
      var ml:Object = (mipChecks[mc][0] as Array)[mlv];
      var mw:int = int(ml.w), mh:int = int(ml.h);
      var sx:int = mw >> 1, sy:int = mh >> 1;
      var moff:uint = uint(ml.byteOffset) + uint((sy * mw + sx) * 8);
      var srcBa:ByteArray = (mc < 3) ? t.rawNoise : t.rawWater;
      v4A = expected4(readHalfAt(srcBa, moff), readHalfAt(srcBa, moff + 2), readHalfAt(srcBa, moff + 4), readHalfAt(srcBa, moff + 6));
      fA = mlv;
      var fsMip:String = "uniform vec4 uExp; uniform float uLod; layout(location=0) out vec4 o0;\nvoid main(){ int lod = int(uLod + 0.5); ivec2 sz = textureSize(uTex, lod); vec4 v = texelFetch(uTex, ivec2(sz.x/2, sz.y/2), lod); float e = max(abs(v.x-uExp.x), max(abs(v.y-uExp.y), max(abs(v.z-uExp.z), abs(v.w-uExp.w)))); o0 = vec4(encErr(e, 0.002), 0, 0, 1); }";
      var texForMip:Texture = (mc < 3) ? t.noiseTable : t.waterWave;
      var pxM:int = drawEnc("mipTex", fsMip, NycShaderLib.COMMON, texForMip, REPEAT, LIN, MIPN, function(p4:NativeProgram3D):void {
        c3n.setUniform4f(p4, "uExp", v4A[0], v4A[1], v4A[2], v4A[3]);
        c3n.setUniform4f(p4, "uLod", fA, 0, 0, 0);
      });
      var mr:int = redOf(pxM);
      if (mr > mipWorst) mipWorst = mr;
      if (mr >= 200) mipOk = false;
    }
    check(mipOk, "custom mip chain levels 1/3/4/5/8 uploaded to exact GPU subresources (7 texelFetch checks, err < 0.002, worst=" + mipWorst + ")");

    // textureLod at explicit non-zero mip (lod 2) with MIPNEAREST: must not be clamped to level 0
    var ml2:Object = (waterMips as Array)[2];
    var mw2:int = int(ml2.w), mh2:int = int(ml2.h);
    var px2:int = mw2 >> 1, py2:int = mh2 >> 1;
    var moff2:uint = uint(ml2.byteOffset) + uint((py2 * mw2 + px2) * 8);
    v4A = expected4(readHalfAt(t.rawWater, moff2), readHalfAt(t.rawWater, moff2 + 2), readHalfAt(t.rawWater, moff2 + 4), readHalfAt(t.rawWater, moff2 + 6));
    v4B = expected4((px2 + 0.5) / mw2, (py2 + 0.5) / mh2, 0, 0);
    var fsLod2:String = "uniform vec4 uExp; uniform vec2 uUV; layout(location=0) out vec4 o0;\nvoid main(){ vec4 v = textureLod(uTex, uUV, 2.0); float e = max(abs(v.x-uExp.x), max(abs(v.y-uExp.y), max(abs(v.z-uExp.z), abs(v.w-uExp.w)))); o0 = vec4(encErr(e, 0.002), 0, 0, 1); }";
    var pxL2:int = drawEnc("lod2Water", fsLod2, NycShaderLib.COMMON, t.waterWave, REPEAT, LIN, MIPN, function(pl:NativeProgram3D):void {
      c3n.setUniform4f(pl, "uExp", v4A[0], v4A[1], v4A[2], v4A[3]);
      c3n.setUniform4f(pl, "uUV", v4B[0], v4B[1], 0, 0);
    });
    check(redOf(pxL2) < 200, "textureLod explicit mip 2 with MIPNEAREST reads mip 2 (not clamped to level 0), err < 0.002 (enc=" + redOf(pxL2) + ")");

    // Water LEAN channel semantics: mean slope ~0 and mean squared-slope ~1 at mip 0
    var sumB:Number = 0, sumX:Number = 0;
    for (var wi:int = 0; wi < 256 * 256; wi++) {
      sumX += readHalfAt(t.rawWater, wi * 8);
      sumB += readHalfAt(t.rawWater, wi * 8 + 4);
    }
    check(Math.abs(sumB / 65536.0 - 1.0) < 0.01 && Math.abs(sumX / 65536.0) < 0.02, "water wave LEAN mip0 statistics (mean slope ~0, mean squared-slope = 1: B=" + (sumB/65536).toFixed(4) + ")");

    // 5) Height map lookupHeightMap on GPU vs CPU Float32 (incl. outside bounds = 0)
    var wzPts:Array = [[0.0,0.0],[-22.0,-7310.0],[300.0,-1200.0],[-900.0,100.0],[-5000.0,0.0],[10000.0,0.0],[0.0,-20000.0],[640.5,-3001.25]];
    var hmOk:Boolean = true, hmWorst:int = 0;
    for (var hp:int = 0; hp < wzPts.length; hp++) {
      var hx:Number = wzPts[hp][0], hz:Number = wzPts[hp][1];
      var ci:int = Math.floor((hx - t.hmMinX) / t.hmCell), cj:int = Math.floor((hz - t.hmMinZ) / t.hmCell);
      fC = (ci < 0 || cj < 0 || ci >= t.hmW || cj >= t.hmH) ? 0 : readF32At(t.rawHeight, (cj * t.hmW + ci) * 4);
      fA = hx; fB = hz;
      var fsH:String = "uniform vec2 uWXZ; uniform float uExp; layout(location=0) out vec4 o0;\nvoid main(){ float h = lookupHeightMap(uTex, vec2(-2242.0, -7316.0), 4.0, uWXZ); o0 = vec4(encErr(abs(h - uExp), 0.005), 0, 0, 1); }";
      var pxH:int = drawEnc("height", fsH, NycShaderLib.COMMON, t.heightMap, CLAMP, NEAR, MIPN, function(p5:NativeProgram3D):void {
        c3n.setUniform4f(p5, "uWXZ", fA, fB, 0, 0);
        c3n.setUniform4f(p5, "uExp", fC, 0, 0, 0);
      });
      var hr:int = redOf(pxH);
      if (hr > hmWorst) hmWorst = hr;
      if (hr >= 200) hmOk = false;
    }
    check(hmOk, "lookupHeightMap R32F texelFetch lookup matches CPU Float32 at 8 world positions (incl. out-of-bounds 0, err < 5mm)");

    // 6) DFG LUT GPU sampling vs CPU bilinear (RG16F linear filter) + multiscattering formula < 1e-4
    var dfgCases:Array = [[0.0,1.0],[0.3,0.5],[0.7,0.2],[1.0,0.0],[0.45,0.85]];
    var dfgLutOk:Boolean = true, dfgWorst:int = 0;
    for (var dc:int = 0; dc < dfgCases.length; dc++) {
      fA = dfgCases[dc][0]; fB = dfgCases[dc][1];
      fC = cpuDfgBilinear(fA, fB, true);
      var dfgExpY:Number = cpuDfgBilinear(fA, fB, false);
      v3A = [fC, dfgExpY, 0];
      var fsDfg:String = "uniform vec2 uRD; uniform vec2 uExp; layout(location=0) out vec4 o0;\nvoid main(){ vec2 fab = sampleDfgLut(uTex, uRD.x, uRD.y); o0 = vec4(encErr(max(abs(fab.x-uExp.x), abs(fab.y-uExp.y)), 0.01), 0, 0, 1); }";
      var pxD:int = drawEnc("dfg", fsDfg, NycShaderLib.COMMON + NycShaderLib.ENV_BRDF, t.dfgLut, CLAMP, LIN, MIPN, function(p6:NativeProgram3D):void {
        c3n.setUniform4f(p6, "uRD", fA, fB, 0, 0);
        c3n.setUniform4f(p6, "uExp", v3A[0], v3A[1], 0, 0);
      });
      var dr:int = redOf(pxD);
      if (dr > dfgWorst) dfgWorst = dr;
      if (dr >= 200) dfgLutOk = false;
    }
    check(dfgLutOk, "sampleDfgLut textureLod(...,0) RG16F bilinear matches CPU DFG_LUT (5 UVs, err < 0.01, worst=" + dfgWorst + ")");

    var msCases:Array = [
      [[0.99,0.01],[0.04,0.04,0.04],1.0],
      [[0.86,0.14],[0.04,0.04,0.04],1.0],
      [[0.5,0.4],[0.9,0.65,0.12],1.0],
      [[0.35,0.55],[0.04,0.04,0.04],0.6],
      [[0.7,0.2],[0.75,0.72,0.68],0.9]
    ];
    var msOk:Boolean = true, msWorst:int = 0;
    for (var ms:int = 0; ms < msCases.length; ms++) {
      var fabA:Array = msCases[ms][0];
      var f0A:Array = msCases[ms][1];
      var f90A:Number = msCases[ms][2];
      var fx0:Number = fabA[0], fy0:Number = fabA[1];
      var ess:Number = fx0 + fy0, ems:Number = 1 - ess;
      var expS:Array = [0,0,0], expM:Array = [0,0,0];
      for (var mc2:int = 0; mc2 < 3; mc2++) {
        var fr0:Number = f0A[mc2];
        var fss:Number = fr0 * fx0 + f90A * fy0;
        var favg:Number = fr0 + (1 - fr0) * 0.047619;
        var fms:Number = (fss * favg) / (1 - ems * favg);
        expS[mc2] = fss;
        expM[mc2] = fms * ems;
      }
      v3A = expS; v3B = expM; v4A = [fabA[0], fabA[1], f0A[0], f0A[1]];
      fA = f90A; fB = f0A[2];
      var fsMs:String = "uniform vec2 uFab; uniform vec3 uF0; uniform float uF90; uniform vec3 uES; uniform vec3 uEM; layout(location=0) out vec4 o0;\nvoid main(){ vec3 s = vec3(0.0), m = vec3(0.0); computeMultiscattering(uFab, uF0, uF90, s, m); float e = max(max(abs(s.r-uES.r), abs(s.g-uES.g)), max(abs(s.b-uES.b), max(abs(m.r-uEM.r), max(abs(m.g-uEM.g), abs(m.b-uEM.b))))); o0 = vec4(encErr(e, 0.0001), 0, 0, 1); }";
      var pxMs:int = drawEnc("ms", fsMs, NycShaderLib.ENV_BRDF, null, CLAMP, NEAR, MIPN, function(p7:NativeProgram3D):void {
        c3n.setUniform4f(p7, "uFab", v4A[0], v4A[1], 0, 0);
        c3n.setUniform4f(p7, "uF0", v4A[2], v4A[3], fB, 0);
        c3n.setUniform4f(p7, "uF90", fA, 0, 0, 0);
        c3n.setUniform4f(p7, "uES", v3A[0], v3A[1], v3A[2], 0);
        c3n.setUniform4f(p7, "uEM", v3B[0], v3B[1], v3B[2], 0);
      });
      var msr:int = redOf(pxMs);
      if (msr > msWorst) msWorst = msr;
      if (msr >= 200) msOk = false;
    }
    check(msOk, "r188 computeMultiscattering GLSL matches reference formula (< 1e-4 across 5 dielectric/metallic/grazing cases, worst=" + msWorst + ")");

    // 7) Depth reconstruction: 10m / 100m / 500m planes, D3D12 [0,1] and WebGL [-1,1] conventions (< 0.05 m)
    var depthChecks:Array = runDepthPlanes();
    check(int(depthChecks[1]) == 0, "viewPosFromDepth + linearDist plane reconstruction 10/100/500 m < 0.05 m in BOTH D3D and WebGL NDC conventions (maxEncR=" + depthChecks[0] + ")");

    // 8) PMREM synthetic atlas: exact GPU vs CPU bilinear mirror of 16-slice layout (no cross-tile bleed, wrap, LOD)
    var synthDirs:Array = [[0.3,0.9,0.2],[0.7,0.03,-0.7],[-1,0.05,0.001],[1,0.02,-0.001],[0.02,0.99,0.02],[0.1,-0.95,0.2],[0.001,0.3,1],[0.4,0.4,0.8]];
    var synthRoughs:Array = [0.0, 0.137, 0.5, 0.833, 1.0];
    var synthWorst:int = 0;
    for (var si:int = 0; si < synthDirs.length; si++) {
      var sd:Array = synthDirs[si];
      var sl:Number = Math.sqrt(sd[0]*sd[0]+sd[1]*sd[1]+sd[2]*sd[2]);
      fA = sd[0]/sl; fB = sd[1]/sl; fC = sd[2]/sl;
      for (var sr:int = 0; sr < synthRoughs.length; sr++) {
        var rgh:Number = synthRoughs[sr];
        var expC:Array = cpuSynthSample(fA, fB, fC, rgh);
        v3A = expC;
        fRough = rgh;
        var fsPm:String = "uniform vec3 uDir; uniform float uRough; uniform vec3 uExp; layout(location=0) out vec4 o0;\nvoid main(){ vec3 c = samplePmremAtlas(uTex, uDir, uRough); float e = max(abs(c.r-uExp.r), max(abs(c.g-uExp.g), abs(c.b-uExp.b))); o0 = vec4(encErr(e, 0.004), 0, 0, 1); }";
        var pxP:int = drawEnc("pmSynth", fsPm, NycShaderLib.COMMON + NycShaderLib.PMREM_ATLAS, t.pmremSynth, CLAMP, NEAR, MIPN, function(p8:NativeProgram3D):void {
          c3n.setUniform4f(p8, "uDir", fA, fB, fC, 0);
          c3n.setUniform4f(p8, "uRough", fRough, 0, 0, 0);
          c3n.setUniform4f(p8, "uExp", v3A[0], v3A[1], v3A[2], 0);
        });
        var pr:int = redOf(pxP);
        if (pr > synthWorst) synthWorst = pr;
      }
    }
    check(synthWorst < 200, "samplePmremAtlas on 16-slice synth atlas matches CPU layout mirror (40 dir/rough points incl. wrap & poles, err < 0.004; worstEnc=" + synthWorst + ")");

    // 9) PMREM real reference IBL vs reference pmremTexture 240 GPU truth points (Reinhard space)
    var truthPts:Array = t.manifest.pmremTruth.points as Array;
    var sliceN:int = 0, offN:int = 0;
    var sliceSum:Number = 0, sliceMax:Number = 0;
    var offSum:Number = 0, offMax:Number = 0;
    var fsGold:String = "uniform vec3 uDir; uniform float uRough; layout(location=0) out vec4 o0;\nvoid main(){ vec3 c = samplePmremAtlas(uTex, uDir, uRough); vec3 r = c / (vec3(1.0) + c); o0 = vec4(r, 1.0); }";
    var pGold:NativeProgram3D = prog("pmGold", "#version 300 es\nprecision highp float;\nuniform sampler2D uTex;\n" + NycShaderLib.COMMON + NycShaderLib.PMREM_ATLAS + fsGold);
    for (var tp:int = 0; tp < truthPts.length; tp++) {
      var pt:Object = truthPts[tp];
      var pd:Array = pt.dir as Array;
      v3A = pd; fA = Number(pt.rough);
      var prgb:Array = pt.rgb as Array;
      var exR:Number = prgb[0] / (1.0 + prgb[0]), exG:Number = prgb[1] / (1.0 + prgb[1]), exB:Number = prgb[2] / (1.0 + prgb[2]);
      var pxG:int = renderWithSetup(pGold, t.pmremGolden, CLAMP, NEAR, MIPN, function(pg:NativeProgram3D):void {
        c3n.setUniform4f(pg, "uDir", v3A[0], v3A[1], v3A[2], 0);
        c3n.setUniform4f(pg, "uRough", fA, 0, 0, 0);
      });
      var gR:Number = ((pxG >> 16) & 0xFF) / 255.0, gG:Number = ((pxG >> 8) & 0xFF) / 255.0, gB:Number = (pxG & 0xFF) / 255.0;
      var dMax:Number = Math.max(Math.abs(gR - exR), Math.max(Math.abs(gG - exG), Math.abs(gB - exB)));
      var dMean:Number = (Math.abs(gR - exR) + Math.abs(gG - exG) + Math.abs(gB - exB)) / 3.0;
      if (Boolean(pt.exactSlice)) {
        sliceN++; sliceSum += dMean; if (dMax > sliceMax) sliceMax = dMax;       } else {
        offN++; offSum += dMean; if (dMax > offMax) offMax = dMax;
      }
    }
    var sliceMean:Number = sliceSum / sliceN, offMean:Number = offSum / offN;
    trace("PMREM-WORST-SUMMARY maxSliceCh=" + sliceMax.toFixed(5) + " maxOffCh=" + offMax.toFixed(5));
    trace("PMREM-GOLDEN-TRUTH sliceExact(n=" + sliceN + ") Reinhard meanErr=" + sliceMean.toFixed(5) + " maxChannelErr=" + sliceMax.toFixed(5) + "; offSlice(n=" + offN + ") meanErr=" + offMean.toFixed(5) + " maxChannelErr=" + offMax.toFixed(5));
    check(sliceN == 120 && offN == 120 && sliceMean < 0.002 && sliceMax < 0.03, "PMREM atlas on exact slice roughness (k/15) matches reference pmremTexture (Reinhard mean < 0.002, max < 0.03)");
    check(offMean < 0.03, "PMREM atlas slice-blended at off-slice roughness tracks reference pmremTexture (Reinhard mean < 0.03; measured " + offMean.toFixed(5) + ")");
  }

  private var fRough:Number = 0;

  private function noiseByteAt(cx:int, cy:int, channel:int):Number {
    var wx:int = ((cx % 256) + 256) % 256, wy:int = ((cy % 256) + 256) % 256;
    return noiseBytes[(wy * 256 + wx) * 4 + channel] / 255.0;
  }

  private function cpuDfgBilinear(rough:Number, dotNV:Number, first:Boolean):Number {
    var ba:ByteArray = t.rawDfg;
    var txf:Number = rough * 16 - 0.5, tyf:Number = dotNV * 16 - 0.5;
    if (txf < 0) txf = 0; if (txf > 15) txf = 15;
    if (tyf < 0) tyf = 0; if (tyf > 15) tyf = 15;
    var fx:Number = Math.floor(txf), fy:Number = Math.floor(tyf);
    var wx:Number = txf - fx, wy:Number = tyf - fy;
    if (txf >= 15) wx = 0;
    if (tyf >= 15) wy = 0;
    var x0:int = int(fx), y0:int = int(fy);
    var x1:int = x0 < 15 ? x0 + 1 : 15, y1:int = y0 < 15 ? y0 + 1 : 15;
    var off:uint = first ? uint(0) : uint(2);
    var a:Number = readHalfAt(ba, (y0 * 16 + x0) * 4 + off);
    var b:Number = readHalfAt(ba, (y0 * 16 + x1) * 4 + off);
    var c:Number = readHalfAt(ba, (y1 * 16 + x0) * 4 + off);
    var d:Number = readHalfAt(ba, (y1 * 16 + x1) * 4 + off);
    return (a * (1 - wx) + b * wx) * (1 - wy) + (c * (1 - wx) + d * wx) * wy;
  }

  private function cpuSynthTexel(k:int, ix:int, iy:int):Array {
    var col:int = k % 4, row:int = int(k / 4);
    var gx:int = col * 256 + ix, gy:int = row * 128 + iy;
    var o:uint = uint((gy * 1024 + gx) * 8);
    return [readHalfAt(t.rawSynth, o), readHalfAt(t.rawSynth, o + 2), readHalfAt(t.rawSynth, o + 4)];
  }

  private function cpuSynthSample(nx:Number, ny:Number, nz:Number, rough:Number):Array {
    var u:Number = Math.atan2(nz, nx) / (2 * Math.PI) + 0.5;
    var tPolar:Number = Math.acos(ny < -1 ? -1 : (ny > 1 ? 1 : ny)) / Math.PI;
    var fx:Number = u * 256 - 0.5;
    var fyc:Number = tPolar * 128 - 0.5;
    if (fyc < 0) fyc = 0; if (fyc > 127) fyc = 127;
    var rf:Number = (rough < 0 ? 0 : (rough > 1 ? 1 : rough)) * 15;
    var k0:int = int(Math.floor(rf)), k1:int = k0 + 1 < 15 ? k0 + 1 : 15;
    var tr:Number = rf - Math.floor(rf);
    if (rf >= 15) tr = 0;
    var s0:Array = cpuSynthSlice(k0, fx, fyc), s1:Array = cpuSynthSlice(k1, fx, fyc);
    return [s0[0] * (1 - tr) + s1[0] * tr, s0[1] * (1 - tr) + s1[1] * tr, s0[2] * (1 - tr) + s1[2] * tr];
  }

  private function cpuSynthSlice(k:int, fx:Number, fyc:Number):Array {
    var xf:Number = Math.floor(fx), yf:Number = Math.floor(fyc);
    var tx:Number = fx - xf, ty:Number = fyc - yf;
    var x0:int = int(xf), y0:int = int(yf);
    var wx0:int = ((x0 % 256) + 256) % 256, wx1:int = (wx0 + 1) % 256;
    var y1:int = y0 < 127 ? y0 + 1 : 127;
    var c00:Array = cpuSynthTexel(k, wx0, y0), c10:Array = cpuSynthTexel(k, wx1, y0);
    var c01:Array = cpuSynthTexel(k, wx0, y1), c11:Array = cpuSynthTexel(k, wx1, y1);
    return [
      (c00[0]*(1-tx)+c10[0]*tx)*(1-ty) + (c01[0]*(1-tx)+c11[0]*tx)*ty,
      (c00[1]*(1-tx)+c10[1]*tx)*(1-ty) + (c01[1]*(1-tx)+c11[1]*tx)*ty,
      (c00[2]*(1-tx)+c10[2]*tx)*(1-ty) + (c01[2]*(1-tx)+c11[2]*tx)*ty
    ];
  }

  private function runDepthPlanes():Array {
    var fov:Number = 60 * Math.PI / 180, aspect:Number = 16 / 10, nearZ:Number = 0.5, farZ:Number = 2000;
    var f:Number = 1 / Math.tan(fov / 2);
    var m:Array = [
      f / aspect, 0, 0, 0,
      0, f, 0, 0,
      0, 0, (farZ + nearZ) / (nearZ - farZ), (2 * farZ * nearZ) / (nearZ - farZ),
      0, 0, -1, 0
    ];
    var inv:Array = invert4x4(m);
    var worstR:int = 0, bad:int = 0;
    var dists:Array = [10, 100, 500];
    for (var di:int = 0; di < dists.length; di++) {
      var dist:Number = dists[di];
      for (var uvi:int = 0; uvi < 2; uvi++) {
        var uvx:Number = uvi == 0 ? 0.31 : 0.68, uvy:Number = uvi == 0 ? 0.62 : 0.44;
        var vx:Number = (uvx * 2 - 1) * (dist / f) * aspect;
        var vy:Number = (uvy * 2 - 1) * (dist / f);
        var vz:Number = -dist;
        var cx:Number = m[0] * vx, cy:Number = m[5] * vy;
        var cz:Number = m[10] * vz + m[11], cw:Number = -vz;
        var ndcZ:Number = cz / cw;
        var dD3D:Number = ndcZ, dGL:Number = ndcZ * 0.5 + 0.5;
        c0 = [inv[0], inv[4], inv[8], inv[12]];
        c1 = [inv[1], inv[5], inv[9], inv[13]];
        c2 = [inv[2], inv[6], inv[10], inv[14]];
        c3 = [inv[3], inv[7], inv[11], inv[15]];
        for (var mode:int = 0; mode < 2; mode++) {
          fA = uvx; fB = uvy; fC = dist;
          v4A = [mode == 0 ? dD3D : dGL, 0, 0, 0];
          var fnBody:String = mode == 0
            ? "vec3 vp = viewPosFromDepthD3D(uUV, uD, Pinv); float lz = linearDistD3D(uD, 0.5, 2000.0);"
            : "vec3 vp = viewPosFromDepthWebGL(uUV, uD, Pinv); float lz = linearDistWebGL(uD, 0.5, 2000.0);";
          var fsD:String = "uniform vec2 uUV; uniform float uD; uniform vec4 pc0; uniform vec4 pc1; uniform vec4 pc2; uniform vec4 pc3; uniform float uExpZ; layout(location=0) out vec4 o0;\nvoid main(){ mat4 Pinv = mat4(pc0, pc1, pc2, pc3); " + fnBody + " float e = max(abs(-vp.z - uExpZ), abs(lz - uExpZ)); o0 = vec4(encErr(e, 0.05), 0, 0, 1); }";
          var px:int = drawEnc("depth" + mode, fsD, NycShaderLib.COMMON, null, Context3DWrapMode.CLAMP, Context3DTextureFilter.NEAREST, Context3DMipFilter.MIPNEAREST, function(pd:NativeProgram3D):void {
            c3n.setUniform4f(pd, "uUV", fA, fB, 0, 0);
            c3n.setUniform4f(pd, "uD", v4A[0], 0, 0, 0);
            c3n.setUniform4f(pd, "pc0", c0[0], c0[1], c0[2], c0[3]);
            c3n.setUniform4f(pd, "pc1", c1[0], c1[1], c1[2], c1[3]);
            c3n.setUniform4f(pd, "pc2", c2[0], c2[1], c2[2], c2[3]);
            c3n.setUniform4f(pd, "pc3", c3[0], c3[1], c3[2], c3[3]);
            c3n.setUniform4f(pd, "uExpZ", fC, 0, 0, 0);
          });
          var rr:int = redOf(px);
          if (rr > worstR) worstR = rr;
          if (rr >= 200) bad++;
        }
      }
    }
    trace("depth check maxEncR=" + worstR + " badCount=" + bad);
    return [worstR, bad];
  }

  private static function invert4x4(m:Array):Array {
    var a:Array = [];
    for (var r:int = 0; r < 4; r++) {
      var row:Array = [];
      for (var c:int = 0; c < 8; c++) row.push(c < 4 ? m[r * 4 + c] : (c - 4 == r ? 1 : 0));
      a.push(row);
    }
    for (var i:int = 0; i < 4; i++) {
      var piv:int = i;
      for (var r2:int = i + 1; r2 < 4; r2++) if (Math.abs(a[r2][i]) > Math.abs(a[piv][i])) piv = r2;
      var tmp:Array = a[i]; a[i] = a[piv]; a[piv] = tmp;
      var div:Number = a[i][i];
      for (var c2:int = 0; c2 < 8; c2++) a[i][c2] /= div;
      for (var r3:int = 0; r3 < 4; r3++) {
        if (r3 == i) continue;
        var fct:Number = a[r3][i];
        for (var c3:int = 0; c3 < 8; c3++) a[r3][c3] -= fct * a[i][c3];
      }
    }
    var out:Array = [];
    for (var r4:int = 0; r4 < 4; r4++) for (var c4:int = 0; c4 < 4; c4++) out.push(a[r4][c4 + 4]);
    return out;
  }
}
}
