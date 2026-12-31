// native-mip-region probe (nyc-m36 batch 34 / compiler stage 516):
// Runtime GPU verification of E-G1..E-G3 and E-G5 plus the deferred-renderer
// building blocks (6-attachment MRT, std140 uniform block, texelFetch on a large
// RGBA32F bone texture updated in place with uploadTextureRegion).
//
// Headless: `new Stage()` gives a real Stage3D context (same pattern as
// examples/s3d-native-mrt.as). Every offscreen texture is read back by sampling
// it in a fullscreen native pass to the back buffer and calling drawToBitmapData.

import flash.display.BitmapData;
import flash.display.Stage;
import flash.display.Stage3D;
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

var pass:int = 0;
var fail:int = 0;

function check(cond:Boolean, msg:String):void {
  if (cond) { pass++; trace("PASS " + msg); }
  else { fail++; trace("FAIL " + msg); }
}

const VS:String =
  "#version 300 es\n" +
  "layout(location=0) in vec2 aPos;\n" +
  "out vec2 vUV;\n" +
  "void main() {\n" +
  "  vUV = aPos * 0.5 + 0.5;\n" +
  "  gl_Position = vec4(aPos, 0.0, 1.0);\n" +
  "}\n";

const FS_SOLID:String =
  "#version 300 es\n" +
  "precision highp float;\n" +
  "uniform vec4 uColor;\n" +
  "layout(location=0) out vec4 o0;\n" +
  "void main() { o0 = uColor; }\n";

const FS_SAMPLE_UV:String =
  "#version 300 es\n" +
  "precision highp float;\n" +
  "in vec2 vUV;\n" +
  "uniform sampler2D uTex;\n" +
  "uniform vec2 uUV;\n" +
  "layout(location=0) out vec4 o0;\n" +
  "void main() { o0 = texture(uTex, uUV); }\n";

const FS_LOD:String =
  "#version 300 es\n" +
  "precision highp float;\n" +
  "in vec2 vUV;\n" +
  "uniform sampler2D uTex;\n" +
  "uniform float uLevel;\n" +
  "layout(location=0) out vec4 o0;\n" +
  "void main() { o0 = textureLod(uTex, vUV, uLevel); }\n";

const FS_MRT6:String =
  "#version 300 es\n" +
  "precision highp float;\n" +
  "in vec2 vUV;\n" +
  "layout(location=0) out vec4 o0;\n" +
  "layout(location=1) out vec4 o1;\n" +
  "layout(location=2) out vec4 o2;\n" +
  "layout(location=3) out vec4 o3;\n" +
  "layout(location=4) out vec4 o4;\n" +
  "layout(location=5) out vec4 o5;\n" +
  "void main() {\n" +
  "  o0 = vec4(1.0, 0.0, 0.0, 1.0);\n" +
  "  o1 = vec4(0.0, 1.0, 0.0, 1.0);\n" +
  "  o2 = vec4(0.0, 0.0, 1.0, 1.0);\n" +
  "  o3 = vec4(1.0, 1.0, 0.0, 1.0);\n" +
  "  o4 = vec4(0.0, 1.0, 1.0, 1.0);\n" +
  "  o5 = vec4(1.0, 0.0, 1.0, 1.0);\n" +
  "}\n";

const FS_UBO:String =
  "#version 300 es\n" +
  "precision highp float;\n" +
  "in vec2 vUV;\n" +
  "layout(std140) uniform Weights {\n" +
  "  vec4 uTint;\n" +
  "  vec4 uRows[4];\n" +
  "};\n" +
  "uniform sampler2D uTex;\n" +
  "layout(location=0) out vec4 o0;\n" +
  "void main() {\n" +
  "  o0 = uTint + uRows[0] * 0.5 + uRows[3] * 0.25 + texture(uTex, vUV) * 0.0;\n" +
  "}\n";

