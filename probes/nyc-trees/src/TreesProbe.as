// TreesProbe -- batch 45 dual-backend verification for CityTrees / NycTreeShaders / NycTreeTex.
package {
import asaot.three.scenes.Scene;
import city.CityTrees;
import city.NycTreeShaders;
import city.NycTreeTex;
import city.NycTables;
import city.NycSunShadow;
import city.NycDeferred;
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
import flash.display3D.TextureBase;
import flash.display3D.VertexBuffer3D;
import flash.utils.ByteArray;
import flash.utils.getTimer;
import flash.system.System;

import asaot.three.NativeShaderRenderer;
import asaot.three.cameras.PerspectiveCamera;
import asaot.three.core.InstancedBufferGeometry;
import asaot.three.materials.ShaderMaterial;
import asaot.three.objects.Mesh;
import asaot.three.core.Object3D;

public class TreesProbe extends Sprite {
  private var s3d:Stage3D;
  private var c:Context3D;
  private var c3n:Context3DNative;
  private var vb:VertexBuffer3D;
  private var ib:IndexBuffer3D;
  private var requested:Boolean = false;
  private var pass:int = 0;
  private var fail:int = 0;
  private var flipV:Boolean = false;
  private var pUV:NativeProgram3D;
  private var _nr:NativeShaderRenderer = null;
  private var _sunShadow:NycSunShadow = null;
  private var _tables:NycTables = null;
  private var _trees:CityTrees = null;
  private var _scene:Scene = null;
  private var _stageFrames:int = 0;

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
    "uniform int uMode;\n" +
    "layout(location=0) out vec4 o0;\n" +
    "void main() {\n" +
    "  vec4 t = textureLod(uTex, uUV, 0.0);\n" +
    "  if (uMode == 1) o0 = vec4(vec3(t.a), 1.0);\n" +
    "  else o0 = vec4(t.rgb * uScale, 1.0);\n" +
    "}\n";

  public function TreesProbe() {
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
    c.configureBackBuffer(256, 256, 0, false);
    removeEventListener(Event.ENTER_FRAME, onEnter);
    c3n = Context3DNative.fromContext(c);
    vb = c.createVertexBuffer(3, 2);
    vb.uploadFromVector(V([-1, -1, 3, -1, -1, 3]), 0, 3);
    ib = c.createIndexBuffer(3);
    ib.uploadFromVector(UU32([0, 1, 2]), 0, 3);
    pUV = c3n.uploadProgram(VS, FS_SAMPLE);
    check(pUV != null && pUV.ok, "probe readback program compiles");
    _nr = new NativeShaderRenderer(c);
    _sunShadow = new NycSunShadow(_nr, c);
    try {
      NycTables.loadFromBase(c, ProbePaths.BASE_URL, onTablesReady, onTablesError, true);
    } catch (err:Error) {
      trace("FAIL sync tables error: " + err.message);
      finishProbe();
    }
  }
  private function onTablesError(err:Error):void {
    fail++; trace("FAIL tables load error: " + err.message);
    finishProbe();
  }
  private function onTablesReady(tables:NycTables):void {
    _tables = tables;
    _trees = new CityTrees();
    var t0:int = getTimer();
    try {
      _trees.load(c, _sunShadow, function(t:CityTrees):void {
        trace("PROBE CityTrees ready callback ms=" + (getTimer() - t0) + " memMB=" + Number(System.privateMemory / 1048576).toFixed(0));
        addEventListener(Event.ENTER_FRAME, onPostLoadFrame);
      }, function(errT:Error):void {
        fail++; trace("FAIL CityTrees load/build error: " + errT.message + "\n" + errT.getStackTrace());
        finishProbe();
      }, ProbePaths.BASE_URL);
    } catch (eL:Error) {
      trace("FAIL CityTrees sync exception: " + eL.message + "\n" + eL.getStackTrace());
      fail++;
      finishProbe();
    }
  }
  private function onPostLoadFrame(e:Event):void {
    if (_trees == null || !_trees.isReady) return;
    _stageFrames++;
    if (_stageFrames < 4) return;
    removeEventListener(Event.ENTER_FRAME, onPostLoadFrame);
    try {
      runAllChecks();
    } catch (err:Error) {
      trace("FAIL checks exception: " + err.message + "\n" + err.getStackTrace());
      fail++;
    }
    finishProbe();
  }
  private function check(ok:Boolean, label:String):void {
    if (ok) { pass++; trace("PASS " + label); }
    else { fail++; trace("FAIL " + label); }
  }
  private function finishProbe():void {
    trace("TREES-PROBE-DONE pass=" + pass + " fail=" + fail);
  }

  private function runAllChecks():void {
    var names:Array = ["tLeafAtlas", "tLeafNormals"];
    for (var k:int = 0; k < 6; k++) { names.push("impAlb" + k); names.push("impSurf" + k); }
    var texOk:int = 0;
    for (var ti:int = 0; ti < names.length; ti++) if (NycTreeTex.getTex(String(names[ti])) != null) texOk++;
    check(NycTreeTex.ready && texOk == 14 && NycTreeTex.fallback() != null,
      "NycTreeTex uploaded all 14 B45 mipmapped textures (" + texOk + "/14)");

    // Leaf atlas coverage channel sanity (not all-opaque, not all-empty).
    var leafTex:TextureBase = NycTreeTex.getTex("tLeafAtlas");
    var cov:Number = 0, tot:int = 0;
    for (var gx:int = 1; gx < 16; gx += 2) for (var gy:int = 1; gy < 16; gy += 2) {
      var pxA:int = sampleMode(leafTex, gx / 16, gy / 16, 1.0, 1);
      if (chR(pxA) > 0.5) cov++;
      tot++;
    }
    check(tot == 64 && cov >= 4 && cov <= 60, "leaf atlas alpha carries real coverage (covered " + int(cov) + "/" + tot + ")");

    var albTex:TextureBase = NycTreeTex.getTex("impAlb0");
    var albLit:int = 0;
    for (var ax:int = 1; ax < 16; ax += 2) for (var ay:int = 1; ay < 16; ay += 2) {
      var pxC:int = sampleMode(albTex, ax / 16, ay / 16, 1.0, 0);
      if (chR(pxC) + chG(pxC) + chB(pxC) > 0.02) albLit++;
    }
    check(albLit > 10, "impostor atlas 0 baked albedo non-empty (" + albLit + "/64 lit samples)");

    check(_trees.totalTrees == 54863 && _trees.cellCount() == 1136,
      "tree census matches reference (trees=" + _trees.totalTrees + " cells=" + _trees.cellCount() + ")");
    check(_trees.lodProbeRef.length == 5, "reference lodProbeCounts exported (" + _trees.lodProbeRef.length + " poses)");
    check(int(_trees.speciesCounts[0]) == 18745 && int(_trees.speciesCounts[1]) == 24240 && int(_trees.speciesCounts[2]) == 11878,
      "species distribution matches reference plane/locust/elm (" + _trees.speciesCounts.join("/") + ")");
    check(int(_trees.tierCounts[0]) == 22831 && int(_trees.tierCounts[1]) == 14041 && int(_trees.tierCounts[2]) == 17991,
      "tier distribution matches reference (" + _trees.tierCounts.join("/") + ")");
    _trees.update(0, 10, 140, 0.0, true, null);
    var cutLow:Array = [Number(_trees.cutoffs[0]), Number(_trees.cutoffs[1]), Number(_trees.cutoffs[2])];
    _trees.update(0, 1800, 140, 0.0, true, null);
    var cutHigh:Array = [Number(_trees.cutoffs[0]), Number(_trees.cutoffs[1]), Number(_trees.cutoffs[2])];
    check(cutLow[0] == 1150 && cutLow[1] == 1150 && cutLow[2] == 950 && cutHigh[0] == 3000 && cutHigh[1] == 1600 && cutHigh[2] == 950,
      "ALOFT/LOW_CUTOFF altitude cutoff curve exact low=[" + cutLow.join(",") + "] high=[" + cutHigh.join(",") + "]");

    var allMeshes:Vector.<Mesh> = new Vector.<Mesh>();
    collectMeshes(_trees.root, allMeshes);
    check(allMeshes.length == 23, "scene tree root has 18 LOD buckets + 2 borough + 3 pit meshes (" + allMeshes.length + ")");

    var nonGb:int = 0, instOk:int = 0, maxVerts:int = 0;
    for (var mi:int = 0; mi < allMeshes.length; mi++) {
      var mm:Mesh = allMeshes[mi];
      if (!NycDeferred.isDeferredMesh(mm, mm.material)) nonGb++;
    }
    for (var b:int = 0; b < 18; b++) {
      var bm:Mesh = _trees.bucketMesh(b);
      var bg:InstancedBufferGeometry = bm.geometry as InstancedBufferGeometry;
      if (bg == null) continue;
      var nv:int = int(bg.getAttribute("position").array.length / 3);
      if (nv > maxVerts) maxVerts = nv;
      var d1:Boolean = bg.getAttribute("aTreeData").divisor == 1 && bg.getAttribute("aTreePlace").divisor == 1 && bg.getAttribute("aTreeScale").divisor == 1;
      if (d1 && nv < 65535 && bg.getAttribute("position").count == nv) instOk++;
    }
    check(nonGb == allMeshes.length, "all tree materials route to forward, none to G-buffer (" + nonGb + "/" + allMeshes.length + ")");
    check(instOk == 18 && maxVerts < 65535, "all 18 buckets use divisor=1 instancing and 16-bit-safe templates (maxVerts=" + maxVerts + ")");

    var geoSm:ShaderMaterial = _trees.bucketMesh(0).material as ShaderMaterial;
    var impSm:ShaderMaterial = _trees.bucketMesh(12).material as ShaderMaterial;
    var geoAttrs:int = countOcc(geoSm.vertexShader, "layout(location =");
    var impAttrs:int = countOcc(impSm.vertexShader, "layout(location =");
    var geoSamplers:int = countOcc(geoSm.fragmentShader, "uniform sampler2D ");
    var impSamplers:int = countOcc(impSm.fragmentShader, "uniform sampler2D ");
    check(geoAttrs == 8 && impAttrs == 4, "VS input streams within Stage3D limit (geo=" + geoAttrs + "/8, imp=" + impAttrs + "/4)");
    check(geoSamplers <= 12 && impSamplers <= 12, "FS samplers within 16 budget incl. wrapper env (geo=" + geoSamplers + ", imp=" + impSamplers + ")");

    // Exact reference cell-hierarchical LOD selection across all 5 reference probe poses.
    var exactN:int = 0;
    var refSummary:String = "";
    for (var lp:int = 0; lp < _trees.lodProbeRef.length; lp++) {
      var rp:Object = _trees.lodProbeRef[lp];
      var pv:Vector.<Number> = toNumVec(rp.pose as Object);
      var rv:Vector.<Number> = toNumVec(rp.counts as Object);
      var got:Array = _trees.forceLodRebuild(pv[0], pv[1], pv[2]);
      var same:Boolean = int(got[0]) == int(rv[0]) && int(got[1]) == int(rv[1]) && int(got[2]) == int(rv[2]);
      if (same) exactN++;
      trace("PROBE lodProbe[" + lp + "] pose=" + pv[0] + "," + pv[1] + "," + pv[2] + " ref=" + int(rv[0]) + "/" + int(rv[1]) + "/" + int(rv[2]) + " got=" + int(got[0]) + "/" + int(got[1]) + "/" + int(got[2]));
      refSummary += " [" + int(got[0]) + "/" + int(got[1]) + "/" + int(got[2]) + "]";
    }
    check(exactN == 5, "all 5 LOD0/1/2 instance counts match reference rebuild() exactly (" + exactN + "/5, overflow=" + _trees.overflowCount + ")" + refSummary);
    check(_trees.overflowCount == 0, "zero bucket capacity overflow during probe poses");

    // Rebuild threshold UPDATE_STEP=4 m exact (<4 m skip, >=4 m rebuild).
    _trees.forceLodRebuild(0, 10, 140);
    var r0:int = _trees.lastRebuilds;
    _trees.update(2.5, 10.0, 140.5, 1.0, false, null); // sqrt(2.5^2+0.5^2)=2.55 m < 4
    var rSkip:int = _trees.lastRebuilds;
    _trees.update(5.0, 10.0, 140.0, 2.0, false, null); // 5 m >= 4 -> rebuild
    var rAfter:int = _trees.lastRebuilds;
    check(rSkip == r0 && rAfter == r0 + 1, "UPDATE_STEP 4 m rebuild gate exact (" + r0 + " -> " + rSkip + " -> " + rAfter + ")");

    // Dense street pose: non-empty LOD0, LOD1 and LOD2 buckets simultaneously (cross-fade zone).
    var counts:Array = _trees.forceLodRebuild(-2021.75, 3.0, -2857.21);
    check(int(counts[0]) > 0 && int(counts[1]) > 0 && int(counts[2]) > 0, "dense street pose populates all 3 LOD levels (" + counts.join("/") + ")");

    var cam:PerspectiveCamera = new PerspectiveCamera(60, 1.0, 0.3, 40000.0);
    cam.position.set(-2021.75 + 8.0, 7.0, -2857.21 + 16.0);
    cam.lookAt(-2021.75 - 10.0, 6.0, -2857.21 - 30.0);
    cam.updateMatrixWorld(true);
    cam.updateMatrixWorldInverse();
    var ls:Object = {
      lightDir: norm3([0.35, 0.82, 0.45]), lightColor: [1.0, 0.95, 0.86], lightIntensity: 1.3,
      hemiSky: [0.42, 0.52, 0.78], hemiGround: [0.2, 0.19, 0.16], hemiIntensity: 0.5,
      fogDensity: 0.0, fogColor: [0.5, 0.5, 0.5], envIntensity: 0.6, interiorGlow: 0.0
    };
    _trees.update(cam.position.x, cam.position.y, cam.position.z, 0.0, true, ls);

    _scene = new Scene();
    _scene.add(_trees.root);
    var cd0:int = _trees.customCasterDraws;
    _sunShadow.render(_scene, cam, ls, true);
    var cdDelta:int = _trees.customCasterDraws - cd0;
    check(_sunShadow.cascadeDrawCalls >= 2 && cdDelta > 0, "NycSunShadow draws tree casters with custom wind/cutout materials (draws=" + cdDelta + ", cascadeCalls=" + _sunShadow.cascadeDrawCalls + ")");

    var _allMeshes:Vector.<Mesh> = new Vector.<Mesh>();
    collectMeshes(_trees.root, _allMeshes);
    // Forward linear render through NycDeferred: G-buffer mesh count stays zero.
    // Sampler hygiene: every declared sampler2D must resolve to a bound TextureBase value.
    var smOkCount:int = 0;
    var failSamplers:Object = {};
    for (var smI:int = 0; smI < _allMeshes.length; smI++) {
      var sMat:ShaderMaterial = _allMeshes[smI].material as ShaderMaterial;
      var srcT:String = (sMat.vertexShader || "") + "\n" + (sMat.fragmentShader || "");
      var sOk:Boolean = true, posK:int = 0;
      while ((posK = srcT.indexOf("uniform sampler2D ", posK)) >= 0) {
        var ns0:int = posK + 18, ns1:int = ns0;
        while (ns1 < srcT.length) {
          var cc0:String = srcT.charAt(ns1);
          if ((cc0 >= "a" && cc0 <= "z") || (cc0 >= "A" && cc0 <= "Z") || (cc0 >= "0" && cc0 <= "9") || cc0 == "_") ns1++;
          else break;
        }
        var sn0:String = srcT.substring(ns0, ns1);
        posK = ns1;
        if (sn0.length == 0) continue;
        var box0:Object = sMat.uniforms[sn0];
        var val0:Object = box0 == null ? null : (box0["value"] != null ? box0["value"] as Object : box0);
        if (!(val0 is TextureBase)) { sOk = false; failSamplers[sn0] = String(typeof val0) + ":" + String(val0); }
      }
      if (sOk) smOkCount++;
    }
    check(smOkCount == _allMeshes.length, "all declared sampler2D uniforms bound to TextureBase (" + smOkCount + "/" + _allMeshes.length + ") " + failKeys(failSamplers));

    var _def:NycDeferred = new NycDeferred(_nr, c);
    _def.scale = 0.5;
    _def.tables = _tables;
    _def.postEnabled = false;
    var opts:Object = {
      lightState: ls, envAtlas: null, dfgLut: _tables.dfgLut, sunShadow: _sunShadow,
      shadowOn: true, toneMode: 0, interiorGlow: 0.0, time: 0.0, dt: 0.016, tables: _tables
    };
    _trees.update(cam.position.x, cam.position.y, cam.position.z, 0.0, true, ls);
    _def.render(_scene, cam, opts);
    check(_def.gbMeshCount == 0 && _def.fwdMeshCount >= 3, "NycDeferred renders trees in forward pass with zero G-buffer meshes (gb=" + _def.gbMeshCount + " fwd=" + _def.fwdMeshCount + ")");

    var colTex:TextureBase = _def.sceneColor != null ? _def.sceneColor : _def.lightingColor;
    var litPx:int = 0, sampled:int = 0;
    if (colTex != null) {
      for (var qx:int = 1; qx < 16; qx += 2) for (var qy:int = 1; qy < 16; qy += 2) {
        var qpx:int = sampleMode(colTex, qx / 16, qy / 16, 1.0, 0);
        if (chR(qpx) + chG(qpx) + chB(qpx) > 0.008) litPx++;
        sampled++;
      }
    }
    trace("PROBE sceneColor sampled non-background pixels=" + litPx + "/" + sampled + " colTexNull=" + (colTex == null));
    check(colTex != null && litPx >= 12, "forward-rendered tree view produces visible lit pixels (" + litPx + "/" + sampled + ")");

    // ASCII isolation
    for (var ab:int = 0; ab < 18; ab++) _trees.bucketMesh(ab).visible = true;
    for (var ab2:int = 0; ab2 < 18; ab2++) _trees.bucketMesh(ab2).visible = (ab2 >= 12);
    for (var ab3:int = 0; ab3 < 18; ab3++) _trees.bucketMesh(ab3).visible = (ab3 < 12);

    // Wind time uniform propagates and renders cleanly at a second time point (A/B uses fixed 0).
    _trees.update(cam.position.x, cam.position.y, cam.position.z, 7.25, false, ls);
    _def.render(_scene, cam, opts);
    var tVal:Number = Number(geoSm.uniforms["uTime"]["value"]);
    check(tVal == 7.25, "wind uTime uniform updated on tree material (" + tVal + ")");
    trace("PROBE native MemoryMB=" + Number(System.privateMemory / 1048576).toFixed(1) + " driver=" + c.driverInfo);
  }


  private static function toNumVec(o:Object):Vector.<Number> {
    if (o == null) throw new Error("expected numeric array/vector");
    var n:int = int(o["length"]);
    var out:Vector.<Number> = new Vector.<Number>(n, true);
    for (var i:int = 0; i < n; i++) out[i] = Number(o[i]);
    return out;
  }
  private static function countOcc(s:String, sub:String):int {
    var n:int = 0, i:int = 0;
    while ((i = s.indexOf(sub, i)) >= 0) { n++; i += sub.length; }
    return n;
  }
  private function failKeys(o:Object):String { var a:Array = []; for (var k:String in o) a.push(k + "=" + o[k]); return a.slice(0, 8).join(","); }
  private function collectMeshes(o:Object3D, out:Vector.<Mesh>):void {
    if (o == null) return;
    if (o is Mesh && (o as Mesh).geometry != null) out.push(o as Mesh);
    var ch:Vector.<Object3D> = o.children;
    for (var i:int = 0; i < ch.length; i++) collectMeshes(ch[i] as Object3D, out);
  }
  private function sampleMode(tex:TextureBase, u:Number, v:Number, scale:Number, mode:int):int {
    c3n.setBackBuffer();
    c.clear(0, 0, 0, 1);
    c.setVertexBufferAt(0, vb, 0, Context3DVertexBufferFormat.FLOAT_2);
    c.setCulling("none");
    c.setDepthTest(false, "always");
    c.setBlendFactors("one", "zero");
    c3n.useProgram(pUV);
    c3n.setSamplerStateAtStage(0, 0, Context3DWrapMode.CLAMP, Context3DTextureFilter.NEAREST, Context3DMipFilter.MIPNONE);
    c3n.setUniform2f(pUV, "uUV", u, v);
    c3n.setUniform1f(pUV, "uScale", scale);
    c3n.setUniformInts(pUV, "uMode", U32([mode]));
    c3n.bindTexture(pUV, "uTex", tex);
    c3n.drawTriangles(pUV, ib, 0, 1);
    var bb:BitmapData = new BitmapData(256, 256, false, 0);
    c.drawToBitmapData(bb);
    var px:int = bb.getPixel(128, 128);
    bb.dispose();
    return px;
  }
  private static function norm3(a:Array):Array {
    var l:Number = Math.sqrt(Number(a[0]) * Number(a[0]) + Number(a[1]) * Number(a[1]) + Number(a[2]) * Number(a[2]));
    return [Number(a[0]) / l, Number(a[1]) / l, Number(a[2]) / l];
  }
  private static function chR(px:int):Number { return Number((px >> 16) & 0xFF) / 255.0; }
  private static function chG(px:int):Number { return Number((px >> 8) & 0xFF) / 255.0; }
  private static function chB(px:int):Number { return Number(px & 0xFF) / 255.0; }
  private static function V(a:Array):Vector.<Number> {
    var out:Vector.<Number> = new Vector.<Number>(a.length, true);
    for (var i:int = 0; i < a.length; i++) out[i] = Number(a[i]);
    return out;
  }
  private static function U32(a:Array):Vector.<int> {
    var out:Vector.<int> = new Vector.<int>(a.length, true);
    for (var i:int = 0; i < a.length; i++) out[i] = int(a[i]);
    return out;
  }
  private static function UU32(a:Array):Vector.<uint> {
    var out:Vector.<uint> = new Vector.<uint>(a.length, true);
    for (var i:int = 0; i < a.length; i++) out[i] = uint(a[i]);
    return out;
  }
}
}
