package {
import city.NycReflections;
import flash.display.BitmapData;
import flash.display.Sprite;
import flash.display.Stage3D;
import flash.events.Event;
import flash.system.System;
import flash.utils.ByteArray;
import flash.utils.Endian;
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

import asaot.three.NativeShaderRenderer;
import asaot.three.cameras.PerspectiveCamera;
import asaot.three.core.BufferAttribute;
import asaot.three.core.BufferGeometry;
import asaot.three.objects.Mesh;
import asaot.three.math.Matrix4;

// Batch 40 GPU probe for NycReflections: ReprojectedBeauty history + SSR trace/blur
// + compose metalness gate and switches, on two geometrically consistent 3D planes
// (tilted metallic mirror patch A on left, matte target wall B on right; no city assets).
public class ReflectionsProbe extends Sprite {
  private var s3d:Stage3D;
  private var c:Context3D;
  private var c3n:Context3DNative;
  private var nr:NativeShaderRenderer;
  private var cam:PerspectiveCamera;
  private var fsMesh:Mesh;
  private var vb:VertexBuffer3D;
  private var ib:IndexBuffer3D;
  private var pSample:NativeProgram3D;
  private var requested:Boolean = false;
  private var pass:int = 0;
  private var fail:int = 0;
  private var W:int = 64;
  private var H:int = 64;

  private static const FS_SAMPLE:String =
    "#version 300 es\n" +
    "precision highp float;\n" +
    "in vec2 vUV;\n" +
    "uniform sampler2D uTex;\n" +
    "uniform vec2 uUV;\n" +
    "uniform float uChan;\n" +
    "layout(location=0) out vec4 o0;\n" +
    "void main() { vec4 t = textureLod(uTex, uUV, 0.0); if (uChan < 0.5) o0 = vec4(t.rgb, 1.0); else if (uChan < 1.5) o0 = vec4(t.aaa, 1.0); else if (uChan < 2.5) o0 = vec4(t.rrr, 1.0); else o0 = vec4(t.ggg, 1.0); }\n";

  public function ReflectionsProbe() {
    super();
    addEventListener(Event.ADDED_TO_STAGE, onAdded);
  }

  private function onAdded(e:Event):void {
    removeEventListener(Event.ADDED_TO_STAGE, onAdded);
    addEventListener(Event.ENTER_FRAME, onEnter);
  }

  private function onEnter(e:Event):void {
    if (stage == null || stage.stage3Ds.length == 0) return;
    if (s3d == null) s3d = stage.stage3Ds[0];
    if (s3d.context3D == null) {
      if (!requested) { requested = true; s3d.requestContext3D(Context3DRenderMode.AUTO); }
      return;
    }
    if (c != null) return;
    removeEventListener(Event.ENTER_FRAME, onEnter);
    c = s3d.context3D;
    c.configureBackBuffer(320, 180, 0, false);
    c3n = Context3DNative.fromContext(c);
    nr = new NativeShaderRenderer(c);
    cam = new PerspectiveCamera(60, 1, 0.1, 1000);
    cam.position.set(0, 0, 0);
    cam.updateMatrixWorld();

    vb = c.createVertexBuffer(3, 2);
    vb.uploadFromVector(V([-1, -1, 3, -1, -1, 3]), 0, 3);
    ib = c.createIndexBuffer(3);
    ib.uploadFromVector(U([0, 1, 2]), 0, 3);
    pSample = c3n.uploadProgram(
      "#version 300 es\nlayout(location=0) in vec2 aPos;\nout vec2 vUV;\nvoid main(){vUV=aPos*0.5+0.5;gl_Position=vec4(aPos,0,1);}\n",
      FS_SAMPLE);
    check(pSample != null && pSample.ok, "readback program compiles");

    var fg:BufferGeometry = new BufferGeometry();
    fg.setAttribute("position", new BufferAttribute(V([-1, -1, 0, 3, -1, 0, -1, 3, 0]), 3));
    fg.setIndex(new BufferAttribute(V([0, 1, 2]), 1));
    fsMesh = new Mesh(fg, null);
    fsMesh.frustumCulled = false;

    try {
      runProbe();
    } catch (err:Error) {
      trace("FAIL probe exception: " + err.message);
      fail++;
      finishNow();
    }
  }

  private function check(cond:Boolean, msg:String):void {
    if (cond) { pass++; trace("PASS " + msg); }
    else { fail++; trace("FAIL " + msg); }
  }

  private function finishNow():void {
    trace("REFL-PROBE-DONE pass=" + pass + " fail=" + fail);
    if (c == null || c.driverInfo == null || c.driverInfo.toLowerCase().indexOf("webgl") < 0) System.exit(fail == 0 ? 0 : 1);
  }

  private static function V(arr:Array):Vector.<Number> {
    var v:Vector.<Number> = new Vector.<Number>();
    for (var i:int = 0; i < arr.length; i++) v.push(Number(arr[i]));
    return v;
  }
  private static function U(arr:Array):Vector.<uint> {
    var u:Vector.<uint> = new Vector.<uint>();
    for (var i:int = 0; i < arr.length; i++) u.push(uint(arr[i]));
    return u;
  }
  private function sampleChan(tex:TextureBase, u:Number, v:Number, ch:Number):int {
    c3n.setRenderTargets(null, null, 0);
    c3n.setBackBuffer();
    c.clear(0, 0, 0, 1);
    c.setVertexBufferAt(0, vb, 0, Context3DVertexBufferFormat.FLOAT_2);
    c.setCulling("none");
    c.setDepthTest(false, "always");
    c.setBlendFactors("one", "zero");
    c3n.useProgram(pSample);
    c3n.setSamplerStateAtStage(1, 0, Context3DWrapMode.CLAMP, Context3DTextureFilter.NEAREST, Context3DMipFilter.MIPNONE);
    c3n.setUniform2f(pSample, "uUV", u, v);
    c3n.setUniform1f(pSample, "uChan", ch);
    c3n.bindTexture(pSample, "uTex", tex as Texture);
    c3n.drawTriangles(pSample, ib, 0, 1);
    var bb:BitmapData = new BitmapData(320, 180, false, 0);
    c.drawToBitmapData(bb);
    var px:int = bb.getPixel(160, 90);
    bb.dispose();
    return px;
  }

  private function sampleRGBA(tex:TextureBase, u:Number, v:Number):Array {
    var prgb:int = sampleChan(tex, u, v, 0.0);
    var pa:int = sampleChan(tex, u, v, 1.0);
    return [chR(prgb), chG(prgb), chB(prgb), chR(pa)];
  }

  private static function fmt(a:Array):String { return Number(a[0]).toFixed(3) + "," + Number(a[1]).toFixed(3) + "," + Number(a[2]).toFixed(3) + "," + Number(a[3]).toFixed(3); }
  private static function chR(px:int):Number { return Number((px >> 16) & 0xFF) / 255.0; }
  private static function chG(px:int):Number { return Number((px >> 8) & 0xFF) / 255.0; }
  private static function chB(px:int):Number { return Number(px & 0xFF) / 255.0; }

  private static function dot3(a:Array, b:Array):Number {
    return Number(a[0]) * Number(b[0]) + Number(a[1]) * Number(b[1]) + Number(a[2]) * Number(b[2]);
  }
  private static function unpackOct(e:Array):Array {
    var nx:Number = Number(e[0]), ny:Number = Number(e[1]);
    var nz:Number = 1.0 - Math.abs(nx) - Math.abs(ny);
    var t:Number = Math.max(-nz, 0.0);
    var x:Number = nx + (nx >= 0 ? -t : t), y:Number = ny + (ny >= 0 ? -t : t);
    var l:Number = Math.sqrt(x * x + y * y + nz * nz);
    return [x / l, y / l, nz / l];
  }

  private function viewPosAt(u:Number, vTop:Number, rawD:Number):Array {
    var proj:Matrix4 = cam.projectionMatrix.clone();
    proj.invert();
    var e:Vector.<Number> = proj.elements;
    var nx:Number = u * 2.0 - 1.0;
    var ny:Number = (1.0 - vTop) * 2.0 - 1.0;
    var isWebGL:Boolean = c.driverInfo != null && c.driverInfo.toLowerCase().indexOf("webgl") >= 0;
    var nz:Number = isWebGL ? (rawD * 2.0 - 1.0) : rawD;
    var x:Number = Number(e[0]) * nx + Number(e[4]) * ny + Number(e[8]) * nz + Number(e[12]);
    var y:Number = Number(e[1]) * nx + Number(e[5]) * ny + Number(e[9]) * nz + Number(e[13]);
    var z:Number = Number(e[2]) * nx + Number(e[6]) * ny + Number(e[10]) * nz + Number(e[14]);
    var w:Number = Number(e[3]) * nx + Number(e[7]) * ny + Number(e[11]) * nz + Number(e[15]);
    return [x / w, y / w, z / w];
  }

  private function rawForPoint(v:Array):Number {
    var pe:Vector.<Number> = cam.projectionMatrix.elements;
    var cx:Number = Number(pe[0]) * Number(v[0]) + Number(pe[4]) * Number(v[1]) + Number(pe[8]) * Number(v[2]) + Number(pe[12]);
    var cy:Number = Number(pe[1]) * Number(v[0]) + Number(pe[5]) * Number(v[1]) + Number(pe[9]) * Number(v[2]) + Number(pe[13]);
    var cz:Number = Number(pe[2]) * Number(v[0]) + Number(pe[6]) * Number(v[1]) + Number(pe[10]) * Number(v[2]) + Number(pe[14]);
    var cw:Number = Number(pe[3]) * Number(v[0]) + Number(pe[7]) * Number(v[1]) + Number(pe[11]) * Number(v[2]) + Number(pe[15]);
    var nd:Number = cz / cw;
    var isWebGL:Boolean = c.driverInfo != null && c.driverInfo.toLowerCase().indexOf("webgl") >= 0;
    return isWebGL ? ((nd + 1.0) / 2.0) : nd;
  }

  // Depth of camera ray through (u, vTop) intersecting plane dot(N, X - P) = 0.
  private function rawOnPlane(u:Number, vTop:Number, N:Array, P:Array):Number {
    var rp:Array = viewPosAt(u, vTop, 0.5);
    var rl:Number = Math.sqrt(dot3(rp, rp));
    var dir:Array = [Number(rp[0]) / rl, Number(rp[1]) / rl, Number(rp[2]) / rl];
    var tt:Number = dot3(N, P) / dot3(N, dir);
    return rawForPoint([Number(dir[0]) * tt, Number(dir[1]) * tt, Number(dir[2]) * tt]);
  }

  private function runProbe():void {
    var refl:NycReflections = new NycReflections(nr, c);
    check(refl.ensureTargets(W, H), "ensureTargets(64,64) creates targets");
    check(refl.reflectionTex != null && refl.historyTex != null && refl.ssrRawTex != null && refl.ssrBlurTex != null,
      "reflection/history/ssrRaw/ssrBlur textures all non-null");
    check(!refl.ready, "ready is false before first render");

    // Two front-facing 3D planes (verified by CPU exact mirror of SSR trace on both D3D and WebGL):
    // plane A: normal octA=(0.63827365,0), passes P0=(0,0,-10); band A columns x in [0,23] (metal on [16,23]).
    // plane B: normal octB=(-0.8,0), passes PB=(3,0,-10); band B columns x in [24,63] (metal=0).
    // Sample column xi=20 (u=20.5/64) traces, crosses from inFront->!inFront, bisects and passes validHit.
    var octA:Array = [0.63827365, 0.0];
    var octB:Array = [-0.8, 0.0];
    var NA:Array = unpackOct(octA);
    var NB:Array = unpackOct(octB);
    var P0:Array = [0.0, 0.0, -10.0];
    var PB:Array = [3.0, 0.0, -10.0];

    var depthBA:ByteArray = new ByteArray();
    var normBA:ByteArray = new ByteArray();
    var velBA:ByteArray = new ByteArray();
    var glossBA:ByteArray = new ByteArray();
    depthBA.endian = Endian.LITTLE_ENDIAN; normBA.endian = Endian.LITTLE_ENDIAN; velBA.endian = Endian.LITTLE_ENDIAN; glossBA.endian = Endian.LITTLE_ENDIAN;
    depthBA.position = 0; normBA.position = 0; velBA.position = 0; glossBA.position = 0;
    for (var y:int = 0; y < H; y++) {
      for (var x:int = 0; x < W; x++) {
        var bandA:Boolean = (x < 24);
        var uu:Number = (x + 0.5) / W, vv:Number = (y + 0.5) / H;
        depthBA.writeFloat(bandA ? rawOnPlane(uu, vv, NA, P0) : rawOnPlane(uu, vv, NB, PB));
        normBA.writeFloat(bandA ? Number(octA[0]) : Number(octB[0]));
        normBA.writeFloat(bandA ? Number(octA[1]) : Number(octB[1]));
        velBA.writeFloat(0); velBA.writeFloat(0); velBA.writeFloat(0); velBA.writeFloat(0);
        glossBA.writeFloat(0.85);
        glossBA.writeFloat((x >= 16 && x <= 23) ? 1.0 : 0.0);
      }
    }
    var depthTex:Texture = c3n.createTexture(W, H, "r32f", false, false);
    var gNormal:Texture = c3n.createTexture(W, H, "rg32f", false, false);
    var gVel:Texture = c3n.createTexture(W, H, "rgba32f", false, false);
    var gGloss:Texture = c3n.createTexture(W, H, "rg32f", false, false);
    var prevBeauty:Texture = c3n.createTexture(W, H, "rgbaHalfFloat", false, false);
    c3n.uploadTextureRegion(depthTex, 0, 0, W, H, depthBA, 0);
    c3n.uploadTextureRegion(gNormal, 0, 0, W, H, normBA, 0);
    c3n.uploadTextureRegion(gVel, 0, 0, W, H, velBA, 0);
    c3n.uploadTextureRegion(gGloss, 0, 0, W, H, glossBA, 0);
    var pbBA:ByteArray = new ByteArray();
    pbBA.endian = Endian.LITTLE_ENDIAN; pbBA.position = 0;
    for (var k:int = 0; k < W * H; k++) {
      pbBA.writeShort(0x3C00); // half 1.0
      pbBA.writeShort(0x3800); // half 0.5
      pbBA.writeShort(0x3400); // half 0.25
      pbBA.writeShort(0x3C00); // half alpha 1.0
    }
    c3n.uploadTextureRegion(prevBeauty, 0, 0, W, H, pbBA, 0);

    var uHit:Number = 20.5 / 64.0;
    var dAtHit:Number = rawOnPlane(uHit, 0.5, NA, P0);
    var vpA:Array = viewPosAt(uHit, 0.5, dAtHit);
    var planeErr:Number = Math.abs(Number(vpA[0]) * Number(NA[0]) + Number(vpA[1]) * Number(NA[1]) + Number(vpA[2]) * Number(NA[2]) - dot3(NA, P0));
    check(planeErr < 0.02, "plane A depth map matches view-space plane normal (planeErr=" + planeErr.toFixed(4) + ")");

    refl.ssrEnabled = true;
    var r1:Boolean = refl.render(fsMesh, cam, {}, W, H, depthTex, gNormal, gVel, gGloss, prevBeauty, null, null);
    var r2:Boolean = refl.render(fsMesh, cam, {}, W, H, depthTex, gNormal, gVel, gGloss, prevBeauty, null, null);
    check(r1 && r2 && refl.ready && refl.renderedFrames == 2, "two consecutive renders complete and ready=true (frames=" + refl.renderedFrames + ")");

    var diagU:Number = uHit, diagV:Number = 0.5;
    trace("DIAG prevBeauty=" + fmt(sampleRGBA(prevBeauty, diagU, diagV)));
    trace("DIAG gGloss=" + fmt(sampleRGBA(gGloss, diagU, diagV)));
    trace("DIAG gNormal=" + fmt(sampleRGBA(gNormal, diagU, diagV)));
    trace("DIAG depthTex=" + fmt(sampleRGBA(depthTex, diagU, diagV)));
    trace("DIAG historyTex=" + fmt(sampleRGBA(refl.historyTex, diagU, diagV)));
    trace("DIAG ssrRawTex=" + fmt(sampleRGBA(refl.ssrRawTex, diagU, diagV)));
    trace("DIAG ssrBlurTex=" + fmt(sampleRGBA(refl.ssrBlurTex, diagU, diagV)));
    var hitPx:Array = sampleRGBA(refl.reflectionTex, uHit, 0.5);
    trace("PROBE refl hit rgba=" + Number(hitPx[0]).toFixed(4) + "," + Number(hitPx[1]).toFixed(4) + "," + Number(hitPx[2]).toFixed(4) + "," + Number(hitPx[3]).toFixed(4));
    var lr:Number = Number(hitPx[0]), lg:Number = Number(hitPx[1]), lb:Number = Number(hitPx[2]);
    check(Number(hitPx[3]) > 0.15, "metallic band A pixel receives SSR reflection coverage (alpha=" + Number(hitPx[3]).toFixed(3) + ")");
    check(lr > lg * 1.25 && lg > lb * 1.2, "reflected radiance hue follows prevBeauty (1, 0.5, 0.25) (r/g=" + (lr / Math.max(lg, 1e-4)).toFixed(2) + " g/b=" + (lg / Math.max(lb, 1e-4)).toFixed(2) + ")");

    var nonMetalPx:Array = sampleRGBA(refl.reflectionTex, 40.0 / 64.0, 0.5);
    trace("PROBE refl nonMetal rgba=" + Number(nonMetalPx[0]).toFixed(4) + "," + Number(nonMetalPx[3]).toFixed(4));
    check(Number(nonMetalPx[3]) < 0.02 && Number(nonMetalPx[0]) < 0.02, "non-metallic pixel (metalness=0) produces zero reflection coverage and radiance");

    var farBA:ByteArray = new ByteArray();
    farBA.endian = Endian.LITTLE_ENDIAN; farBA.position = 0;
    for (var fy:int = 0; fy < H; fy++) for (var fx:int = 0; fx < W; fx++) farBA.writeFloat(1.0);
    c3n.uploadTextureRegion(depthTex, 0, 0, W, H, farBA, 0);
    refl.render(fsMesh, cam, {}, W, H, depthTex, gNormal, gVel, gGloss, prevBeauty, null, null);
    var bgPx:Array = sampleRGBA(refl.reflectionTex, uHit, 0.5);
    check(Number(bgPx[3]) < 0.02, "background depth (d>=0.99999) produces zero reflection (alpha=" + Number(bgPx[3]).toFixed(3) + ")");

    c3n.uploadTextureRegion(depthTex, 0, 0, W, H, depthBA, 0);
    refl.ssrEnabled = false;
    var rs:Boolean = refl.render(fsMesh, cam, {}, W, H, depthTex, gNormal, gVel, gGloss, prevBeauty, null, null);
    var ssrOffPx:Array = sampleRGBA(refl.reflectionTex, uHit, 0.5);
    check(rs && Number(ssrOffPx[3]) < 0.05, "ssrEnabled=false disables SSR contribution on metallic pixel (alpha=" + Number(ssrOffPx[3]).toFixed(3) + ")");

    refl.ssrEnabled = true;
    var resized:Boolean = refl.ensureTargets(96, 48);
    var r3:Boolean = refl.render(fsMesh, cam, {}, 96, 48, depthTex, gNormal, gVel, gGloss, prevBeauty, null, null);
    check(resized && r3 && refl.ready, "ensureTargets resize to 96x48 reallocates and renders cleanly");

    refl.enabled = false;
    var rOff:Boolean = refl.render(fsMesh, cam, {}, 96, 48, depthTex, gNormal, gVel, gGloss, prevBeauty, null, null);
    check(!rOff && !refl.ready, "enabled=false returns false and marks ready=false");
    refl.enabled = true;

    var uo:Object = {};
    var so:Object = {};
    NycReflections.addUniformSlots(uo);
    NycReflections.addSamplerSlots(so);
    check(uo["uReflOn"] != null && uo["uReflTex"] != null && so["uReflTex"] != null, "addUniformSlots/addSamplerSlots pair uReflOn/uReflTex/uReflTex sampler");

    finishNow();
  }
}
}