const FS_BONE_FETCH:String =
  "#version 300 es\n" +
  "precision highp float;\n" +
  "in vec2 vUV;\n" +
  "uniform sampler2D uBones;\n" +
  "uniform vec2 uBone;\n" +
  "layout(location=0) out vec4 o0;\n" +
  "void main() {\n" +
  "  int b = int(uBone.x);\n" +
  "  vec4 r0 = texelFetch(uBones, ivec2(b, 0), 0);\n" +
  "  vec4 r1 = texelFetch(uBones, ivec2(b, 1), 0);\n" +
  "  o0 = vec4(r0.r, r1.g, r0.b, 1.0);\n" +
  "}\n";

function expectNear(actual:int, expected:int, tol:int, label:String):void {
  var r:int = (actual >> 16) & 0xFF, g:int = (actual >> 8) & 0xFF, b:int = actual & 0xFF;
  var er:int = (expected >> 16) & 0xFF, eg:int = (expected >> 8) & 0xFF, eb:int = expected & 0xFF;
  check(Math.abs(r - er) <= tol && Math.abs(g - eg) <= tol && Math.abs(b - eb) <= tol,
        label + " (got 0x" + actual.toString(16) + ", expected ~0x" + expected.toString(16) + ")");
}

var st:Stage = new Stage();
var s3d:Stage3D = st.stage3Ds[0];
s3d.requestContext3D(Context3DRenderMode.AUTO);
var c:Context3D = s3d.context3D;
check(c != null, "Stage3D context created");
c.configureBackBuffer(64, 64, 0, false);

var c3n:Context3DNative = Context3DNative.fromContext(c);
check(c3n != null, "Context3DNative.fromContext");

var vb:VertexBuffer3D = c.createVertexBuffer(3, 2);
vb.uploadFromVector(Vector.<Number>([-1, -1, 3, -1, -1, 3]), 0, 3);
var ib:IndexBuffer3D = c.createIndexBuffer(3);
ib.uploadFromVector(Vector.<uint>([0, 1, 2]), 0, 3);

var pSolid:NativeProgram3D = c3n.uploadProgram(VS, FS_SOLID);
var pUV:NativeProgram3D = c3n.uploadProgram(VS, FS_SAMPLE_UV);
var pLOD:NativeProgram3D = c3n.uploadProgram(VS, FS_LOD);
check(pSolid.ok, "pSolid compiles: " + pSolid.infoLog);
check(pUV.ok, "pUV compiles: " + pUV.infoLog);
check(pLOD.ok, "pLOD compiles: " + pLOD.infoLog);

function sampleUniformBlockMat(prog:NativeProgram3D, data:ByteArray):int {
  c3n.setBackBuffer();
  c.clear(0, 0, 0, 1);
  c.setVertexBufferAt(0, vb, 0, Context3DVertexBufferFormat.FLOAT_2);
  c3n.useProgram(prog);
  c3n.setUniformBlock(prog, "MatArr", data);
  c3n.drawTriangles(prog, ib, 0, 1);
  var bb:BitmapData = new BitmapData(64, 64, false, 0);
  c.drawToBitmapData(bb);
  var px:int = bb.getPixel(32, 32);
  bb.dispose();
  return px;
}

function drawSolidInto(colors:Array, r:Number, g:Number, b:Number, mip:int = 0):void {
  c3n.setRenderTargets(colors, null, mip);
  c.clear(0, 0, 0, 1);
  c.setVertexBufferAt(0, vb, 0, Context3DVertexBufferFormat.FLOAT_2);
  c3n.useProgram(pSolid);
  c3n.setUniform4f(pSolid, "uColor", r, g, b, 1);
  c3n.drawTriangles(pSolid, ib, 0, 1);
}

function sampleUV(tex:TextureBase, prog:NativeProgram3D, u:Number, v:Number, lod:Number = -1):int {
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
    c3n.useProgram(prog);
    c3n.setSamplerStateAtStage(1, 0, Context3DWrapMode.CLAMP, Context3DTextureFilter.NEAREST, Context3DMipFilter.MIPNONE);
    c3n.setUniform2f(prog, "uUV", u, v);
    c3n.bindTexture(prog, "uTex", tex);
    c3n.drawTriangles(prog, ib, 0, 1);
  }
  var bb:BitmapData = new BitmapData(64, 64, false, 0);
  c.drawToBitmapData(bb);
  var px:int = bb.getPixel(32, 32);
  bb.dispose();
  return px;
}

