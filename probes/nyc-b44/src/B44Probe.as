// B44Probe -- batch 44 dual-backend verification for CityB44 / NycB44Tex /
// CityTowers / FireEscapes / NycRoofEquip / NycB44Shaders on D3D12 and WebGL2.
package {
import city.CityB44;
import city.NycB44Shaders;
import city.NycB44Tex;
import city.NycDeferred;
import city.NycFacadeMaterials;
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
import flash.display3D.TextureBase;
import flash.display3D.VertexBuffer3D;
import flash.utils.ByteArray;
import flash.utils.getTimer;
import flash.system.System;

import asaot.three.NativeShaderRenderer;
import asaot.three.cameras.PerspectiveCamera;
import asaot.three.core.BufferAttribute;
import asaot.three.core.BufferGeometry;
import asaot.three.core.Object3D;
import asaot.three.materials.ShaderMaterial;
import asaot.three.objects.Group;
import asaot.three.objects.Mesh;

public class B44Probe extends Sprite {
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
  private var _tables:NycTables = null;
  private var _b:CityB44 = null;
  private var _def:NycDeferred = null;
  private var _stageFrames:int = 0;
  private var _phase:int = 0;
  private var _beforeProg:int = 0;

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
    "  else if (uMode == 2) o0 = vec4(t.rg * 0.5 + 0.5, 0.0, 1.0);\n" +
    "  else o0 = vec4(t.rgb * uScale, 1.0);\n" +
    "}\n";

  public function B44Probe() {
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
    check(pUV != null && pUV.ok, "readback program compiles: " + (pUV != null ? pUV.infoLog : "null"));

    _beforeProg = NycFacadeMaterials.programCount();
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
    trace("PROBE tables ready, starting CityB44 load");
    var t0:int = getTimer();
    _b = new CityB44();
    try {
      _b.load(c, function():void { trace("PROBE beforeBuild fired ms=" + (getTimer() - t0)); },
        function(b:CityB44):void {
          trace("PROBE CityB44 ready callback ms=" + (getTimer() - t0) + " mem=" + Number(System.privateMemory / 1048576).toFixed(0) + "MB");
          _phase = 1;
          addEventListener(Event.ENTER_FRAME, onPostLoadFrame);
        }, function(errB:Error):void {
          fail++; trace("FAIL CityB44 load/build error: " + errB.message + " " + errB.getStackTrace());
          finishProbe();
        }, ProbePaths.BASE_URL);
    } catch (eL:Error) {
      trace("FAIL CityB44 load sync exception: " + eL.message);
      finishProbe();
    }
  }

  private function onPostLoadFrame(e:Event):void {
    if (_b == null || !_b.ready) return;
    _stageFrames++;
    if (_stageFrames < 3) return;
    removeEventListener(Event.ENTER_FRAME, onPostLoadFrame);
    try {
      runAllChecks();
    } catch (err:Error) {
      trace("FAIL checks exception: " + err.message + "\n" + err.getStackTrace());
    }
    finishProbe();
  }

  private function check(ok:Boolean, label:String):void {
    if (ok) { pass++; trace("PASS " + label); }
    else { fail++; trace("FAIL " + label); }
  }

  private function finishProbe():void {
    trace("B44-PROBE-DONE pass=" + pass + " fail=" + fail);
  }

  private function makeOpts():Object {
    return {
      lightState: {
        lightDir: norm3([0.3, 0.8, 0.5]), lightColor: [1.0, 0.95, 0.85], lightIntensity: 1.2,
        hemiSky: [0.4, 0.5, 0.8], hemiGround: [0.2, 0.15, 0.1], hemiIntensity: 0.5,
        fogDensity: 0.0, fogColor: [0.5, 0.5, 0.5], envIntensity: 0.0, interiorGlow: 0.78
      },
      envAtlas: null, dfgLut: (_tables != null ? _tables.dfgLut : null),
      shadowOn: false, linear: true, toneMode: 0, interiorGlow: 0.78,
      time: 0.0, dt: 0.016, tables: _tables
    };
  }

  private static function norm3(a:Array):Array {
    var l:Number = Math.sqrt(Number(a[0]) * Number(a[0]) + Number(a[1]) * Number(a[1]) + Number(a[2]) * Number(a[2]));
    return [Number(a[0]) / l, Number(a[1]) / l, Number(a[2]) / l];
  }

  private function collectMeshes(o:Object3D, out:Vector.<Mesh>):void {
    if (o == null || o is Mesh) {
      if (o != null && (o as Mesh).geometry != null) out.push(o as Mesh);
    }
    var ch:Vector.<Object3D> = o.children;
    for (var i:int = 0; i < ch.length; i++) collectMeshes(ch[i] as Object3D, out);
  }

  private function runAllChecks():void {
    var b:CityB44 = _b;
    check(NycB44Tex.ready, "NycB44Tex ready flag set");
    var tn:Array = ["bLandUse", "bZone", "bMetLife", "bWaterWave"];
    var missingT:Array = [];
    for (var ti:int = 0; ti < tn.length; ti++) if (NycB44Tex.getTex(String(tn[ti])) == null) missingT.push(tn[ti]);
    check(missingT.length == 0, "all 4 b44 textures uploaded to GPU (missing=" + missingT.join(",") + ")");
    check(b.ready && b.cullRecords >= 500, "CityB44 ready with cull records >= 500 (" + b.cullRecords + ")");
    check(NycFacadeMaterials.programCount() <= NycFacadeMaterials.MAX_PROGRAMS && NycFacadeMaterials.MAX_PROGRAMS == 24,
          "NycFacadeMaterials program budget respected (" + NycFacadeMaterials.programCount() + "/24, before=" + _beforeProg + ")");

    var all:Vector.<Mesh> = new Vector.<Mesh>();
    collectMeshes(b.root, all);
    var maxV:int = 0, totalV:int = 0, deferOk:Boolean = true, sampOk:Boolean = true;
    var maxStreams:int = 0, streamBad:Array = [];
    var instOk:Boolean = true;
    var byMat:Object = {};
    var outerMeshes:int = 0, outerInstTotal:int = 0;
    for (var i:int = 0; i < all.length; i++) {
      var m:Mesh = all[i];
      var g:BufferGeometry = m.geometry;
      var posA:BufferAttribute = g.getAttribute("position");
      var nv:int = posA != null ? posA.count : 0;
      if (nv > maxV) maxV = nv;
      totalV += nv;
      var mat:ShaderMaterial = m.material as ShaderMaterial;
      if (mat == null || !NycDeferred.isDeferredMesh(m, mat)) deferOk = false;
      if (mat != null) {
        if (byMat[mat.name] == null) byMat[mat.name] = m;
        var sk:Array = [];
        for (var sk1:String in mat.samplers) sk.push(sk1);
        if (sk.length > 16) sampOk = false;
        // NycFacadeMaterials templates keep uNoise in samplers (bound via deferred pass); strict box pairing on b44 customs.
        if (mat.name != null && mat.name.indexOf("GbCustom_b44_") == 0) {
          for (var s2:int = 0; s2 < sk.length; s2++) if (mat.uniforms == null || mat.uniforms[sk[s2]] == null) sampOk = false;
        }
        var vs:String = mat.vertexShader;
        var lines:Array = vs.split("\n");
        var nIn:int = 0;
        for (var li:int = 0; li < lines.length; li++) {
          var ls:String = String(lines[li]).replace(/^\s+/, "");
          if (ls.indexOf("in ") == 0) nIn++;
        }
        if (nIn > maxStreams) maxStreams = nIn;
        if (nIn > 8) streamBad.push(mat.name + "=" + nIn);
      }
      if (m.name.indexOf("b44-outer#") == 0) {
        outerMeshes++;
        var ixA:BufferAttribute = g.getAttribute("iXform"), szA:BufferAttribute = g.getAttribute("iSize"), clA:BufferAttribute = g.getAttribute("iColor");
        if (ixA == null || szA == null || clA == null || ixA.divisor != 1 || szA.divisor != 1 || clA.divisor != 1
            || ixA.count != szA.count || ixA.count != clA.count) instOk = false;
        if (ixA != null) outerInstTotal += ixA.count;
      }
    }
    trace("PROBE mesh inventory: meshes=" + all.length + " maxChunkVerts=" + maxV + " sumPosVerts=" + totalV + " maxVSIn=" + maxStreams + " matKinds=" + countKeys(byMat));
    check(maxV > 0 && maxV < 65535, "every chunk fits 16-bit index buffer (maxVerts=" + maxV + ")");
    check(deferOk, "all b44 meshes route to G-buffer (isDeferredMesh true)");
    check(sampOk, "sampler uniform pairing + <=16 samplers on every b44 material");
    check(maxStreams <= 8, "vertex shader attribute streams <= S3D_MAX_STREAMS=8 (max=" + maxStreams + " bad=" + streamBad.join(",") + ")");
    check(outerMeshes > 100 && outerInstTotal == 117731 && instOk,
          "outer borough instances complete (chunks=" + outerMeshes + " instances=" + outerInstTotal + " divisor-consistent=" + instOk + ")");

    // Streaming rules: 18 m threshold and uTime binding on water material.
    var cam:PerspectiveCamera = new PerspectiveCamera(60, 1.0, 0.5, 40000.0);
    cam.position.set(0, 25, 40);
    cam.lookAt(0, 50, -80);
    cam.updateMatrixWorld(true);
    cam.updateMatrixWorldInverse();
    b.update(cam, 3.7, 0, 0);
    var fe0:Object = b.summary();
    var calls1:int = int(fe0["feCalls"]);
    var feInst1:int = int(fe0["feInstances"]);
    b.update(cam, 3.7, 10, 0);
    var callsAfter10:int = int(b.summary()["feCalls"]);
    b.update(cam, 3.7, 30, 0);
    var callsAfter30:int = int(b.summary()["feCalls"]);
    check(calls1 >= 1 && callsAfter10 == calls1 && callsAfter30 == calls1 + 1,
          "FireEscapes 18 m focus movement threshold exact (<18 skip, >18 rebuild): " + calls1 + " -> " + callsAfter10 + " -> " + callsAfter30);
    check(feInst1 > 100, "fire escapes streamed near Midtown focus (instances=" + feInst1 + ")");
    var waterMesh:Mesh = findByNamePrefix(b.root, "b44-park-water#0");
    var wu:Number = waterMesh != null ? Number((waterMesh.material as ShaderMaterial).uniforms["uTime"]["value"]) : -999;
    check(waterMesh != null && Math.abs(wu - 3.7) < 1e-4, "water material uTime uniform driven by CityB44.update (" + wu + ")");

    // Required custom materials present in scene.
    var reqKeys:Array = ["staticPbr", "land", "bulk", "crown", "metSign", "water", "outer", "fireEscape", "roofInst1", "roofInst2", "roofInst3"];
    var missingKeys:Array = [];
    for (var rk:int = 0; rk < reqKeys.length; rk++) {
      if (byMat["GbCustom_b44_" + String(reqKeys[rk])] == null) missingKeys.push(String(reqKeys[rk]));
    }
    check(missingKeys.length == 0, "all 11 custom batch-44 material families instantiated in scene (missing=" + missingKeys.join(",") + ")");

    _def = new NycDeferred(new NativeShaderRenderer(c), c);
    _def.scale = 0.5;
    _def.tables = _tables;

    // Per-material isolated G-buffer render checks.
    for (var rk2:int = 0; rk2 < reqKeys.length; rk2++) {
      var key:String = String(reqKeys[rk2]);
      var mm:Mesh = byMat["GbCustom_b44_" + key] as Mesh;
      if (mm == null && key == "fireEscape") mm = findVisibleBucketMesh(b.root);
      if (mm != null) checkMaterialGBuffer(mm, key, cam);
    }
    // Also check one surveyed facade style material from sbStyles.
    var styleMesh:Mesh = null;
    for (var mk:String in byMat) {
      if (mk != null && mk.indexOf("GbCustom_") != 0 && mk.indexOf("GbCustom") < 0) {
        // Storefront / groundPark / facadeStyle templates start with "GbCustom_" too? Check sample coverage below regardless.
      }
    }
    var wallsGroup:Group = b.cityTowersGroup;
    if (wallsGroup != null && wallsGroup.children.length > 0) {
      var firstWall:Mesh = wallsGroup.children[0] as Mesh;
      if (firstWall != null) checkMaterialGBuffer(firstWall, "sbStyle0", cam);
    }

    // Two real scene views rendered through NycDeferred.
    renderSceneView(b, cam, -40, 25, 90, -20, 80, -250, "Midtown street canyon");
    renderSceneView(b, cam, -380, 240, 4550, -204, 210, 5255, "OWTC / Hudson approach");
  }

  private function findVisibleBucketMesh(root:Object3D):Mesh {
    var arr:Vector.<Mesh> = new Vector.<Mesh>();
    collectMeshes(root, arr);
    for (var i:int = 0; i < arr.length; i++) {
      var m:Mesh = arr[i];
      if (m.name != null && m.name.indexOf("FireEscapes") == 0) {
        var fo:BufferAttribute = m.geometry.getAttribute("feOrigin");
        if (fo != null && fo.count > 0) return m;
      }
    }
    return null;
  }

  private function findByNamePrefix(root:Object3D, prefix:String):Mesh {
    var arr:Vector.<Mesh> = new Vector.<Mesh>();
    collectMeshes(root, arr);
    for (var i:int = 0; i < arr.length; i++) {
      if (arr[i].name != null && arr[i].name.indexOf(prefix) == 0) return arr[i];
    }
    return null;
  }

  private function checkMaterialGBuffer(srcMesh:Mesh, label:String, cam:PerspectiveCamera):void {
    try {
      var m:Mesh = srcMesh;
      var center:Array = [0, 0, 0], span:Number = 20.0, camDist:Number = 10.0;
      var g:BufferGeometry = m.geometry;
      var ixName:String = m.name.indexOf("b44-outer") == 0 ? "iXform"
        : (m.name.indexOf("FireEscapes") == 0 ? "feOrigin" : "iPos");
      var ia:BufferAttribute = g.getAttribute(ixName);
      var pos:BufferAttribute = g.getAttribute("position");
      if (ia != null && ia.count > 0 && ia.divisor > 0) {
        center = [ia.array[0], ia.array[1], ia.array[2]];
        var szA:BufferAttribute = g.getAttribute("iSize");
        if (szA != null && szA.count > 0) {
          center[1] += Number(szA.array[1]) * 0.5;
          span = Math.max(Math.max(Number(szA.array[0]), Number(szA.array[1])), 4.0);
        } else {
          span = 6.0;
        }
      } else if (pos != null && pos.count > 0) {
        var a:Vector.<Number> = pos.array;
        var idxA:BufferAttribute = g.getIndex();
        var iv:int = 0;
        if (idxA != null && idxA.array.length >= 3) iv = int(idxA.array[0]);
        var vx:Number = a[iv * 3], vy:Number = a[iv * 3 + 1], vz:Number = a[iv * 3 + 2];
        var nArr:Vector.<Number> = (g.getAttribute("normal") as BufferAttribute).array;
        var nx:Number = nArr[iv * 3], ny:Number = nArr[iv * 3 + 1], nz:Number = nArr[iv * 3 + 2];
        var nl2:Number = Math.sqrt(nx * nx + ny * ny + nz * nz);
        if (nl2 < 1e-5) { nx = 0; ny = 1; nz = 0; } else { nx /= nl2; ny /= nl2; nz /= nl2; }
        var edge:Number = 2.0;
        if (idxA != null && idxA.array.length >= 2) {
          var jv:int = int(idxA.array[1]);
          var dx:Number = a[jv * 3] - vx, dy:Number = a[jv * 3 + 1] - vy, dz:Number = a[jv * 3 + 2] - vz;
          edge = Math.sqrt(dx * dx + dy * dy + dz * dz);
        }
        var off:Number = Math.min(Math.max(edge * 1.2, 3.0), 90.0);
        // Place camera along outward vertex normal so the real surface faces us at screen center.
        camDist = off;
        center = [vx, vy, vz];
        var cxp:Number = vx + nx * off, cyp:Number = vy + ny * off, czp:Number = vz + nz * off;
        cam.position.set(cxp, cyp, czp);
        cam.lookAt(vx, vy, vz);
        cam.near = 0.2; cam.far = Math.max(4000.0, off * 80.0);
        cam.updateProjectionMatrix();
        cam.updateMatrixWorld(true);
        cam.updateMatrixWorldInverse();
        var solo0:Group = new Group();
        m.visible = true;
        solo0.add(m);
        _def.render(solo0, cam, makeOpts());
        var hits0:int = 0, tot0:int = 0;
        for (var gx0:int = 0; gx0 < 10; gx0++) {
          for (var gy0:int = 0; gy0 < 10; gy0++) {
            var px0:int = s(_def.gGloss, 0.3 + gx0 * 0.045, 0.3 + gy0 * 0.045, 1.0, 0);
            if (chR(px0) > 0.004 || chG(px0) > 0.004) hits0++;
            tot0++;
          }
        }
        trace("PROBE G-buffer mat=" + label + " origMat=" + (m.material as ShaderMaterial).name + " gbCustom=" + _def.gbCustomMeshCount + " gbTotal=" + _def.gbMeshCount + " hits=" + hits0 + "/" + tot0 + " aim=" + vx.toFixed(1) + "," + vy.toFixed(1) + "," + vz.toFixed(1) + " d=" + off.toFixed(1));
        check(_def.gbMeshCount >= 1 && hits0 >= 3 && _def.gSurface != null,
              "6-MRT G-buffer non-empty for material family " + label + " (hits=" + hits0 + "/" + tot0 + " gbCustom=" + _def.gbCustomMeshCount + ")");
        m.visible = false;
        return;
      }
      camDist = label == "fireEscape" ? 5.0 : Math.max(span * 1.4, 12.0);
      cam.position.set(center[0] + camDist * 0.25, center[1] + camDist * 0.28, center[2] + camDist);
      cam.lookAt(center[0], center[1], center[2]);
      cam.near = 0.3; cam.far = Math.max(4000.0, camDist * 40.0);
      cam.updateProjectionMatrix();
      cam.updateMatrixWorld(true);
      cam.updateMatrixWorldInverse();

      var solo:Group = new Group();
      m.visible = true;
      solo.add(m);
      _def.render(solo, cam, makeOpts());
      var hits:int = 0, tot:int = 0;
      for (var gx:int = 0; gx < 10; gx++) {
        for (var gy:int = 0; gy < 10; gy++) {
          var u:Number = 0.2 + gx * 0.06, v:Number = 0.2 + gy * 0.06;
          var pxG:int = s(_def.gGloss, u, v, 1.0, 0);
          if (chR(pxG) > 0.004 || chG(pxG) > 0.004) hits++;
          tot++;
        }
      }
      var cov:Number = tot > 0 ? hits / tot : 0;
      trace("PROBE G-buffer mat=" + label + " origMat=" + (m.material as ShaderMaterial).name + " gbCustom=" + _def.gbCustomMeshCount + " gbTotal=" + _def.gbMeshCount + " cover=" + cov.toFixed(3) + " center=" + center[0].toFixed(1) + "," + center[1].toFixed(1) + "," + center[2].toFixed(1));
      check(_def.gbMeshCount >= 1 && hits >= 3 && _def.gSurface != null,
            "6-MRT G-buffer non-empty for material family " + label + " (hits=" + hits + "/" + tot + " gbCustom=" + _def.gbCustomMeshCount + ")");
      m.visible = false;
    } catch (eR:Error) {
      trace("FAIL material G-buffer " + label + " exception: " + eR.message);
      fail++;
    }
  }

  private function renderSceneView(b:CityB44, cam:PerspectiveCamera, px:Number, py:Number, pz:Number,
                                  lx:Number, ly:Number, lz:Number, label:String):void {
    try {
      cam.position.set(px, py, pz);
      cam.lookAt(lx, ly, lz);
      cam.near = 0.5; cam.far = 45000.0;
      cam.updateProjectionMatrix();
      cam.updateMatrixWorld(true);
      cam.updateMatrixWorldInverse();
      b.update(cam, 0.0, px, pz);
      var opts:Object = makeOpts();
      opts["time"] = 1.25;
      _def.render(b.root, cam, opts);
      var cov:int = 0, tot:int = 0;
      for (var gx:int = 0; gx < 16; gx++) {
        for (var gy:int = 0; gy < 16; gy++) {
          var pxG:int = s(_def.gGloss, 0.04 + gx * 0.06, 0.04 + gy * 0.06, 1.0, 0);
          if (chR(pxG) > 0.004 || chG(pxG) > 0.004) cov++;
          tot++;
        }
      }
      trace("PROBE scene view [" + label + "] gbMesh=" + _def.gbMeshCount + " gbCustom=" + _def.gbCustomMeshCount + " glossCoverage=" + (cov / tot).toFixed(3));
      check(_def.gbMeshCount >= 10 && cov >= 40, "full G-buffer view renders non-trivial scene: " + label + " (meshes=" + _def.gbMeshCount + " cov=" + (cov / tot).toFixed(3) + ")");
    } catch (eV:Error) {
      trace("FAIL scene view " + label + " exception: " + eV.message);
      fail++;
    }
  }

    private function sampleMode(tex:TextureBase, u:Number, v:Number, scale:Number, mode:int):int {
    c3n.setBackBuffer();
    c.clear(0, 0, 0, 1);
    c.setVertexBufferAt(0, vb, 0, Context3DVertexBufferFormat.FLOAT_2);
    c.setCulling("none");
    c.setDepthTest(false, "always");
    c.setBlendFactors("one", "zero");
    c3n.useProgram(pUV);
    c3n.setSamplerStateAtStage(1, 0, Context3DWrapMode.CLAMP, Context3DTextureFilter.NEAREST, Context3DMipFilter.MIPNONE);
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

  private function s(tex:TextureBase, u:Number, vTop:Number, scale:Number = 1.0, mode:int = 0):int {
    return sampleMode(tex, u, flipV ? (1.0 - vTop) : vTop, scale, mode);
  }

  private static function chR(px:int):Number { return Number((px >> 16) & 0xFF) / 255.0; }
  private static function chG(px:int):Number { return Number((px >> 8) & 0xFF) / 255.0; }
  private static function chB(px:int):Number { return Number(px & 0xFF) / 255.0; }

  private function projectUV(cam:PerspectiveCamera, x:Number, y:Number, z:Number):Array {
    var ve:Vector.<Number> = cam.matrixWorldInverse.elements;
    var pe:Vector.<Number> = cam.projectionMatrix.elements;
    var vx:Number = ve[0]*x + ve[4]*y + ve[8]*z + ve[12];
    var vy:Number = ve[1]*x + ve[5]*y + ve[9]*z + ve[13];
    var vz:Number = ve[2]*x + ve[6]*y + ve[10]*z + ve[14];
    var cx:Number = pe[0]*vx + pe[4]*vy + pe[8]*vz + pe[12];
    var cy:Number = pe[1]*vx + pe[5]*vy + pe[9]*vz + pe[13];
    var cw:Number = pe[3]*vx + pe[7]*vy + pe[11]*vz + pe[15];
    var nx:Number = cx / cw, ny:Number = cy / cw;
    return [nx * 0.5 + 0.5, 0.5 - ny * 0.5];
  }

  private static function countKeys(o:Object):int { var n:int = 0; for (var k:String in o) n++; return n; }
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
