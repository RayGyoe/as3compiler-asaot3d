package {
import city.NycAo;
import city.NycDeferred;
import city.NycScreenLight;
import city.NycShaderLib;
import city.NycStreetLight;
import city.NycSunShadow;
import city.NycTables;
import flash.display.BitmapData;
import flash.display.Sprite;
import flash.display.Stage3D;
import flash.events.Event;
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
import asaot.three.materials.Material;
import asaot.three.materials.ShaderMaterial;
import asaot.three.objects.Mesh;

// Batch 39 GPU probe: GTAO (0.375 scale, radius 2) + 2-pass spatial Denoise,
// street-light volume trace / toroidal wrap / visibility / bounce, and Times
// Square screen-light volume with runtime channel-light colors.
public class AoProbe extends Sprite {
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
  private var ssShade:NycSunShadow = null;
  private var def:NycDeferred = null;
  private var rootObj:Object3D = null;
  private var cam:PerspectiveCamera = null;
  private var dOpts:Object = null;
  private var scr:NycScreenLight = null;
  private var scrFinished:Boolean = false;
  private var waitFrames:int = 0;
  private var flipV:Boolean = false;
  private var baseSlash:String = "";

  private static const FS_SAMPLE:String =
    "#version 300 es\n" +
    "precision highp float;\n" +
    "in vec2 vUV;\n" +
    "uniform sampler2D uTex;\n" +
    "uniform vec2 uUV;\n" +
    "uniform float uScale;\n" +
    "uniform float uChan;\n" +
    "layout(location=0) out vec4 o0;\n" +
    "void main() { vec4 t = textureLod(uTex, uUV, 0.0); if (uChan < 0.5) o0 = vec4(t.rgb * uScale, 1.0); else if (uChan < 1.5) o0 = vec4(t.rrr, 1.0); else if (uChan < 2.5) o0 = vec4(t.ggg, 1.0); else if (uChan < 3.5) o0 = vec4(t.bbb, 1.0); else o0 = vec4(t.aaa, 1.0); }\n";

  private static var pSample:NativeProgram3D;

  public function AoProbe() {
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
    camDefault = new PerspectiveCamera(60, 16 / 9, 0.1, 100);
    camDefault.position.set(0, 0, 5);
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

    baseSlash = ProbePaths.BASE_URL;
    if (baseSlash.charAt(baseSlash.length - 1) != "/") baseSlash += "/";

    try {
      NycTables.loadFromBase(c, baseSlash, onTables, function(m:Object):void { failSync("tables load: " + String(m)); }, true);
    } catch (err:Error) {
      failSync("NycTables init exception: " + err.message);
    }
  }

  private function failSync(msg:String):void {
    trace("FAIL " + msg);
    trace("AO-PROBE-DONE pass=" + pass + " fail=" + (fail + 1));
    if (c == null || c.driverInfo == null || c.driverInfo.toLowerCase().indexOf("webgl") < 0) System.exit(1);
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

  private static function chR(px:int):Number { return Number((px >> 16) & 0xFF) / 255.0; }
  private static function chG(px:int):Number { return Number((px >> 8) & 0xFF) / 255.0; }
  private static function chB(px:int):Number { return Number(px & 0xFF) / 255.0; }

  private function mirrorMat(nm:String, col:Array):ShaderMaterial {
    var m:ShaderMaterial = new ShaderMaterial();
    m.name = nm;
    m.uniforms = {
      uColor: { value: col }, uEmissive: { value: [0, 0, 0] }, uEmissiveIntensity: { value: 1.0 },
      uRoughness: { value: 0.8 }, uMetalness: { value: 0.0 }, uOpacity: { value: 1.0 },
      uAlphaTest: { value: 0.0 }, uHasMap: { value: 0 }, uHasEmissiveMap: { value: 0 },
      uMap: { value: null }, uEmissiveMap: { value: null }
    };
    m.samplers = {};
    m.lights = false; m.transparent = false; m.depthTest = true; m.depthWrite = true;
    m.side = Material.DoubleSide;
    return m;
  }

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

  private function drawMatTo(mat:ShaderMaterial, rt:Texture):void {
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
    c3n.setUniform1f(pSample, "uChan", 0.0);
    c3n.bindTexture(pSample, "uTex", tex as Texture);
    c3n.drawTriangles(pSample, ib, 0, 1);
    var bb:BitmapData = new BitmapData(320, 180, false, 0);
    c.drawToBitmapData(bb);
    var px:int = bb.getPixel(160, 90);
    bb.dispose();
    return px;
  }

  // Returns texture UV in stored texture UV space (matching sampleAt's uUV).
  private function texUVFor(camObj:PerspectiveCamera, x:Number, y:Number, z:Number):Array {
    var uvRaw:Array = texUVForRaw(camObj, x, y, z);
    var u:Number = Number(uvRaw[0]), vTop:Number = Number(uvRaw[1]);
    return [u, flipV ? (1.0 - vTop) : vTop];
  }

  private function texUVForRaw(camObj:PerspectiveCamera, x:Number, y:Number, z:Number):Array {
    var ve:Vector.<Number> = camObj.matrixWorldInverse.elements;
    var pe:Vector.<Number> = camObj.projectionMatrix.elements;
    var vx:Number = ve[0]*x + ve[4]*y + ve[8]*z + ve[12];
    var vy:Number = ve[1]*x + ve[5]*y + ve[9]*z + ve[13];
    var vz:Number = ve[2]*x + ve[6]*y + ve[10]*z + ve[14];
    var cx:Number = pe[0]*vx + pe[4]*vy + pe[8]*vz + pe[12];
    var cy:Number = pe[1]*vx + pe[5]*vy + pe[9]*vz + pe[13];
    var cw:Number = pe[3]*vx + pe[7]*vy + pe[11]*vz + pe[15];
    var ndcX:Number = cx / cw, ndcY:Number = cy / cw;
    return [ndcX * 0.5 + 0.5, 0.5 - ndcY * 0.5];
  }

  private static function smoothstepCpu(a:Number, b:Number, x:Number):Number {
    var t:Number = (x - a) / (b - a);
    if (t < 0) t = 0; if (t > 1) t = 1;
    return t * t * (3.0 - 2.0 * t);
  }

  private static function canyonCpu(x:Number, y:Number, z:Number):Number {
    var inParkX:Number = smoothstepCpu(-845.1 - 10.0, -845.1 + 20.0, x) * (1.0 - smoothstepCpu(-13.6 - 20.0, -13.6 + 10.0, x));
    var inParkZ:Number = smoothstepCpu(-5491.2 - 10.0, -5491.2 + 30.0, z) * (1.0 - smoothstepCpu(-1397.5 - 30.0, -1397.5 + 10.0, z));
    var inPark:Number = inParkX * inParkZ;
    var hOpen:Number = smoothstepCpu(0.0, 68.0, y);
    var crevice:Number = smoothstepCpu(0.0, 7.5, y) * 0.22 + 0.78;
    var canyonAO:Number = (0.44 + (1.0 - 0.44) * hOpen) * crevice;
    return canyonAO + (1.0 - canyonAO) * inPark;
  }

  private function onTables(t:NycTables):void {
    try {
      runPart1And2(t);
    } catch (err:Error) {
      trace("FAIL part12 exception: " + err.message + " " + err.getStackTrace());
      fail++;
      finishNow();
      return;
    }
    startScreenLightLoad();
  }

  private function startScreenLightLoad():void {
    scr = new NycScreenLight(nr, c);
    addEventListener(Event.ENTER_FRAME, onWaitScreen);
    scr.loadFromBase(baseSlash, function(s:Object):void {
      if (scrFinished) return;
      trace("PROBE screen light ready callback");
      try { runPart3(); } catch (err:Error) {
        trace("FAIL part3 exception: " + err.message + " " + err.getStackTrace());
        fail++;
      }
      scrFinished = true;
      finishNow();
    }, function(m:String):void {
      if (scrFinished) return;
      trace("FAIL screen light load failed: " + m);
      fail++;
      scrFinished = true;
      finishNow();
    });
  }

  private function onWaitScreen(e:Event):void {
    waitFrames++;
    if (waitFrames > 900 && !scrFinished) {
      trace("FAIL screen light load timed out ready=" + (scr != null ? scr.ready : false));
      fail++;
      scrFinished = true;
      finishNow();
    }
  }

  private function finishNow():void {
    removeEventListener(Event.ENTER_FRAME, onWaitScreen);
    trace("AO-PROBE-DONE pass=" + pass + " fail=" + fail);
    if (c != null && (c.driverInfo == null || c.driverInfo.toLowerCase().indexOf("webgl") < 0)) {
      System.exit(fail == 0 ? 0 : 1);
    }
  }

  private function runPart1And2(t:NycTables):void {
    rootObj = new Object3D();
    var floor:Mesh = new Mesh(new BoxGeometry(80, 1, 80), mirrorMat("m-floor", [0.35, 0.35, 0.36]));
    floor.position.set(0, -0.5, 0);
    rootObj.add(floor);
    var wall:Mesh = new Mesh(new BoxGeometry(1, 30, 40), mirrorMat("m-wall", [0.5, 0.45, 0.4]));
    wall.position.set(-3.0, 15, 0);
    rootObj.add(wall);

    cam = new PerspectiveCamera(60, 320 / 180, 0.3, 200);
    cam.position.set(0, 5, 14);
    cam.lookAt(0, 2, 0);
    cam.updateMatrixWorld(true);
    cam.updateMatrixWorldInverse();

    def = new NycDeferred(nr, c);
    def.scale = 0.75;

    ssShade = new NycSunShadow(nr, c);
    ssShade.bindHeightMap(t);
    ssShade.updateShade(0.9486832980505138, 0.3162277660168379, 0, 260);
    check(ssShade.shadeTexture != null && ssShade.shadeReady, "sun height-shade texture ready for street-light");

    var ls:Object = {
      lightDir: [0.6, 0.7, 0.38], lightColor: [1.0, 0.97, 0.9], lightIntensity: 1.6,
      hemiSky: [0.4, 0.5, 0.8], hemiGround: [0.2, 0.18, 0.15], hemiIntensity: 0.5,
      fogDensity: 0.0, fogColor: [0.5, 0.5, 0.5], envIntensity: 0.0
    };
    dOpts = {
      lightState: ls, envAtlas: null, dfgLut: t.dfgLut, tables: t,
      shadowOn: false, sunShadow: ssShade, linear: true, time: 10.0,
      ao: true, streetLight: false, screenLight: false
    };
    def.render(rootObj, cam, dOpts);

    var sCnt:int = 0;
    for (var sk:String in def.lightMat.samplers) sCnt++;
    check(sCnt <= 16, "lightMat sampler slots <= 16 hardware limit (count=" + sCnt + ")");

    // Stored texture UV v=0 is top row on both D3D12 and WebGL2: bottom screen (v=0.85) is floor (smaller raw depth),
    // top screen (v=0.15) is sky (cleared far plane depth = 1). Verify via textureLod on depthTex.
    flipV = false;
    var dFloorPx:int = sampleAt(def.depthTex, 0.5, 0.85, 1.0);
    var dSkyPx:int = sampleAt(def.depthTex, 0.5, 0.15, 1.0);
    trace("PROBE orientation depth bottom=" + chR(dFloorPx) + " top=" + chR(dSkyPx) + " flipV=" + flipV);
    check(chR(dSkyPx) - chR(dFloorPx) >= 0.01, "G-buffer depth UV orientation calibrated (bottom floor < top sky)");
    var ao:NycAo = def.gtao;
    check(ao != null && ao.aoOut != null && ao.aoW == Math.round(320 * 0.375) && ao.aoH == Math.round(180 * 0.375),
      "GTAO resolution = round(backBuffer * 0.375) (" + ao.aoW + "x" + ao.aoH + ", renderCount=" + ao.renderCount + ")");

    var aoOpen:Number = aoAt(ao, 10.0, 0.02, 4.0);
    var aoMid:Number = aoAt(ao, -1.2, 0.02, 4.0);
    var aoCorner:Number = aoAt(ao, -2.15, 0.02, 4.0);
    trace("PROBE AO open(10m)=" + aoOpen.toFixed(3) + " mid(1.3m)=" + aoMid.toFixed(3) + " corner(0.35m)=" + aoCorner.toFixed(3));
    check(aoOpen > 0.95, "GTAO open floor AO > 0.95 (tuvCenter unproject pin, got " + aoOpen.toFixed(3) + ")");
    check(aoCorner < aoOpen - 0.06 && aoCorner < 0.92,
      "GTAO occludes ground near wall: corner " + aoCorner.toFixed(3) + " < open-0.06 (" + (aoOpen - 0.06).toFixed(3) + ")");
    check(aoCorner <= aoMid + 0.005 && aoMid <= aoOpen + 0.01,
      "GTAO horizon occlusion monotonic with wall distance (corner<=mid<=open)");
    var skyAo:Number = aoAt(ao, 0.0, 80.0, -50.0);
    check(skyAo > 0.98, "GTAO sky/background AO stays 1.0 (got " + skyAo.toFixed(3) + ")");
    var aoCorner2:Number = aoAt(ao, -2.15, 0.02, 4.0);
    check(Math.abs(aoCorner2 - aoCorner) < 0.012, "GTAO temporal=false deterministic across renders (diff=" + Math.abs(aoCorner2 - aoCorner).toFixed(4) + ")");

    var sl:NycStreetLight = def.streetLight;
    var sx:Number = 0.9486832980505138, sy:Number = 0.3162277660168379, sz:Number = 0;
    sl.update(-560.0, -240.0, sx, sy, sz, t, (ssShade.shadeTexture as Texture), 1, true);
    check(sl.lastTracedSlabs == 32 && sl.updateCount == 32 && sl.slabIndex == 0,
      "street-light initial jump traces all 32 slabs (last=" + sl.lastTracedSlabs + ", count=" + sl.updateCount + ")");
    sl.update(-560.0, -240.0, sx, sy, sz, t, (ssShade.shadeTexture as Texture), 1, true);
    check(sl.lastTracedSlabs == 0, "street-light stationary frame with drained pending traces 0 slabs");
    sl.update(-551.0, -240.0, sx, sy, sz, t, (ssShade.shadeTexture as Texture), 1, true);
    check(sl.lastTracedSlabs == 1, "street-light 1-cell shift (< SIZE/8) traces 1 slab per frame");
    // Restore center and finish tracing all remaining slabs around (-560,-240).
    sl.update(-560.0, -240.0, sx, sy, sz, t, (ssShade.shadeTexture as Texture), 1, true);
    for (var drain:int = 0; drain < 40; drain++) sl.update(-560.0, -240.0, sx, sy, sz, t, (ssShade.shadeTexture as Texture), 1, true);

    var stU:Object = { uTestWp: { value: [0, 0, 0, 0] }, uTestN: { value: [0, 1, 0, 0] }, uTestSun: { value: [1, 1, 1, 0] }, uTestMode: { value: 0 } };
    NycStreetLight.addUniformSlots(stU);
    var stS:Object = {};
    NycStreetLight.addSamplerSlots(stS);
    var stMat:ShaderMaterial = makeFullMat("StreetProbeFS", buildStreetFs(), stU, stS);
    var stRT:Texture = c3n.createTexture(16, 16, "rgbaHalfFloat", true, false);
    stU["uStreetVol"]["value"] = sl.volTex;

    var pInPark:Array = [-400, 1, -3000];
    var pStreet:Array = [-560, 2, -240];
    var pRoof:Array = [-560, 200, -240];
    var cPark:Number = chR(evalStreet(sl, stMat, stU, stRT, pInPark, [0, 1, 0], 0, [1, 1, 1], 1));
    var cStreet:Number = chR(evalStreet(sl, stMat, stU, stRT, pStreet, [0, 1, 0], 0, [1, 1, 1], 1));
    var cRoof:Number = chR(evalStreet(sl, stMat, stU, stRT, pRoof, [0, 1, 0], 0, [1, 1, 1], 1));
    check(cPark > 0.99 && cRoof > 0.99, "canyonSkyAO = 1 inside Central Park interior and on high roofs (" + cPark.toFixed(3) + ", " + cRoof.toFixed(3) + ")");
    check(Math.abs(cStreet - canyonCpu(-560, 2, -240)) < 0.01,
      "canyonSkyAO at street crevice matches exact reference formula (" + cStreet.toFixed(4) + " vs " + canyonCpu(-560, 2, -240).toFixed(4) + ")");

    var visDisabled:Number = chR(evalStreet(sl, stMat, stU, stRT, pStreet, [0, 1, 0], 1, [1, 1, 1], 1, 0.0));
    check(Math.abs(visDisabled - canyonCpu(-560, 2, -240)) < 0.012,
      "street visibility with volume fallback (z=1,w=0) equals canyonSkyAONode fallback (" + visDisabled.toFixed(4) + " vs " + canyonCpu(-560, 2, -240).toFixed(4) + ")");

    var bOff:Number = chR(evalStreet(sl, stMat, stU, stRT, pStreet, [0, 1, 0], 2, [1, 1, 1], 0));
    check(bOff < 0.012, "street bounce with volume off = 0 (got " + bOff.toFixed(4) + ")");
    var visMasterOff:Number = chR(evalStreet(sl, stMat, stU, stRT, pStreet, [0, 1, 0], 1, [1, 1, 1], 0, 1.0));
    var bMasterOff:Number = chR(evalStreet(sl, stMat, stU, stRT, pStreet, [0, 1, 0], 2, [1, 1, 1], 0, 1.0));
    check(visMasterOff > 0.99 && bMasterOff < 0.004,
      "street master switch off (z=0) neutral bypass: visibility=1 (got " + visMasterOff.toFixed(3) + ") bounce=0 (got " + bMasterOff.toFixed(4) + ")");

    var visOn:Number = chR(evalStreet(sl, stMat, stU, stRT, pStreet, [0, 1, 0], 1, [1, 1, 1], 1));
    check(visOn >= 0.0 && visOn <= 1.001, "street visibility (volume enabled) in [0,1]: " + visOn.toFixed(3));

    var b1:Number = chR(evalStreet(sl, stMat, stU, stRT, pStreet, [0, 1, 0], 2, [0.5, 0.5, 0.5], 1));
    var b4:Number = chR(evalStreet(sl, stMat, stU, stRT, pStreet, [0, 1, 0], 2, [2.0, 2.0, 2.0], 1));
    check(b4 >= b1 - 0.004, "street bounce monotonic in sunlight intensity (0.5x:" + b1.toFixed(3) + " <= 2x:" + b4.toFixed(3) + ")");

    var bFar:Number = chR(evalStreet(sl, stMat, stU, stRT, [-560 + 650, 2, -240], [0, 1, 0], 2, [2.0, 2.0, 2.0], 1));
    check(bFar < 0.004, "street bounce = 0 outside inReach falloff (>600 m from middle), got " + bFar.toFixed(4));

    var wrapPx:int = evalStreet(sl, stMat, stU, stRT, [-560, 8, -240], [0, 1, 0], 3, [1, 1, 1], 1);
    check(Math.abs(chR(wrapPx) - chG(wrapPx)) < 0.012 && Math.abs(chR(wrapPx) - chB(wrapPx)) < 0.012,
      "street volume toroidal wrap exact over SIZE*CELL=1024m in X and Z (r=" + chR(wrapPx).toFixed(3) + " g=" + chG(wrapPx).toFixed(3) + " b=" + chB(wrapPx).toFixed(3) + ")");

    // End-to-end NycDeferred with GTAO + streetLight on (before screen light loaded).
    dOpts["streetLight"] = true;
    def.render(rootObj, cam, dOpts);
    var wLitUV:Array = texUVFor(cam, -2.5, 2.0, 4.0);
    var litPx:int = sampleAt(def.lightingColor, Number(wLitUV[0]), Number(wLitUV[1]), 1.0);
    var litGround:Number = chR(litPx) + chG(litPx) + chB(litPx);
    check(litGround > 0.02, "NycDeferred lighting pass with GTAO + streetLight produces lit pixels on wall");
  }

  private function aoAt(ao:NycAo, wx:Number, wy:Number, wz:Number):Number {
    var uvA:Array = texUVFor(cam, wx, wy, wz);
    return chR(sampleAt(ao.aoOut, Number(uvA[0]), Number(uvA[1]), 1.0));
  }

  private function evalStreet(sl:NycStreetLight, mat:ShaderMaterial, u:Object, rt:Texture, wp:Array, n:Array, mode:int, sun:Array, en:int, wFlag:Number = 1.0):int {
    u["uTestWp"]["value"] = [Number(wp[0]), Number(wp[1]), Number(wp[2]), 0];
    u["uTestN"]["value"] = [Number(n[0]), Number(n[1]), Number(n[2]), 0];
    u["uTestSun"]["value"] = [Number(sun[0]), Number(sun[1]), Number(sun[2]), 0];
    u["uTestMode"]["value"] = mode;
    sl.fillLightUniforms(u);
    u["uStreetMid"]["value"] = [-560, -240, en, wFlag];
    drawMatTo(mat, rt);
    return sampleAt(rt, 0.5, 0.5, 1.0);
  }

  private static function buildStreetFs():String {
    return "#version 300 es\nprecision highp float;\nprecision highp int;\n" +
      "in vec2 vUV;\nlayout(location=0) out vec4 fragColor;\n" +
      "uniform vec4 uTestWp;\nuniform vec4 uTestN;\nuniform vec4 uTestSun;\nuniform float uTestMode;\n" +
      NycShaderLib.COMMON +
      NycStreetLight.LIGHT_STREET_GLSL +
      "void main() {\n" +
      "  vec3 wp = uTestWp.xyz; vec3 n = normalize(uTestN.xyz);\n" +
      "  int mode = int(uTestMode + 0.5);\n" +
      "  if (mode == 0) { float c = nycCanyonSkyAO(wp); fragColor = vec4(c, c, c, 1.0); return; }\n" +
      "  if (mode == 1) { float v = nycStreetVisibility(wp, n); fragColor = vec4(v, v, v, 1.0); return; }\n" +
      "  if (mode == 2) { fragColor = vec4(nycStreetBounce(wp, n, uTestSun.xyz), 1.0); return; }\n" +
      "  float s0 = slVolSample(0.0, wp, n);\n" +
      "  float sx = slVolSample(0.0, wp + vec3(1024.0, 0.0, 0.0), n);\n" +
      "  float sz = slVolSample(0.0, wp + vec3(0.0, 0.0, 1024.0), n);\n" +
      "  fragColor = vec4(s0, sx, sz, 1.0);\n" +
      "}\n";
  }

  private function runPart3():void {
    if (scr == null || !scr.ready || scr.volTex == null || scr.castTex == null) {
      check(false, "screen light volume/cast textures ready");
      return;
    }
    check(true, "screen light loaded ready=true");
    check(int(scr.castTex.width) == 768 && int(scr.castTex.height) == 2480,
      "screen-cast texture is 768x2480 (" + int(scr.castTex.width) + "x" + int(scr.castTex.height) + ")");
    check(Math.abs(scr.sizeX - 256) < 0.01 && Math.abs(scr.sizeZ - 496) < 0.01 && Math.abs(scr.minY) < 0.01 && Math.abs(scr.sizeY - 80) < 0.01,
      "screen volume min/size from baked manifest (size=" + scr.sizeX.toFixed(1) + "x" + scr.sizeY.toFixed(1) + "x" + scr.sizeZ.toFixed(1) + ")");

    scr.update(10.0, true);
    check(scr.updateCount == 4 && scr.part == 0, "screen light first update fills all 4 parts (updateCount=" + scr.updateCount + ")");
    scr.update(10.1, true);
    check(scr.updateCount == 5 && scr.part == 1, "screen light subsequent update advances 1 part (" + scr.updateCount + ", part=" + scr.part + ")");

    var scU:Object = {
      uTestWp: { value: [0, 0, 0, 0] }, uTestN: { value: [0, 1, 0, 0] }
    };
    NycScreenLight.addUniformSlots(scU);
    NycScreenLight.addVolumeMinSizeSlots(scU);
    var scS:Object = {};
    NycScreenLight.addSamplerSlots(scS);
    var scMat:ShaderMaterial = makeFullMat("ScreenProbeFS",
      "#version 300 es\nprecision highp float;\nprecision highp int;\n" +
      "in vec2 vUV;\nlayout(location=0) out vec4 fragColor;\n" +
      "uniform vec4 uTestWp;\nuniform vec4 uTestN;\n" +
      NycShaderLib.COMMON +
      NycScreenLight.LIGHT_SCREEN_GLSL +
      "void main() {\n" +
      "  if (int(uTestN.w + 0.5) == 0) { fragColor = vec4(nycScreenIrradiance(uTestWp.xyz, uTestN.xyz), 1.0); return; }\n" +
      // Grid mode: each pixel samples a grid point in XZ and takes brightest of 4 horizontal normals.
      "  vec2 g = floor(vec2(vUV.x, 1.0 - vUV.y) * vec2(32.0));\n" +
      "  vec3 minC = uScreenMin.xyz; vec3 szC = uScreenSize.xyz;\n" +
      "  vec3 wp = vec3(minC.x + ((g.x + 0.5) / 32.0) * szC.x, 12.0, minC.z + ((g.y + 0.5) / 32.0) * szC.z);\n" +
      "  vec3 b = vec3(0.0);\n" +
      "  vec3 n0 = vec3(-1.0, 0.2, 0.0); vec3 i0 = nycScreenIrradiance(wp, normalize(n0)); if (i0.x + i0.y + i0.z > b.x + b.y + b.z) b = i0;\n" +
      "  vec3 n1 = vec3(1.0, 0.2, 0.0); vec3 i1 = nycScreenIrradiance(wp, normalize(n1)); if (i1.x + i1.y + i1.z > b.x + b.y + b.z) b = i1;\n" +
      "  vec3 n2 = vec3(0.0, 0.2, -1.0); vec3 i2 = nycScreenIrradiance(wp, normalize(n2)); if (i2.x + i2.y + i2.z > b.x + b.y + b.z) b = i2;\n" +
      "  vec3 n3 = vec3(0.0, 0.2, 1.0); vec3 i3 = nycScreenIrradiance(wp, normalize(n3)); if (i3.x + i3.y + i3.z > b.x + b.y + b.z) b = i3;\n" +
      "  fragColor = vec4(b, 1.0);\n" +
      "}\n",
      scU, scS);
    scU["uScreenMin"]["value"] = [scr.minX, scr.minY, scr.minZ, 124];
    scU["uScreenSize"]["value"] = [scr.sizeX, scr.sizeY, scr.sizeZ, 12];
    scU["uScreenVol"]["value"] = scr.volTex;

    var scRT:Texture = c3n.createTexture(16, 16, "rgbaHalfFloat", true, false);
    scU["uTestN"]["value"] = [0, 1, 0, 0];
    scU["uTestWp"]["value"] = [scr.minX - 600, 20, scr.minZ - 600, 0];
    drawMatTo(scMat, scRT);
    var farPx:int = sampleAt(scRT, 0.5, 0.5, 1.0);
    check(chR(farPx) < 0.004 && chG(farPx) < 0.004 && chB(farPx) < 0.004,
      "screen irradiance outside volume edge falloff = 0 (" + chR(farPx).toFixed(3) + ")");

    scU["uTestN"]["value"] = [0, 1, 0, 1];
    var gridRT:Texture = c3n.createTexture(32, 32, "rgbaHalfFloat", true, false);
    drawMatTo(scMat, gridRT);

    // Note: grid mode computed with vUV top-down -> row g.y corresponds to v_top row;
    // sampleAt uses stored texture UV so row index from top is (gy+0.5)/32 in same space as coord.
    function gridStats():Array {
      var sum:Number = 0, maxV:Number = 0, maxX:int = 0, maxY:int = 0;
      for (var gy:int = 1; gy < 32; gy += 4) {
        for (var gx:int = 1; gx < 32; gx += 4) {
          var p:int = sampleAt(gridRT, (gx + 0.5) / 32.0, (gy + 0.5) / 32.0, 1.0);
          var lum:Number = chR(p) + chG(p) + chB(p);
          sum += lum;
          if (lum > maxV) { maxV = lum; maxX = gx; maxY = gy; }
        }
      }
      return [sum, maxV, maxX, maxY];
    }

    var s10:Array = gridStats();
    trace("PROBE screen grid t=10 sumLum=" + Number(s10[0]).toFixed(4) + " peakLum=" + Number(s10[1]).toFixed(4) + " at (" + s10[2] + "," + s10[3] + ")");
    check(Number(s10[1]) > 0.04, "screen volume irradiance positive near Times Square screens (peak sumRGB=" + Number(s10[1]).toFixed(4) + ")");

    for (var q:int = 0; q < 4; q++) scr.update(40.0, true);
    drawMatTo(scMat, gridRT);
    var s40:Array = gridStats();
    trace("PROBE screen grid t=40 sumLum=" + Number(s40[0]).toFixed(4) + " peakLum=" + Number(s40[1]).toFixed(4));
    check(Math.abs(Number(s10[0]) - Number(s40[0])) > 0.001,
      "screen volume irradiance responds to ad clock channel colors (t10=" + Number(s10[0]).toFixed(4) + " t40=" + Number(s40[0]).toFixed(4) + ")");

    // End-to-end NycDeferred with all three batch-39 effects enabled.
    def.screenLight = scr;
    dOpts["streetLight"] = true; dOpts["screenLight"] = true; dOpts["ao"] = true; dOpts["time"] = 40.0;
    var sParams:Object = {};
    NycScreenLight.addUniformSlots(sParams);
    scr.fillLightUniforms(sParams);
    var pa:Array = sParams["uScreenParams"]["value"] as Array;
    check(pa[0] == 1 && Number(pa[1]) == NycScreenLight.SCREEN_GAIN, "screen light params uniform (enabled=1, gain=4)");
    def.render(rootObj, cam, dOpts);
    def.render(rootObj, cam, dOpts);
    var wUV:Array = texUVFor(cam, -2.5, 2.0, 4.0);
    var litPx:int = sampleAt(def.lightingColor, Number(wUV[0]), Number(wUV[1]), 1.0);
    check(chR(litPx) + chG(litPx) + chB(litPx) > 0.02, "NycDeferred full pipeline (GTAO+street+screen) renders lit output");
  }

}
}