// =====================================================================
// E-G2: 64x64 mipmapped rgbaHalfFloat, write mip 0..4 distinct colours,
// read back via textureLod with mipnearest filter.
// =====================================================================
var mt:Texture = c3n.createTexture(64, 64, "rgbaHalfFloat", true, true);
check(mt != null, "E-G2 mipmapped rgbaHalfFloat 64x64 created");
var mipCols:Array = [
  [0.125, 0.0, 0.0],
  [0.0, 0.25, 0.0],
  [0.0, 0.0, 0.5],
  [0.25, 0.25, 0.0],
  [0.5, 0.0, 0.25]
];
var mipExpect:Array = [0x200000, 0x004000, 0x000080, 0x404000, 0x800040];
for (var lv:int = 0; lv < 5; lv++) {
  drawSolidInto([mt], mipCols[lv][0], mipCols[lv][1], mipCols[lv][2], lv);
}
for (var lv2:int = 0; lv2 < 5; lv2++) {
  var pxL:int = sampleUV(mt, pLOD, 0.5, 0.5, lv2);
  expectNear(pxL, mipExpect[lv2], 3, "E-G2 textureLod mip " + lv2 + " distinct colour");
}

// Re-render into mip 3 a NEW colour and prove mip 0 is untouched (only mip 3 written).
drawSolidInto([mt], 0.75, 0.0, 0.0, 3);
expectNear(sampleUV(mt, pLOD, 0.5, 0.5, 3), 0xC00000, 3, "E-G2 mip 3 re-render takes new colour");
expectNear(sampleUV(mt, pLOD, 0.5, 0.5, 0), 0x200000, 3, "E-G2 mip 0 still holds its own colour (mip 3 pass did not clobber mip 0)");

// Default-arg 2-arg call writes mip 0 (backward compatibility).
drawSolidInto([mt], 0.0, 0.5, 0.0);
expectNear(sampleUV(mt, pLOD, 0.5, 0.5, 0), 0x008000, 3, "E-G2 2-arg setRenderTargets still writes mip 0");

// =====================================================================
// E-G3: in-place uploadTextureRegion on 4x4 rgba32f + offset parameter.
// =====================================================================
var bt:Texture = c3n.createTexture(4, 4, "rgba32f", false, false);
var initBA:ByteArray = new ByteArray();
initBA.endian = Endian.LITTLE_ENDIAN;
for (var i:int = 0; i < 16; i++) {
  initBA.writeFloat(0.0); initBA.writeFloat(0.25); initBA.writeFloat(0.0); initBA.writeFloat(1.0);
}
c3n.uploadTextureRegion(bt, 0, 0, 4, 4, initBA, 0);
check(sampleUV(bt, pUV, 0.5, 0.5) != 0, "E-G3 non-renderable rgba32f texture sampled back non-zero");
// Read exact texels via a small 4x4 rgbaHalfFloat render target and UV sample per texel centre.
// Note: vUV in Stage3D/GL orientation — sampleUV uses uUV directly on texture(uTex, uUV), so UV (tx,ty) maps identically.
var patchBA:ByteArray = new ByteArray();
patchBA.endian = Endian.LITTLE_ENDIAN;
patchBA.writeBytes(initBA, 0, 16); // 16 leading dummy bytes to prove offset is honoured
for (var k:int = 0; k < 4; k++) {
  patchBA.writeFloat(0.75); patchBA.writeFloat(0.0); patchBA.writeFloat(0.25); patchBA.writeFloat(1.0);
}
c3n.uploadTextureRegion(bt, 1, 1, 2, 2, patchBA, 16);
// Compare via per-texel numeric check rather than exact string rounding.
var regionOk:Boolean = true;
for (var py:int = 0; py < 4; py++) {
  for (var px2:int = 0; px2 < 4; px2++) {
    var got:int = sampleUV(bt, pUV, (px2 + 0.5) / 4.0, (py + 0.5) / 4.0);
    var rr:int = (got >> 16) & 0xFF, gg:int = (got >> 8) & 0xFF, bb2:int = got & 0xFF;
    var inBox:Boolean = (px2 >= 1 && px2 <= 2 && py >= 1 && py <= 2);
    if (inBox) { if (Math.abs(rr - 191) > 3 || Math.abs(gg) > 2 || Math.abs(bb2 - 64) > 3) regionOk = false; }
    else { if (Math.abs(rr) > 2 || Math.abs(gg - 64) > 3 || Math.abs(bb2) > 2) regionOk = false; }
  }
}
check(regionOk, "E-G3 uploadTextureRegion(x=1,y=1,2x2, offset=16) changed ONLY centre 2x2 of 4x4 rgba32f (outside stays (0,64,0), inside becomes (191,0,64))");

