package {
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
import flash.display3D.textures.TextureBase;
import flash.utils.ByteArray;
import flash.utils.Endian;

// WebGL2 verification of batch 34 / stage 516:
//   E-G1  32 distinct (colour, depth) FBO sets alternating 32 frames -> pool caches them,
//         zero (or near-zero) createFramebuffer/deleteFramebuffer between warm-up and frame 32
//         (checked externally via an injected WebGL2 hook); then 80 distinct sets overflow the
//         64-slot pool -> LRU eviction runs (deleteFramebuffer fires) while colours stay exact.
//   E-G2  mipLevel 0..4 rendering on WebGL2 FBOs + textureLod readback.
//   E-G3  uploadTextureRegion via glTexSubImage2D in place on rgba32f.
//   E-G5  alternating RT sizes full viewport + #2004 size/mip assertions.
public class ProbeWeb extends Sprite {
  private var s3d:Stage3D;
  private var c:Context3D;
  private var c3n:Context3DNative;
  private var vb:VertexBuffer3D;
  private var ib:IndexBuffer3D;
  private var pSolid:NativeProgram3D;
  private var pUV:NativeProgram3D;
  private var pLOD:NativeProgram3D;
  private var pass:int = 0;
  private var fail:int = 0;
  private var frame:int = 0;
  private var inited:Boolean = false;
  private var waitFrames:int = 0;

  private var poolCols:Array = [];
  private var poolDepths:Array = [];
  private var bigCols:Array = [];
  private var bigDepths:Array = [];

  private static const VS:String =
    "#version 300 es\n" +
    "layout(location=0) in vec2 aPos;\n" +
    "out vec2 vUV;\n" +
    "void main() { vUV = aPos * 0.5 + 0.5; gl_Position = vec4(aPos, 0.0, 1.0); }\n";

  private static const FS_SOLID:String =
    "#version 300 es\n" +
    "precision highp float;\n" +
    "uniform vec4 uColor;\n" +
    "layout(location=0) out vec4 o0;\n" +
    "void main() { o0 = uColor; }\n";

  private static const FS_UV:String =
    "#version 300 es\n" +
    "precision highp float;\n" +
    "in vec2 vUV;\n" +
    "uniform sampler2D uTex;\n" +
    "uniform vec2 uUV;\n" +
    "layout(location=0) out vec4 o0;\n" +
    "void main() { o0 = texture(uTex, uUV); }\n";

  private static const FS_LOD:String =
    "#version 300 es\n" +
    "precision highp float;\n" +
    "in vec2 vUV;\n" +
    "uniform sampler2D uTex;\n" +
    "uniform float uLevel;\n" +
    "layout(location=0) out vec4 o0;\n" +
    "void main() { o0 = textureLod(uTex, vUV, uLevel); }\n";

  public function ProbeWeb() {
    super();
    trace("ProbeWeb ctor");
    addEventListener(Event.ADDED_TO_STAGE, onAdded);
  }

  private function onAdded(e:Event):void {
    removeEventListener(Event.ADDED_TO_STAGE, onAdded);
    trace("ProbeWeb addedToStage stage3Ds=" + stage.stage3Ds.length);
    s3d = stage.stage3Ds[0];
    s3d.addEventListener("context3DCreate", onCtxCreated);
    s3d.requestContext3D(Context3DRenderMode.AUTO);
    addEventListener(Event.ENTER_FRAME, onEnter);
  }

  private function onCtxCreated(e:Event):void {
    trace("ProbeWeb context3DCreate");
    c = s3d.context3D;
  }

  private function check(cond:Boolean, msg:String):void {
    if (cond) { pass++; trace("PASS " + msg); }
    else { fail++; trace("FAIL " + msg); }
  }

  private function expectNear(actual:int, expected:int, tol:int, label:String):void {
    var r:int = (actual >> 16) & 0xFF, g:int = (actual >> 8) & 0xFF, b:int = actual & 0xFF;
    var er:int = (expected >> 16) & 0xFF, eg:int = (expected >> 8) & 0xFF, eb:int = expected & 0xFF;
    check(Math.abs(r - er) <= tol && Math.abs(g - eg) <= tol && Math.abs(b - eb) <= tol,
          label + " (got 0x" + actual.toString(16) + ", expected ~0x" + expected.toString(16) + ")");
  }

  private function drawSolidInto(colors:Array, r:Number, g:Number, b:Number, mip:int = 0, depth:TextureBase = null):void {
    c3n.setRenderTargets(colors, depth, mip);
    c.clear(0, 0, 0, 1);
    c.setVertexBufferAt(0, vb, 0, Context3DVertexBufferFormat.FLOAT_2);
    c3n.useProgram(pSolid);
    c3n.setUniform4f(pSolid, "uColor", r, g, b, 1);
    c3n.drawTriangles(pSolid, ib, 0, 1);
  }

  private function sampleUV(tex:TextureBase, u:Number, v:Number, lod:Number = -1):int {
    c3n.setBackBuffer();
    c.clear(0, 0, 0, 1);
    c.setVertexBufferAt(0, vb, 0, Context3DVertexBufferFormat.FLOAT_2);
    if (lod >= 0) {
      c3n.useProgram(pLOD);
      c3n.setSamplerStateAtStage(1, 0, Context3DWrapMode.CLAMP, Context3DTextureFilter.NEAREST, Context3DMipFilter.MIPNEAREST);
      c3n.setUniform1f(pLOD, "uLevel", lod);
      c3n.bindTexture(pLOD, "uTex", tex);
      c3n.drawTriangles(pLOD, ib, 0, 1);
    } else {
      c3n.useProgram(pUV);
      c3n.setSamplerStateAtStage(1, 0, Context3DWrapMode.CLAMP, Context3DTextureFilter.NEAREST, Context3DMipFilter.MIPNONE);
      c3n.setUniform2f(pUV, "uUV", u, v);
      c3n.bindTexture(pUV, "uTex", tex);
      c3n.drawTriangles(pUV, ib, 0, 1);
    }
    var bb:BitmapData = new BitmapData(64, 64, false, 0);
    c.drawToBitmapData(bb);
    var px:int = bb.getPixel(32, 32);
    bb.dispose();
    return px;
  }

  private function initOnce():void {
    inited = true;
    stage.frameRate = 60;
    s3d = stage.stage3Ds[0];
    c = s3d.context3D;
    c.configureBackBuffer(64, 64, 0, false);
    c3n = Context3DNative.fromContext(c);
    vb = c.createVertexBuffer(3, 2);
    vb.uploadFromVector(Vector.<Number>([-1, -1, 3, -1, -1, 3]), 0, 3);
    ib = c.createIndexBuffer(3);
    ib.uploadFromVector(Vector.<uint>([0, 1, 2]), 0, 3);
    pSolid = c3n.uploadProgram(VS, FS_SOLID);
    pUV = c3n.uploadProgram(VS, FS_UV);
    pLOD = c3n.uploadProgram(VS, FS_LOD);
    check(pSolid.ok && pUV.ok && pLOD.ok, "WebGL2 native programs compile (" + pSolid.infoLog + ")");

    // E-G2: mipmapped rgbaHalfFloat, render mip 0..4 distinct colours and textureLod-read them.
    var mt:Texture = c3n.createTexture(64, 64, "rgbaHalfFloat", true, true);
    var cols:Array = [[0.125,0,0],[0,0.25,0],[0,0,0.5],[0.25,0.25,0],[0.5,0,0.25]];
    var exp:Array = [0x200000, 0x004000, 0x000080, 0x404000, 0x800040];
    for (var lv:int = 0; lv < 5; lv++) drawSolidInto([mt], cols[lv][0], cols[lv][1], cols[lv][2], lv);
    for (var lv2:int = 0; lv2 < 5; lv2++) expectNear(sampleUV(mt, 0.5, 0.5, lv2), exp[lv2], 4, "WebGL2 E-G2 textureLod mip " + lv2);

    // E-G3: uploadTextureRegion center 2x2 of 4x4 rgba32f with offset.
    var bt:Texture = c3n.createTexture(4, 4, "rgba32f", false, false);
    var ba:ByteArray = new ByteArray();
    ba.endian = Endian.LITTLE_ENDIAN;
    for (var i:int = 0; i < 16; i++) { ba.writeFloat(0); ba.writeFloat(0.25); ba.writeFloat(0); ba.writeFloat(1); }
    c3n.uploadTextureRegion(bt, 0, 0, 4, 4, ba, 0);
    var pba:ByteArray = new ByteArray();
    pba.endian = Endian.LITTLE_ENDIAN;
    pba.writeBytes(ba, 0, 16);
    for (var k:int = 0; k < 4; k++) { pba.writeFloat(0.75); pba.writeFloat(0); pba.writeFloat(0.25); pba.writeFloat(1); }
    c3n.uploadTextureRegion(bt, 1, 1, 2, 2, pba, 16);
    var regOk:Boolean = true;
    for (var ty:int = 0; ty < 4; ty++) {
      for (var tx:int = 0; tx < 4; tx++) {
        var got:int = sampleUV(bt, (tx + 0.5) / 4.0, (ty + 0.5) / 4.0);
        var rr:int = (got >> 16) & 0xFF, gg:int = (got >> 8) & 0xFF, bb2:int = got & 0xFF;
        if (tx >= 1 && tx <= 2 && ty >= 1 && ty <= 2) { if (Math.abs(rr - 191) > 3 || Math.abs(bb2 - 64) > 3 || gg > 2) regOk = false; }
        else { if (rr > 2 || Math.abs(gg - 64) > 3 || bb2 > 2) regOk = false; }
      }
    }
    check(regOk, "WebGL2 E-G3 uploadTextureRegion only changed 2x2 centre");

    // E-G5: viewport + error assertions.
    var a64:Texture = c3n.createTexture(64, 64, "rgbaHalfFloat", true, false);
    var b128:Texture = c3n.createTexture(128, 128, "rgbaHalfFloat", true, false);
    drawSolidInto([a64], 0, 0.5, 0); drawSolidInto([b128], 0.5, 0, 0);
    expectNear(sampleUV(b128, 0.97, 0.97), 0x800000, 4, "WebGL2 E-G5 128x128 full viewport corner after 64x64");
    var ed:int = 0;
    var d128:Texture = c3n.createDepthTexture(128, 128, "depth32f");
    try { c3n.setRenderTargets([a64], d128); } catch (e1:Error) { ed = e1.errorID; }
    check(ed == 2004, "WebGL2 E-G5 depth size mismatch #2004 (got #" + ed + ")");

    // std140 mat4[4] array stride on WebGL2 too
    var mfs:String = "#version 300 es\n" +
      "precision highp float;\nin vec2 vUV;\n" +
      "layout(std140) uniform MatArr { mat4 uM4[4]; };\n" +
      "layout(location=0) out vec4 o0;\n" +
      "void main() { o0 = vec4(uM4[1][2].x, uM4[2][0].y, uM4[3][3].z, 1.0); }\n";
    var pM:NativeProgram3D = c3n.uploadProgram(VS, mfs);
    check(pM.ok, "WebGL2 mat4-array program compiles");
    var mba:ByteArray = new ByteArray();
    mba.endian = Endian.LITTLE_ENDIAN;
    var mv:Array = new Array(64);
    for (var mi:int = 0; mi < 64; mi++) mv[mi] = 0;
    mv[24] = 0.125; mv[25] = 0.9; mv[33] = 0.5; mv[34] = 0.9; mv[62] = 0.375; mv[63] = 0.9;
    for (var mj:int = 0; mj < 64; mj++) mba.writeFloat(mv[mj]);
    c3n.setBackBuffer(); c.clear(0, 0, 0, 1);
    c.setVertexBufferAt(0, vb, 0, Context3DVertexBufferFormat.FLOAT_2);
    c3n.useProgram(pM); c3n.setUniformBlock(pM, "MatArr", mba); c3n.drawTriangles(pM, ib, 0, 1);
    var mbb:BitmapData = new BitmapData(64, 64, false, 0); c.drawToBitmapData(mbb);
    expectNear(mbb.getPixel(32, 32), 0x208060, 2, "WebGL2 std140 mat4[4] stride exact");
    mbb.dispose();

    // Create 32 warm sets and warm both FBOs and one drawToBitmapData readback path.
    for (var s:int = 0; s < 32; s++) {
      poolCols[s] = c3n.createTexture(16, 16, "rgbaHalfFloat", true, false);
      poolDepths[s] = c3n.createDepthTexture(16, 16, "depth32f");
    }
    for (var w:int = 0; w < 32; w++) drawSolidInto([poolCols[w]], 0, ((w % 8) + 1) / 10.0, 0, 0, poolDepths[w]);
    sampleUV(poolCols[0], 0.5, 0.5); // warm Skia/readback FBO caches before measuring pool stability
    c3n.setBackBuffer();
    trace("EG1-WARMUP-DONE pass=" + pass + " fail=" + fail);

    // Pre-create 80 extra distinct textures (FBOs only allocated when first bound later).
    for (var b:int = 0; b < 80; b++) {
      bigCols[b] = c3n.createTexture(16, 16, "rgbaHalfFloat", true, false);
      bigDepths[b] = c3n.createDepthTexture(16, 16, "depth32f");
    }
  }

  private function onEnter(e:Event):void {
    if (s3d == null) {
      if (stage == null || stage.stage3Ds.length == 0) return;
      s3d = stage.stage3Ds[0];
    }
    if (c == null) c = s3d.context3D;
    if (c == null) { if (++waitFrames == 60) trace("ProbeWeb still waiting context3D after 60 frames"); return; }
    if (!inited) { initOnce(); return; }
    frame++;

    if (frame >= 1 && frame <= 32) {
      for (var s:int = 0; s < 32; s++) {
        var idx:int = (s + frame) % 32;
        drawSolidInto([poolCols[idx]], 0, ((idx % 8) + 1) / 10.0, 0, 0, poolDepths[idx]);
      }
      if (frame == 2 || frame == 20 || frame == 32) {
        var ok:Boolean = true;
        for (var v:int = 0; v < 32; v++) {
          var px:int = sampleUV(poolCols[v], 0.5, 0.5);
          var expG:int = Math.round((((v % 8) + 1) / 10.0) * 255);
          if (Math.abs(((px >> 8) & 0xFF) - expG) > 5) ok = false;
        }
        check(ok, "WebGL2 E-G1 all 32 sets correct after frame " + frame);
      }
      c3n.setBackBuffer();
      if (frame == 32) trace("EG1-32FRAMES-DONE pass=" + pass + " fail=" + fail);
      return;
    }

    if (frame == 90) {
      // Overflow phase: 80 distinct sets (> pool capacity 64) bound 3 rounds (240 bindings).
      for (var r:int = 0; r < 3; r++) {
        for (var b:int = 0; b < 80; b++) {
          var idx2:int = (b + r * 17) % 80;
          drawSolidInto([bigCols[idx2]], 0, 0, ((idx2 % 8) + 1) / 10.0, 0, bigDepths[idx2]);
        }
      }
      var ok2:Boolean = true;
      for (var vb2:int = 0; vb2 < 80; vb2++) {
        // Last round r=2: idx2=(vb2)%80 last written in round r=2 when b=(vb2-34)%80 -> colour is still keyed on idx2=vb2!
        var px2:int = sampleUV(bigCols[vb2], 0.5, 0.5);
        var expB:int = Math.round((((vb2 % 8) + 1) / 10.0) * 255);
        if (Math.abs((px2 & 0xFF) - expB) > 5) ok2 = false;
      }
      check(ok2, "WebGL2 E-G1 80 sets (>64 pool) overflow LRU eviction keeps all colours exact");
      c3n.setBackBuffer();
      trace("OVERFLOW-80-DONE pass=" + pass + " fail=" + fail);
      trace("WEB-PROBE-DONE pass=" + pass + " fail=" + fail);
      removeEventListener(Event.ENTER_FRAME, onEnter);
    }
  }
}
}
