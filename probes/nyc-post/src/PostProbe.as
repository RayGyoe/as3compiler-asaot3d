package {
import city.NycDeferred;
import city.NycPost;
import city.NycSky;
import city.NycTables;
import city.NycShaderLib;
import city.LightPresets;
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

import asaot.three.NativeShaderRenderer;
import asaot.three.cameras.PerspectiveCamera;
import asaot.three.core.BufferAttribute;
import asaot.three.core.BufferGeometry;
import asaot.three.core.Object3D;
import asaot.three.geometries.BoxGeometry;
import asaot.three.math.Matrix4;
import asaot.three.materials.Material;
import asaot.three.materials.ShaderMaterial;
import asaot.three.objects.Mesh;

// Batch 37 GPU verification: physical SkyMesh + cloud noise, preset PMREM blend,
// NycPost metered auto-exposure / LOOKS transitions / Bloom / AgX + sRGB / FSR1
// (EASU + RCAS full-resolution output), and NycDeferred end-to-end post chain.
public class PostProbe extends Sprite {
  private var s3d:Stage3D;
  private var c:Context3D;
  private var c3n:Context3DNative;
  private var nr:NativeShaderRenderer;
  private var camDefault:PerspectiveCamera;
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
    "layout(location=0) out vec4 o0;\n" +
    "void main() { o0 = vec4(textureLod(uTex, uUV, 0.0).rgb * uScale, 1.0); }\n";

  private var pSample:NativeProgram3D;

  public function PostProbe() {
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
    check(pSample != null && pSample.ok, "post probe readback program compiles: " + (pSample != null ? pSample.infoLog : "null"));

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
    trace("POST-PROBE-DONE pass=" + pass + " fail=" + (fail + 1));
  }

  private function onBaseTables(inst:NycTables):void {
    try {
      NycTables.loadPresetEnvs(c3n, ProbePaths.BASE_URL, inst, onAllTables, onErr);
    } catch (err:Error) {
      failSync("loadPresetEnvs exception: " + err.message);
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

  // Fullscreen draw with a ShaderMaterial through NativeShaderRenderer (same path as NycPost).
  private function drawMatTo(mat:ShaderMaterial, rt:Texture, w:int, h:int, fsMesh:Mesh):void {
    if (rt != null) {
      c3n.setRenderTargets([rt], null, 0);
    } else {
      c3n.setBackBuffer();
    }
    c.clear(0, 0, 0, 1);
    c.setDepthTest(false, "always");
    c.setCulling("none");
    c.setBlendFactors("one", "zero");
    nr.setDrawCamera(camDefault);
    nr.drawNative(fsMesh, mat);
  }

  private function sampleAt(tex:Texture, u:Number, v:Number, scale:Number):int {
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
    c3n.bindTexture(pSample, "uTex", tex);
    c3n.drawTriangles(pSample, ib, 0, 1);
    var bb:BitmapData = new BitmapData(320, 180, false, 0);
    c.drawToBitmapData(bb);
    var px:int = bb.getPixel(160, 90);
    bb.dispose();
    return px;
  }

  private static function chR(px:int):Number { return Number((px >> 16) & 0xFF) / 255.0; }
  private static function chG(px:int):Number { return Number((px >> 8) & 0xFF) / 255.0; }
  private static function chB(px:int):Number { return Number(px & 0xFF) / 255.0; }
  private static function lumaByte(px:int):Number { return 0.2126 * ((px >> 16) & 0xFF) + 0.7152 * ((px >> 8) & 0xFF) + 0.0722 * (px & 0xFF); }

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

  private function fillUniformTex(tex:Texture, r:Number, g:Number, b:Number, fsMesh:Mesh):void {
    var fm:ShaderMaterial = makeFullMat("FillUniform",
      "#version 300 es\nprecision highp float;\nout vec4 fragColor;\nuniform vec3 uCol;\nvoid main() { fragColor = vec4(uCol, 1.0); }\n",
      { uCol: { value: [r, g, b] } }, {});
    drawMatTo(fm, tex, int(tex.width), int(tex.height), fsMesh);
  }

  private function onAllTables(tables:NycTables):void {
    try {
      runAll(tables);
    } catch (err:Error) {
      failSync("runAll exception: " + err.message + " stack=" + err.getStackTrace());
    }
  }

  private function runAll(tables:NycTables):void {
    // 1. Preset PMREM atlases loaded + distinct from golden
    check(tables.presetAtlas(0) == tables.pmremGolden && tables.presetAtlas(1) != null &&
          tables.presetAtlas(2) != null && tables.presetAtlas(3) != null,
          "all 4 preset PMREM atlases loaded (golden/midday/twilight/midnight)");
    check(tables.presetAtlas(1) != tables.presetAtlas(0), "presetAtlas(1) is distinct texture instance from golden");

    // 2. CPU cloud noise: tileable with period 32 and non-constant
    var n1:Number = NycSky.cloudNoiseVal(3.25, 7.5);
    var nTile:Number = NycSky.cloudNoiseVal(35.25, 39.5);
    var nOther:Number = NycSky.cloudNoiseVal(3.25, 8.5);
    check(Math.abs(n1 - nTile) < 1e-6 && Math.abs(n1 - nOther) > 1e-4 && Math.abs(n1) <= 1.6,
          "cloud noise tiles with period 32 and is non-constant (n=" + n1.toFixed(4) + ")");

    // 3. Physical SkyMesh renders non-flat linear HDR sky (day blue-ish / brighter than night)
    var sky:NycSky = new NycSky(c, c3n);
    check(sky.built && sky.noiseTex != null, "NycSky cloud noise 512^2 R8 texture + Sky material built");
    var skyRT:Texture = c3n.createTexture(128, 128, "rgbaHalfFloat", true, false);
    var whiteRT:Texture = c3n.createTexture(8, 8, "rgbaHalfFloat", true, false);

    var gDay:BufferGeometry = new BufferGeometry();
    gDay.setAttribute("position", new BufferAttribute(V([-1, 3, 0, -1, -1, 0, 3, -1, 0]), 3));
    gDay.setIndex(new BufferAttribute(V([0, 1, 2]), 1));
    var fsMesh:Mesh = new Mesh(gDay, null);
    fsMesh.frustumCulled = false;

    fillUniformTex(whiteRT, 1, 1, 1, fsMesh); // fake all-background depth=1.0
    var lsDay:Object = LightPresets.presetState(0, null);
    // camera looking toward horizon/up so center pixels see direction.y > 0
    var skyCam:PerspectiveCamera = new PerspectiveCamera(60, 1.0, 0.1, 100);
    skyCam.position.set(0, 5, 0);
    skyCam.lookAt(0, 11, -10);
    skyCam.updateMatrixWorld(true);
    var mInv:Matrix4 = new Matrix4();
    mInv.copy(skyCam.projectionMatrix).invert();
    var projInvM:Vector.<Number> = mInv.elements;
    var p5Real:Number = skyCam.projectionMatrix.elements[5];
    sky.fillUniforms(whiteRT, skyCam.matrixWorld.elements, projInvM, p5Real, 128, 0.0, lsDay);
    drawMatTo(sky.material, skyRT, 128, 128, fsMesh);

    var sDayA:int = sampleAt(skyRT, 0.5, 0.2, 1.0);
    var sDayB:int = sampleAt(skyRT, 0.5, 0.45, 1.0);
    trace("PROBE sky day pxA=0x" + sDayA.toString(16) + " pxB=0x" + sDayB.toString(16));
    check(skyRT != null && lumaByte(sDayA) > 2.0, "SkyMesh renders non-black linear HDR daylight sky (lumaByte=" + lumaByte(sDayA).toFixed(2) + ")");

    var lsNight:Object = LightPresets.presetState(3, null);
    sky.fillUniforms(whiteRT, skyCam.matrixWorld.elements, projInvM, p5Real, 128, 0.0, lsNight);
    drawMatTo(sky.material, skyRT, 128, 128, fsMesh);
    var sNight:int = sampleAt(skyRT, 0.5, 0.2, 1.0);
    trace("PROBE sky night px=0x" + sNight.toString(16));
    check(lumaByte(sNight) < lumaByte(sDayA) - 3.0, "midnight sky (glow only) darker than daytime sky");

    // 4. PMREM A/B blend helper: blend=0 returns A, blend=1 returns B
    var fsBlend:String = "#version 300 es\nprecision highp float;\nuniform sampler2D uA;\nuniform sampler2D uB;\nuniform float uBlend;\nuniform float uRough;\nlayout(location=0) out vec4 o0;\n" +
      NycShaderLib.COMMON + "\n" + NycShaderLib.PMREM_ATLAS + "\n" + NycShaderLib.AERIAL_FOG + "\n" +
      "void main() { vec3 r = nycPmremBlend(uA, uB, uBlend, normalize(vec3(0.4, 0.35, 0.85)), uRough); o0 = vec4(r, 1.0); }";
    var blendMat:ShaderMaterial = makeFullMat("BlendTest", fsBlend,
      { uA: { value: null }, uB: { value: null }, uBlend: { value: 0 }, uRough: { value: 0.6 } },
      { uA: "clamp/nearest/none", uB: "clamp/nearest/none" });
    blendMat.uniforms["uA"]["value"] = tables.presetAtlas(0);
    blendMat.uniforms["uB"]["value"] = tables.presetAtlas(1);
    var rt64:Texture = c3n.createTexture(16, 16, "rgbaHalfFloat", true, false);
    blendMat.uniforms["uBlend"]["value"] = 0;
    drawMatTo(blendMat, rt64, 16, 16, fsMesh);
    var b0:int = sampleAt(rt64, 0.5, 0.5, 1.0);
    blendMat.uniforms["uBlend"]["value"] = 1;
    drawMatTo(blendMat, rt64, 16, 16, fsMesh);
    var b1:int = sampleAt(rt64, 0.5, 0.5, 1.0);
    blendMat.uniforms["uB"]["value"] = tables.presetAtlas(0);
    blendMat.uniforms["uBlend"]["value"] = 0;
    drawMatTo(blendMat, rt64, 16, 16, fsMesh);
    var bAA:int = sampleAt(rt64, 0.5, 0.5, 1.0);
    trace("PROBE pmrem blend b0=0x" + b0.toString(16) + " b1=0x" + b1.toString(16) + " bAA=0x" + bAA.toString(16));
    check(Math.abs(chR(b0) - chR(bAA)) < 0.02 && Math.abs(chG(b0) - chG(bAA)) < 0.02,
          "nycPmremBlend(envBlend=0) ignores envB and returns envA");
    check(b0 != b1 || Math.abs(chB(b0) - chB(b1)) >= 0.02,
          "golden vs midday PMREM radiance differ (blend=1 produces distinct result)");

    // 5. NycPost: LOOKS table & exact transition math
    var post:NycPost = new NycPost(nr, c);
    post.applyPreset(0);
    var exp0:Number = post.lookExposure;
    var trStart:Number = getTimer();
    post.transitionTo(1, 2.0);
    post.update(0.016, trStart + 1000.0);
    check(Math.abs(post.lookExposure - 0.73) < 0.03, "LOOKS transition golden->midday midpoint exposure ~0.73 (got " + post.lookExposure.toFixed(4) + ")");
    post.applyPreset(3);
    check(post.lookThreshold == 1.0 && post.lookKey == 0.028 && NycPost.LOOKS.length == 4, "LOOKS midnight preset values match reference");

    // Adaptation schedule: settle 3 -> adaptation sequence 0, 1, 1, then in (0,1)
    post.applyPreset(0);
    post.update(0.1);
    var ad0:Number = post.adaptation;
    post.update(0.1);
    var ad1:Number = post.adaptation;
    post.update(0.1);
    var ad2:Number = post.adaptation;
    post.update(0.1);
    var ad3:Number = post.adaptation;
    trace("PROBE adaptation seq=" + ad0.toFixed(2) + "," + ad1.toFixed(2) + "," + ad2.toFixed(2) + "," + ad3.toFixed(3));
    check(ad0 == 0.0 && ad1 == 1.0 && ad2 == 1.0 && ad3 > 0.0 && ad3 < 1.0, "auto-exposure adaptation schedule matches reference settling logic");

    // 6. GPU meter convergence: bright scene -> adapted drops toward min; dark scene -> adapted rises
    var in64:Texture = c3n.createTexture(64, 64, "rgbaHalfFloat", true, false);
    post.applyPreset(0);
    fillUniformTex(in64, 10.0, 10.0, 10.0, fsMesh);
    for (var bi:int = 0; bi < 36; bi++) post.stepMeter(fsMesh, in64, 1.0);
    var mBright:int = sampleAt(post.meterTexture, 0.5, 0.5, 0.4);
    var mbVal:Number = chR(mBright) / 0.4;

    post.applyPreset(0);
    fillUniformTex(in64, 0.001, 0.001, 0.001, fsMesh);
    for (var di:int = 0; di < 36; di++) post.stepMeter(fsMesh, in64, 1.0);
    var mDark:int = sampleAt(post.meterTexture, 0.5, 0.5, 0.4);
    var mdVal:Number = chR(mDark) / 0.4;
    trace("PROBE meter adapted bright=" + mbVal.toFixed(3) + " dark=" + mdVal.toFixed(3));
    check(mbVal >= 0.59 && mbVal < 0.9 && mdVal > 1.4 && mdVal <= 1.81,
          "metered auto-exposure converges bright->min bound and dark->max bound (" + mbVal.toFixed(3) + " / " + mdVal.toFixed(3) + ")");

    // 7. Bloom high-pass threshold selectivity + blur energy spread
    var hp:ShaderMaterial = post.highPassMat;
    post.applyPreset(0);
    hp.uniforms["uExposure"]["value"] = 1.0;
    hp.uniforms["uBalance"]["value"] = [1, 1, 1];
    hp.uniforms["uThreshold"]["value"] = 1.2;
    hp.uniforms["uSmoothWidth"]["value"] = 0.3;
    hp.uniforms["uMeterTex"]["value"] = post.meterTexture;
    var hpDark:Texture = c3n.createTexture(16, 16, "rgbaHalfFloat", true, false);
    fillUniformTex(in64, 0.5, 0.5, 0.5, fsMesh); // below threshold 1.2 even after exposure
    hp.uniforms["uSceneColor"]["value"] = in64;
    drawMatTo(hp, hpDark, 16, 16, fsMesh);
    var hpDimPx:int = sampleAt(hpDark, 0.5, 0.5, 1.0);

    fillUniformTex(in64, 30.0, 30.0, 30.0, fsMesh);
    hp.uniforms["uSceneColor"]["value"] = in64;
    drawMatTo(hp, hpDark, 16, 16, fsMesh);
    var hpLitPx:int = sampleAt(hpDark, 0.5, 0.5, 1.0);
    trace("PROBE bloom highpass below=" + lumaByte(hpDimPx).toFixed(1) + " above=" + lumaByte(hpLitPx).toFixed(1));
    check(lumaByte(hpDimPx) < 2.0 && lumaByte(hpLitPx) > 40.0, "Bloom high-pass rejects below-threshold HDR and passes bright highlights");

    // 8. Color grade + AgX + sRGB monotonicity and range
    var gm:ShaderMaterial = post.gradeMat;
    var bloomBlack:Texture = c3n.createTexture(16, 16, "rgbaHalfFloat", true, false);
    fillUniformTex(bloomBlack, 0, 0, 0, fsMesh);
    gm.uniforms["uBloomTex"]["value"] = bloomBlack;
    gm.uniforms["uMeterTex"]["value"] = post.meterTexture;
    gm.uniforms["uExposure"]["value"] = 1.0;
    gm.uniforms["uContrast"]["value"] = 1.3;
    gm.uniforms["uSaturation"]["value"] = 1.1;
    gm.uniforms["uBalance"]["value"] = [1, 1, 1];
    gm.uniforms["uRes"]["value"] = [64, 64];
    var gradeRT:Texture = c3n.createTexture(32, 32, "rgbaHalfFloat", true, false);
    fillUniformTex(in64, 0.005, 0.005, 0.005, fsMesh);
    gm.uniforms["uSceneColor"]["value"] = in64;
    drawMatTo(gm, gradeRT, 32, 32, fsMesh);
    var gDark:int = sampleAt(gradeRT, 0.5, 0.5, 1.0);
    fillUniformTex(in64, 0.5, 0.5, 0.5, fsMesh);
    gm.uniforms["uSceneColor"]["value"] = in64;
    drawMatTo(gm, gradeRT, 32, 32, fsMesh);
    var gMid:int = sampleAt(gradeRT, 0.5, 0.5, 1.0);
    trace("PROBE grade dark=" + lumaByte(gDark).toFixed(1) + " mid=" + lumaByte(gMid).toFixed(1));
    check(lumaByte(gDark) > 1.0 && lumaByte(gMid) > lumaByte(gDark) + 25.0 && lumaByte(gMid) < 253.0,
          "AgX + sRGB grade monotonic and non-clipping on normal range");

    // 9. Full renderPost chain with FSR1 upscaling 160x90 -> 320x180 to backbuffer
    var inPat:Texture = c3n.createTexture(160, 90, "rgbaHalfFloat", true, false);
    var patMat:ShaderMaterial = makeFullMat("PatFS",
      "#version 300 es\nprecision highp float;\nin vec2 vUV;\nout vec4 fragColor;\nvoid main() { float chk = mod(floor(vUV.x * 16.0) + floor(vUV.y * 9.0), 2.0); float grid = max(step(0.94, fract(vUV.x * 16.0)), step(0.94, fract(vUV.y * 9.0))); float v = 0.02 + 0.15 * chk + 0.8 * grid; fragColor = vec4(v, v * 0.8, v * 0.6, 1.0); }\n",
      {}, {});
    drawMatTo(patMat, inPat, 160, 90, fsMesh);
    c.configureBackBuffer(320, 180, 0, false);
    post.applyPreset(0);
    post.renderPost(fsMesh, inPat, 1.0 / 60.0, 160, 90, 320, 180);
    var bb:BitmapData = new BitmapData(320, 180, false, 0);
    c.drawToBitmapData(bb);
    var sumL:Number = 0, sum2:Number = 0, cnt:Number = 0;
    for (var y:int = 2; y < 178; y += 3) {
      for (var x:int = 2; x < 318; x += 3) {
        var l:Number = lumaByte(bb.getPixel(x, y));
        sumL += l; sum2 += l * l; cnt++;
      }
    }
    bb.dispose();
    var meanL:Number = sumL / cnt, stdL:Number = Math.sqrt(Math.max(0, sum2 / cnt - meanL * meanL));
    trace("PROBE post+FSR1 backbuffer mean=" + meanL.toFixed(2) + " std=" + stdL.toFixed(2) + " gradedTexW=" + post.gradedTex.width + " easuTexW=" + post.easuTex.width);
    check(post.gradedTex.width == 160 && post.easuTex.width == 320 && meanL > 5.0 && stdL > 5.0,
          "Post->FSR1 renders graded internal texture and sharp full-res output to backbuffer");

    // 10. End-to-end NycDeferred with linear HDR Sky + Post on a real box scene (no linear flag)
    c.configureBackBuffer(256, 144, 0, false);
    var def:NycDeferred = new NycDeferred(nr, c);
    def.scale = 0.5;
    def.post.applyPreset(0);
    var cam:PerspectiveCamera = new PerspectiveCamera(60, 256 / 144, 0.1, 500);
    cam.position.set(0, 2, 12);
    cam.lookAt(0, 2.2, 0);
    var root:Object3D = new Object3D();
    var boxMat:ShaderMaterial = makeFullMat("E2EGb",
      "#version 300 es\nprecision highp float;\nuniform vec3 uColor;\nout vec4 fragColor;\nvoid main() { fragColor = vec4(uColor, 1.0); }\n",
      { uColor: { value: [0.65, 0.3, 0.2] }, uEmissive: { value: [0, 0, 0] }, uEmissiveIntensity: { value: 1.0 },
        uRoughness: { value: 0.6 }, uMetalness: { value: 0.0 }, uOpacity: { value: 1.0 },
        uAlphaTest: { value: 0.0 }, uHasMap: { value: 0 }, uHasEmissiveMap: { value: 0 },
        uMap: { value: null }, uEmissiveMap: { value: null } }, {});
    var bm:Mesh = new Mesh(new BoxGeometry(5, 5, 5), boxMat);
    bm.position.set(0, 0.5, 0);
    boxMat.depthTest = true; boxMat.depthWrite = true;
    bm.frustumCulled = false;
    root.add(bm);
    var eOpts:Object = {
      lightState: lsDay, envAtlasA: tables.presetAtlas(0), envAtlasB: tables.presetAtlas(1), envBlend: 0.0,
      dfgLut: tables.dfgLut, shadowOn: false, dt: 1.0 / 60.0, time: 0.0
    };
    def.render(root, cam, eOpts);
    var bb2:BitmapData = new BitmapData(256, 144, false, 0);
    c.drawToBitmapData(bb2);
    var s2L:Number = 0, s2Q:Number = 0, n2:Number = 0;
    for (var yy:int = 3; yy < 141; yy += 4) {
      for (var xx:int = 3; xx < 253; xx += 4) {
        var px2:int = bb2.getPixel(xx, yy);
        var l2:Number = lumaByte(px2);
        s2L += l2; s2Q += l2 * l2; n2++;
      }
    }
    bb2.dispose();
    var m2:Number = s2L / n2, sd2:Number = Math.sqrt(Math.max(0, s2Q / n2 - m2 * m2));
    trace("PROBE NycDeferred sky+post e2e mean=" + m2.toFixed(2) + " std=" + sd2.toFixed(2) + " gbMeshes=" + def.gbMeshCount + " fwdMeshes=" + def.fwdMeshCount);
    check(def.gbMeshCount >= 1 && m2 > 3.0 && sd2 > 8.0, "NycDeferred end-to-end linear HDR sky + deferred + forward + post/FSR1 writes non-flat backbuffer");

    // 11. Reference-equation CPU model vs GPU meter at frame 90 (reference adapted is module-private).
    var post2:NycPost = new NycPost(nr, c);
    var meterScene:Texture = c3n.createTexture(64, 64, "rgbaHalfFloat", true, false);
    fillUniformTex(meterScene, 0.06, 0.08, 0.05, fsMesh);
    post2.applyPreset(0);
    var sX:Number = 0, sY:Number = 0;
    for (var rr:int = 0; rr < 18; rr++) {
      for (var cc:int = 0; cc < 32; cc++) {
        var atx:Number = (cc + 0.5) / 32.0, aty:Number = (rr + 0.5) / 18.0;
        var bL:Number = (0.2126 * 0.06 + 0.7152 * 0.08 + 0.0722 * 0.05) * 1.04;
        bL = Math.min(1.0, Math.max(0.002, bL));
        var wgt:Number = 1.0 - Math.sqrt((atx - 0.5) * (atx - 0.5) + (aty - 0.5) * (aty - 0.5)) * 0.9;
        sX += Math.log(bL) * wgt; sY += wgt;
      }
    }
    var tgt:Number = Math.min(1.8, Math.max(0.6, Math.pow(0.10 / Math.exp(sX / sY), 0.45)));
    var refA:Number = 1.0, refS:int = 3, dt90:Number = 1.0 / 60.0;
    for (var f90:int = 0; f90 < 90; f90++) {
      var ad90:Number = refS === 3 ? 0.0 : (refS > 0 ? 1.0 : 1.0 - Math.exp(-dt90 / 0.6));
      if (refS > 0) refS--;
      post2.stepMeter(fsMesh, meterScene, dt90);
      refA = refA + (tgt - refA) * ad90;
    }
    var m90px:int = sampleAt(post2.meterTexture, 0.5, 0.5, 0.4);
    var gpuA90:Number = chR(m90px) / 0.4;
    trace("PROBE meter frame-90 GPU=" + gpuA90.toFixed(4) + " reference-model=" + refA.toFixed(4) + " target=" + tgt.toFixed(4));
    check(Math.abs(gpuA90 - refA) < 0.012, "GPU frame-90 adapted matches reference meter equation model within 1.2% (" + gpuA90.toFixed(4) + " vs " + refA.toFixed(4) + ")");

    // 12. AgX neutral grey & saturated color checks through gradeMat.
    var meterOne:Texture = c3n.createTexture(1, 1, "rgbaHalfFloat", true, false);
    fillUniformTex(meterOne, 1.0, 0.0, 0.0, fsMesh);
    c3n.setBackBuffer();
    var bloomZero:Texture = c3n.createTexture(16, 16, "rgbaHalfFloat", true, false);
    fillUniformTex(bloomZero, 0, 0, 0, fsMesh);
    var dbgM1:int = sampleAt(meterOne, 0.5, 0.5, 1.0);
    var gm2:ShaderMaterial = post2.gradeMat;
    gm2.uniforms["uSceneColor"]["value"] = in64;
    gm2.uniforms["uBloomTex"]["value"] = bloomZero;
    gm2.uniforms["uMeterTex"]["value"] = meterOne;
    gm2.uniforms["uExposure"]["value"] = 1.0;
    gm2.uniforms["uContrast"]["value"] = 1.0;
    gm2.uniforms["uSaturation"]["value"] = 1.0;
    gm2.uniforms["uBalance"]["value"] = [1, 1, 1];
    gm2.uniforms["uRes"]["value"] = [64, 64];
    var gradeAgxRT:Texture = c3n.createTexture(64, 64, "rgbaHalfFloat", true, false);
    fillUniformTex(in64, 0.18, 0.18, 0.18, fsMesh);
    drawMatTo(gm2, gradeAgxRT, 64, 64, fsMesh);
    var nPx:int = sampleAt(gradeAgxRT, 0.5, 0.5, 1.0);
    var gnr:int = int(Math.round(chR(nPx) * 255)), gng:int = int(Math.round(chG(nPx) * 255)), gnb:int = int(Math.round(chB(nPx) * 255));
    trace("PROBE AgX neutral byte R=" + gnr + " G=" + gng + " B=" + gnb);
    check(Math.abs(gnr - gng) <= 4 && Math.abs(gnr - gnb) <= 4 && gnr > 40 && gnr < 200,
          "AgX neutral grey 0.18 stays achromatic and mid-gray (RGB " + gnr + "," + gng + "," + gnb + ")");
    fillUniformTex(in64, 4.0, 0.02, 0.02, fsMesh);
    drawMatTo(gm2, gradeAgxRT, 64, 64, fsMesh);
    var rPx:int = sampleAt(gradeAgxRT, 0.5, 0.5, 1.0);
    var rrC:int = int(Math.round(chR(rPx) * 255)), rgC:int = int(Math.round(chG(rPx) * 255)), rbC:int = int(Math.round(chB(rPx) * 255));
    trace("PROBE AgX saturated red byte R=" + rrC + " G=" + rgC + " B=" + rbC);
    check(rrC > 150 && rrC - rgC > 60 && rrC - rbC > 60,
          "AgX saturated HDR red retains vivid hue and finite highlight shoulder (RGB " + rrC + "," + rgC + "," + rbC + ")");

    // 13. RCAS limiter: [0,1] boundedness on high-contrast pattern (no out-of-range ringing overshoot).
    var patIn:Texture = c3n.createTexture(32, 32, "rgbaHalfFloat", true, false);
    var patInMat:ShaderMaterial = makeFullMat("RcasPattern",
      "#version 300 es\nprecision highp float;\nout vec4 fragColor;\nvoid main() { int x = int(floor(gl_FragCoord.x)); int y = int(floor(gl_FragCoord.y)); float v = (x < 16) ? 0.05 : 0.95; if ((x + y) % 7 == 0) v = (x < 16) ? 0.95 : 0.05; fragColor = vec4(v, v, v, 1.0); }\n",
      {}, {});
    drawMatTo(patInMat, patIn, 32, 32, fsMesh);
    var rcasInRT:Texture = c3n.createTexture(32, 32, "rgbaHalfFloat", true, false);
    post2.easuMat.uniforms["uGraded"]["value"] = patIn;
    drawMatTo(post2.easuMat, rcasInRT, 32, 32, fsMesh);
    post2.rcasMat.uniforms["uEasu"]["value"] = rcasInRT;
    post2.rcasMat.uniforms["uSharpness"]["value"] = 0.2;
    var rcasOutRT:Texture = c3n.createTexture(32, 32, "rgbaHalfFloat", true, false);
    drawMatTo(post2.rcasMat, rcasOutRT, 32, 32, fsMesh);
    var rcChk:ShaderMaterial = makeFullMat("RcasCheck",
      "#version 300 es\nprecision highp float;\nuniform sampler2D uTex;\nout vec4 fragColor;\nvoid main() { float bad = 0.0; float lit = 0.0; for (int y = 2; y < 30; y++) { for (int x = 2; x < 30; x++) { vec3 c = texelFetch(uTex, ivec2(x, y), 0).rgb; if (c.r < -0.002 || c.r > 1.002) bad = 1.0; if (c.r > 0.5) lit += 1.0; } } fragColor = vec4(bad, lit / 784.0, 0.0, 1.0); }\n",
      { uTex: { value: rcasOutRT } }, { uTex: "clamp/nearest/none" });
    var flagRT:Texture = c3n.createTexture(8, 8, "rgbaHalfFloat", true, false);
    drawMatTo(rcChk, flagRT, 8, 8, fsMesh);
    var flagPx:int = sampleAt(flagRT, 0.5, 0.5, 1.0);
    check(chR(flagPx) === 0 && chG(flagPx) > 0.3, "FSR1 RCAS limiters keep high-contrast sharpened output within [0,1] (no black/white overshoot ringing)");

    trace("POST-PROBE-DONE pass=" + pass + " fail=" + fail);
    if (c.driverInfo == null || c.driverInfo.toLowerCase().indexOf("webgl") < 0) System.exit(fail === 0 ? 0 : 1);
  }

}
}