// Renderable rgbaHalfFloat target keeps its renderable status & GPU handle after region upload.
var hr:Texture = c3n.createTexture(8, 8, "rgbaHalfFloat", true, false);
var hba:ByteArray = new ByteArray();
hba.endian = Endian.LITTLE_ENDIAN;
for (var i2:int = 0; i2 < 64; i2++) { hba.writeFloat(0.5); hba.writeFloat(0.0); hba.writeFloat(0.5); hba.writeFloat(1.0); }
c3n.uploadTextureRegion(hr, 0, 0, 8, 8, hba, 0);
drawSolidInto([hr], 0.0, 0.75, 0.0);
expectNear(sampleUV(hr, pUV, 0.5, 0.5), 0x00C000, 4, "E-G3 rgbaHalfFloat target still renderable after uploadTextureRegion");

// =====================================================================
// E-G5: alternating 64^2 and 128^2 render targets — full mip-0 viewport on both
// (check 0.97 corner UV is drawn, not left at clear colour), and explicit depth
// size mismatch / mip range errors throw #2004 instead of silently dropping depth.
// =====================================================================
var a64:Texture = c3n.createTexture(64, 64, "rgbaHalfFloat", true, false);
var b128:Texture = c3n.createTexture(128, 128, "rgbaHalfFloat", true, false);
var vpOk:Boolean = true;
for (var round:int = 0; round < 3; round++) {
  drawSolidInto([a64], 0.0, 0.5, 0.0);
  drawSolidInto([b128], 0.5, 0.0, 0.0);
  var pa:int = sampleUV(a64, pUV, 0.97, 0.97);
  var pb:int = sampleUV(b128, pUV, 0.97, 0.97);
  if (Math.abs(((pa >> 8) & 0xFF) - 128) > 4 || ((pa >> 16) & 0xFF) > 3) vpOk = false;
  if (Math.abs(((pb >> 16) & 0xFF) - 128) > 4 || ((pb >> 8) & 0xFF) > 3) vpOk = false;
}
check(vpOk, "E-G5 alternating 64x64 and 128x128 targets render full size to (0.97,0.97) corner every round");

var d128:Texture = c3n.createDepthTexture(128, 128, "depth32f");
var eDepth:int = 0;
try { c3n.setRenderTargets([a64], d128); } catch (ed:Error) { eDepth = ed.errorID; }
check(eDepth == 2004, "E-G5 mismatched depth (128^2 on 64^2) throws #2004, got #" + eDepth);
var eDiffColor:int = 0;
try { c3n.setRenderTargets([a64, b128]); } catch (ec:Error) { eDiffColor = ec.errorID; }
check(eDiffColor == 2004, "E-G5 mismatched colour attachment sizes throw #2004, got #" + eDiffColor);
var eMipRange:int = 0;
try { c3n.setRenderTargets([a64], null, 1); } catch (em:Error) { eMipRange = em.errorID; }
check(eMipRange == 2004, "E-G5 non-mipmapped texture mipLevel=1 throws #2004, got #" + eMipRange);
var eRect:int = 0;
try { c3n.uploadTextureRegion(bt, 3, 0, 2, 2, initBA, 0); } catch (er:Error) { eRect = er.errorID; }
check(eRect == 2004, "E-G3 out-of-bounds uploadTextureRegion rect throws #2004, got #" + eRect);
var eShort:int = 0;
var tinyBA:ByteArray = new ByteArray();
try { c3n.uploadTextureRegion(bt, 0, 0, 4, 4, tinyBA, 0); } catch (es:Error) { eShort = es.errorID; }
check(eShort == 2004, "E-G3 short ByteArray uploadTextureRegion throws #2004, got #" + eShort);

