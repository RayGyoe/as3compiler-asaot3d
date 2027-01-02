// GroundStorefrontProbe -- batch 43 verification: ground LEaN asphalt / wetness
// masks / sidewalks / curbs / lawn & meadow / park paths, per-pixel parallax
// storefront interiors + sign bands + roll-down gates, instanced reference awnings
// (per-vertex iColor.x = awnPart, streams <= 8) & blade signs, Times Square LED
// forward HDR shader + uNycTime ad rotation, NycGroundTex .binz pack upload &
// cross-backend R<->B byte order, and MAX_PROGRAMS <= 24 budget.
package {
import city.City;
import city.CityBuilder;
import city.CityGeo;
import city.NycDeferred;
import city.NycFacadeMaterials;
import city.NycGroundTex;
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

import asaot.three.NativeShaderRenderer;
import asaot.three.cameras.PerspectiveCamera;
import asaot.three.core.BufferAttribute;
import asaot.three.core.BufferGeometry;
import asaot.three.core.Object3D;
import asaot.three.materials.Material;
import asaot.three.materials.ShaderMaterial;
import asaot.three.objects.Mesh;

public class GroundStorefrontProbe extends Sprite {
  private var s3d:Stage3D;
  private var c:Context3D;
  private var c3n:Context3DNative;
  private var vb:VertexBuffer3D;
  private var ib:IndexBuffer3D;
  private var requested:Boolean = false;
  private var pass:int = 0;
  private var fail:int = 0;
  private var flipV:Boolean = false;
  private var pRegion:NativeProgram3D;
  private var tables:NycTables = null;
  private var tablesDone:Boolean = false;
  private var texDone:Boolean = false;
  private var loadFailed:Boolean = false;
  private var frames:int = 0;

  private static const VS:String =
    "#version 300 es\n" +
    "layout(location=0) in vec2 aPos;\n" +
    "out vec2 vUV;\n" +
    "void main() { vUV = aPos * 0.5 + 0.5; gl_Position = vec4(aPos, 0.0, 1.0); }\n";

  // Mode 1: mean linear albedo (gSurface stores sqrt(albedo)); Mode 2: per-channel std;
  // Mode 3: fraction roughness < uParam; Mode 4: fraction metal > uParam;
  // Mode 5: fraction rough > uParam; Mode 6: mean raw rgb * uParam; Mode 7: drawn coverage (alpha<0.5).
  private static const FS_REGION:String =
    "#version 300 es\n" +
    "precision highp float;\n" +
    "in vec2 vUV;\n" +
    "uniform sampler2D uTex;\n" +
    "uniform vec4 uRect;\n" +
    "uniform float uParam;\n" +
    "uniform int uMode;\n" +
    "layout(location=0) out vec4 o0;\n" +
    "void main() {\n" +
    "  vec3 sum = vec3(0.0);\n" +
    "  vec3 sq = vec3(0.0);\n" +
    "  float cnt = 0.0;\n" +
    "  for (int j = 0; j < 12; j++) {\n" +
    "    for (int i = 0; i < 12; i++) {\n" +
    "      vec2 uv = mix(uRect.xy, uRect.zw, (vec2(float(i), float(j)) + 0.5) / 12.0);\n" +
    "      vec4 t = textureLod(uTex, uv, 0.0);\n" +
    "      if (uMode == 1 || uMode == 2) {\n" +
    "        vec3 a = pow(clamp(t.rgb, vec3(0.0), vec3(1.0)), vec3(2.0));\n" +
    "        sum += a; sq += a * a;\n" +
    "      } else if (uMode == 3) { cnt += (t.r > 1.0 - uParam ? 1.0 : 0.0); }\n" +
    "      else if (uMode == 4) { cnt += step(uParam, t.g); }\n" +
    "      else if (uMode == 5) { cnt += step(uParam, 1.0 - t.r); }\n" +
    "      else if (uMode == 6) { sum += t.rgb; }\n" +
    "      else if (uMode == 7) { cnt += (t.a < 0.5 ? 1.0 : 0.0); }\n" +
    "    }\n" +
    "  }\n" +
    "  if (uMode == 1) o0 = vec4(sum / 144.0, 1.0);\n" +
    "  else if (uMode == 2) { vec3 m = sum / 144.0; o0 = vec4(sqrt(max(sq / 144.0 - m * m, vec3(0.0))), 1.0); }\n" +
    "  else if (uMode == 6) o0 = vec4(clamp(sum / 144.0 * max(uParam, 0.0001), vec3(0.0), vec3(1.0)), 1.0);\n" +
    "  else o0 = vec4(vec3(cnt / 144.0), 1.0);\n" +
    "}\n";

  public function GroundStorefrontProbe() {
    super();
    addEventListener(Event.ADDED_TO_STAGE, onAdded);
  }

  private function onAdded(e:Event):void {
    removeEventListener(Event.ADDED_TO_STAGE, onAdded);
    addEventListener(Event.ENTER_FRAME, onEnter);
  }

  private function onEnter(e:Event):void {
    if (s3d == null) {
      if (stage == null || stage.stage3Ds.length == 0) return;
      s3d = stage.stage3Ds[0];
    }
    if (s3d.context3D == null) {
      if (!requested) { requested = true; s3d.requestContext3D(Context3DRenderMode.AUTO); }
      return;
    }
    if (c == null) {
      c = s3d.context3D;
      c.configureBackBuffer(256, 256, 0, false);
      c3n = Context3DNative.fromContext(c);
      vb = c.createVertexBuffer(3, 2);
      vb.uploadFromVector(V([-1, -1, 3, -1, -1, 3]), 0, 3);
      ib = c.createIndexBuffer(3);
      ib.uploadFromVector(UU32([0, 1, 2]), 0, 3);
      pRegion = c3n.uploadProgram(VS, FS_REGION);
      try {
        NycTables.loadFromBase(c, ProbePaths.BASE_URL, function(t:NycTables):void { tables = t; tablesDone = true; }, function(err:Error):void { loadFailed = true; trace("FAIL tables load: " + err.message); }, true);
        NycGroundTex.load(c, function():void { texDone = true; }, function(err:Error):void { loadFailed = true; trace("FAIL b43 tex load: " + err.message); });
      } catch (err:Error) {
        loadFailed = true;
        trace("FAIL load exception: " + err.message);
      }
      return;
    }
    if (loadFailed || frames > 900) {
      removeEventListener(Event.ENTER_FRAME, onEnter);
      trace("FAIL async load timeout/failure frames=" + frames + " tables=" + tablesDone + " tex=" + texDone);
      finishProbe();
      return;
    }
    if (tablesDone && texDone) {
      removeEventListener(Event.ENTER_FRAME, onEnter);
      try { runChecks(tables); } catch (err:Error) { trace("FAIL runChecks exception: " + err.message + "\n" + err.getStackTrace()); fail++; }
      finishProbe();
      return;
    }
    frames++;
  }

  private function finishProbe():void {
    trace("GROUND-STOREFRONT-PROBE-DONE pass=" + pass + " fail=" + fail);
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

  private function rawUV(cam:PerspectiveCamera, x:Number, y:Number, z:Number):Array {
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

  private function uvPoint(cam:PerspectiveCamera, x:Number, y:Number, z:Number):Array {
    var p:Array = rawUV(cam, x, y, z);
    return [Number(p[0]), flipV ? 1.0 - Number(p[1]) : Number(p[1])];
  }

  private function rectFromWorld(cam:PerspectiveCamera, x0:Number, y0:Number, x1:Number, y1:Number, z:Number = 0):Array {
    var pA:Array = uvPoint(cam, x0, y0, z);
    var pB:Array = uvPoint(cam, x1, y1, z);
    return [Math.min(pA[0], pB[0]), Math.min(pA[1], pB[1]), Math.max(pA[0], pB[0]), Math.max(pA[1], pB[1])];
  }

  private function regionVec(tex:TextureBase, rect:Array, mode:int, param:Number = 0):Array {
    c3n.setBackBuffer();
    c.clear(0, 0, 0, 1);
    c.setVertexBufferAt(0, vb, 0, Context3DVertexBufferFormat.FLOAT_2);
    c.setCulling("none");
    c.setDepthTest(false, "always");
    c.setBlendFactors("one", "zero");
    c3n.useProgram(pRegion);
    c3n.setSamplerStateAtStage(1, 0, Context3DWrapMode.CLAMP, Context3DTextureFilter.NEAREST, Context3DMipFilter.MIPNONE);
    c3n.setUniform4f(pRegion, "uRect", Number(rect[0]), Number(rect[1]), Number(rect[2]), Number(rect[3]));
    c3n.setUniform1f(pRegion, "uParam", param);
    c3n.setUniformInts(pRegion, "uMode", U32([mode]));
    c3n.bindTexture(pRegion, "uTex", tex);
    c3n.drawTriangles(pRegion, ib, 0, 1);
    var bb:BitmapData = new BitmapData(256, 256, false, 0);
    c.drawToBitmapData(bb);
    var px:int = bb.getPixel(128, 128);
    bb.dispose();
    return [Number((px >> 16) & 0xFF) / 255.0, Number((px >> 8) & 0xFF) / 255.0, Number(px & 0xFF) / 255.0];
  }

  private function region1(tex:TextureBase, rect:Array, mode:int, param:Number = 0):Number {
    return Number(regionVec(tex, rect, mode, param)[0]);
  }

  // Capture region of backbuffer after a NycDeferred composite render.
  private function backRectStats(x0:int, y0:int, x1:int, y1:int):Array {
    c3n.setBackBuffer();
    var bb:BitmapData = new BitmapData(256, 256, false, 0);
    c.drawToBitmapData(bb);
    var sr:Number = 0, sg:Number = 0, sb:Number = 0, n:int = 0;
    for (var y:int = y0; y <= y1; y++) for (var x:int = x0; x <= x1; x++) {
      var px:int = bb.getPixel(x, y);
      sr += (px >> 16) & 0xFF; sg += (px >> 8) & 0xFF; sb += px & 0xFF; n++;
    }
    bb.dispose();
    return [sr / n / 255.0, sg / n / 255.0, sb / n / 255.0];
  }

  private function makeGroundQuad(w:Number, d:Number, y:Number):BufferGeometry {
    var g:BufferGeometry = new BufferGeometry();
    g.setAttribute("position", new BufferAttribute(V([-w*0.5, y, -d*0.5, w*0.5, y, -d*0.5, w*0.5, y, d*0.5, -w*0.5, y, d*0.5]), 3));
    g.setAttribute("normal", new BufferAttribute(V([0,1,0, 0,1,0, 0,1,0, 0,1,0]), 3));
    g.setAttribute("uv", new BufferAttribute(V([0,0, 1,0, 1,1, 0,1]), 2));
    g.setIndex(new BufferAttribute(V([0, 2, 1, 0, 3, 2]), 1));
    return g;
  }

  // Storefront quad on z=0 facing +Z, using CityGeo.addShopQuad so aShopWall/aShop conventions match.
  private function makeShopGeo(w:Number, topY:Number, shopSeed:Number, namePick:Number, lit:Number, hasAw:Number):BufferGeometry {
    var cg:CityGeo = new CityGeo(64);
    cg.addShopQuad(-w*0.5, 0, w*0.5, 0, City.SIDEWALK_Y, topY, w, shopSeed, namePick, lit, hasAw);
    return cg.takeGeometries()[0] as BufferGeometry;
  }

  private function makeOpts(tables:NycTables, glow:Number, wet:Number, t:Number = 0.0):Object {
    return {
      lightState: {
        lightDir: [0.3, 0.8, 0.5], lightColor: [1.0, 0.95, 0.85], lightIntensity: 1.2,
        hemiSky: [0.4, 0.5, 0.8], hemiGround: [0.2, 0.15, 0.1], hemiIntensity: 0.5,
        fogDensity: 0.0, fogColor: [0.5, 0.5, 0.5], envIntensity: 0.0,
        interiorGlow: glow, roadWetness: wet
      },
      envAtlas: null, dfgLut: tables.dfgLut, tables: tables,
      shadowOn: false, linear: true, toneMode: 0, interiorGlow: glow, time: t, ao: false, streetLight: false
    };
  }

  private function drawSingle(def:NycDeferred, cam:PerspectiveCamera, opts:Object, geo:BufferGeometry, mat:ShaderMaterial, pos:Array = null):void {
    var root:Object3D = new Object3D();
    var m:Mesh = new Mesh(geo, mat);
    if (pos != null) m.position.set(Number(pos[0]), Number(pos[1]), Number(pos[2]));
    m.frustumCulled = false;
    m.castShadow = false;
    root.add(m);
    cam.updateMatrixWorld(true);
    cam.updateMatrixWorldInverse();
    def.render(root, cam, opts);
  }

  private function runChecks(tables:NycTables):void {
    check(NycGroundTex.ready, "NycGroundTex b43-ground-storefront.binz loaded and uploaded");
    var names:Array = ["asphalt", "concrete", "crack", "parkA", "parkB", "shopLabel", "shopAtlas", "bladeAtlas", "adSheet"];
    var allTex:Boolean = true;
    for (var ti:int = 0; ti < names.length; ti++) if (NycGroundTex.getTex(String(names[ti])) == null) allTex = false;
    check(allTex, "all 9 batch-43 GPU textures (asphalt/concrete/crack/parkA/parkB/shopLabel/shopAtlas/bladeAtlas/adSheet) non-null");

    // CPU: template cache & naming contract
    var gMats:Array = [
      NycFacadeMaterials.groundRoadMaterial(), NycFacadeMaterials.groundSidewalkMaterial(),
      NycFacadeMaterials.groundCurbMaterial(), NycFacadeMaterials.groundLawnMaterial(false),
      NycFacadeMaterials.groundMeadowMaterial(), NycFacadeMaterials.groundParkPathMaterial(),
      NycFacadeMaterials.groundParkMaterial(), NycFacadeMaterials.storefrontMaterial(),
      NycFacadeMaterials.awningMaterial(), NycFacadeMaterials.bladeMaterial()
    ];
    var namedOk:Boolean = true, pairOk:Boolean = true, cacheOk:Boolean = true, sampOk:Boolean = true;
    var reCbs:Array = [
      NycFacadeMaterials.groundRoadMaterial(), NycFacadeMaterials.groundSidewalkMaterial(),
      NycFacadeMaterials.groundCurbMaterial(), NycFacadeMaterials.groundLawnMaterial(false),
      NycFacadeMaterials.groundMeadowMaterial(), NycFacadeMaterials.groundParkPathMaterial(),
      NycFacadeMaterials.groundParkMaterial(), NycFacadeMaterials.storefrontMaterial(),
      NycFacadeMaterials.awningMaterial(), NycFacadeMaterials.bladeMaterial()
    ];
    for (var gi:int = 0; gi < gMats.length; gi++) {
      var gm:ShaderMaterial = gMats[gi] as ShaderMaterial;
      if (gm == null || gm.name == null || gm.name.indexOf("GbCustom_") != 0) namedOk = false;
      if (gm !== reCbs[gi]) cacheOk = false;
      for (var uk:String in gm.uniforms) {
        if (gm.samplers[uk] != null) {
          if (gm.samplers[uk] != "repeat/linear/miplinear" && gm.samplers[uk] != "clamp/linear/miplinear" && gm.samplers[uk] != "clamp/nearest/none") sampOk = false;
        }
      }
      for (var sk:String in gm.samplers) {
        if (gm.uniforms[sk] == null) pairOk = false;
        if (gm.uniforms[sk] != null && (gm.samplers[sk] != "repeat/linear/miplinear" && gm.samplers[sk] != "clamp/linear/miplinear")) sampOk = false;
      }
      var nSamp:int = 0; for (var ks:String in gm.samplers) nSamp++;
      if (nSamp > 16) sampOk = false;
    }
    // Verify each sampler has a matching uniform entry (uniforms contain texture box too).
    for (var gi2:int = 0; gi2 < gMats.length; gi2++) {
      var gm2:ShaderMaterial = gMats[gi2] as ShaderMaterial;
      for (var sk2:String in gm2.samplers) if (!(sk2 in gm2.uniforms)) pairOk = false;
    }
    check(namedOk && pairOk && sampOk, "10 G-buffer templates use GbCustom_ prefix, valid sampler modes and <=16 paired samplers");
    check(cacheOk, "all 10 G-buffer factory methods return cached shared template instances");
    check(gMats[4] !== gMats[3] && gMats[4].uniforms["uMeadow"]["value"] != gMats[3].uniforms["uMeadow"]["value"],
      "lawn (uMeadow=0) and meadow (uMeadow=1) are distinct templates");
    var ledMat:ShaderMaterial = NycFacadeMaterials.billboardLedMaterial();
    check(ledMat.name != null && ledMat.name.indexOf("NycBillboardLed_") == 0 && ledMat.name.indexOf("GbCustom_") < 0
          && ledMat.side == Material.DoubleSide && ledMat === NycFacadeMaterials.billboardLedMaterial()
          && ledMat.samplers["uAdSheet"] != null && ledMat.uniforms["uAdSheet"] != null
          && NycFacadeMaterials.programCount() <= NycFacadeMaterials.MAX_PROGRAMS,
      "LED material is forward (no GbCustom_ prefix), double-sided, cached; total templates=" + NycFacadeMaterials.programCount() + " <= " + NycFacadeMaterials.MAX_PROGRAMS);

    // CPU: CityGeo shop quad attributes & storeyFloorHeight / shopAt tables
    var cg:CityGeo = new CityGeo(64);
    cg.addShopQuad(0, 0, 8, 0, 0.15, 3.7, 8.0, 321, 0.25, 1, 1);
    var qg:BufferGeometry = cg.takeGeometries()[0] as BufferGeometry;
    var pA:BufferAttribute = qg.getAttribute("position");
    var swA:BufferAttribute = qg.getAttribute("aShopWall");
    var siA:BufferAttribute = qg.getAttribute("aShop");
    check(swA != null && siA != null && swA.count == pA.count && siA.count == 4
          && Number(swA.array[2]) == 3.7 && Number(swA.array[1]) == 8.0 && Number(siA.array[0]) == 321 && Number(siA.array[1]) == 0.25 && Number(siA.array[2]) == 1,
      "CityGeo.addShopQuad aShopWall/aShop vec4 layout (localX, width, topY) and (seed, namePick, lit, hasAw)");
    var fhOk:Boolean = true;
    var expFh:Array = [3.7, 3.5, 3.9, 3.8, 4.1, 3.6];
    for (var fi:int = 0; fi < 6; fi++) if (Math.abs(CityBuilder.storeyFloorHeight(fi) - Number(expFh[fi])) > 1e-6) fhOk = false;
    var sa1:Object = CityBuilder.shopAt(12.25, -40.5), sa2:Object = CityBuilder.shopAt(12.25, -40.5);
    check(fhOk && Number(sa1["namePick"]) == Number(sa2["namePick"]) && Number(sa1["seed"]) == Number(sa2["seed"])
          && Number(sa1["namePick"]) >= 0 && Number(sa1["namePick"]) < 1,
      "storeyFloorHeight matches buildings.js floorHeight and shopAt integer hash is deterministic");

    // GPU setup
    check(pRegion != null && pRegion.ok, "region aggregation readback program compiles");
    var def:NycDeferred = new NycDeferred(new NativeShaderRenderer(c), c);
    def.scale = 0.5;
    var cam:PerspectiveCamera = new PerspectiveCamera(50, 1.0, 0.2, 800.0);

    // Orientation lock using a facade quad like batch 42 probe
    var orientMat:ShaderMaterial = NycFacadeMaterials.facadeStyleMaterial(0);
    var cgO:CityGeo = new CityGeo(64);
    cgO.addFacadeWall(10, 0, -10, 0, 0.0, 12.0, 20.0, 11.78, 12.0, 123.5, 0, 1, 1);
    var qOrient:BufferGeometry = cgO.takeGeometries()[0] as BufferGeometry;
    cam.position.set(0, 3.0, 18); cam.lookAt(0, 3.0, 0);
    drawSingle(def, cam, makeOpts(tables, 0.0, 0.1), qOrient, orientMat);
    flipV = false;
    var pOutW:Array = uvPoint(cam, 0, -1.5, 0);
    var hitOut:Number = region1(def.gSurface, [Number(pOutW[0]) - 0.03, Number(pOutW[1]) - 0.03, Number(pOutW[0]) + 0.03, Number(pOutW[1]) + 0.03], 7);
    flipV = hitOut > 0.5;
    var pInW:Array = uvPoint(cam, 0, 7.5, 0);
    var covInW:Number = region1(def.gSurface, [Number(pInW[0]) - 0.03, Number(pInW[1]) - 0.03, Number(pInW[0]) + 0.03, Number(pInW[1]) + 0.03], 7);
    var covOutW:Number = region1(def.gSurface, [Number(pOutW[0]) - 0.03, Number(pOutW[1]) - 0.03, Number(pOutW[0]) + 0.03, Number(pOutW[1]) + 0.03], 7);
    check(covInW > 0.5 && covOutW < 0.1, "G-buffer V orientation locked by inside/outside coverage (flipV=" + flipV + " covIn=" + covInW.toFixed(2) + " covOut=" + covOutW.toFixed(2) + ")");

    // --- 1. Road LEaN & wetness response (dry vs downpour) ---
    var roadMat:ShaderMaterial = NycFacadeMaterials.groundRoadMaterial();
    var roadGeo:BufferGeometry = makeGroundQuad(160, 160, 0.0);
    cam.position.set(0, 14, 24); cam.lookAt(0, 0, -6);
    cam.updateMatrixWorld(true); cam.updateMatrixWorldInverse();
    drawSingle(def, cam, makeOpts(tables, 0.24, 0.05), roadGeo, roadMat);
    var rCenter:Array = rectFromWorld(cam, -8, 0, 8, 0, -4);
    rCenter = [0.25, 0.30, 0.75, 0.70];
    var covDry:Number = region1(def.gSurface, rCenter, 7);
    var metalDry:Number = Number(regionVec(def.gGloss, rCenter, 6, 1.0)[1]);
    var glossDry:Number = Number(regionVec(def.gGloss, rCenter, 6, 1.0)[0]);
    var roughStd:Array = regionVec(def.gSurface, rCenter, 2, 0);
    drawSingle(def, cam, makeOpts(tables, 0.24, 0.95), roadGeo, roadMat);
    var metalWet:Number = Number(regionVec(def.gGloss, rCenter, 6, 1.0)[1]);
    var glossWet:Number = Number(regionVec(def.gGloss, rCenter, 6, 1.0)[0]);
    trace("PROBE road dry: cov=" + covDry.toFixed(3) + " metal=" + metalDry.toFixed(4) + " rough=" + (1 - glossDry).toFixed(4)
          + " | wet=0.95: metal=" + metalWet.toFixed(4) + " rough=" + (1 - glossWet).toFixed(4) + " albStd=" + roughStd[0].toFixed(5));
    check(covDry > 0.95 && metalDry < 0.03, "dry asphalt writes full G-buffer coverage with near-zero standing-water metalness (" + metalDry.toFixed(4) + ")");
    check(metalWet > metalDry + 0.02 && (1.0 - glossWet) < (1.0 - glossDry) - 0.05, "uRoadWetness=0.95 increases standing-water metalness and lowers roughness vs dry road");
    check(Number(roughStd[0]) + Number(roughStd[1]) + Number(roughStd[2]) > 0.004, "asphalt aggregate/stone/wear detail produces spatial albedo variance (not flat color)");

    // Grazing sun angle regression pin: nycFresnel must be Schlick (non-negative BRDF).
    cam.position.set(0, 1.7, 14); cam.lookAt(0, 0, -10);
    cam.updateMatrixWorld(true); cam.updateMatrixWorldInverse();
    var gOpt:Object = makeOpts(tables, 0.24, 0.2);
    (gOpt["lightState"] as Object)["lightDir"] = [0.0, 0.045, -1.0];
    drawSingle(def, cam, gOpt, roadGeo, roadMat);
    var gRoadStats:Array = backRectStats(50, 70, 206, 190);
    var roadLitLum:Number = (Number(gRoadStats[0]) + Number(gRoadStats[1]) + Number(gRoadStats[2])) / 3.0;
    trace("PROBE grazing-lit road backbuffer mean=" + roadLitLum.toFixed(4));
    check(roadLitLum > 0.02, "grazing-sun road GGX lighting stays positive (Schlick Fresnel non-negative regression pin, mean=" + roadLitLum.toFixed(3) + ")");
    cam.position.set(0, 14, 24); cam.lookAt(0, 0, -6); // restored for sidewalk/lawn/park checks
    cam.updateMatrixWorld(true); cam.updateMatrixWorldInverse();

    // --- 2. Sidewalk concrete flags & curb DoubleSide ---
    var swMat:ShaderMaterial = NycFacadeMaterials.groundSidewalkMaterial();
    drawSingle(def, cam, makeOpts(tables, 0.24, 0.1), makeGroundQuad(120, 120, 0.15), swMat);
    var covSw:Number = region1(def.gSurface, rCenter, 7);
    var swStd:Array = regionVec(def.gSurface, rCenter, 2, 0);
    var metalSw:Number = Number(regionVec(def.gGloss, rCenter, 6, 1.0)[1]);
    check(covSw > 0.95 && metalSw < 0.05 && Number(swStd[0]) > 0.004,
      "sidewalk G-buffer concrete flags write full coverage with joint/texture variance and non-metallic finish (stdR=" + Number(swStd[0]).toFixed(4) + ")");
    check(gMats[2].side == Material.DoubleSide, "curb G-buffer material is DoubleSide for 15 cm vertical curb faces");

    // --- 3. Lawn vs meadow materials render distinct vegetation colors ---
    var lawnMat:ShaderMaterial = NycFacadeMaterials.groundLawnMaterial(false);
    var meadowMat:ShaderMaterial = NycFacadeMaterials.groundMeadowMaterial();
    drawSingle(def, cam, makeOpts(tables, 0.24, 0.1), makeGroundQuad(120, 120, 0.05), lawnMat);
    var lawnAlb:Array = regionVec(def.gSurface, rCenter, 1, 0);
    var covL:Number = region1(def.gSurface, rCenter, 7);
    drawSingle(def, cam, makeOpts(tables, 0.24, 0.1), makeGroundQuad(120, 120, 0.05), meadowMat);
    var meadowAlb:Array = regionVec(def.gSurface, rCenter, 1, 0);
    var covM:Number = region1(def.gSurface, rCenter, 7);
    var lmDiff:Number = Math.abs(Number(lawnAlb[0]) - Number(meadowAlb[0])) + Math.abs(Number(lawnAlb[1]) - Number(meadowAlb[1]));
    trace("PROBE lawn=" + lawnAlb.map(function(v:Object, ii:int, aa:Array):String { return Number(v).toFixed(4); }).join("/") + " meadow=" + meadowAlb.map(function(v:Object, ii:int, aa:Array):String { return Number(v).toFixed(4); }).join("/"));
    check(covL > 0.9 && covM > 0.9 && lmDiff > 0.003, "lawn and meadow G-buffer branches render distinct ground cover albedos (diff=" + lmDiff.toFixed(4) + ")");

    // --- 4. Park ground base texture ---
    var parkG:ShaderMaterial = NycFacadeMaterials.groundParkMaterial();
    drawSingle(def, cam, makeOpts(tables, 0.24, 0.1), makeGroundQuad(160, 160, 0.02), parkG);
    var covPg:Number = region1(def.gSurface, rCenter, 7);
    var pgStd:Array = regionVec(def.gSurface, rCenter, 2, 0);
    check(covPg > 0.95 && Number(pgStd[0]) + Number(pgStd[1]) > 0.002, "park ground material samples parkA/parkB baked textures with spatial detail (cov=" + covPg.toFixed(2) + ")");

    // --- 5. Storefront parallax interior + night emissive + sign band label ---
    // Quads at z=0 normal (0,0,1): CityGeo outward normal for ring a=(0,0) b=(w,0) is (dz,-dx)/len = (0,-1) -> facing -Z!
    // Use a=(-w/2) to b=(w/2)? Compute: dx=w, dz=0 -> normal (0, -1) faces -Z. So place camera at z = -10!
    var sfMat:ShaderMaterial = NycFacadeMaterials.storefrontMaterial();
    var shopGeo:BufferGeometry = makeShopGeo(7.5, 3.7, 321, 0.13, 1.0, 0.0);
    // Camera on -Z side (normal of a=(-3.75) b=(3.75): dx=+7.5, dz=0 -> n=(dz,-dx)=(0,-7.5) -> (0,-1) faces -Z)
    cam.position.set(0, 1.55, -10.0); cam.lookAt(0, 1.55, 0);
    cam.updateMatrixWorld(true); cam.updateMatrixWorldInverse();
    drawSingle(def, cam, makeOpts(tables, 0.2, 0.1), shopGeo, sfMat);
    var winRect:Array = rectFromWorld(cam, -2.2, 0.7, 2.2, 2.35, 0);
    var covSf:Number = region1(def.gSurface, winRect, 7);
    var albDayA:Array = regionVec(def.gSurface, winRect, 1, 0);
    // Offset camera horizontally (oblique angle) to exercise parallax interior ray marching.
    cam.position.set(4.2, 1.55, -10.0); cam.lookAt(0, 1.55, 0);
    cam.updateMatrixWorld(true); cam.updateMatrixWorldInverse();
    drawSingle(def, cam, makeOpts(tables, 0.2, 0.1), shopGeo, sfMat);
    // Screen region covering world (-1.5..1.5, 0.8..2.2) from oblique camera
    var winRectB:Array = rectFromWorld(cam, -1.8, 0.9, 1.8, 2.2, 0);
    var albDayB:Array = regionVec(def.gSurface, winRectB, 1, 0);
    var parDiff:Number = Math.abs(Number(albDayA[0]) - Number(albDayB[0])) + Math.abs(Number(albDayA[1]) - Number(albDayB[1])) + Math.abs(Number(albDayA[2]) - Number(albDayB[2]));
    trace("PROBE storefront parallax day cov=" + covSf.toFixed(3) + " albFront=" + albDayA.map(function(v:Object, ii:int, aa:Array):String { return Number(v).toFixed(4); }).join("/") + " albOblique=" + albDayB.map(function(v:Object, ii:int, aa:Array):String { return Number(v).toFixed(4); }).join("/"));
    check(covSf > 0.9 && parDiff > 0.004, "storefront interior parallax responds to camera angle (ray-marched room depth, not flat texture, diff=" + parDiff.toFixed(4) + ")");

    // Night lit vs unlit emission
    cam.position.set(0, 1.55, -10.0); cam.lookAt(0, 1.55, 0);
    cam.updateMatrixWorld(true); cam.updateMatrixWorldInverse();
    var shopLitGeo:BufferGeometry = makeShopGeo(7.5, 3.7, 321, 0.13, 1.0, 0.0);
    var shopDarkGeo:BufferGeometry = makeShopGeo(7.5, 3.7, 321, 0.13, 0.0, 0.0);
    drawSingle(def, cam, makeOpts(tables, 1.6, 0.1), shopLitGeo, sfMat);
    var emLit:Number = Number(regionVec(def.gOut, winRect, 6, 1.0)[0]) + Number(regionVec(def.gOut, winRect, 6, 1.0)[1]);
    var emLitScale:Array = regionVec(def.gOut, winRect, 6, 1.0);
    drawSingle(def, cam, makeOpts(tables, 1.6, 0.1), shopDarkGeo, sfMat);
    var emDarkScale:Array = regionVec(def.gOut, winRect, 6, 1.0);
    var emSumLit:Number = Number(emLitScale[0]) + Number(emLitScale[1]) + Number(emLitScale[2]);
    var emSumDark:Number = Number(emDarkScale[0]) + Number(emDarkScale[1]) + Number(emDarkScale[2]);
    trace("PROBE storefront night emissive litSum=" + emSumLit.toFixed(5) + " darkLitSum=" + emSumDark.toFixed(5));
    check(emSumLit > emSumDark + 0.005 || (emSumLit > 0.01 && emSumDark < 0.01), "storefront lit interior emits at night (uInteriorGlow=1.6) brighter than unlit/vacant shop (lit=" + emSumLit.toFixed(4) + " unlit=" + emSumDark.toFixed(4) + ")");

    // Sign band label difference across two namePick values (glyph ink changes sign mean or std)
    var signRect:Array = rectFromWorld(cam, -2.6, 3.06, 2.6, 3.56, 0);
    var signGeo1:BufferGeometry = makeShopGeo(7.5, 3.7, 111, 0.03, 1.0, 0.0);
    var signGeo2:BufferGeometry = makeShopGeo(7.5, 3.7, 999, 0.31, 1.0, 0.0);
    drawSingle(def, cam, makeOpts(tables, 0.2, 0.1), signGeo1, sfMat);
    var s1Alb:Array = regionVec(def.gSurface, signRect, 1, 0);
    var s1Std:Array = regionVec(def.gSurface, signRect, 2, 0);
    drawSingle(def, cam, makeOpts(tables, 0.2, 0.1), signGeo2, sfMat);
    var s2Alb:Array = regionVec(def.gSurface, signRect, 1, 0);
    var s2Std:Array = regionVec(def.gSurface, signRect, 2, 0);
    var sDiff:Number = Math.abs(Number(s1Alb[0]) - Number(s2Alb[0])) + Math.abs(Number(s1Alb[1]) - Number(s2Alb[1])) + Math.abs(Number(s1Alb[2]) - Number(s2Alb[2]));
    var sStdSum:Number = Number(s1Std[0]) + Number(s1Std[1]) + Number(s1Std[2]) + Number(s2Std[0]) + Number(s2Std[1]) + Number(s2Std[2]);
    trace("PROBE sign band s1=" + s1Alb[0].toFixed(4) + " s2=" + s2Alb[0].toFixed(4) + " diff=" + sDiff.toFixed(4) + " stdSum=" + sStdSum.toFixed(4));
    check(sDiff > 0.001 || sStdSum > 0.02, "storefront sign band renders lettering/label variants (diff=" + sDiff.toFixed(4) + " stdSum=" + sStdSum.toFixed(4) + ")");

    // --- 6. Instanced awning G-buffer (stream <= 8 contract with pinned locations 6/7 & per-vertex iColor) ---
    var awUnit:BufferGeometry = buildTestAwningUnit();
    var nAw:int = 1;
    var aXf:Vector.<Number> = V([0.0, 4.0, 0.0, 0.0]);
    var aSz:Vector.<Number> = V([1.0, 1.0, 6.0, 0.0]);
    var aCol:Vector.<Number> = V([0.55, 0.05, 0.06, 0.0]);
    var aStyle:Vector.<Number> = V([2.0, 0.0, 0.0, 6.0]); // non-striped so slope shows lettering
    setInstanceAttrs(awUnit, aXf, aSz, aCol, aStyle, "aAwnCol", "aAwnStyle", true);
    var awMat:ShaderMaterial = NycFacadeMaterials.awningMaterial();
    // Slope projects +X from x=0..1.4 at y=4..3.3, valance at x=1.4 from 3.3..3.02; view from +X side
    cam.position.set(5.5, 3.6, 0.0); cam.lookAt(0.7, 3.5, 0.0);
    cam.updateMatrixWorld(true); cam.updateMatrixWorldInverse();
    drawSingle(def, cam, makeOpts(tables, 0.3, 0.1), awUnit, awMat);
    var covAw:Number = region1(def.gSurface, [0.2, 0.2, 0.8, 0.8], 7);
    var albAw:Array = regionVec(def.gSurface, [0.2, 0.2, 0.8, 0.8], 1, 0);
    var stdAw:Array = regionVec(def.gSurface, [0.2, 0.2, 0.8, 0.8], 2, 0);
    trace("PROBE awning cov=" + covAw.toFixed(3) + " albR=" + albAw[0].toFixed(4) + " stdSum=" + (Number(stdAw[0])+Number(stdAw[1])+Number(stdAw[2])).toFixed(4));
    check(covAw > 0.2 && Number(albAw[0]) > Number(albAw[1]) + 0.03, "instanced G-buffer awning draws red canvas slope via pinned streams (locations 6/7, per-vertex iColor.x part, no PSO failure)");
    check(Number(stdAw[0]) + Number(stdAw[1]) + Number(stdAw[2]) > 0.01, "awning canvas lettering detail produces surface contrast");

    // --- 7. Instanced blade sign G-buffer (front +Z/-Z faces have letters; side faces dark frame) ---
    var blUnit:BufferGeometry = new BufferGeometry();
    // Simple unit cube faces (only need +Z and -Z front/back faces for label, plus side): 24 verts
    var bPos:Vector.<Number> = V([-0.5,-0.5,0.5, 0.5,-0.5,0.5, 0.5,0.5,0.5, -0.5,0.5,0.5,  0.5,-0.5,-0.5, -0.5,-0.5,-0.5, -0.5,0.5,-0.5, 0.5,0.5,-0.5]);
    var bNrm:Vector.<Number> = V([0,0,1, 0,0,1, 0,0,1, 0,0,1,  0,0,-1, 0,0,-1, 0,0,-1, 0,0,-1]);
    var bUv:Vector.<Number> = V([0,0, 1,0, 1,1, 0,1,  1,0, 0,0, 0,1, 1,1]);
    var bIdx:Vector.<Number> = V([0,1,2, 0,2,3, 4,5,6, 4,6,7]);
    blUnit.setAttribute("position", new BufferAttribute(bPos, 3));
    blUnit.setAttribute("normal", new BufferAttribute(bNrm, 3));
    blUnit.setAttribute("uv", new BufferAttribute(bUv, 2));
    blUnit.setIndex(new BufferAttribute(bIdx, 1));
    setInstanceAttrs(blUnit, V([0, 6, 0, 0]), V([1.2, 1.8, 0.14, 0]), V([0.12, 0.3, 0.08, 0]), V([5.0, 1.0, 0, 0]), "aBladeCol", "aBladeInfo", false);
    var blMat:ShaderMaterial = NycFacadeMaterials.bladeMaterial();
    cam.position.set(0, 6, 5.5); cam.lookAt(0, 6, 0);
    cam.updateMatrixWorld(true); cam.updateMatrixWorldInverse();
    drawSingle(def, cam, makeOpts(tables, 1.5, 0.1), blUnit, blMat);
    var blRect:Array = rectFromWorld(cam, -0.35, 5.45, 0.35, 6.55, 0);
    var covBl:Number = region1(def.gSurface, blRect, 7);
    var blEm:Array = regionVec(def.gOut, blRect, 6, 1.0);
    var blEmSum:Number = Number(blEm[0]) + Number(blEm[1]) + Number(blEm[2]);
    trace("PROBE blade cov=" + covBl.toFixed(3) + " emSum=" + blEmSum.toFixed(4));
    check(covBl > 0.5 && blEmSum > 0.002, "instanced blade sign renders lit face lettering emission in G-buffer (cov=" + covBl.toFixed(2) + " em=" + blEmSum.toFixed(4) + ")");

    // --- 8. Forward Times Square LED screen: HDR rendering, visibility & uNycTime 9s rotation ---
    var ledGeo:BufferGeometry = new BufferGeometry();
    ledGeo.setAttribute("position", new BufferAttribute(V([-6, -4, 0, 6, -4, 0, 6, 4, 0, -6, 4, 0]), 3));
    ledGeo.setAttribute("normal", new BufferAttribute(V([0,0,1, 0,0,1, 0,0,1, 0,0,1]), 3));
    ledGeo.setAttribute("uv", new BufferAttribute(V([0,0, 1,0, 1,1, 0,1]), 2));
    ledGeo.setAttribute("aChannel", new BufferAttribute(V([0, 0, 0, 0]), 1));
    ledGeo.setIndex(new BufferAttribute(V([0, 1, 2, 0, 2, 3]), 1));
    var ledRoot:Object3D = new Object3D();
    var ledMesh:Mesh = new Mesh(ledGeo, ledMat);
    ledMesh.frustumCulled = false;
    ledMesh.position.set(0, 5, 0);
    ledRoot.add(ledMesh);
    cam.position.set(0, 5, 14); cam.lookAt(0, 5, 0);
    cam.updateMatrixWorld(true); cam.updateMatrixWorldInverse();
    def.render(ledRoot, cam, makeOpts(tables, 0.3, 0.1, 0.0));
    // Backbuffer is 256x256 (configured on context). Sample center of screen.
    var sT0:Array = backRectStats(80, 70, 176, 186);
    def.render(ledRoot, cam, makeOpts(tables, 0.3, 0.1, 10.5));
    var sT10:Array = backRectStats(80, 70, 176, 186);
    // LED screen is HDR emissive -> in composite sRGB backbuffer it should have color and vary when time advances 9s cycle.
    var ledLum:Number = (Number(sT0[0]) + Number(sT0[1]) + Number(sT0[2])) / 3.0;
    var tDiff:Number = Math.abs(Number(sT0[0]) - Number(sT10[0])) + Math.abs(Number(sT0[1]) - Number(sT10[1])) + Math.abs(Number(sT0[2]) - Number(sT10[2]));
    trace("PROBE LED backbuffer t=0 mean=" + ledLum.toFixed(4) + " rgb=" + sT0[0].toFixed(3) + "/" + sT0[1].toFixed(3) + "/" + sT0[2].toFixed(3) + " t=10.5 diff=" + tDiff.toFixed(4));
    check(ledLum > 0.03, "forward Times Square LED billboard renders visible HDR ad content on screen (mean=" + ledLum.toFixed(3) + ")");
    check(tDiff > 0.01, "uNycTime ad creative rotation changes LED image across 9s cycle (t=0 vs t=10.5 pixel MAE sum=" + tDiff.toFixed(4) + ")");
  }

  private function buildTestAwningUnit():BufferGeometry {
    var outA:Number = 1.4, lowA:Number = -0.7, hemA:Number = -0.98;
    var pos:Vector.<Number> = new Vector.<Number>(), nrm:Vector.<Number> = new Vector.<Number>();
    var uv:Vector.<Number> = new Vector.<Number>(), idx:Vector.<Number> = new Vector.<Number>(), col:Vector.<Number> = new Vector.<Number>();
    var quads:Array = [
      { c: [[0, 0, -0.5], [0, 0, 0.5], [outA, lowA, 0.5], [outA, lowA, -0.5]], uv: [[0, 0], [1, 0], [1, 1], [0, 1]], p: 0 },
      { c: [[outA, lowA, 0.5], [outA, lowA, -0.5], [outA, hemA, -0.5], [outA, hemA, 0.5]], uv: [[0, 0], [1, 0], [1, 1], [0, 1]], p: 1 }
    ];
    for (var q:int = 0; q < quads.length; q++) {
      var qq:Object = quads[q] as Object;
      var base:int = pos.length / 3;
      for (var vi:int = 0; vi < 4; vi++) {
        var cv:Array = (qq["c"] as Array)[vi] as Array;
        var uvv:Array = (qq["uv"] as Array)[vi] as Array;
        pos.push(Number(cv[0]), Number(cv[1]), Number(cv[2]));
        nrm.push(0.5, 0.86, 0);
        uv.push(Number(uvv[0]), Number(uvv[1]));
        col.push(Number(qq["p"]), 0, 0, 1);
      }
      idx.push(base, base + 1, base + 2, base, base + 2, base + 3);
    }
    var g:BufferGeometry = new BufferGeometry();
    g.setAttribute("position", new BufferAttribute(pos, 3));
    g.setAttribute("normal", new BufferAttribute(nrm, 3));
    g.setAttribute("uv", new BufferAttribute(uv, 2));
    g.setIndex(new BufferAttribute(idx, 1));
    g.setAttribute("iColor", new BufferAttribute(col, 4));
    return g;
  }

  private function setInstanceAttrs(geo:BufferGeometry, xf:Vector.<Number>, sz:Vector.<Number>, extra1:Vector.<Number>, extra2:Vector.<Number>, n1:String, n2:String, keepPerVertColor:Boolean):void {
    var xa:BufferAttribute = new BufferAttribute(xf, 4); xa.divisor = 1; geo.setAttribute("iXform", xa);
    var sa:BufferAttribute = new BufferAttribute(sz, 4); sa.divisor = 1; geo.setAttribute("iSize", sa);
    if (!keepPerVertColor) {
      var col:Vector.<Number> = new Vector.<Number>(4, false);
      for (var i:int = 0; i < 4; i++) col[i] = 1.0;
      var ca:BufferAttribute = new BufferAttribute(col, 4); ca.divisor = 1; geo.setAttribute("iColor", ca);
    }
    var ea1:BufferAttribute = new BufferAttribute(extra1, 4); ea1.divisor = 1; geo.setAttribute(n1, ea1);
    var ea2:BufferAttribute = new BufferAttribute(extra2, 4); ea2.divisor = 1; geo.setAttribute(n2, ea2);
  }
}
}
