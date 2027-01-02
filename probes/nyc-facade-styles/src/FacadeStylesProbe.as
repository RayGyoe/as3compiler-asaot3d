// FacadeStylesProbe -- batch 42 verification for five per-pixel G-buffer facade
// materials + landmark box twins (NycFacadeMaterials.facadeStyleMaterial /
// facadeBoxMaterial), parallax home/office interiors, window frames/sills/corner
// piers, entrance doors, lot-line blank walls, roof flatRoof branch, canyon/SSR
// rough-metal outputs, CityGeo aBox/aWall attributes, and MAX_PROGRAMS<=24 budget.
package {
import city.CityGeo;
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

import asaot.three.NativeShaderRenderer;
import asaot.three.cameras.PerspectiveCamera;
import asaot.three.core.BufferAttribute;
import asaot.three.core.BufferGeometry;
import asaot.three.core.Object3D;
import asaot.three.geometries.BoxGeometry;
import asaot.three.materials.ShaderMaterial;
import asaot.three.objects.Mesh;

public class FacadeStylesProbe extends Sprite {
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

  private static const VS:String =
    "#version 300 es\n" +
    "layout(location=0) in vec2 aPos;\n" +
    "out vec2 vUV;\n" +
    "void main() { vUV = aPos * 0.5 + 0.5; gl_Position = vec4(aPos, 0.0, 1.0); }\n";

  // 12x12 sample aggregation inside a UV rect in ONE draw call (avoids hundreds of
  // backbuffer readbacks per metric on software WebGL2). Backbuffer is 8-bit UNORM
  // so HDR-ish quantities are scaled into [0,1] by the shader and restored in AS3.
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
    "      else if (uMode == 8) { cnt += (t.r + t.g + t.b > uParam ? 1.0 : 0.0); }\n" +
    "    }\n" +
    "  }\n" +
    "  if (uMode == 1) o0 = vec4(sum / 144.0, 1.0);\n" +
    "  else if (uMode == 2) { vec3 m = sum / 144.0; o0 = vec4(sqrt(max(sq / 144.0 - m * m, vec3(0.0))), 1.0); }\n" +
    "  else if (uMode == 3 || uMode == 4 || uMode == 5 || uMode == 7 || uMode == 8) o0 = vec4(vec3(cnt / 144.0), 1.0);\n" +
    "  else if (uMode == 6) o0 = vec4(clamp(sum / 144.0 * max(uParam, 0.0001), vec3(0.0), vec3(1.0)), 1.0);\n" +
    "  else o0 = vec4(0.0);\n" +
    "}\n";

  public function FacadeStylesProbe() {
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
    pRegion = c3n.uploadProgram(VS, FS_REGION);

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
      runChecks(tables);
    } catch (e:Error) {
      trace("FAIL exception: " + e.message + "\n" + e.getStackTrace());
      fail++;
    }
    finishProbe();
  }

  private function finishProbe():void {
    trace("FACADE-STYLES-PROBE-DONE pass=" + pass + " fail=" + fail);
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

  // Project world point into screen UV [0..1], already mapped to texture UV space.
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
    var u0:Number = Math.min(pA[0], pB[0]), u1:Number = Math.max(pA[0], pB[0]);
    var v0:Number = Math.min(pA[1], pB[1]), v1:Number = Math.max(pA[1], pB[1]);
    return [u0, v0, u1, v1];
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

  // Build a +Z-facing wall quad centred at x=0 with top at y0+h and exact per-vertex
  // aBox/aWall matching CityGeo.addFacadeWall conventions (footprintLocal mode).
  private function makeWallQuad(w:Number, h:Number, y0:Number, kind:int, seedVal:Number, normalArr:Array = null):BufferGeometry {
    var n:Array = normalArr != null ? normalArr : [0, 0, 1];
    var x0:Number = -w * 0.5, x1:Number = w * 0.5, y1:Number = y0 + h;
    var boxY:Number = y1 - 0.22;
    var g:BufferGeometry = new BufferGeometry();
    g.setAttribute("position", new BufferAttribute(V([x0, y0, 0, x1, y0, 0, x1, y1, 0, x0, y1, 0]), 3));
    g.setAttribute("normal", new BufferAttribute(V([
      Number(n[0]), Number(n[1]), Number(n[2]),
      Number(n[0]), Number(n[1]), Number(n[2]),
      Number(n[0]), Number(n[1]), Number(n[2]),
      Number(n[0]), Number(n[1]), Number(n[2])
    ]), 3));
    g.setAttribute("uv", new BufferAttribute(V([0, 0, 1, 0, 1, 1, 0, 1]), 2));
    g.setIndex(new BufferAttribute(V([0, 1, 2, 0, 2, 3]), 1));
    var b:Vector.<Number> = new Vector.<Number>();
    var a:Vector.<Number> = new Vector.<Number>();
    var xs:Array = [0, 1, 1, 0];       // along01 at the 4 corners
    var ys:Array = [y0, y0, y1, y1];   // vertex world y
    for (var i:int = 0; i < 4; i++) {
      b.push(w, boxY, h, seedVal);
      a.push(Number(xs[i]), y1 - Number(ys[i]), kind, 0);
    }
    g.setAttribute("aBox", new BufferAttribute(b, 4));
    g.setAttribute("aWall", new BufferAttribute(a, 4));
    return g;
  }

  private function setBoxAttrsUnit(geo:BufferGeometry, w:Number, h:Number, d:Number, seedVal:Number):void {
    var posA:BufferAttribute = geo.getAttribute("position");
    var cnt:int = posA.count;
    var b:Vector.<Number> = new Vector.<Number>(cnt * 4, true);
    var a:Vector.<Number> = new Vector.<Number>(cnt * 4, true);
    for (var i:int = 0; i < cnt; i++) {
      b[i * 4] = w; b[i * 4 + 1] = h; b[i * 4 + 2] = d; b[i * 4 + 3] = seedVal;
    }
    geo.setAttribute("aBox", new BufferAttribute(b, 4));
    geo.setAttribute("aWall", new BufferAttribute(a, 4));
  }

  private function makeOpts(tables:NycTables, glow:Number):Object {
    return {
      lightState: {
        lightDir: [0.3, 0.8, 0.5], lightColor: [1.0, 0.95, 0.85], lightIntensity: 1.2,
        hemiSky: [0.4, 0.5, 0.8], hemiGround: [0.2, 0.15, 0.1], hemiIntensity: 0.5,
        fogDensity: 0.0, fogColor: [0.5, 0.5, 0.5], envIntensity: 0.0,
        interiorGlow: glow, roadWetness: 0.38
      },
      envAtlas: null, dfgLut: tables.dfgLut,
      shadowOn: false, linear: true, toneMode: 0, interiorGlow: glow
    };
  }

  private function drawSingle(def:NycDeferred, cam:PerspectiveCamera, opts:Object, geo:BufferGeometry, mat:ShaderMaterial, pos:Array = null, scaleArr:Array = null):Mesh {
    var root:Object3D = new Object3D();
    var m:Mesh = new Mesh(geo, mat);
    if (pos != null) m.position.set(Number(pos[0]), Number(pos[1]), Number(pos[2]));
    if (scaleArr != null) m.scale.set(Number(scaleArr[0]), Number(scaleArr[1]), Number(scaleArr[2]));
    m.frustumCulled = false;
    root.add(m);
    cam.updateMatrixWorld(true);
    cam.updateMatrixWorldInverse();
    def.render(root, cam, opts);
    return m;
  }

  private function runChecks(tables:NycTables):void {
    // ---------- CPU: CityGeo aBox/aWall attribute plumbing ----------
    var cg:CityGeo = new CityGeo(1000);
    cg.addFacadeWall(0, 0, 20, 0, 0.15, 30.15, 20.0, 29.93, 30.0, 123.5, 0, 1, 1);
    cg.addFacadeWall(20, 0, 20, 20, 0.15, 30.15, 20.0, 29.93, 30.0, 123.5, 1, 0, 3);
    var geos:Vector.<BufferGeometry> = cg.takeGeometries();
    var g0:BufferGeometry = geos[0];
    var posA:BufferAttribute = g0.getAttribute("position");
    var bxA:BufferAttribute = g0.getAttribute("aBox");
    var wlA:BufferAttribute = g0.getAttribute("aWall");
    check(posA != null && bxA != null && wlA != null && bxA.count == posA.count && wlA.count == posA.count
          && bxA.array.length == posA.count * 4 && wlA.array.length == posA.count * 4,
          "CityGeo.addFacadeWall emits aBox/aWall vec4 attributes aligned with position count (" + posA.count + ")");
    var alignOk:Boolean = true;
    for (var vi:int = 0; vi < 8; vi++) {
      if (Math.abs(Number(bxA.array[vi * 4 + 1]) - 29.93) > 0.01) alignOk = false;
    }
    check(alignOk && Math.abs(Number(wlA.array[0]) - 0) < 1e-6 && Math.abs(Number(wlA.array[1]) - 30.0) < 1e-4
          && Number(wlA.array[2]) == 1 && Math.abs(Number(wlA.array[4]) - 1) < 1e-6 && Math.abs(Number(wlA.array[5])) < 1e-6
          && Math.abs(Number(wlA.array[12])) < 1e-6 && Math.abs(Number(wlA.array[13])) < 1e-6,
          "CityGeo aWall order (along, metresBelowTop, kind) matches reference per-vertex mapping");

    // ---------- CPU: template cache, shared instance per style, param table, budget ----------
    var p0:int = NycFacadeMaterials.programCount();
    var ms:Array = [];
    for (var s:int = 0; s < 6; s++) ms.push(NycFacadeMaterials.facadeStyleMaterial(s));
    check(NycFacadeMaterials.programCount() == p0 + 6 && NycFacadeMaterials.programCount() <= NycFacadeMaterials.MAX_PROGRAMS,
          "6 facadeStyleMaterial templates register once and stay within budget (count=" + (NycFacadeMaterials.programCount() - p0) + ")");
    var sameInst:Boolean = true, namedOk:Boolean = true, uTableOk:Boolean = true;
    var expWW:Array = [2.6, 2.4, 2.7, 2.5, 2.9, 2.5];
    var expFH:Array = [3.7, 3.5, 3.9, 3.8, 4.1, 3.6];
    for (var mi:int = 0; mi < 6; mi++) {
      var mm:ShaderMaterial = ms[mi] as ShaderMaterial;
      if (mm !== NycFacadeMaterials.facadeStyleMaterial(mi)) sameInst = false;
      if (mm.name == null || mm.name.indexOf("GbCustom_") != 0) namedOk = false;
      if (Math.abs(Number(mm.uniforms["uWindowWidth"]["value"]) - Number(expWW[mi])) > 1e-4
          || Math.abs(Number(mm.uniforms["uFloorHeight"]["value"]) - Number(expFH[mi])) > 1e-4) uTableOk = false;
    }
    check(sameInst && namedOk && uTableOk, "each style reuses ONE shared ShaderMaterial instance with exact buildings.js windowWidth/floorHeight");

    var bx0:ShaderMaterial = NycFacadeMaterials.facadeBoxMaterial(0);
    var bx2:ShaderMaterial = NycFacadeMaterials.facadeBoxMaterial(2);
    var bx5:ShaderMaterial = NycFacadeMaterials.facadeBoxMaterial(5);
    check(NycFacadeMaterials.programCount() == p0 + 9 && NycFacadeMaterials.facadeBoxMaterial(0) === bx0
          && bx0 !== ms[0] && bx2 !== ms[2],
          "landmark box-local twin materials cached separately from footprint twins (" + NycFacadeMaterials.programCount() + " programs)");

    // ---------- GPU via NycDeferred 6-MRT ----------
    check(pRegion != null && pRegion.ok, "region aggregation readback program compiles");
    var def:NycDeferred = new NycDeferred(new NativeShaderRenderer(c), c);
    def.scale = 0.5;
    var cam:PerspectiveCamera = new PerspectiveCamera(50, 1.0, 0.2, 600.0);

    // --- PreWar style 0: front wall (kind=1) vs lot-line party wall (kind=3) ---
    var m0:ShaderMaterial = ms[0] as ShaderMaterial;
    // Orientation lock: quad y in [0,12], lookAt y=3.0 -> world y=-1.5 is outside quad
    // while its screen mirror maps to world y=7.5 inside the quad.
    var qOrient:BufferGeometry = makeWallQuad(20, 12, 0.0, 1, 123.5);
    cam.position.set(0, 3.0, 18); cam.lookAt(0, 3.0, 0);
    drawSingle(def, cam, makeOpts(tables, 0.0), qOrient, m0);
    flipV = false;
    var rOut:Array = rawUV(cam, 0, -1.5, 0);
    var smallR:Array = [Number(rOut[0]) - 0.03, Number(rOut[1]) - 0.03, Number(rOut[0]) + 0.03, Number(rOut[1]) + 0.03];
    var hitAtRaw:Number = region1(def.gSurface, smallR, 7);
    flipV = hitAtRaw > 0.5;
    var pIn:Array = uvPoint(cam, 0, 7.5, 0);
    var covIn:Number = region1(def.gSurface, [Number(pIn[0]) - 0.03, Number(pIn[1]) - 0.03, Number(pIn[0]) + 0.03, Number(pIn[1]) + 0.03], 7);
    var pOut2:Array = uvPoint(cam, 0, -1.5, 0);
    var covOut:Number = region1(def.gSurface, [Number(pOut2[0]) - 0.03, Number(pOut2[1]) - 0.03, Number(pOut2[0]) + 0.03, Number(pOut2[1]) + 0.03], 7);
    check(covIn > 0.9 && covOut < 0.1, "G-buffer readback V orientation locked (flipV=" + flipV + ", inside=" + covIn.toFixed(2) + " outside=" + covOut.toFixed(2) + ")");

    // Wall w=40 h=36, camera frames whole upper-middle band; corners at x=+-20.
    var qFront:BufferGeometry = makeWallQuad(40, 36, 0.15, 1, 123.5);
    var qLot:BufferGeometry = makeWallQuad(40, 36, 0.15, 3, 123.5);
    cam.position.set(0, 16, 26); cam.lookAt(0, 16, 0);
    drawSingle(def, cam, makeOpts(tables, 0.0), qFront, m0);

    var upperRect:Array = rectFromWorld(cam, -12.0, 10.0, 12.0, 26.0, 0);
    var frontCov:Number = region1(def.gSurface, upperRect, 7);
    var frontGlassFrac:Number = region1(def.gGloss, upperRect, 3, 0.30); // rough < 0.30 -> glass panes
    var frontPaneMetal:Number = region1(def.gGloss, upperRect, 4, 0.03); // metal > 0.03 on glazing (glazing*0.06 = 0.06)
    drawSingle(def, cam, makeOpts(tables, 0.0), qLot, m0);
    var lotCov:Number = region1(def.gSurface, upperRect, 7);
    var lotGlassFrac:Number = region1(def.gGloss, upperRect, 3, 0.30);
    var lotMetal:Number = region1(def.gGloss, upperRect, 4, 0.03);
    trace("PROBE prewar front glassFrac=" + frontGlassFrac.toFixed(3) + " metalFrac=" + frontPaneMetal.toFixed(3)
          + " lot glassFrac=" + lotGlassFrac.toFixed(3) + " lot metalFrac=" + lotMetal.toFixed(3) + " cov=" + frontCov.toFixed(3));
    check(frontCov > 0.9 && frontGlassFrac > 0.15 && frontGlassFrac < 0.85 && frontPaneMetal > 0.10,
          "preWar front facade writes window glazing (rough<0.30 metal=0.06) interspersed with masonry");
    check(lotCov > 0.9 && lotGlassFrac < 0.01 && lotMetal < 0.01, "lotLine (party) wall renders blank masonry without windows (kind=WALL_KINDS.lotLine, cov=" + lotCov.toFixed(2) + ")");

    // Corner pier solid masonry (first ~0.9 m of wall above ground floor) vs inner bays
    drawSingle(def, cam, makeOpts(tables, 0.0), qFront, m0);
    // Dedicated 24 m wide wall fully visible in view (half-view width ~14.9 m at z=32).
    var qPier:BufferGeometry = makeWallQuad(24, 36, 0.15, 1, 123.5);
    cam.position.set(0, 16, 32); cam.lookAt(0, 16, 0);
    drawSingle(def, cam, makeOpts(tables, 0.0), qPier, m0);
    var pierRect:Array = rectFromWorld(cam, -11.75, 8.0, -10.95, 24.0, 0);
    var pierCov:Number = region1(def.gSurface, pierRect, 7);
    var pierGlass:Number = region1(def.gGloss, pierRect, 3, 0.30);
    var midPierGlass:Number = region1(def.gGloss, rectFromWorld(cam, -3.0, 8.0, 3.0, 24.0, 0), 3, 0.30);
    check(pierCov > 0.9 && pierGlass < 0.03 && midPierGlass > 0.12, "preWar 1.2 m cornerPier keeps wall ends solid masonry (cov=" + pierCov.toFixed(2) + " pierGlass=" + pierGlass.toFixed(3) + " midGlass=" + midPierGlass.toFixed(3) + ")");
    cam.position.set(0, 16, 26); cam.lookAt(0, 16, 0);
    drawSingle(def, cam, makeOpts(tables, 0.0), qFront, m0);

    // Entrance door on front (kind=1) vs rear (kind=2): door region dark paint at wallS center.
    // w=40 -> entrance bay width = 40 m, centre at world x=0; door halfWidth 0.95, y in [0.32..2.70].
    cam.position.set(0, 3.0, 12); cam.lookAt(0, 3.0, 0);
    drawSingle(def, cam, makeOpts(tables, 0.0), qFront, m0);
    var doorRect:Array = rectFromWorld(cam, -0.30, 0.85, 0.30, 1.55, 0);
    var doorCov:Number = region1(def.gSurface, doorRect, 7);
    var doorAlb:Array = regionVec(def.gSurface, doorRect, 1);
    var qRear:BufferGeometry = makeWallQuad(40, 36, 0.15, 2, 123.5);
    drawSingle(def, cam, makeOpts(tables, 0.0), qRear, m0);
    var rearCov:Number = region1(def.gSurface, doorRect, 7);
    var rearAtDoor:Array = regionVec(def.gSurface, doorRect, 1);
    trace("PROBE entrance door cov=" + doorCov.toFixed(2) + " alb=" + doorAlb[0].toFixed(4) + "/" + doorAlb[1].toFixed(4) + " rearAlb=" + rearAtDoor[0].toFixed(4) + " rearCov=" + rearCov.toFixed(2));
    check(doorCov > 0.95 && rearCov > 0.95 && Number(doorAlb[0]) < 0.12 && Number(doorAlb[1]) < 0.15,
          "building entrance door renders dark painted leaf/glazing on front ground floor (cov=" + doorCov.toFixed(2) + " linR=" + Number(doorAlb[0]).toFixed(4) + ")");

    // Lit window emission scales with uInteriorGlow (0 -> ~0 emissive, 1.55 -> bright lit rooms)
    cam.position.set(0, 16, 26); cam.lookAt(0, 16, 0);
    drawSingle(def, cam, makeOpts(tables, 0.0), qFront, m0);
    var glowRect:Array = rectFromWorld(cam, -11.0, 9.0, 11.0, 26.0, 0);
    var emScale:Number = 20.0;
    var emNightOffB:Number = region1(def.gOut, glowRect, 6, emScale);
    var litPixOff:Number = region1(def.gOut, glowRect, 8, 0.05);
    drawSingle(def, cam, makeOpts(tables, 1.55), qFront, m0);
    var emNightOnB:Number = region1(def.gOut, glowRect, 6, emScale);
    var litPixOn:Number = region1(def.gOut, glowRect, 8, 0.05);
    trace("PROBE prewar emissive glow=0: scaledMean=" + emNightOffB.toFixed(4) + " pixFrac=" + litPixOff.toFixed(3)
          + " glow=1.55: scaledMean=" + emNightOnB.toFixed(4) + " pixFrac=" + litPixOn.toFixed(3));
    check(litPixOff < 0.001 && emNightOffB < 0.01 && litPixOn > 0.02 && emNightOnB > emNightOffB + 0.005,
          "homeInterior night lights & uInteriorGlow drive emissive channel (lit pixel share=" + litPixOn.toFixed(3) + ", scaled mean=" + emNightOnB.toFixed(4) + ")");

    // Parallax home interior view dependence: aim both cameras at the SAME window cell centre,
    // sample a fixed screen-space pane patch; flat texture albedo would be view-invariant.
    // Compute a bay centre: wall w=40, cornerPier=1.2 -> inner=37.6, bays=floor(37.6/2.6+0.497)=14 -> bayW=2.6857.
    var bayW:Number = 37.6 / 14.0;
    // wallSeed = floor(123.5 + dot((0,0,1),(17,0,37))) = 123 + 37 = 160.
    // Pick cellUV=(0.62, 0.62) inside bay with floor(gridU)=166: s = pier + (6.62)*bayW, world x = s - 20.
    var xc:Number = (1.2 + 6.62 * bayW) - 20.0;
    var yc:Number = (2.0 + 0.62) * 3.7;
    var camF:PerspectiveCamera = new PerspectiveCamera(45, 1.0, 0.2, 600.0);
    camF.position.set(xc, yc, 4.6); camF.lookAt(xc, yc, 0);
    drawSingle(def, camF, makeOpts(tables, 0.0), qFront, m0);
    var paneFRect:Array = [0.41, 0.39, 0.59, 0.61];
    var albF:Array = regionVec(def.gSurface, paneFRect, 1);
    var glassFracF:Number = region1(def.gGloss, paneFRect, 3, 0.30);
    var stdF:Array = regionVec(def.gSurface, paneFRect, 2);
    var camO:PerspectiveCamera = new PerspectiveCamera(45, 1.0, 0.2, 600.0);
    camO.position.set(xc + 3.4, yc + 1.5, 3.6); camO.lookAt(xc, yc, 0);
    drawSingle(def, camO, makeOpts(tables, 0.0), qFront, m0);
    var albO:Array = regionVec(def.gSurface, paneFRect, 1);
    var glassFracO:Number = region1(def.gGloss, paneFRect, 3, 0.30);
    var dAlb:Number = Math.abs(Number(albF[0]) - Number(albO[0])) + Math.abs(Number(albF[1]) - Number(albO[1])) + Math.abs(Number(albF[2]) - Number(albO[2]));
    trace("PROBE home parallax glassFrac=" + glassFracF.toFixed(3) + "/" + glassFracO.toFixed(3)
          + " meanF=" + albF[0].toFixed(4) + "," + albF[1].toFixed(4) + " meanO=" + albO[0].toFixed(4) + "," + albO[1].toFixed(4)
          + " dAlb=" + dAlb.toFixed(4) + " stdF=" + stdF[0].toFixed(4));
    check(glassFracF > 0.5 && glassFracO > 0.4, "close-up samples land inside home glazing (rough<0.30 fraction=" + glassFracF.toFixed(3) + ")");
    check(dAlb > 0.015, "parallax apartment interior changes with view ray angle (delta linear albedo=" + dAlb.toFixed(4) + ")");

    // Roof branch on facade template: horizontal normal +Y -> flatRoof roughness 0.88 metal 0.
    // Flat horizontal quad at y=5 in XZ with normal +Y for isRoof branch.
    var roofGeo:BufferGeometry = new BufferGeometry();
    roofGeo.setAttribute("position", new BufferAttribute(V([-20, 5, -20, 20, 5, -20, 20, 5, 20, -20, 5, 20]), 3));
    roofGeo.setAttribute("normal", new BufferAttribute(V([0, 1, 0, 0, 1, 0, 0, 1, 0, 0, 1, 0]), 3));
    roofGeo.setAttribute("uv", new BufferAttribute(V([0, 0, 1, 0, 1, 1, 0, 1]), 2));
    roofGeo.setIndex(new BufferAttribute(V([0, 2, 1, 0, 3, 2]), 1));
    var rBox:Vector.<Number> = new Vector.<Number>();
    var rWall:Vector.<Number> = new Vector.<Number>();
    for (var ri:int = 0; ri < 4; ri++) { rBox.push(40, 40, 40, 123.5); rWall.push(0, 0, 1, 0); }
    roofGeo.setAttribute("aBox", new BufferAttribute(rBox, 4));
    roofGeo.setAttribute("aWall", new BufferAttribute(rWall, 4));
    var camR:PerspectiveCamera = new PerspectiveCamera(50, 1.0, 0.2, 600.0);
    camR.position.set(0, 24, 9); camR.lookAt(0, 5, 0);
    drawSingle(def, camR, makeOpts(tables, 0.5), roofGeo, m0);
    // Assert rough>0.75 fraction (mode 5 tests 1-t.r > uParam, i.e. rough > uParam) is ~1 and metal>0.1 fraction (mode 4) is 0.
    var roughHi:Number = region1(def.gGloss, [0.3, 0.3, 0.7, 0.7], 5, 0.75);
    var metalHi:Number = region1(def.gGloss, [0.3, 0.3, 0.7, 0.7], 4, 0.10);
    check(roughHi > 0.95 && metalHi < 0.02, "facade roof pixels take flatRoof branch (rough=0.88 fraction=" + roughHi.toFixed(3) + ")");

    // --- Curtain wall styles (2 teal, 3 bronze, 4 silver): office interior + metal 0.72 + mullion/spandrel ---
    var curtainResults:Array = [];
    for (var cs:int = 2; cs <= 4; cs++) {
      var mc:ShaderMaterial = ms[cs] as ShaderMaterial;
      var fh:Number = Number(mc.uniforms["uFloorHeight"]["value"]);
      var qC:BufferGeometry = makeWallQuad(40, 45, 0.15, 1, 321.5 + cs * 11);
      var camC:PerspectiveCamera = new PerspectiveCamera(50, 1.0, 0.2, 600.0);
      camC.position.set(0, 20, 24); camC.lookAt(0, 20, 0);
      drawSingle(def, camC, makeOpts(tables, 1.55), qC, mc);
      var cRect:Array = rectFromWorld(camC, -12.0, 11.0, 12.0, 29.0, 0);
      var glassC:Number = region1(def.gGloss, cRect, 3, 0.25);
      var metalC:Number = region1(def.gGloss, cRect, 4, 0.65);
      var litC:Number = region1(def.gOut, cRect, 8, 0.02);
      curtainResults.push([glassC, metalC, litC]);
      trace("PROBE curtain style " + cs + " glassFrac=" + glassC.toFixed(3) + " metalFrac=" + metalC.toFixed(3) + " litFrac=" + litC.toFixed(3));
    }
    var cOkAll:Boolean = true;
    for (var ci:int = 0; ci < curtainResults.length; ci++) {
      var cr:Array = curtainResults[ci] as Array;
      if (!(Number(cr[0]) > 0.15 && Number(cr[1]) > 0.6 && Number(cr[2]) > 0.01)) cOkAll = false;
    }
    check(cOkAll, "3 curtain styles write glass mullion/spandrel masks with metal=0.72 and lit office windows at night");

    // Curtain office parallax view dependence (close-up on a mullion-free window band).
    var mc2:ShaderMaterial = ms[2] as ShaderMaterial;
    var qC2:BufferGeometry = makeWallQuad(40, 45, 0.15, 1, 321.5 + 22);
    // curtain bayWidth: wallW=40, pier=0 -> bays=floor(40/2.7+0.497)=15 -> bayW=40/15; along=0 at x=-20 -> uCoord=gridU*bayW where gridU=along*bays+wallSeed
    // wallSeed=floor(343.5 + 37)=380 -> choose gridU=380+8+0.5 -> s=(8.5)*bayW (m from x=-20) -> worldX=s-20
    var cbw:Number = 40.0 / 15.0;
    var xw:Number = 8.5 * cbw - 20.0, yw:Number = 6.5 * 3.9;
    var camCF:PerspectiveCamera = new PerspectiveCamera(45, 1.0, 0.2, 600.0);
    camCF.position.set(xw, yw, 4.8); camCF.lookAt(xw, yw, 0);
    drawSingle(def, camCF, makeOpts(tables, 0.0), qC2, mc2);
    var cAlbF:Array = regionVec(def.gSurface, [0.42, 0.40, 0.58, 0.60], 1);
    var camCO:PerspectiveCamera = new PerspectiveCamera(45, 1.0, 0.2, 600.0);
    camCO.position.set(xw + 3.6, yw + 1.8, 3.8); camCO.lookAt(xw, yw, 0);
    drawSingle(def, camCO, makeOpts(tables, 0.0), qC2, mc2);
    var cAlbO:Array = regionVec(def.gSurface, [0.42, 0.40, 0.58, 0.60], 1);
    var cDelta:Number = Math.abs(Number(cAlbF[0]) - Number(cAlbO[0])) + Math.abs(Number(cAlbF[1]) - Number(cAlbO[1])) + Math.abs(Number(cAlbF[2]) - Number(cAlbO[2]));
    trace("PROBE office parallax dAlb=" + cDelta.toFixed(4));
    check(cDelta > 0.008, "curtain officeInterior parallax varies with camera angle (dAlb=" + cDelta.toFixed(4) + ")");

    // --- Landmark box twins (modeFlags=1, BoxGeometry scaled to w,h,d, bottom on ground y=0) ---
    var boxW:Number = 30, boxH:Number = 40, boxD:Number = 20;
    var qB0:BufferGeometry = new BoxGeometry(1, 1, 1);
    setBoxAttrsUnit(qB0, boxW, boxH, boxD, 77.5);
    var camB:PerspectiveCamera = new PerspectiveCamera(50, 1.0, 0.2, 600.0);
    camB.position.set(0, 20, 42); camB.lookAt(0, 20, 0);
    drawSingle(def, camB, makeOpts(tables, 0.5), qB0, bx0, [0, 20, 0], [boxW, boxH, boxD]);
    var bPierRect:Array = rectFromWorld(camB, -boxW * 0.5 + 0.15, 12.0, -boxW * 0.5 + 0.85, 28.0, boxD * 0.5);
    var bMidRect:Array = rectFromWorld(camB, -10.0, 12.0, 10.0, 28.0, boxD * 0.5);
    var bPierGlass:Number = region1(def.gGloss, bPierRect, 3, 0.30);
    var bMidGlass:Number = region1(def.gGloss, bMidRect, 3, 0.30);
    trace("PROBE box twin preWar corner glass=" + bPierGlass.toFixed(3) + " mid glass=" + bMidGlass.toFixed(3) + " gbCustom=" + def.gbCustomMeshCount);
    var bPierCov:Number = region1(def.gSurface, bPierRect, 7);
    check(def.gbCustomMeshCount == 1 && bPierCov > 0.9 && bPierGlass < 0.02 && bMidGlass > 0.10,
          "landmark box-twin preWar lays out whole bays between 1.2 m solid corner piers (cov=" + bPierCov.toFixed(2) + " pierGlass=" + bPierGlass.toFixed(3) + " midGlass=" + bMidGlass.toFixed(3) + ")");

    var qB2:BufferGeometry = new BoxGeometry(1, 1, 1);
    setBoxAttrsUnit(qB2, boxW, boxH, boxD, 88.5);
    drawSingle(def, camB, makeOpts(tables, 0.5), qB2, bx2, [0, 20, 0], [boxW, boxH, boxD]);
    var bCMetal:Number = region1(def.gGloss, bMidRect, 4, 0.65);
    check(bCMetal > 0.6, "landmark box-twin curtain material draws box-local glass/metal walls in G-buffer (metalFrac=" + bCMetal.toFixed(3) + ")");

    // ---------- Budget overflow last (mutates cache to full 24) ----------
    var keep:ShaderMaterial = ms[0] as ShaderMaterial;
    var maxB:int = NycFacadeMaterials.MAX_PROGRAMS;
    for (var k:int = NycFacadeMaterials.programCount(); k < maxB; k++) {
      NycFacadeMaterials.makeTemplate("b42.budget.fill." + k, false,
        "nycWriteGb(vec3(0.5), normalize(vNormalV), 0.5, 0.0, vec3(0.0), 1.0);\n", null, null, false);
    }
    var threw:Boolean = false;
    try {
      NycFacadeMaterials.makeTemplate("b42.budget.overflow", false,
        "nycWriteGb(vec3(0.5), normalize(vNormalV), 0.5, 0.0, vec3(0.0), 1.0);\n", null, null, false);
    } catch (eB:Error) { threw = true; }
    check(threw && NycFacadeMaterials.programCount() == 24 && maxB == 24 && NycFacadeMaterials.facadeStyleMaterial(0) === keep,
          "MAX_PROGRAMS=24 budget enforced and style template instances survive budget saturation");
  }
}
}