// =====================================================================
// E-G1 pattern: 32 distinct colour/depth target sets alternating 32 frames.
// (On D3D12 this exercises RTV/DSV switching; on WebGL2 it exercises the 64-slot
// FBO pool without recreating FBOs after warm-up.)
// =====================================================================
var poolCols:Array = [];
var poolDepths:Array = [];
for (var pi:int = 0; pi < 32; pi++) {
  poolCols[pi] = c3n.createTexture(16, 16, "rgbaHalfFloat", true, false);
  poolDepths[pi] = c3n.createDepthTexture(16, 16, "depth32f");
}
for (var f:int = 0; f < 32; f++) {
  for (var s:int = 0; s < 32; s++) {
    var idx:int = (s + f) % 32;
    c3n.setRenderTargets([poolCols[idx]], poolDepths[idx]);
    c.clear(0, 0, 0, 1);
    c.setVertexBufferAt(0, vb, 0, Context3DVertexBufferFormat.FLOAT_2);
    c3n.useProgram(pSolid);
    var gval:Number = ((idx % 8) + 1) / 10.0;
    c3n.setUniform4f(pSolid, "uColor", 0.0, gval, 0.0, 1.0);
    c3n.drawTriangles(pSolid, ib, 0, 1);
  }
}
var poolOk:Boolean = true;
for (var vi:int = 0; vi < 32; vi++) {
  // Last write for texture vi happened in frame f with (s+f)%32 == vi and maximum f=31 -> s = (vi-31)%32 = (vi+1)%32, so last drawn green is determined by idx=vi itself!
  var vpx:int = sampleUV(poolCols[vi], pUV, 0.5, 0.5);
  var expG:int = Math.round((((vi % 8) + 1) / 10.0) * 255);
  if (Math.abs(((vpx >> 8) & 0xFF) - expG) > 4) poolOk = false;
}
check(poolOk, "E-G1 32 colour+depth target sets alternating 32 frames all retain their exact per-target colour");

// =====================================================================
// Toolchain verification: 6 MRT + std140 UBO + texelFetch on 64x4 RGBA32F bone atlas.
// =====================================================================
var m6:Array = [];
for (var m:int = 0; m < 6; m++) m6.push(c3n.createTexture(64, 64, "bgra", true, false));
c3n.setRenderTargets(m6);
c.clear(0, 0, 0, 1);
c.setVertexBufferAt(0, vb, 0, Context3DVertexBufferFormat.FLOAT_2);
var pM6:NativeProgram3D = c3n.uploadProgram(VS, FS_MRT6);
check(pM6.ok && pM6.colorAttachments == 6, "6-output MRT program compiles with 6 attachments (" + pM6.infoLog + ")");
c3n.useProgram(pM6);
c3n.drawTriangles(pM6, ib, 0, 1);
var m6Exp:Array = [0xFF0000, 0x00FF00, 0x0000FF, 0xFFFF00, 0x00FFFF, 0xFF00FF];
for (var mi:int = 0; mi < 6; mi++) {
  var mpx:int = sampleUV(m6[mi], pUV, 0.5, 0.5);
  expectNear(mpx, m6Exp[mi], 2, "6 MRT attachment " + mi + " holds its own colour");
}

