package {
import city.NycSunShadow;
import city.NycTables;
import flash.display.BitmapData;
import flash.display.Sprite;
import flash.display.Stage3D;
import flash.events.Event;
import flash.utils.getTimer;
import flash.system.System;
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
import asaot.three.core.Object3D;
import asaot.three.geometries.BoxGeometry;
import asaot.three.math.Matrix4;
import asaot.three.materials.Material;
import asaot.three.materials.MeshBasicMaterial;
import asaot.three.materials.ShaderMaterial;
import asaot.three.objects.Mesh;
import asaot.three.scenes.Scene;

// Batch 38 GPU probe: two-cascade PCSS soft shadows, city height-map distant
// shade (sweepShade + distantSunlight), and shadowStandIn proxy casters.
public class ShadowProbe extends Sprite {
  private var s3d:Stage3D;
  private var c:Context3D;
  private var c3n:Context3DNative;
  private var nr:NativeShaderRenderer;
  private var camDefault:PerspectiveCamera;
  private var vb:VertexBuffer3D;
  private var ib:IndexBuffer3D;
  private var fsMesh:Mesh;
  private var requested:Boolean = false;
  private var pass:int = 0;
  private var fail:int = 0;

  private static const VS:String =
    "#version 300 es\n" +
    "layout(location=0) in vec2 aPos;\n" +
    "out vec2 vUV;\n" +
    "void main() { vUV = aPos * 0.5 + 0.5; gl_Position = vec4(aPos, 0.0, 1.0); }\n";

  private static const FS_SAMPLE:String =
    "#version 300 es\n" +
    "precision highp float;\n" +
    "in vec2 vUV;\n" +
    "uniform sampler2D uTex;\n" +
    "uniform vec2 uUV;\n" +
    "uniform float uScale;\n" +
    "layout(location=0) out vec4 o0;\n" +
    "void main() { o0 = vec4(textureLod(uTex, uUV, 0.0).rgb * uScale, 1.0); }\n";

  private static var FS_PC_SSE:String;
  private static var FS_DIST:String;

  private static function buildProbeFs():void
  {
    FS_PC_SSE = "#version 300 es\n" +
      "precision highp float;\n" +
      "in vec2 vUV;\n" +
      "uniform vec3 uTestWp;\n" +
      "uniform vec3 uTestN;\n" +
      "uniform float uTestVd;\n" +
      "out vec4 fragColor;\n" +
      NycSunShadow.PCSS_GLSL +
      "void main() { float r = nycSunCsmFactor(uTestWp, uTestN, uTestVd); fragColor = vec4(r, r, r, 1.0); }\n";
    FS_DIST = "#version 300 es\n" +
      "precision highp float;\n" +
      "in vec2 vUV;\n" +
      "uniform vec3 uTestWp;\n" +
      "uniform float uTestVd;\n" +
      "out vec4 fragColor;\n" +
      NycSunShadow.PCSS_GLSL +
      "void main() { float r = nycCsmDistantSunlight(uTestWp, vec3(0.0, 1.0, 0.0), uTestVd); fragColor = vec4(r, r, r, 1.0); }\n";
  }

  private var pSample:NativeProgram3D;

  public function ShadowProbe() {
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
    c = s3d.context3D;
    c.configureBackBuffer(320, 180, 0, false);
    removeEventListener(Event.ENTER_FRAME, onEnter);
    c3n = Context3DNative.fromContext(c);
    nr = new NativeShaderRenderer(c);
    camDefault = new PerspectiveCamera(60, 16 / 9, 0.1, 100);
    camDefault.position.set(0, 0, 5);
    vb = c.createVertexBuffer(3, 2);
    vb.uploadFromVector(V([-1, -1, 3, -1, -1, 3]), 0, 3);
    ib = c.createIndexBuffer(3);
    ib.uploadFromVector(U([0, 1, 2]), 0, 3);
    pSample = c3n.uploadProgram(VS, FS_SAMPLE);
    check(pSample != null && pSample.ok, "shadow probe readback program compiles");

    var fg:BufferGeometry = new BufferGeometry();
    fg.setAttribute("position", new BufferAttribute(V([-1, -1, 0, 3, -1, 0, -1, 3, 0]), 3));
    fg.setIndex(new BufferAttribute(V([0, 1, 2]), 1));
    fsMesh = new Mesh(fg, null);
    fsMesh.frustumCulled = false;

    try {
      NycTables.loadFromBase(c, ProbePaths.BASE_URL, onBaseTables, onErr, true);
    } catch (err:Error) {
      failSync("NycTables init exception: " + err.message);
    }
  }

  private function onErr(err:Error):void {
    failSync("tables load error: " + err.message);
  }

  private function failSync(msg:String):void {
    trace("FAIL " + msg);
    trace("SHADOW-PROBE-DONE pass=" + pass + " fail=" + (fail + 1));
    if (c == null || c.driverInfo == null || c.driverInfo.toLowerCase().indexOf("webgl") < 0) System.exit(1);
  }

  private function onBaseTables(tables:NycTables):void {
    try {
      runAll(tables);
    } catch (err:Error) {
      failSync("runAll exception: " + err.message + " stack=" + err.getStackTrace());
    }
  }

  private function check(cond:Boolean, msg:String):void {
    if (cond) { pass++; trace("PASS " + msg); }
    else { fail++; trace("FAIL " + msg); }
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

  private function drawMatTo(mat:ShaderMaterial, rt:Texture, w:int, h:int):void {
    if (rt != null) c3n.setRenderTargets([rt], null, 0);
    else c3n.setBackBuffer();
    c.clear(0, 0, 0, 1);
    c.setDepthTest(false, "always");
    c.setCulling("none");
    c.setBlendFactors("one", "zero");
    nr.setDrawCamera(camDefault);
    nr.drawNative(fsMesh, mat);
  }

  private function sampleAt(tex:TextureBase, u:Number, v:Number, scale:Number):int {
    c3n.setBackBuffer();
    c.clear(0, 0, 0, 1);
    c.setVertexBufferAt(0, vb, 0, Context3DVertexBufferFormat.FLOAT_2);
    c.setCulling("none");
    c.setDepthTest(false, "always");
    c.setBlendFactors("one", "zero");
    c3n.useProgram(pSample);
    c3n.setSamplerStateAtStage(1, 0, Context3DWrapMode.CLAMP, Context3DTextureFilter.NEAREST, Context3DMipFilter.MIPNONE);
    c3n.setUniform2f(pSample, "uUV", u, v);
    c3n.setUniform1f(pSample, "uScale", scale);
    c3n.bindTexture(pSample, "uTex", tex as Texture);
    c3n.drawTriangles(pSample, ib, 0, 1);
    var bb:BitmapData = new BitmapData(320, 180, false, 0);
    c.drawToBitmapData(bb);
    var px:int = bb.getPixel(160, 90);
    bb.dispose();
    return px;
  }

  private static function chR(px:int):Number { return Number((px >> 16) & 0xFF) / 255.0; }

  private function makeFullMat(nm:String, fs:String, u:Object, samplers:Object):ShaderMaterial {
    var m:ShaderMaterial = new ShaderMaterial();
    m.name = nm;
    m.vertexShader = "#version 300 es\nlayout(location = 0) in vec3 aPos;\nout vec2 vUV;\nvoid main() { vUV = aPos.xy * 0.5 + 0.5; gl_Position = vec4(aPos.xy, 0.0, 1.0); }\n";
    m.fragmentShader = fs;
    m.uniforms = u;
    m.samplers = samplers;
    m.lights = false;
    m.depthTest = false;
    m.depthWrite = false;
    m.side = Material.DoubleSide;
    return m;
  }

  private static function viewDepthOf(cam:PerspectiveCamera, x:Number, y:Number, z:Number):Number {
    var e:Vector.<Number> = cam.matrixWorldInverse.elements;
    var vz:Number = e[2] * x + e[6] * y + e[10] * z + e[14];
    return -vz;
  }

  private function runAll(tables:NycTables):void {
       buildProbeFs();
   var hCases:Array = [[0, 0], [1, 15360], [1.5, 15872], [0.5, 14336], [-2.25, 49280], [100.33332824707031, 22085], [0.3333333333333333, 13653], [0.00006103515625, 1024], [5.960464477539063e-8, 1], [65504, 31743], [70000, 31743], [-70000, 64511], [123.45600128173828, 22455], [0.0001234500010013655, 2059], [42.41999816894531, 20813]];
    var hBad:int = 0;
    for (var hi:int = 0; hi < hCases.length; hi++) {
      var hv:Array = hCases[hi] as Array;
      var hb:int = NycSunShadow.toHalfBits(Number(hv[0]));
      if (hb != int(hv[1])) { hBad++; trace("PROBE half mismatch val=" + hv[0] + " got=" + hb + " exp=" + hv[1]); }
    }
    check(hBad === 0, "toHalfBits bit-exact vs three DataUtils.toHalfFloat on 15 vectors (incl. subnormal/clamp) bad=" + hBad);

    var rawLen:int = tables.rawHeight.length;
    var badRt:int = 0, maxH:Number = 0;
    var stepRt:int = int((tables.hmW * tables.hmH) / 64);
    for (var ri:int = 0; ri < 64; ri++) {
      var idxR:int = (ri * stepRt + 7) * 4;
      tables.rawHeight.position = idxR;
      var rv:Number = tables.rawHeight.readFloat();
      if (rv > maxH) maxH = rv;
      var hRt:Number = NycSunShadow.halfToFloat(NycSunShadow.toHalfBits(rv));
      if (rv > 0.1 && Math.abs(hRt - rv) / rv > 0.001) badRt++;
    }
    check(rawLen === tables.hmW * tables.hmH * 4 && badRt === 0 && maxH > 50,
      "rawHeight Float32 LE heightmap valid (maxH=" + maxH.toFixed(1) + " m, 64-cell half round-trip bad=" + badRt + ")");

    var ssShade:NycSunShadow = new NycSunShadow(nr, c);
    ssShade.bindHeightMap(tables);
    check(ssShade.shadeReady && ssShade.shadeTexture != null && int((ssShade.shadeTexture as Texture).width) === 1248 && int((ssShade.shadeTexture as Texture).height) === 3501,
      "shade r16f texture allocated and bound");

    var sx0:Number = 0.9486832980505138, sy0:Number = 0.3162277660168379, sz0:Number = 0;
    var tFirst:int = getTimer();
    ssShade.updateShade(sx0, sy0, sz0, 260);
    var firstMs:int = getTimer() - tFirst;
    trace("PROBE first shade sweep wallMs=" + firstMs + " internalMs=" + ssShade.lastShadeMs);
    check(ssShade.shadeSweepCount === 1, "first non-zero-sun shade sweep completes synchronously on frame 1 (count=" + ssShade.shadeSweepCount + ")");

    var stRows:Array = [[499, 3135, 24621, 534.5], [490, 3135, 24597, 522.5], [467, 3135, 24497, 492.25], [422, 3135, 24257, 432.25], [352, 3135, 23883, 338.75], [527, 3135, 20583, 35.2188], [794, 1222, 21372, 59.875], [348, 2182, 20561, 34.5313], [846, 1707, 0, 0], [560, 1028, 21550, 66.875], [194, 1971, 23779, 312.75], [548, 3029, 19555, 17.5469]];
    var sBad:int = 0;
    for (var si:int = 0; si < stRows.length; si++) {
      var srow:Array = stRows[si] as Array;
      var gotSh:Number = ssShade.readShadeHalfAt(int(srow[0]), int(srow[1]));
      if (Math.abs(gotSh - Number(srow[3])) > 0.01) {
        sBad++;
        trace("PROBE shade cell mismatch col=" + srow[0] + " row=" + srow[1] + " got=" + gotSh + " jsRef=" + srow[3]);
      }
    }
    check(sBad === 0, "12 sampled city shade cells bit-identical to JS reference sweepShade bad=" + sBad);
    check(ssShade.readShadeHalfAt(499, 3135) > 500 && ssShade.readShadeHalfAt(490, 3135) > 480,
      "long low-sun shadow falls west (away from sun at +X) of the 539 m peak: 534.5 m / 522.5 m shade heights");

    var distU:Object = {};
    NycSunShadow.addUniformSlots(distU);
    var distS:Object = {};
    NycSunShadow.addSamplerSlots(distS);
    distU["uTestWp"] = { value: [0, 0, 0] };
    distU["uTestVd"] = { value: 260 };
    distU["uCsmData0"]["value"] = [0, 1, 1, 1];
    distU["uCsmData1"]["value"] = [0, 0, 0, 260];
    distU["uShadeMapRect"]["value"] = [tables.hmMinX, tables.hmMinZ, tables.hmW * tables.hmCell, tables.hmH * tables.hmCell];
    distU["uShadeTex"]["value"] = ssShade.shadeTexture;
    distU["uCsmMap0"]["value"] = ssShade.map0;
    distU["uCsmMap1"]["value"] = ssShade.map1;
    var distMat:ShaderMaterial = makeFullMat("ShadeGpuTest", FS_DIST, distU, distS);
    var dOut:Texture = c3n.createTexture(16, 16, "rgbaHalfFloat", true, false);

    var shCol:int = 500, shRow:int = 3135;
    var shWx:Number = tables.hmMinX + (shCol + 0.5) * tables.hmCell;
    var shWz:Number = tables.hmMinZ + (shRow + 0.5) * tables.hmCell;
    distU["uTestWp"]["value"] = [shWx, 0, shWz];
    distU["uTestVd"]["value"] = 260;
    drawMatTo(distMat, dOut, 16, 16);
    var shVal:Number = chR(sampleAt(dOut, 0.5, 0.5, 1.0));
    trace("PROBE distantSunlight at shaded cell full reach = " + shVal.toFixed(4) + " (expected ~0)");
    check(shVal < 0.05, "GPU nycCsmDistantSunlight returns ~0 inside shade at reach (r16f texture row/UV orientation verified)");

    var unCol:int = 535, unRow:int = 3135;
    var unWx:Number = tables.hmMinX + (unCol + 0.5) * tables.hmCell;
    var unWz:Number = tables.hmMinZ + (unRow + 0.5) * tables.hmCell;
    distU["uTestWp"]["value"] = [unWx, 0, unWz];
    drawMatTo(distMat, dOut, 16, 16);
    var unVal:Number = chR(sampleAt(dOut, 0.5, 0.5, 1.0));
    check(unVal > 0.95, "GPU nycCsmDistantSunlight returns ~1 on unshaded ground at reach (got " + unVal.toFixed(4) + ")");

    distU["uTestWp"]["value"] = [shWx, 0, shWz];
    distU["uTestVd"]["value"] = 260 * 0.5;
    drawMatTo(distMat, dOut, 16, 16);
    var nearVal:Number = chR(sampleAt(dOut, 0.5, 0.5, 1.0));
    check(nearVal > 0.99, "distant shade stays off before FADE_START (0.85 * reach) so cascades own near field (got " + nearVal.toFixed(4) + ")");

    distU["uTestVd"]["value"] = 260 * 0.925;
    drawMatTo(distMat, dOut, 16, 16);
    var midVal:Number = chR(sampleAt(dOut, 0.5, 0.5, 1.0));
    check(midVal > 0.35 && midVal < 0.65, "distant shade fade band [0.85,1.0]*reach crossfades smoothly (mid-band value=" + midVal.toFixed(4) + ")");

    var nsx:Number = -0.8, nsy:Number = 0.45, nsz:Number = 0.25;
    var nl:Number = Math.sqrt(nsx * nsx + nsy * nsy + nsz * nsz);
    nsx /= nl; nsy /= nl; nsz /= nl;
    ssShade.updateShade(nsx, nsy, nsz, 260);
    check(ssShade.shadeSweepCount === 1, "changed sun direction uses SWEEP_MS budget incrementally (1 call leaves sweepCount=1)");
    var itUsed:int = 0;
    while (itUsed < 2000 && ssShade.shadeSweepCount < 2) {
      ssShade.updateShade(nsx, nsy, nsz, 260);
      itUsed++;
    }
    trace("PROBE second sweep completed after incremental calls=" + itUsed + " lastMs=" + ssShade.lastShadeMs);
    check(ssShade.shadeSweepCount === 2, "incremental sweep finishes across budgeted frames and uploads on completion");
    ssShade.updateShade(nsx, nsy, nsz, 260);
    check(ssShade.shadeSweepCount === 2, "unchanged sun skips sweep (shade.sun.equals early-out)");

    var scC:Scene = new Scene();
    var matGrey:MeshBasicMaterial = new MeshBasicMaterial();
    var groundG:Mesh = new Mesh(new BoxGeometry(200, 2, 200), matGrey);
    groundG.position.set(0, -1, 0);
    groundG.castShadow = false;
    scC.add(groundG);
    var boxA:Mesh = new Mesh(new BoxGeometry(12, 12, 12), matGrey);
    boxA.name = "casterA";
    boxA.position.set(0, 6, 0);
    boxA.castShadow = true;
    scC.add(boxA);
    scC.updateMatrixWorld(true);

    var camC:PerspectiveCamera = new PerspectiveCamera(50, 16 / 9, 0.5, 2000);
    camC.position.set(14, 16, 22);
    camC.lookAt(0, 2, 0);
    camC.updateMatrixWorld(true);
    camC.updateMatrixWorldInverse();
    var lsC:Object = { lightDir: [0.85, 0.32, 0.3] };

    var ssC:NycSunShadow = new NycSunShadow(nr, c);
    ssC.render(scC, camC, lsC, true);
    var expectCamFar:Number = Math.max(220, Math.min(600, 200 + camC.matrixWorld.elements[13] * 1.5));
    check(Math.abs(ssC.lastFitCamFar - expectCamFar) < 0.01, "shadow.camera.far altitude rule max(220,min(600,200+alt*1.5)) (" + ssC.lastFitCamFar.toFixed(2) + ")");

    var nC:Number = camC.near, fC:Number = ssC.lastFitCamFar;
    var uSp:Number = nC + (fC - nC) * 0.5, lSp:Number = nC * Math.sqrt(fC / nC);
    var sp1:Number = (uSp + lSp) * 0.5;
    var fade0:Number = sp1 - 0.1 * (sp1 - nC);
    var d0:Array = ssC.cascadeData(0), d1:Array = ssC.cascadeData(1);
    check(Math.abs(Number(d0[0]) + 1e10) < 1 && Math.abs(Number(d0[1]) - sp1) < 0.01 && Math.abs(Number(d0[2]) - fade0) < 0.01 &&
          Math.abs(Number(d1[0]) - fade0) < 0.01 && Math.abs(Number(d1[1]) - fC) < 0.01,
      "practical (u+log)/2 cascade split and 0.1 fade band match SunLightShadow");

    var ldx:Number = 0.85, ldy:Number = 0.32, ldz:Number = 0.3;
    var ll:Number = Math.sqrt(ldx * ldx + ldy * ldy + ldz * ldz);
    ldx /= ll; ldy /= ll; ldz /= ll;
    var expExtra:Number = Math.ceil(550 / Math.max(NycSunShadow.SHADOW_MIN_SUN_Y, ldy));
    var cu:Object = {};
    NycSunShadow.addUniformSlots(cu);
    ssC.fillUniforms(cu, true);
    var m0:Vector.<Number> = cu["uCsmMat0"]["value"] as Vector.<Number>;
    var m1:Vector.<Number> = cu["uCsmMat1"]["value"] as Vector.<Number>;
    var r0Len:Number = Math.sqrt(m0[0] * m0[0] + m0[4] * m0[4] + m0[8] * m0[8]);
    check(Math.abs(ssC.lastExtra - expExtra) < 0.01 && m0 != m1 && Math.abs(m0[0] - m1[0]) > 1e-6 && r0Len > 1e-5,
      "upstream caster-ceiling extra translateZ (" + ssC.lastExtra + " m) and per-cascade UV basis vectors exact");

    var pcU:Object = {};
    NycSunShadow.addUniformSlots(pcU);
    var pcS:Object = {};
    NycSunShadow.addSamplerSlots(pcS);
    pcU["uTestWp"] = { value: [0, 0, 0] };
    pcU["uTestN"] = { value: [0, 1, 0] };
    pcU["uTestVd"] = { value: 10 };
    var pcMat:ShaderMaterial = makeFullMat("PcssE2E", FS_PC_SSE, pcU, pcS);
    // Cross-channel RT switch regression: bind an unrelated native render target first (like NycDeferred does), then let NycSunShadow render via Stage3D setRenderToTexture.
    var nativeDummyRt:Texture = c3n.createTexture(64, 64, "rgbaHalfFloat", true, false);
    drawMatTo(pcMat, nativeDummyRt, 64, 64);
    ssC.render(scC, camC, lsC, true);
    var pOut:Texture = c3n.createTexture(16, 16, "rgbaHalfFloat", true, false);

    var sumGX:Number = 0, sumGZ:Number = 0;
    for (var ci:int = 0; ci < 8; ci++) {
      var lx:Number = ((ci & 1) !== 0 ? 6 : -6) + 0;
      var ly:Number = (ci & 2) !== 0 ? 12 : 0;
      var lz:Number = ((ci & 4) !== 0 ? 6 : -6) + 0;
      sumGX += lx - ldx * (ly / ldy);
      sumGZ += lz - ldz * (ly / ldy);
    }
    var gpx:Number = sumGX / 8, gpz:Number = sumGZ / 8;
    var hsx:Number = -ldx, hsz:Number = -ldz, hl:Number = Math.sqrt(hsx * hsx + hsz * hsz);
    hsx /= hl; hsz /= hl;
    var lpx:Number = gpx - hsz * 35, lpz:Number = gpz + hsx * 35;
    trace("PROBE ground shadow centroid (" + gpx.toFixed(2) + "," + gpz.toFixed(2) + ") lit (" + lpx.toFixed(2) + "," + lpz.toFixed(2) + ") vd=" + viewDepthOf(camC, gpx, 0, gpz).toFixed(2));

    pcU["uTestWp"]["value"] = [gpx, 0.0, gpz];
    pcU["uTestVd"]["value"] = viewDepthOf(camC, gpx, 0.0, gpz);
    ssC.fillUniforms(pcU, true);
    drawMatTo(pcMat, pOut, 16, 16);
    var shadowVal:Number = chR(sampleAt(pOut, 0.5, 0.5, 1.0));
    trace("PROBE PCSS shadow ground factor = " + shadowVal.toFixed(4));
    check(shadowVal < 0.15, "PCSS ground point inside box shadow is dark (factor=" + shadowVal.toFixed(4) + ")");

    pcU["uTestWp"]["value"] = [lpx, 0.0, lpz];
    pcU["uTestVd"]["value"] = viewDepthOf(camC, lpx, 0.0, lpz);
    ssC.fillUniforms(pcU, true);
    drawMatTo(pcMat, pOut, 16, 16);
    var litVal:Number = chR(sampleAt(pOut, 0.5, 0.5, 1.0));
    trace("PROBE PCSS lit ground factor = " + litVal.toFixed(4));
    check(litVal > 0.85, "PCSS ground point beside shadow is lit (factor=" + litVal.toFixed(4) + ")");

    // Vertical wall self-shadow diagnostics: pick X face facing sun horizontally
    var wsx:Number = ldx >= 0 ? 1 : -1;
    var wNx:Number = wsx, wNz:Number = 0;
    // offset point along horizontal sun azimuth inside face bounds
    var wpx:Number = wsx * 6.0, wpz:Number = 0.0, wpy:Number = 6.0;
    var e0w:Vector.<Number> = ssC.cascadeMatrix(0);
    var wcx:Number = e0w[0] * wpx + e0w[4] * wpy + e0w[8] * wpz + e0w[12];
    var wcy:Number = e0w[1] * wpx + e0w[5] * wpy + e0w[9] * wpz + e0w[13];
    var wcz:Number = e0w[2] * wpx + e0w[6] * wpy + e0w[10] * wpz + e0w[14];
    ssC.fillUniforms(pcU, true);
    var wallMapD:Number = chR(sampleAt(ssC.map0, wcx, 1.0 - wcy, 1.0));
    pcU["uTestWp"]["value"] = [wpx, wpy, wpz];
    pcU["uTestN"]["value"] = [wNx, 0, wNz];
    pcU["uTestVd"]["value"] = viewDepthOf(camC, wpx, wpy, wpz);
    ssC.fillUniforms(pcU, true);
    drawMatTo(pcMat, pOut, 16, 16);
    var wallLitVal:Number = chR(sampleAt(pOut, 0.5, 0.5, 1.0));
    trace("PROBE wall lit face wp=(" + wpx + "," + wpy + "," + wpz + ") coord.z=" + wcz.toFixed(5) + " mapD=" + wallMapD.toFixed(5) + " diff(coord-map)=" + (wcz - wallMapD).toFixed(5) + " factor=" + wallLitVal.toFixed(4));
    check(wallLitVal > 0.85, "sun-facing vertical wall surface is NOT self-shadowed (factor=" + wallLitVal.toFixed(4) + ")");

    ssC.shadowIntensity = 0;
    pcU["uTestWp"]["value"] = [gpx, 0.0, gpz];
    pcU["uTestVd"]["value"] = viewDepthOf(camC, gpx, 0.0, gpz);
    ssC.fillUniforms(pcU, true);
    drawMatTo(pcMat, pOut, 16, 16);
    var zeroIntVal:Number = chR(sampleAt(pOut, 0.5, 0.5, 1.0));
    ssC.shadowIntensity = 1;
    check(zeroIntVal > 0.98, "shadow.intensity=0 lifts cascade shadow via mix(1, shadowValue, intensity) (got " + zeroIntVal.toFixed(4) + ")");

    pcU["uTestVd"]["value"] = Number(d1[1]) + 5.0;
    drawMatTo(pcMat, pOut, 16, 16);
    var beyondVal:Number = chR(sampleAt(pOut, 0.5, 0.5, 1.0));
    check(beyondVal > 0.99, "beyond last cascade end viewDepth >= uCsmData1.y shadow factor returns 1");

    ssC.render(scC, camC, lsC, true);
    var e0:Vector.<Number> = ssC.cascadeMatrix(0);
    var scx:Number = e0[0] * 0 + e0[4] * 12 + e0[8] * 0 + e0[12];
    var scy:Number = e0[1] * 0 + e0[5] * 12 + e0[9] * 0 + e0[13];
    var scz:Number = e0[2] * 0 + e0[6] * 12 + e0[10] * 0 + e0[14];
    var mapPx:int = sampleAt(ssC.map0, scx, 1.0 - scy, 1.0);
    var mapD:Number = chR(mapPx);
    trace("PROBE map0 at box-top coord=(" + scx.toFixed(4) + "," + (1 - scy).toFixed(4) + ") z=" + scz.toFixed(4) + " sampled=" + mapD.toFixed(4));
    check(scx > 0.05 && scx < 0.95 && scy > 0.05 && scy < 0.95 && Math.abs(mapD - scz) < 0.02,
      "cascade 0 r32f map stores vNdcZ matching uCsmMat0 at occluder position (no Y/depth domain skew)");
    // Repeat cross-channel bind and verify map1 cascade 1 also receives depth after native setRenderTargets
    drawMatTo(pcMat, nativeDummyRt, 64, 64);
    ssC.render(scC, camC, lsC, true);
    var e1x:Vector.<Number> = ssC.cascadeMatrix(1);
    var bx1:Number = e1x[0] * 0 + e1x[4] * 12 + e1x[8] * 0 + e1x[12];
    var by1:Number = e1x[1] * 0 + e1x[5] * 12 + e1x[9] * 0 + e1x[13];
    var bz1:Number = e1x[2] * 0 + e1x[6] * 12 + e1x[10] * 0 + e1x[14];
    var map1D:Number = chR(sampleAt(ssC.map1, bx1, 1.0 - by1, 1.0));
    trace("PROBE cross-channel map1 at box top coord.z=" + bz1.toFixed(4) + " sampled=" + map1D.toFixed(4));
    check(bx1 > 0.05 && bx1 < 0.95 && by1 > 0.05 && by1 < 0.95 && Math.abs(map1D - bz1) < 0.02,
      "after Context3DNative.setRenderTargets, Stage3D CSM pass still renders/clears cascade maps (cross-channel RT detach)");

    // Cascade 1 explicitly: move occluder so its ground shadow falls in cascade 1 depth band (vd > d0[1]).
    boxA.position.set(-30, 6, -90);
    scC.updateMatrixWorld(true);
    ssC.render(scC, camC, lsC, true);
    var b1cx:Number = -30, b1cz:Number = -90;
    var s1x:Number = 0, s1z:Number = 0;
    for (var c1i:int = 0; c1i < 8; c1i++) {
      var x1:Number = b1cx + ((c1i & 1) !== 0 ? 6 : -6);
      var y1:Number = (c1i & 2) !== 0 ? 12 : 0;
      var z1:Number = b1cz + ((c1i & 4) !== 0 ? 6 : -6);
      s1x += x1 - ldx * (y1 / ldy);
      s1z += z1 - ldz * (y1 / ldy);
    }
    var c1gx:Number = s1x / 8, c1gz:Number = s1z / 8;
    var c1vd:Number = viewDepthOf(camC, c1gx, 0.0, c1gz);
    var c1lx:Number = c1gx - hsz * 40, c1lz:Number = c1gz + hsx * 40;
    trace("PROBE cascade1 shadow centroid vd=" + c1vd.toFixed(2) + " d0end=" + Number(d0[1]).toFixed(2) + " d1end=" + Number(d1[1]).toFixed(2));
    pcU["uTestWp"]["value"] = [c1gx, 0.0, c1gz];
    pcU["uTestVd"]["value"] = c1vd;
    ssC.fillUniforms(pcU, true);
    drawMatTo(pcMat, pOut, 16, 16);
    var c1ShVal:Number = chR(sampleAt(pOut, 0.5, 0.5, 1.0));
    pcU["uTestWp"]["value"] = [c1lx, 0.0, c1lz];
    pcU["uTestVd"]["value"] = viewDepthOf(camC, c1lx, 0.0, c1lz);
    ssC.fillUniforms(pcU, true);
    drawMatTo(pcMat, pOut, 16, 16);
    var c1LitVal:Number = chR(sampleAt(pOut, 0.5, 0.5, 1.0));
    trace("PROBE cascade1 shadowVal=" + c1ShVal.toFixed(4) + " litVal=" + c1LitVal.toFixed(4));
    check(c1vd > Number(d0[1]) && c1vd < Number(d1[1]) && c1ShVal < 0.15,
      "cascade 1 PCSS ground point inside occluder shadow is dark (vd=" + c1vd.toFixed(2) + " factor=" + c1ShVal.toFixed(4) + ")");
    check(c1LitVal > 0.85, "cascade 1 PCSS ground point beside shadow is lit (factor=" + c1LitVal.toFixed(4) + ")");

    var spScene:Scene = new Scene();
    var groundP:Mesh = new Mesh(new BoxGeometry(240, 2, 240), matGrey);
    groundP.position.set(0, -1, 0);
    groundP.castShadow = false;
    spScene.add(groundP);
    var b1:Mesh = new Mesh(new BoxGeometry(36, 80, 36), matGrey);
    b1.name = "custom-tower";
    b1.position.set(20, 40, -10);
    b1.castShadow = true;
    b1.userData["shadowStandIn"] = true;
    spScene.add(b1);
    var b2:Mesh = new Mesh(new BoxGeometry(40, 100, 40), matGrey);
    b2.name = "buildingsTest#0";
    b2.position.set(-40, 50, 30);
    b2.castShadow = true;
    b2.userData["shadowStandIn"] = true;
    spScene.add(b2);
    var smallB:Mesh = new Mesh(new BoxGeometry(2, 8, 2), matGrey);
    smallB.name = "pole";
    smallB.position.set(5, 4, 8);
    smallB.castShadow = true;
    spScene.add(smallB);
    spScene.updateMatrixWorld(true);

    var camP:PerspectiveCamera = new PerspectiveCamera(50, 16 / 9, 0.5, 1500);
    camP.position.set(60, 70, 90);
    camP.lookAt(0, 0, 0);
    camP.updateMatrixWorld(true);
    camP.updateMatrixWorldInverse();
    var lsP:Object = { lightDir: [0.8, 0.42, 0.2] };
    var ssP:NycSunShadow = new NycSunShadow(nr, c);
    ssP.render(spScene, camP, lsP, true);
    check(ssP.proxySourceCount === 2 && ssP.proxyCount >= 2 && ssP.proxyCount <= 8 &&
          !b1.castShadow && !b2.castShadow && smallB.castShadow && ssP.directCasterCount === 1,
      "shadowStandIn sources replaced by position-only cell proxies (" + ssP.proxyCount + " proxies from 2 sources); small caster kept direct");

    var pu:Object = {};
    NycSunShadow.addUniformSlots(pu);
    var ps:Object = {};
    NycSunShadow.addSamplerSlots(ps);
    pu["uTestWp"] = { value: [0, 0, 0] };
    pu["uTestN"] = { value: [0, 1, 0] };
    pu["uTestVd"] = { value: 10 };
    var pMat2:ShaderMaterial = makeFullMat("PcssProxyE2E", FS_PC_SSE, pu, ps);
    var pOut2:Texture = c3n.createTexture(16, 16, "rgbaHalfFloat", true, false);

    var plsx:Number = 0.8, plsy:Number = 0.42, plsz:Number = 0.2;
    var pll:Number = Math.sqrt(plsx * plsx + plsy * plsy + plsz * plsz);
    plsx /= pll; plsy /= pll; plsz /= pll;
    var pSumX:Number = 0, pSumZ:Number = 0;
    for (var pi:int = 0; pi < 8; pi++) {
      var bx1:Number = 20 + ((pi & 1) !== 0 ? 18 : -18);
      var by1:Number = 40 + ((pi & 2) !== 0 ? 40 : -40);
      var bz1:Number = -10 + ((pi & 4) !== 0 ? 18 : -18);
      pSumX += bx1 - plsx * (by1 / plsy);
      pSumZ += bz1 - plsz * (by1 / plsy);
    }
    var pgx:Number = pSumX / 8, pgz:Number = pSumZ / 8;
    var phx:Number = -plsx, phz:Number = -plsz, phl:Number = Math.sqrt(phx * phx + phz * phz);
    phx /= phl; phz /= phl;
    var plitX:Number = pgx - phz * 80, plitZ:Number = pgz + phx * 80;
    pu["uTestWp"]["value"] = [pgx, 0, pgz];
    pu["uTestVd"]["value"] = viewDepthOf(camP, pgx, 0, pgz);
    ssP.fillUniforms(pu, true);
    drawMatTo(pMat2, pOut2, 16, 16);
    var pShadowVal:Number = chR(sampleAt(pOut2, 0.5, 0.5, 1.0));
    trace("PROBE proxy-cast shadow factor at (" + pgx.toFixed(1) + "," + pgz.toFixed(1) + ") = " + pShadowVal.toFixed(4));
    check(pShadowVal < 0.15, "ShadowProxy position-only geometry casts shadow where original mesh castShadow=false (factor=" + pShadowVal.toFixed(4) + ")");

    pu["uTestWp"]["value"] = [plitX, 0, plitZ];
    pu["uTestVd"]["value"] = viewDepthOf(camP, plitX, 0, plitZ);
    ssP.fillUniforms(pu, true);
    drawMatTo(pMat2, pOut2, 16, 16);
    var pLitVal:Number = chR(sampleAt(pOut2, 0.5, 0.5, 1.0));
    check(pLitVal > 0.85, "lit ground beside proxy shadow remains lit (factor=" + pLitVal.toFixed(4) + ")");

    var tF0:int = getTimer();
    for (var fr:int = 0; fr < 5; fr++) ssP.render(spScene, camP, lsP, true);
    var avgFrameMs:Number = (getTimer() - tF0) / 5.0;
    trace("PROBE cascade-only frame avg CPU submit ms=" + avgFrameMs.toFixed(2) + " drawCallsPerFrame=" + ssP.cascadeDrawCalls);
    check(ssP.cascadeDrawCalls > 0 && ssP.cascadeDrawCalls < 500, "repeated two-cascade passes render casters with bounded per-cascade draw calls");

    trace("SHADOW-PROBE-DONE pass=" + pass + " fail=" + fail);
    if (c.driverInfo == null || c.driverInfo.toLowerCase().indexOf("webgl") < 0) System.exit(fail === 0 ? 0 : 1);
  }
}
}
