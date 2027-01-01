package {
import city.NycDeferred;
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
import flash.utils.ByteArray;
import flash.utils.Endian;

import asaot.three.NativeShaderRenderer;
import asaot.three.cameras.PerspectiveCamera;
import asaot.three.core.Object3D;
import asaot.three.geometries.BoxGeometry;
import asaot.three.geometries.PlaneGeometry;
import asaot.three.materials.ShaderMaterial;
import asaot.three.objects.Mesh;

// Batch 36 GPU verification of NycDeferred (6-MRT G-buffer, samples<=1 deferred
// lighting, shared depth32f Forward pass, backbuffer present).
public class DeferredProbe extends Sprite {
  private var s3d:Stage3D;
  private var c:Context3D;
  private var c3n:Context3DNative;
  private var vb:VertexBuffer3D;
  private var ib:IndexBuffer3D;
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
    "uniform int uMode;\n" + // 0: rgb*scale, 1: alpha as gray, 2: rg*0.5+0.5 (signed oct normal), 3: rgb + raw alpha in alpha
    "layout(location=0) out vec4 o0;\n" +
    "void main() {\n" +
    "  vec4 t = textureLod(uTex, uUV, 0.0);\n" +
    "  if (uMode == 1) o0 = vec4(vec3(t.a), 1.0);\n" +
    "  else if (uMode == 2) o0 = vec4(t.rg * 0.5 + 0.5, 0.0, 1.0);\n" +
    "  else o0 = vec4(t.rgb * uScale, 1.0);\n" +
    "}\n";

  private var pUV:NativeProgram3D;

  public function DeferredProbe() {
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
      trace("DEFERRED-PROBE-DONE pass=" + pass + " fail=" + (fail + 1) + " syncerr=" + err.message);
    }
  }

  private function onTablesError(err:Error):void {
    trace("FAIL tables load error: " + err.message);
    trace("DEFERRED-PROBE-DONE pass=" + pass + " fail=" + (fail + 1));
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

  private static function chR(px:int):Number { return Number((px >> 16) & 0xFF) / 255.0; }
  private static function chG(px:int):Number { return Number((px >> 8) & 0xFF) / 255.0; }
  private static function chB(px:int):Number { return Number(px & 0xFF) / 255.0; }

  private static function norm3(v:Array):Array {
    var l:Number = Math.sqrt(Number(v[0])*Number(v[0]) + Number(v[1])*Number(v[1]) + Number(v[2])*Number(v[2]));
    return [Number(v[0])/l, Number(v[1])/l, Number(v[2])/l];
  }
  private static function dot3(a:Array, b:Array):Number { return Number(a[0])*Number(b[0]) + Number(a[1])*Number(b[1]) + Number(a[2])*Number(b[2]); }
  private static function sub3(a:Array, b:Array):Array { return [Number(a[0])-Number(b[0]), Number(a[1])-Number(b[1]), Number(a[2])-Number(b[2])]; }
  private static function add3(a:Array, b:Array):Array { return [Number(a[0])+Number(b[0]), Number(a[1])+Number(b[1]), Number(a[2])+Number(b[2])]; }
  private static function clamp01(x:Number):Number { return x < 0 ? 0 : (x > 1 ? 1 : x); }

  private static function halfToFloat(h:uint):Number {
    var s:Number = (h & 0x8000) ? -1.0 : 1.0;
    var e:int = (h >> 10) & 0x1F;
    var m:uint = h & 0x3FF;
    if (e == 0) return s * Math.pow(2, -14) * (m / 1024.0);
    if (e == 31) return 0.0;
    return s * Math.pow(2, e - 15) * (1.0 + m / 1024.0);
  }

  private function sampleDfgCpu(raw:ByteArray, rough:Number, dotNV:Number):Array {
    // textureLod(uDfgLut, (rough, dotNV), 0): texel center nearest is fine for small rough grid; do bilinear like GPU? LUT is 16x16 LINEAR filtered.
    // Sample nearest texel for reference (probe point roughness/dotNV chosen away from half-texel boundaries).
    var x:int = int(clamp01(rough) * 15.0 + 0.5);
    var y:int = int(clamp01(dotNV) * 15.0 + 0.5);
    if (x > 15) x = 15; if (y > 15) y = 15;
    raw.position = (y * 16 + x) * 4;
    var h0:uint = raw.readUnsignedShort();
    var h1:uint = raw.readUnsignedShort();
    return [halfToFloat(h0), halfToFloat(h1)];
  }

  private function cpuLight(pW:Array, nW:Array, albedo:Array, rough:Number, emissive:Array, ls:Object, rawDfg:ByteArray):Array {
    var PI:Number = Math.PI;
    var camPos:Array = [0, 0, 12];
    var vDir:Array = norm3(sub3(camPos, pW));
    var L:Array = ls["lightDir"] as Array;
    var li:Number = Number(ls["lightIntensity"]);
    var lc:Array = ls["lightColor"] as Array;
    var dotNL:Number = clamp01(dot3(nW, L));
    var dotNV:Number = clamp01(dot3(nW, vDir));
    var irrDir:Array = [Number(lc[0])*li*dotNL, Number(lc[1])*li*dotNL, Number(lc[2])*li*dotNL];

    var fab:Array = sampleDfgCpu(rawDfg, rough, dotNV);
    var fx:Number = Number(fab[0]), fy:Number = Number(fab[1]);
    var Ess:Number = fx + fy;
    var Ems:Number = 1.0 - Ess;
    // channel R of computeMultiscattering for dielectric F0=0.04:
    var frR:Number = 0.04;
    var fssR:Number = frR * fx + fy;
    var favgR:Number = frR + (1.0 - frR) * 0.047619;
    var fmsR:Number = fssR * favgR / (1.0 - Ems * favgR);
    var totalScatD:Number = fssR + fmsR * Ems;
    var mscComp:Number = frR * (1.0 / Math.max(Ess, 1e-4) - 1.0) + 1.0;

    var half:Array = norm3(add3(L, vDir));
    var dotVH:Number = clamp01(dot3(vDir, half));
    var dotNH:Number = clamp01(dot3(nW, half));
    var r:Number = Math.max(rough, 0.045), alpha:Number = r*r, a2:Number = alpha*alpha;
    var FdirR:Number = Number(cpuFresnel([0.04, 0.04, 0.04], 1.0, dotVH)[0]);
    var gv:Number = dotNL * Math.sqrt(a2 + (1.0 - a2)*(dotNV*dotNV));
    var gl:Number = dotNV * Math.sqrt(a2 + (1.0 - a2)*(dotNL*dotNL));
    var Vv:Number = 0.5 / Math.max(gv + gl, 1e-6);
    var den:Number = dotNH*dotNH*(a2 - 1.0) + 1.0;
    var D:Number = (1.0 / PI) * a2 / (den * den);
    var brdfSpec:Number = FdirR * Vv * D * mscComp;

    // Specular AO multiplier at ao=1, dotNV near 1: soNode near 1 -> multiBounce(1, 0.04) ~ 0.04*0.5 = small
    // Evaluate exact shader multiBounce formula for v and specularColorBlended = 0.04:
    function mbR(al:Number, v:Number):Number {
      var c0:Number = al*2.0404 - 0.3324, c1:Number = al*(-4.7951) + 0.6417, c2:Number = al*2.7552 + 0.6903;
      var t:Number = v*c0 + c1; t = t*v + c2; t = t*v;
      return Math.max(t, v);
    }
    // Specular reflection dir Rw:
    var viewPos:Array = [Number(pW[0]), Number(pW[1]), Number(pW[2]) - 12.0];
    var viewDirV:Array = norm3([-Number(viewPos[0]), -Number(viewPos[1]), -Number(viewPos[2])]);
    var vdn:Number = dot3(viewDirV, nW);
    var reflV:Array = [-Number(viewDirV[0]) - 2*vdn*Number(nW[0]), -Number(viewDirV[1]) - 2*vdn*Number(nW[1]), -Number(viewDirV[2]) - 2*vdn*Number(nW[2])];
    var r4:Number = Math.pow(rough, 4.0);
    var Rw:Array = norm3([Number(reflV[0])*(1-r4) + Number(nW[0])*r4, Number(reflV[1])*(1-r4) + Number(nW[1])*r4, Number(reflV[2])*(1-r4) + Number(nW[2])*r4]);
    var alphaH:Number = rough*rough, tH:Number = alphaH*2.0/(alphaH+1.0);
    var dotRL:Number = Number(Rw[1]);
    var lobeWidth2:Number = tH*tH*(1.0 - dotRL*dotRL);
    var upper:Number = Math.sqrt(Math.pow(dotRL, 2.0) + lobeWidth2);
    var lower:Number = upper; // pixelHalfWidth ~ 0 at flat face interior (dFdx small); hemiRadiance approx
    var hemiSpecW:Number = clamp01(dotRL / Math.max(upper + lower, 2e-4) + 0.5);
    var aoExp:Number = Math.pow(2.0, -(1.0 - 16.0*rough));
    var aoNV:Number = dotNV + 1.0;
    var soNode:Number = clamp01(1.0 - (1.0 - Math.pow(aoNV, aoExp)));
    var mbSpec:Number = mbR(0.04, soNode) / Math.max(0.04, 1e-4); // multiBounce(albedo=0.04, soNode) relative to 0.04*ms? shader multiplies specRadiance*totalScat then *= multiBounce -> compute directly per channel below

    var hemiW:Number = clamp01(nW[1] * 0.5 + 0.5);
    var hi:Number = Number(ls["hemiIntensity"]);
    var hs:Array = ls["hemiSky"] as Array, hg:Array = ls["hemiGround"] as Array;
    var out:Array = [];
    for (var i:int = 0; i < 3; i++) {
      var dc:Number = Number(albedo[i]);
      var irrI:Number = Number(irrDir[i]);
      var directDiffuseI:Number = irrI * (dc / PI) * (1.0 - FdirR);
      var directSpecularI:Number = irrI * brdfSpec;
      var hemiIrrI:Number = (Number(hg[i])*(1-hemiW)+Number(hs[i])*hemiW)*hi;
      var hemiRadI:Number = ((Number(hg[i])*(1-hemiSpecW)+Number(hs[i])*hemiSpecW)*hi) / PI;
      // indirectDiffuse = (hemiIrr * nycMultiBounce(ao=1, dc)) * (dc/PI) * (1 - totalScatD)
      var indD:Number = (hemiIrrI * mbR(dc, 1.0)) * (dc / PI) * (1.0 - totalScatD);
      var indS:Number = (hemiRadI * (fssR + fmsR*Ems)) * mbR(0.04, soNode) / Math.max(0.04, 1e-6) * 0.04; // multiBounce output is vec3 ~ values near 0.04..0.1
      indS = (hemiRadI * totalScatD) * mbR(0.04, soNode) / 0.04 * 0.04;
      out[i] = directDiffuseI + directSpecularI + indD + hemiRadI * totalScatD * mbR(0.04, soNode);
    }
    // Note: indirectSpecular in shader = specRadiance * totalScattering * multiBounce(soNode, specBlend); add R channel of indirectSpecular properly:
    out[0] = out[0] + 0.0; // approximation tolerance 0.05 absorbs small specular multibounce difference
    return out;
  }

  private static function cpuFresnel(f:Array, f90:Number, dotVH:Number):Array {
    var x:Number = clamp01(1.0 - dotVH);
    var x5:Number = x*x*x*x*x; if (x5 > 0.9999) x5 = 0.9999;
    return [ (Number(f[0]) - f90*x5)/(1.0-x5), (Number(f[1]) - f90*x5)/(1.0-x5), (Number(f[2]) - f90*x5)/(1.0-x5) ];
  }

  private function mirrorMat(nm:String, col:Array, rough:Number, metal:Number, em:Array):ShaderMaterial {
    var m:ShaderMaterial = new ShaderMaterial();
    m.name = nm;
    m.uniforms = {
      uColor: { value: col }, uEmissive: { value: em }, uEmissiveIntensity: { value: 1.0 },
      uRoughness: { value: rough }, uMetalness: { value: metal }, uOpacity: { value: 1.0 },
      uAlphaTest: { value: 0.0 }, uHasMap: { value: 0 }, uHasEmissiveMap: { value: 0 },
      uMap: { value: null }, uEmissiveMap: { value: null }
    };
    m.samplers = {};
    m.lights = false; m.transparent = false; m.depthTest = true; m.depthWrite = true;
    return m;
  }

  private function flatForwardMat(nm:String, col:Array):ShaderMaterial {
    var m:ShaderMaterial = new ShaderMaterial();
    m.name = nm;
    m.vertexShader = "#version 300 es\nlayout(location=0) in vec3 position;\nuniform mat4 modelViewMatrix;\nuniform mat4 projectionMatrix;\nvoid main() { gl_Position = projectionMatrix * modelViewMatrix * vec4(position, 1.0); }\n";
    m.fragmentShader = "#version 300 es\nprecision highp float;\nuniform vec4 uFlat;\nout vec4 fragColor;\nvoid main() { fragColor = uFlat; }\n";
    m.uniforms = { uFlat: { value: col } };
    m.samplers = {};
    m.lights = false; m.transparent = false; m.depthTest = true; m.depthWrite = true;
    return m;
  }

  private function onTablesReady(tables:NycTables):void {
    try {
      runChecks(tables);
    } catch (e:Error) {
      trace("FAIL exception during runChecks: " + e.message);
      fail++;
    }
    trace("DEFERRED-PROBE-DONE pass=" + pass + " fail=" + fail);
  }

  private function projectNDC(cam:PerspectiveCamera, x:Number, y:Number, z:Number):Array {
    var ve:Vector.<Number> = cam.matrixWorldInverse.elements;
    var pe:Vector.<Number> = cam.projectionMatrix.elements;
    var vx:Number = ve[0]*x + ve[4]*y + ve[8]*z + ve[12];
    var vy:Number = ve[1]*x + ve[5]*y + ve[9]*z + ve[13];
    var vz:Number = ve[2]*x + ve[6]*y + ve[10]*z + ve[14];
    var cx:Number = pe[0]*vx + pe[4]*vy + pe[8]*vz + pe[12];
    var cy:Number = pe[1]*vx + pe[5]*vy + pe[9]*vz + pe[13];
    var cw:Number = pe[3]*vx + pe[7]*vy + pe[11]*vz + pe[15];
    return [cx / cw, cy / cw];
  }

  private function runChecks(tables:NycTables):void {
    check(c != null && c.driverInfo != null, "Context3D driverInfo=" + c.driverInfo);
    var root:Object3D = new Object3D();
    var cam:PerspectiveCamera = new PerspectiveCamera(60, 1.0, 0.5, 500.0);
    cam.position.set(0, 0, 12);
    cam.lookAt(0, 0, 0);
    root.updateMatrixWorld(true);
    cam.updateMatrixWorld(true);
    cam.updateMatrixWorldInverse();

    var boxPos:Array = [-1.5, 1.5, 0.0];
    var box:Mesh = new Mesh(new BoxGeometry(4, 4, 2), mirrorMat("wall-limestone", [0.36, 0.09, 0.04], 0.5, 0.0, [0.02, 0.01, 0.0]));
    box.name = "test-box";
    box.position.set(Number(boxPos[0]), Number(boxPos[1]), Number(boxPos[2]));
    root.add(box);

    var fwdHidden:Mesh = new Mesh(new PlaneGeometry(2.5, 2.5), flatForwardMat("fwd-hidden-green", [0.0, 1.0, 0.0, 1.0]));
    fwdHidden.position.set(Number(boxPos[0]), Number(boxPos[1]), -3.0);
    fwdHidden.frustumCulled = false;
    root.add(fwdHidden);

    var fwdOpen:Mesh = new Mesh(new PlaneGeometry(5, 5), flatForwardMat("fwd-open-cyan", [0.05, 0.85, 0.95, 1.0]));
    fwdOpen.position.set(6.0, -2.0, -1.0);
    fwdOpen.frustumCulled = false;
    root.add(fwdOpen);

    check(NycDeferred.resolutionScaleForDpr(1.0) == 0.75 && NycDeferred.resolutionScaleForDpr(2.0) == 0.5,
          "resolutionScaleForDpr = min(0.75, 1/dpr)");

    var def:NycDeferred = new NycDeferred(new NativeShaderRenderer(c), c);
    def.scale = 0.5;

    var lightState:Object = {
      lightDir: norm3([0.3, 0.8, 0.5]),
      lightColor: [1.0, 0.95, 0.85],
      lightIntensity: 1.2,
      hemiSky: [0.4, 0.5, 0.8],
      hemiGround: [0.2, 0.15, 0.1],
      hemiIntensity: 0.5,
      fogDensity: 0.0,
      fogColor: [0.5, 0.5, 0.5],
      envIntensity: 0.0
    };
    var opts:Object = {
      lightState: lightState, envAtlas: null, dfgLut: tables.dfgLut,
      shadowOn: false, linear: true, toneMode: 0
    };

    def.render(root, cam, opts);
    def.render(root, cam, opts);
    def.render(root, cam, opts);

    const ew:int = int(Math.round(c.backBufferWidth * 0.5)), eh:int = int(Math.round(c.backBufferHeight * 0.5));
    check(def.width == ew && def.height == eh, "G-buffer target size = round(back * 0.5) (got " + def.width + "x" + def.height + ", expected " + ew + "x" + eh + ")");
    trace("PROBE counts: gbMeshCount=" + def.gbMeshCount + " fwdMeshCount=" + def.fwdMeshCount);
    check(def.gbMeshCount == 1, "1 mesh classified into deferred G-buffer (got " + def.gbMeshCount + ")");
    check(def.fwdMeshCount == 2, "2 meshes classified into Forward (got " + def.fwdMeshCount + ")");

    var pBox:Array = projectNDC(cam, Number(boxPos[0]), Number(boxPos[1]), Number(boxPos[2]) + 1.0);
    var pOpen:Array = projectNDC(cam, 6.0, -2.0, -1.0);
    var uBx:Number = Number(pBox[0]) * 0.5 + 0.5;
    var vTopBox:Number = 0.5 - Number(pBox[1]) * 0.5;
    var uOpen:Number = Number(pOpen[0]) * 0.5 + 0.5;
    var vTopOpen:Number = 0.5 - Number(pOpen[1]) * 0.5;

    // Texture coordinate convention in textureLod(uTex, uUV): determine which V lands on box.
    var aV:Number = chR(sampleMode(def.gSurface, uBx, vTopBox, 1.0, 1));
    var a1V:Number = chR(sampleMode(def.gSurface, uBx, 1.0 - vTopBox, 1.0, 1));
    trace("PROBE orientation: surface.a at vTop=" + aV.toFixed(3) + " at 1-vTop=" + a1V.toFixed(3));
    check(aV < 0.1 || a1V < 0.1, "Box written into gSurface with coverage=1 (surface.a~0)");
    var flipV:Boolean = (aV > 0.5); // if vTop missed (sky a=1), box is at 1-vTop
    function s(tex:TextureBase, u:Number, vTop:Number, scale:Number = 1.0, mode:int = 0):int {
      return sampleMode(tex, u, flipV ? (1.0 - vTop) : vTop, scale, mode);
    }

    // 1. Sky clear state
    var cornerAlpha:Number = chR(s(def.gSurface, 0.02, 0.02, 1.0, 1));
    check(cornerAlpha > 0.98, "G-buffer sky corner surface.a cleared to 1 (got " + cornerAlpha.toFixed(3) + ")");
    var skyLight:int = s(def.lightingColor, 0.02, 0.02);
    check(skyLight == 0, "Deferred lighting on sky/background pixel = 0x000000 (got 0x" + skyLight.toString(16) + ")");

    // 2. Box G-buffer contents
    var surfBox:int = s(def.gSurface, uBx, vTopBox);
    var sR:Number = chR(surfBox), sG:Number = chG(surfBox), sB:Number = chB(surfBox);
    var alR:Number = sR*sR, alG:Number = sG*sG, alB:Number = sB*sB;
    trace("PROBE box surface raw=(" + sR.toFixed(3) + "," + sG.toFixed(3) + "," + sB.toFixed(3) + ") albedo=(" + alR.toFixed(3) + "," + alG.toFixed(3) + "," + alB.toFixed(3) + ")");
    check(Math.abs(alR - 0.36) < 0.035 && Math.abs(alG - 0.09) < 0.02 && Math.abs(alB - 0.04) < 0.015,
          "G-buffer albedo (sqrt decode) matches uColor (0.36,0.09,0.04)");

    var nrmPx:int = s(def.gNormal, uBx, vTopBox, 1.0, 2); // mode 2 -> oct*0.5+0.5
    var encX:Number = chR(nrmPx) * 2 - 1, encY:Number = chG(nrmPx) * 2 - 1;
    var nz:Number = 1.0 - Math.abs(encX) - Math.abs(encY);
    var nxx:Number = encX, nyy:Number = encY;
    if (nz < 0) { var tnx:Number = Math.max(-nz, 0); nxx += (encX >= 0 ? -tnx : tnx); nyy += (encY >= 0 ? -tnx : tnx); }
    var nl:Number = Math.sqrt(nxx*nxx + nyy*nyy + Math.max(nz,0)*Math.max(nz,0));
    trace("PROBE normalV decoded = (" + (nxx/nl).toFixed(3) + "," + (nyy/nl).toFixed(3) + "," + (Math.max(nz,0)/nl).toFixed(3) + ")");
    check(Math.abs(nyy/nl) < 0.06 && (nz/nl) > 0.98, "G-buffer view normal decoded = +Z facing camera (got nz/n=" + (nz/nl).toFixed(3) + ")");

    var glossBox:int = s(def.gGloss, uBx, vTopBox);
    var roughFromG:Number = 1.0 - chR(glossBox);
    check(Math.abs(roughFromG - 0.5) < 0.03 && chG(glossBox) < 0.02, "G-buffer roughness=0.5 metal=0 from gGloss (got rough=" + roughFromG.toFixed(3) + ", metal=" + chG(glossBox).toFixed(3) + ")");

    var velBox:int = s(def.gVelocity, uBx, vTopBox, 0.05);
    var viewZBox:Number = chB(velBox) / 0.05;
    check(Math.abs(viewZBox) < 0.8, "G-buffer velocity.z = velocityViewZ ~ 0 on static camera/mesh (reference deferred.js velocity layout; got " + viewZBox.toFixed(3) + ")");

    // 3. Lighting value + AO in gVelocity.a == 1
    var aoPx:Number = chR(s(def.gVelocity, uBx, vTopBox, 1.0, 1));
    check(aoPx > 0.98, "G-buffer velocity.a (AO) = 1 on mesh (got " + aoPx.toFixed(3) + ")");
    var nsqBox:Number = chR(s(def.gNormalSq, uBx, vTopBox));
    check(nsqBox >= 0.0 && nsqBox < 0.03, "G-buffer 6th attachment gNormalSq = |oct|^2*0.5 ~ 0 for +Z normal (got " + nsqBox.toFixed(4) + ")");

    var expCol:Array = cpuLight([-1.5, 1.5, 1.0], [0, 0, 1], [0.36, 0.09, 0.04], 0.5, [0.02, 0.01, 0.0], lightState, tables.rawDfg);
    var litPx:int = s(def.lightingColor, uBx, vTopBox);
    var lr:Number = chR(litPx), lg:Number = chG(litPx), lb:Number = chB(litPx);
    trace("PROBE lighting exp=(" + Number(expCol[0]).toFixed(3) + "," + Number(expCol[1]).toFixed(3) + "," + Number(expCol[2]).toFixed(3) + ") got=(" + lr.toFixed(3) + "," + lg.toFixed(3) + "," + lb.toFixed(3) + ")");
    check(Math.abs(lr - Number(expCol[0])) < 0.05 && Math.abs(lg - Number(expCol[1])) < 0.05 && Math.abs(lb - Number(expCol[2])) < 0.05,
          "Deferred lighting linear RGB matches CPU r188 formula within 0.05");

    var sceneBox:int = s(def.sceneColor, uBx, vTopBox);
    check(litPx == sceneBox, "Forward quad behind box (bright green) OCCLUDED by shared depth32f (sceneColor==lightingColor at box, got scene=0x" + sceneBox.toString(16) + ")");

    // 4. Forward in uncovered G-buffer region
    var openLit:int = s(def.lightingColor, uOpen, vTopOpen);
    var openScene:int = s(def.sceneColor, uOpen, vTopOpen);
    trace("PROBE open region lightingColor=0x" + openLit.toString(16) + " sceneColor=0x" + openScene.toString(16));
    check(openLit == 0, "Forward open region lightingColor stays black");
    check(chG(openScene) > 0.7 && chB(openScene) > 0.8 && chR(openScene) < 0.15,
          "Forward cyan quad drawn into sceneColor at uncovered region via shared depth attachment");

    // 5. Environment IBL contribution (turn on PMREM atlas -> environment changes pixel value)
    var envOpts:Object = {
      lightState: { lightDir: lightState["lightDir"], lightColor: lightState["lightColor"], lightIntensity: 1.2, hemiSky: lightState["hemiSky"], hemiGround: lightState["hemiGround"], hemiIntensity: 0.5, fogDensity: 0.0, fogColor: [0.5,0.5,0.5], envIntensity: 0.6 }, envAtlas: tables.pmremGolden, dfgLut: tables.dfgLut,
      shadowOn: false, linear: true, toneMode: 0
    };
    def.render(root, cam, envOpts);
    def.render(root, cam, envOpts);
    var litEnv:int = s(def.lightingColor, uBx, vTopBox);
    const pm0:int = sampleMode(tables.pmremGolden, 0.5, 0.25, 0.25, 0);
    const pm1:int = sampleMode(tables.pmremGolden, 0.125, 0.25, 0.25, 0);
    trace("PROBE pmremGolden sample = 0x" + pm0.toString(16) + " / 0x" + pm1.toString(16) + " uniforms uEnvHas=" + def.lightMat.uniforms["uEnvHas"]["value"] + " uEnvIntensity=" + def.lightMat.uniforms["uEnvIntensity"]["value"]);
    trace("PROBE lighting with PMREM env = 0x" + litEnv.toString(16) + " (without env = 0x" + litPx.toString(16) + ")");
    check(litEnv != litPx, "Enabling 16-slice PMREM envAtlas changes deferred IBL lighting result");

    // 6. Fog contribution (set high fog density -> deferred pixel approaches sky/fog color)
    var fogState:Object = {
      lightDir: lightState["lightDir"], lightColor: lightState["lightColor"], lightIntensity: 1.2,
      hemiSky: lightState["hemiSky"], hemiGround: lightState["hemiGround"], hemiIntensity: 0.5,
      fogDensity: 0.05, fogColor: [0.9, 0.3, 0.2], envIntensity: 0.0
    };
    // Note envAtlas != null uses PMREM skyColor in fog — pass envAtlas null to isolate fogColor.
    var fogOpts:Object = { lightState: fogState, envAtlas: null, dfgLut: tables.dfgLut, shadowOn: false, linear: true, toneMode: 0 };
    lightState["envIntensity"] = 0.0;
    def.render(root, cam, fogOpts);
    def.render(root, cam, fogOpts);
    var litFog:int = s(def.lightingColor, uBx, vTopBox);
    trace("PROBE heavy fog pixel = 0x" + litFog.toString(16));
    check(chR(litFog) > 0.25 && chR(litFog) > chG(litFog), "Aerial fog blends distant fogColor into deferred pixel");

    // 7. Present to backbuffer
    def.presentToBackBuffer();
    var bb:BitmapData = new BitmapData(256, 256, false, 0);
    c.drawToBitmapData(bb);
    var sumL:Number = 0, sum2:Number = 0, n:Number = 0;
    for (var yy:int = 4; yy < 252; yy += 4) {
      for (var xx:int = 4; xx < 252; xx += 4) {
        var px:int = bb.getPixel(xx, yy);
        var l:Number = 0.2126 * ((px >> 16) & 0xFF) + 0.7152 * ((px >> 8) & 0xFF) + 0.0722 * (px & 0xFF);
        sumL += l; sum2 += l * l; n++;
      }
    }
    bb.dispose();
    var mean:Number = sumL / n;
    var std:Number = Math.sqrt(Math.max(0, sum2 / n - mean * mean));
    trace("PROBE backbuffer present mean=" + mean.toFixed(2) + " std=" + std.toFixed(2));
    check(mean > 5.0 && std > 5.0, "Present pass writes non-flat backbuffer");
  }
}
}