var uba:ByteArray = new ByteArray();
uba.endian = Endian.LITTLE_ENDIAN;
// uTint = (0.25, 0.5, 0.0, 1.0)
uba.writeFloat(0.25); uba.writeFloat(0.5); uba.writeFloat(0.0); uba.writeFloat(1.0);
for (var rI:int = 0; rI < 4; rI++) {
  // rows: r0=(1.0,0,0,0), r1,r2 spare, r3=(0,0,2.0,0) -> result = uTint + 0.5*r0 + 0.25*r3 = (0.75,0.5,0.5)
  if (rI == 0) { uba.writeFloat(1.0); uba.writeFloat(0.0); uba.writeFloat(0.0); uba.writeFloat(0.0); }
  else if (rI == 3) { uba.writeFloat(0.0); uba.writeFloat(0.0); uba.writeFloat(2.0); uba.writeFloat(0.0); }
  else { uba.writeFloat(0.0); uba.writeFloat(0.0); uba.writeFloat(0.0); uba.writeFloat(0.0); }
}
var pUbo:NativeProgram3D = c3n.uploadProgram(VS, FS_UBO);
check(pUbo.ok, "UBO program compiles (" + pUbo.infoLog + ")");
// Render into a dedicated target so the sampler (a64) is not simultaneously a render target.
var outT:Texture = c3n.createTexture(64, 64, "rgbaHalfFloat", true, false);
c3n.setRenderTargets([outT]);
c.clear(0, 0, 0, 1);
c.setVertexBufferAt(0, vb, 0, Context3DVertexBufferFormat.FLOAT_2);
c3n.useProgram(pUbo);
c3n.setUniformBlock(pUbo, "Weights", uba);
c3n.bindTexture(pUbo, "uTex", a64);
c3n.drawTriangles(pUbo, ib, 0, 1);
expectNear(sampleUV(outT, pUV, 0.5, 0.5), 0xC08080, 3, "std140 UBO setUniformBlock supplies uTint and uRows[0..3] to fragment shader");

var boneT:Texture = c3n.createTexture(64, 4, "rgba32f", false, false);
var bba:ByteArray = new ByteArray();
bba.endian = Endian.LITTLE_ENDIAN;
// Fill all 4 rows: row r at texel (x,y) stores R = (x%32 + 1)/255, G = ((x+y)%32 + 1)/255, B = (r*20 + 30)/255
for (var yB:int = 0; yB < 4; yB++) {
  for (var xB:int = 0; xB < 64; xB++) {
    bba.writeFloat(((xB % 32) + 1) / 255.0);
    bba.writeFloat(((xB + yB) % 32 + 1) / 255.0);
    bba.writeFloat(((yB * 20 + 30) % 256) / 255.0);
    bba.writeFloat(1.0);
  }
}
c3n.uploadTextureRegion(boneT, 0, 0, 64, 4, bba, 0);
// Partial update to row 0..1 of bone #37 and #38 via uploadTextureRegion(37, 0, 2, 2).
var updB:ByteArray = new ByteArray();
updB.endian = Endian.LITTLE_ENDIAN;
updB.writeFloat(0.5); updB.writeFloat(0.25); updB.writeFloat(0.0); updB.writeFloat(1.0);
updB.writeFloat(0.125); updB.writeFloat(0.75); updB.writeFloat(0.5); updB.writeFloat(1.0);
updB.writeFloat(0.0); updB.writeFloat(0.5); updB.writeFloat(1.0); updB.writeFloat(1.0);
updB.writeFloat(1.0); updB.writeFloat(0.0); updB.writeFloat(0.0); updB.writeFloat(1.0);
c3n.uploadTextureRegion(boneT, 37, 0, 2, 2, updB, 0);
var pBone:NativeProgram3D = c3n.uploadProgram(VS, FS_BONE_FETCH);
check(pBone.ok, "texelFetch bone program compiles (" + pBone.infoLog + ")");
function sampleBone(boneIdx:Number):int {
  c3n.setBackBuffer();
  c.clear(0, 0, 0, 1);
  c.setVertexBufferAt(0, vb, 0, Context3DVertexBufferFormat.FLOAT_2);
  c3n.useProgram(pBone);
  c3n.setSamplerStateAtStage(1, 0, Context3DWrapMode.CLAMP, Context3DTextureFilter.NEAREST, Context3DMipFilter.MIPNONE);
  c3n.setUniform2f(pBone, "uBone", boneIdx, 0);
  c3n.bindTexture(pBone, "uBones", boneT);
  c3n.drawTriangles(pBone, ib, 0, 1);
  var bb:BitmapData = new BitmapData(64, 64, false, 0);
  c.drawToBitmapData(bb);
  var px:int = bb.getPixel(32, 32);
  bb.dispose();
  return px;
}
// Bone 37: r0=(0.5,0.25,0), r1=(0.0,0.5,1.0) -> output (r0.r, r1.g, r0.b) = (0.5, 0.5, 0.0) => (128,128,0).
var bpA:int = sampleBone(37);
check(Math.abs(((bpA >> 16) & 0xFF) - 128) <= 3 && Math.abs(((bpA >> 8) & 0xFF) - 128) <= 3 && (bpA & 0xFF) <= 3,
      "E-G3 + texelFetch: updated bone 37 texels (37,0) and (37,1) read back via texelFetch (0x" + bpA.toString(16) + ")");
