// FacadeBaseProbe -- batch 41 verification for NycShaderLib MATERIAL_TOOLS +
// FACADE_CELL, NycFacadeMaterials shared G-buffer template cache / <=24 program
// budget, NycRoofDetails 3-part water towers & rooftop placement, and custom
// G-buffer material 6-MRT output through NycDeferred on both D3D12 and WebGL2.
package {
import city.CityData;
import city.CityLandmarks;
import city.CityGeo;
import city.NycDeferred;
import city.NycFacadeMaterials;
import city.NycRoofDetails;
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

import asaot.three.NativeShaderRenderer;
import asaot.three.cameras.PerspectiveCamera;
import asaot.three.core.BufferAttribute;
import asaot.three.core.BufferGeometry;
import asaot.three.core.Object3D;
import asaot.three.geometries.BoxGeometry;
import asaot.three.geometries.PlaneGeometry;
import asaot.three.materials.ShaderMaterial;
import asaot.three.objects.Group;
import asaot.three.objects.Mesh;

public class FacadeBaseProbe extends Sprite {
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

  public function FacadeBaseProbe() {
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

    try {
      NycTables.loadFromBase(c, ProbePaths.BASE_URL, onTablesReady, onTablesError, true);
    } catch (err:Error) {
      trace("FAIL sync tables error: " + err.message);
      finishProbe();
    }
  }

  private function onTablesError(err:Error):void {
    trace("FAIL tables load error: " + err.message);
    finishProbe();
  }

  private function onTablesReady(tables:NycTables):void {
    try {
      runGpuChecks(tables);
      runBudgetOverflowCheck();
    } catch (e:Error) {
      trace("FAIL exception: " + e.message + "\n" + e.getStackTrace());
      fail++;
    }
    finishProbe();
  }

  private function finishProbe():void {
    trace("FACADE-BASE-PROBE-DONE pass=" + pass + " fail=" + fail);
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
  private static function UU32(arr:Array):Vector.<uint> {
    var u:Vector.<uint> = new Vector.<uint>();
    for (var i:int = 0; i < arr.length; i++) u.push(uint(arr[i]));
    return u;
  }
  private static function U32(arr:Array):Vector.<int> {
    var v:Vector.<int> = new Vector.<int>();
    for (var i:int = 0; i < arr.length; i++) v.push(int(arr[i]));
    return v;
  }
  private static function norm3(v:Array):Array {
    var l:Number = Math.sqrt(Number(v[0])*Number(v[0]) + Number(v[1])*Number(v[1]) + Number(v[2])*Number(v[2]));
    return [Number(v[0])/l, Number(v[1])/l, Number(v[2])/l];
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

  private static function boundsOf(geo:BufferGeometry):Array {
    var attr:BufferAttribute = geo.getAttribute("position");
    var a:Vector.<Number> = attr.array;
    var minY:Number = Number.MAX_VALUE, maxY:Number = -Number.MAX_VALUE, maxR:Number = 0.0;
    for (var i:int = 0; i + 2 < a.length; i += 3) {
      var x:Number = Number(a[i]), y:Number = Number(a[i + 1]), z:Number = Number(a[i + 2]);
      if (y < minY) minY = y;
      if (y > maxY) maxY = y;
      var r:Number = Math.sqrt(x * x + z * z);
      if (r > maxR) maxR = r;
    }
    return [minY, maxY, maxR, a.length / 3.0];
  }

  private function makeSynthData():CityData {
    var d:CityData = new CityData();
    d.buildings = [];
    d.minX = new Vector.<Number>(); d.maxX = new Vector.<Number>();
    d.minZ = new Vector.<Number>(); d.maxZ = new Vector.<Number>();
    d.blocks = []; d.streets = []; d.avenues = []; d.parks = []; d.trees = []; d.subway = [];
    var idx:int = 0;
    for (var gz:int = 0; gz < 10; gz++) {
      for (var gx:int = 0; gx < 8; gx++) {
        var cx:Number = 1150 + gx * 34.0, cz:Number = 1150 + gz * 34.0;
        if (CityLandmarks.isReserved(cx - 8, cz - 8, cx + 8, cz + 8)) continue;
        var h:Number = 24.0 + (idx % 9) * 5.0;
        var s:Number = 16.0;
        var ring:Array = [cx - s*0.5, cz - s*0.5, cx + s*0.5, cz - s*0.5, cx + s*0.5, cz + s*0.5, cx - s*0.5, cz + s*0.5];
        d.buildings.push({ h: h, y: 1920, s: [[ring]] });
        d.minX.push(cx - s*0.5); d.maxX.push(cx + s*0.5);
        d.minZ.push(cz - s*0.5); d.maxZ.push(cz + s*0.5);
        idx++;
      }
    }
    return d;
  }

  private function runCpuChecks():void {
    // Program cache identity + shared template budget keys
    var c0:int = NycFacadeMaterials.programCount();
    var mRoof:ShaderMaterial = NycFacadeMaterials.roofFlatMaterial();
    var mCorn:ShaderMaterial = NycFacadeMaterials.corniceStoneMaterial();
    var mBar:ShaderMaterial = NycFacadeMaterials.waterTowerBarrelMaterial();
    var mCap:ShaderMaterial = NycFacadeMaterials.waterTowerCapMaterial();
    var mLeg:ShaderMaterial = NycFacadeMaterials.waterTowerLegMaterial();
    var mHvac:ShaderMaterial = NycFacadeMaterials.hvacDetailMaterial();
    var mBase:ShaderMaterial = NycFacadeMaterials.facadeBaseMaterial();
    var allM:Array = [mRoof, mCorn, mBar, mCap, mLeg, mHvac, mBase];
    check(NycFacadeMaterials.programCount() == c0 + 7, "7 initial templates registered once (count=" + (NycFacadeMaterials.programCount() - c0) + ")");
    var allSame:Boolean = true, allNamed:Boolean = true, samplersOk:Boolean = true;
    for (var mi:int = 0; mi < allM.length; mi++) {
      var mm:ShaderMaterial = allM[mi] as ShaderMaterial;
      if (mm.name == null || mm.name.indexOf("GbCustom_") != 0) allNamed = false;
      var sk:Array = [];
      for (var sk1:String in mm.samplers) sk.push(sk1);
      if (sk.length > 16) samplersOk = false;
      for (var si2:int = 0; si2 < sk.length; si2++) {
        if (mm.uniforms[sk[si2]] == null) samplersOk = false;
      }
      for (var uk:String in mm.uniforms) {
        if (mm.uniforms[uk] != null && mm.uniforms[uk]["value"] is TextureBase && mm.samplers[uk] == null) samplersOk = false;
      }
    }
    check(NycFacadeMaterials.roofFlatMaterial() === mRoof && NycFacadeMaterials.facadeBaseMaterial() === mBase
          && NycFacadeMaterials.lookup("wt.barrel.v1") === mBar && NycFacadeMaterials.programCount() == c0 + 7,
          "template cache returns identical ShaderMaterial instances without new programs");
    check(allNamed && samplersOk, "all custom templates use GbCustom_ prefix and uniform/sampler pair contract <=16 samplers");
    check(NycFacadeMaterials.MAX_PROGRAMS == 24, "static G-buffer program budget constant = 24");

    // Polygon & box containment math
    var squarePoly:Object = { outer: [-10, -10, 10, -10, 10, 10, -10, 10], holes: [[-2, -2, 2, -2, 2, 2, -2, 2]] };
    check(NycRoofDetails.polygonContains(squarePoly, 6, 0) && !NycRoofDetails.polygonContains(squarePoly, 12, 0)
          && !NycRoofDetails.polygonContains(squarePoly, 0, 0),
          "polygonContains respects outer boundary and hole exclusion");
    check(NycRoofDetails.containsBox(squarePoly, 6, 0, 4, 4, 1, 0)
          && !NycRoofDetails.containsBox(squarePoly, 0, 0, 4, 4, 1, 0)
          && !NycRoofDetails.containsBox(squarePoly, 9, 0, 4, 4, 1, 0),
          "containsBox accepts interior boxes and rejects hole / edge overlap");
    check(NycRoofDetails.polygonBoxOverlaps(squarePoly, 2.5, 0, 1.5, 1.0, 1, 0)
          && !NycRoofDetails.polygonBoxOverlaps(squarePoly, 0, 0, 1.0, 1.0, 1, 0)
          && NycRoofDetails.polygonBoxOverlaps(squarePoly, 6, 0, 1, 1, 1, 0)
          && !NycRoofDetails.polygonBoxOverlaps(squarePoly, 12, 0, 1, 1, 1, 0),
          "polygonBoxOverlaps detects straddling box, excludes box wholly in hole/outside, includes interior box");

    // 3-part water tower geometry bounds
    var bGeoG:CityGeo = NycRoofDetails.buildBarrelGeo();
    var bParts:Vector.<BufferGeometry> = bGeoG.takeGeometries();
    var bB:Array = boundsOf(bParts[0]);
    var cGeoG:CityGeo = NycRoofDetails.buildCapGeo();
    var cB:Array = boundsOf(cGeoG.takeGeometries()[0]);
    var tGeoG:CityGeo = NycRoofDetails.buildTrestleGeo();
    var tB:Array = boundsOf(tGeoG.takeGeometries()[0]);
    trace("PROBE geo bounds barrel=" + bB.join(",") + " cap=" + cB.join(",") + " trestle=" + tB.join(","));
    check(Math.abs(Number(bB[0]) + 1.8) < 0.01 && Math.abs(Number(bB[1]) - 1.8) < 0.01
          && Number(bB[2]) >= 1.64 && Number(bB[2]) <= 1.76 && Number(bB[3]) >= 72,
          "water tower barrel 12-sided tapered h=3.6 r=1.75..1.65 bounds");
    check(Math.abs(Number(cB[0]) + 0.75) < 0.01 && Math.abs(Number(cB[1]) - 0.75) < 0.01
          && Number(cB[2]) <= 1.91 && Number(cB[2]) >= 1.85,
          "water tower conical cap h=1.5 r=1.9 bounds");
    check(Number(tB[1]) >= 1.30 && Number(tB[0]) <= -1.29, "water tower trestle spans full support height");

    // Deterministic rooftop placement on synthetic city data
    var d1:CityData = makeSynthData();
    var d2:CityData = makeSynthData();
    check(d1.buildings.length >= 50, "synthetic non-landmark building count sufficient (" + d1.buildings.length + ")");
    var rA:Object = NycRoofDetails.buildAndAdd(d1, new Group());
    var rB:Object = NycRoofDetails.buildAndAdd(d2, new Group());
    check(Number(rA["cornices"]) == Number(rB["cornices"]) && Number(rA["waterTowers"]) == Number(rB["waterTowers"])
          && Number(rA["hvac"]) == Number(rB["hvac"]) && Number(rA["sheds"]) == Number(rB["sheds"])
          && Number(rA["cornices"]) == d1.buildings.length * 4
          && Number(rA["waterTowers"]) > 0 && Number(rA["hvac"]) > 0,
          "roof placement deterministic: " + JSON.stringify({ c: rA["cornices"], wt: rA["waterTowers"], hv: rA["hvac"], sh: rA["sheds"], sameC: rB["cornices"], sameWt: rB["waterTowers"] }));

    // Extract water tower barrel instances and verify every tower sits inside a building and towers never overlap
    var rootChk:Group = new Group();
    NycRoofDetails.buildAndAdd(d1, rootChk);
    var barrelCenters:Array = [];
    var legsScaleOk:Boolean = true;
    for (var ci2:int = 0; ci2 < rootChk.children.length; ci2++) {
      var chM:Mesh = rootChk.children[ci2] as Mesh;
      if (chM == null || chM.name != "water-tower-barrels-b41") continue;
      var ixA:BufferAttribute = chM.geometry.getAttribute("iXform");
      var szA:BufferAttribute = chM.geometry.getAttribute("iSize");
      if (ixA == null || szA == null || ixA.divisor != 1 || szA.divisor != 1) { legsScaleOk = false; continue; }
      var arr:Vector.<Number> = ixA.array;
      for (var ii:int = 0; ii < arr.length; ii += 4) barrelCenters.push([Number(arr[ii]), Number(arr[ii + 2])]);
    }
    check(barrelCenters.length == Number(rA["waterTowers"]) && barrelCenters.length > 0 && legsScaleOk,
          "barrel instance stream divisor=1 and count matches waterTowers (" + barrelCenters.length + ")");

    var insideCount:int = 0, overlapFree:Boolean = true;
    for (var ti:int = 0; ti < barrelCenters.length; ti++) {
      var tx:Number = Number((barrelCenters[ti] as Array)[0]), tz:Number = Number((barrelCenters[ti] as Array)[1]);
      var foundIn:Boolean = false;
      for (var bi:int = 0; bi < d1.buildings.length && !foundIn; bi++) {
        var flatRing:Array = (((d1.buildings[bi] as Object)["s"] as Array)[0] as Array)[0] as Array;
        var poly2:Object = { outer: flatRing, holes: [] };
        if (NycRoofDetails.polygonContains(poly2, tx, tz)) foundIn = true;
      }
      if (foundIn) insideCount++;
      for (var tj:int = ti + 1; tj < barrelCenters.length; tj++) {
        var dx:Number = Number((barrelCenters[tj] as Array)[0]) - tx, dz:Number = Number((barrelCenters[tj] as Array)[1]) - tz;
        if (Math.sqrt(dx * dx + dz * dz) < 2.8) overlapFree = false;
      }
    }
    check(insideCount == barrelCenters.length && overlapFree,
          "all " + barrelCenters.length + " water towers sit inside roofs with non-overlapping footprints");
  }

  private function setBoxAttrs(geo:BufferGeometry, seedTone:Number):void {
    var posA:BufferAttribute = geo.getAttribute("position");
    var n:int = posA.count;
    var boxV:Vector.<Number> = new Vector.<Number>(n * 4, false);
    var wallV:Vector.<Number> = new Vector.<Number>(n * 4, false);
    for (var i:int = 0; i < n; i++) {
      boxV[i * 4] = 20.0; boxV[i * 4 + 1] = 24.0; boxV[i * 4 + 2] = 1.0; boxV[i * 4 + 3] = seedTone;
      wallV[i * 4] = 0.0; wallV[i * 4 + 1] = 0.0; wallV[i * 4 + 2] = 1.0; wallV[i * 4 + 3] = 0.0;
    }
    geo.setAttribute("aBox", new BufferAttribute(boxV, 4));
    geo.setAttribute("aWall", new BufferAttribute(wallV, 4));
  }

  private function runGpuChecks(tables:NycTables):void {
    runCpuChecks();

    var cam:PerspectiveCamera = new PerspectiveCamera(60, 1.0, 0.5, 500.0);
    cam.position.set(0, 12, 14);
    cam.lookAt(0, 12, 0);

    var def:NycDeferred = new NycDeferred(new NativeShaderRenderer(c), c);
    def.scale = 0.5;
    var lightState:Object = {
      lightDir: norm3([0.3, 0.8, 0.5]), lightColor: [1.0, 0.95, 0.85], lightIntensity: 1.2,
      hemiSky: [0.4, 0.5, 0.8], hemiGround: [0.2, 0.15, 0.1], hemiIntensity: 0.5,
      fogDensity: 0.0, fogColor: [0.5, 0.5, 0.5], envIntensity: 0.0, interiorGlow: 0.78
    };
    var opts:Object = {
      lightState: lightState, envAtlas: null, dfgLut: tables.dfgLut,
      shadowOn: false, linear: true, toneMode: 0, interiorGlow: 0.78
    };

    var mBase:ShaderMaterial = NycFacadeMaterials.facadeBaseMaterial();
    var seeds:Array = [1203.42, 2871.42, 4455.42, 6913.42];
    var stoneRMin:Number = 10.0, stoneRMax:Number = -10.0;
    var stoneAlbedos:Array = [];
    var paneGlossChecked:Boolean = true, paneRough:Number = 0, paneMetal:Number = 0;
    var normalOk:Boolean = true, customCounts:Array = [];

    var rootProbe:Object3D = new Object3D();
    var bm:Mesh = null;
    for (var si:int = 0; si < seeds.length; si++) {
      var bMesh:Mesh = new Mesh(new BoxGeometry(1, 1, 1), mBase);
      bMesh.scale.set(20, 24, 1);
      bMesh.position.set(0, 12, 0);
      bMesh.frustumCulled = false;
      setBoxAttrs(bMesh.geometry, Number(seeds[si]));
      rootProbe.add(bMesh);
      def.render(rootProbe, cam, opts);
      customCounts.push(def.gbCustomMeshCount + "/" + def.gbMeshCount);
      bm = bMesh;

      // Detect texture V orientation via gSurface alpha coverage at projected center.
      var pC:Array = projectUV(cam, 0, 12, 0.5);
      if (si == 0) {
        var aTop:Number = chR(s(def.gSurface, Number(pC[0]), Number(pC[1]), 1.0, 1));
        var aBot:Number = chR(s(def.gSurface, Number(pC[0]), 1.0 - Number(pC[1]), 1.0, 1));
        flipV = aTop > 0.5 && aBot < 0.1;
      }

      // Stone pixel (world x=0.15, y=10 -> cellUV.x~0.06, cellUV.y~0.70 outside pane)
      var pS:Array = projectUV(cam, 0.15, 10.0, 0.5);
      var sPx:int = s(def.gSurface, Number(pS[0]), Number(pS[1]));
      var alR:Number = Math.pow(chR(sPx), 2), alG:Number = Math.pow(chG(sPx), 2), alB:Number = Math.pow(chB(sPx), 2);
      stoneAlbedos.push([alR, alG, alB]);
      if (alR < stoneRMin) stoneRMin = alR;
      if (alR > stoneRMax) stoneRMax = alR;

      // Glass pane pixel (world x=1.25, y=10 -> cellUV.x~0.5, cellUV.y~0.70)
      var pP:Array = projectUV(cam, 1.25, 10.0, 0.5);
      var gPx:int = s(def.gGloss, Number(pP[0]), Number(pP[1]));
      paneRough = 1.0 - chR(gPx);
      paneMetal = chG(gPx);

      // View normal on front face +Z
      var nPx:int = s(def.gNormal, Number(pS[0]), Number(pS[1]), 1.0, 2);
      var ex:Number = chR(nPx) * 2 - 1, ey:Number = chG(nPx) * 2 - 1;
      var nz:Number = 1.0 - Math.abs(ex) - Math.abs(ey);
      var nx:Number = ex, ny:Number = ey;
      if (nz < 0) { var tnx:Number = Math.max(-nz, 0); nx += (ex >= 0 ? -tnx : tnx); ny += (ey >= 0 ? -tnx : tnx); }
      var nl:Number = Math.sqrt(nx*nx + ny*ny + Math.max(nz,0)*Math.max(nz,0));
      if (nz / nl < 0.98 || Math.abs(ny / nl) > 0.06) normalOk = false;

      // AO in velocity alpha
      var aoA:Number = chR(s(def.gVelocity, Number(pS[0]), Number(pS[1]), 1.0, 1));
      trace("PROBE seed=" + seeds[si] + " stone alb=(" + alR.toFixed(3) + "," + alG.toFixed(3) + "," + alB.toFixed(3) + ") pane rough=" + paneRough.toFixed(3) + " metal=" + paneMetal.toFixed(3) + " ao=" + aoA.toFixed(3));
      if (aoA < 0.05 || aoA > 1.001) normalOk = false;

      rootProbe.remove(bMesh);
    }

    trace("PROBE custom counts per seed (custom/total): " + customCounts.join(" "));
    check(def.gbCustomMeshCount == 1 && customCounts[0] == "1/1", "custom G-buffer mesh classified into deferred pass (custom/total=" + customCounts.join(",") + ")");
    check(normalOk, "facadeBase oct view normal +Z and canyonSkyAO velocity.a in [0.05,1]");
    check(stoneRMax - stoneRMin > 0.008, "per-vertex aBox.w -> VS buildingLookHash varies stone albedo across seeds with ONE program (range=" + (stoneRMax - stoneRMin).toFixed(4) + ")");
    check(Math.abs(paneRough - 0.14) < 0.05 && Math.abs(paneMetal - 0.72) < 0.06,
          "pane cell at cellUV (0.5,0.70) writes rough=0.14 metal=0.72 in gGloss (got rough=" + paneRough.toFixed(3) + " metal=" + paneMetal.toFixed(3) + ")");

    // Non-instanced roofFlat G-buffer material on a large horizontal roof
    var roofRoot:Object3D = new Object3D();
    var roofMesh:Mesh = new Mesh(new PlaneGeometry(80, 80), NycFacadeMaterials.roofFlatMaterial());
    roofMesh.rotation.x = -Math.PI * 0.5;
    roofMesh.position.set(0, 0, 0);
    roofMesh.frustumCulled = false;
    roofRoot.add(roofMesh);
    cam.position.set(0, 45, 8);
    cam.lookAt(0, 0, 0);
    cam.updateMatrixWorld(true);
    cam.updateMatrixWorldInverse();
    def.render(roofRoot, cam, opts);
    var pR:Array = projectUV(cam, 2.3, 0.0, -1.7);
    var rS:int = s(def.gSurface, Number(pR[0]), Number(pR[1]));
    var rAlR:Number = Math.pow(chR(rS), 2), rAlB:Number = Math.pow(chB(rS), 2);
    var rGloss:int = s(def.gGloss, Number(pR[0]), Number(pR[1]));
    trace("PROBE flatRoof alb=(" + rAlR.toFixed(3) + ") gloss.r=" + chR(rGloss).toFixed(3) + " custom=" + def.gbCustomMeshCount);
    check(rAlR > 0.01 && rAlR < 0.8 && def.gbCustomMeshCount == 1, "roofFlatMaterial writes non-trivial albedo to G-buffer");
    check(Math.abs((1.0 - chR(rGloss)) - 0.88) < 0.05, "roofFlat roughness=0.88 encoded in gGloss");

    // Instanced custom template (waterTowerBarrel) with iXform/iSize/iColor divisor=1
    var instRoot:Object3D = new Object3D();
    var cg:CityGeo = NycRoofDetails.buildBarrelGeo();
    var bgeo:BufferGeometry = cg.takeGeometries()[0];
    var ix:BufferAttribute = new BufferAttribute(V([0, 4.2, 0, 0.3]), 4); ix.divisor = 1;
    var isz:BufferAttribute = new BufferAttribute(V([1, 1, 1, 0]), 4); isz.divisor = 1;
    var ic:BufferAttribute = new BufferAttribute(V([1, 1, 1, 1]), 4); ic.divisor = 1;
    bgeo.setAttribute("iXform", ix); bgeo.setAttribute("iSize", isz); bgeo.setAttribute("iColor", ic);
    var bInstMesh:Mesh = new Mesh(bgeo, NycFacadeMaterials.waterTowerBarrelMaterial());
    bInstMesh.frustumCulled = false;
    instRoot.add(bInstMesh);
    cam.position.set(0, 4.2, 11);
    cam.lookAt(0, 4.2, 0);
    cam.updateMatrixWorld(true);
    cam.updateMatrixWorldInverse();
    def.render(instRoot, cam, opts);
    def.render(instRoot, cam, opts);
    var pI:Array = projectUV(cam, 0, 4.2, 1.72);
    var iS:int = s(def.gSurface, Number(pI[0]), Number(pI[1]));
    var iR:Number = Math.pow(chR(iS), 2), iG:Number = Math.pow(chG(iS), 2), iB:Number = Math.pow(chB(iS), 2);
    var iGloss:int = s(def.gGloss, Number(pI[0]), Number(pI[1]));
    trace("PROBE inst barrel alb=(" + iR.toFixed(3) + "," + iG.toFixed(3) + "," + iB.toFixed(3) + ") gloss.r=" + chR(iGloss).toFixed(3) + " metal=" + chG(iGloss).toFixed(3) + " gbCustom=" + def.gbCustomMeshCount);
    check(def.gbCustomMeshCount == 1 && iR > iB * 1.2 && iR > 0.005, "instanced cedar barrel custom material draws instances in G-buffer");
    check(Math.abs((1.0 - chR(iGloss)) - 0.78) < 0.06 && chG(iGloss) < 0.02, "instanced barrel wood roughness 0.78 / metal 0 in gGloss");
  }

  private function runBudgetOverflowCheck():void {
    var maxB:int = NycFacadeMaterials.MAX_PROGRAMS;
    var cur:int = NycFacadeMaterials.programCount();
    var keep:ShaderMaterial = NycFacadeMaterials.roofFlatMaterial();
    for (var i:int = cur; i < maxB; i++) {
      NycFacadeMaterials.makeTemplate("budget.fill." + i, false,
        "nycWriteGb(vec3(0.5), normalize(vNormalV), 0.5, 0.0, vec3(0.0), 1.0);\n", null, null, false);
    }
    check(NycFacadeMaterials.programCount() == maxB && maxB <= 24,
          "static program cache fills exactly to budget (" + NycFacadeMaterials.programCount() + ")");
    var threw:Boolean = false, msg:String = "";
    try {
      NycFacadeMaterials.makeTemplate("budget.overflow.extra", false,
        "nycWriteGb(vec3(0.5), normalize(vNormalV), 0.5, 0.0, vec3(0.0), 1.0);\n", null, null, false);
    } catch (eB:Error) {
      threw = true;
      msg = eB.message;
    }
    check(threw && msg.indexOf("budget exceeded") >= 0 && NycFacadeMaterials.roofFlatMaterial() === keep,
          "overflow beyond MAX_PROGRAMS throws explicitly and existing cache hits still work");
  }
}
}