// Bone 38 row0 col(38,0) updated to (0.125,0.75,0.5)? Layout of 2x2 upload: rows are [x=37,y=0],[x=38,y=0] then [x=37,y=1],[x=38,y=1]!
// So (38,0) = second float4 = (0.125,0.75,0.5), (37,1) = third float4 = (0,0.5,1.0), (38,1) = fourth = (1,0,0).
// Recompute expected bone 37: r0=(0.5,0.25,0), r1=third float4=(0,0.5,1) -> (0.5, 0.5, 0) as asserted above. Verify bone 38 explicitly too:
// r0 for x=38 is (0.125,0.75,0.5), r1 for x=38 is fourth float4 (1,0,0) -> output (r0.r, r1.g, r0.b) = (0.125, 0, 0.5) => (32,0,128).
var bpB:int = sampleBone(38);
check(Math.abs(((bpB >> 16) & 0xFF) - 32) <= 3 && ((bpB >> 8) & 0xFF) <= 3 && Math.abs((bpB & 0xFF) - 128) <= 3,
      "E-G3 + texelFetch: bone 38 (second column of 2x2 region) has exact row-major placement (0x" + bpB.toString(16) + ")");
// Unmodified bone 20: r0.r = 21/255 -> ~21, r1.g = (20+1+1? row1 col 20: (20+1)%32+1 = 22)/255 -> ~22, r0.b = 30/255 -> ~30.
var bpC:int = sampleBone(20);
check(Math.abs(((bpC >> 16) & 0xFF) - 21) <= 3 && Math.abs(((bpC >> 8) & 0xFF) - 22) <= 3 && Math.abs((bpC & 0xFF) - 30) <= 3,
      "E-G3 + texelFetch: untouched bone 20 in 64x4 RGBA32F atlas keeps original data (0x" + bpC.toString(16) + ")");

c3n.setBackBuffer();
// std140 mat4[4] array stride (4 matrices x 4 column-vec4 x 16 B = 256 B; decoys at misread offsets).
var mfs:String =
  "#version 300 es\n" +
  "precision highp float;\n" +
  "in vec2 vUV;\n" +
  "layout(std140) uniform MatArr { mat4 uM4[4]; };\n" +
  "layout(location=0) out vec4 o0;\n" +
  "void main() { o0 = vec4(uM4[1][2].x, uM4[2][0].y, uM4[3][3].z, 1.0); }\n";
var pMatArr:NativeProgram3D = c3n.uploadProgram(VS, mfs);
check(pMatArr.ok, "mat4-array program compiles");
var mba:ByteArray = new ByteArray();
mba.endian = Endian.LITTLE_ENDIAN;
var mvals:Array = new Array(64);
for (var mi2:int = 0; mi2 < 64; mi2++) mvals[mi2] = 0;
mvals[24] = 0.125; mvals[25] = 0.9; mvals[33] = 0.5; mvals[34] = 0.9; mvals[62] = 0.375; mvals[63] = 0.9;
for (var mj2:int = 0; mj2 < 64; mj2++) mba.writeFloat(mvals[mj2]);
expectNear(sampleUniformBlockMat(pMatArr, mba), 0x208060, 2, "std140 mat4[4] array column stride 64B/vec4 16B exact");

trace("SUMMARY native-mip-region: pass=" + pass + " fail=" + fail);
if (fail > 0) throw new Error("native-mip-region FAILED: " + fail + " check(s)");
