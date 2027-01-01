// NycFacadeMaterials -- batch 41 material->G-buffer entry point, per-material
// G-buffer ShaderMaterial template cache and static program budget.
//
// Reference architecture (tsl-materials.js:318, 1053-1062, 1119-1140):
//   * One compiled G-buffer program per facade style / detail type -- NEVER one
//     program per building. Per-building look differences are computed per vertex
//     from aBox.w (boxSeed) via buildingLookHash() or come from world position.
//   * Every template below is a single shared ShaderMaterial instance registered
//     once under a stable key in _registry and marked userData.nycGbCustom = true,
//     so NycDeferred draws all matching chunk meshes with that one material and
//     NativeShaderRenderer compiles at most one GL/D3D12 program per key.
//   * Six MRT channels must match NycDeferred FS_LIGHT exactly:
//       o0 = emissive * coverage (coverage = 1 - o3.a = 1 for opaque)
//       o1 = oct(viewNormal) in .xy
//       o2 = (velocity.xy screen-UV delta, velocityViewZ, materialAO * coverage)
//       o3 = (sqrt(albedo) * coverage, 0.0)  (opaque coverage = 1)
//       o4 = (1 - roughness, metalness > 0 ? max(metalness, 1/255) : 0, 0, 1)
//       o5 = normal checker helper (same as FS_GB)
package city
{
    import flash.utils.Dictionary;
    import asaot.three.materials.ShaderMaterial;
    import asaot.three.materials.Material;

    public class NycFacadeMaterials
    {
        // Static facade + roof/detail G-buffer program budget (pin asserts <= 24).
        public static const MAX_PROGRAMS:int = 24;

        private static var _registry:Dictionary = new Dictionary();
        private static var _keys:Array = [];

        public static function programCount():int
        {
            return _keys.length;
        }

        public static function registeredKeys():Array
        {
            return _keys.slice();
        }

        // Drop registry slots whose owning meshes were retired (frees budget for later async layers;
        // GPU program cache is keyed by material instance, which is never drawn again once unreferenced).
        public static function releaseRetiredKeys(keys:Array):int
        {
            if (keys == null) return 0;
            var freed:int = 0;
            for (var i:int = 0; i < keys.length; i++) {
                var k:String = String(keys[i]);
                if (_registry[k] == null) continue;
                delete _registry[k];
                for (var j:int = _keys.length - 1; j >= 0; j--) {
                    if (_keys[j] == k) _keys.splice(j, 1);
                }
                freed++;
            }
            return freed;
        }

        public static function lookup(key:String):ShaderMaterial
        {
            return _registry[key] as ShaderMaterial;
        }

        public static function makeTemplate(key:String, inst:Boolean, fsBody:String,
                                            uniforms:Object, samplers:Object,
                                            useNoise:Boolean, boxAttrs:Boolean = false,
                                            batchLib:String = "", extraVsIn:String = "",
                                            extraVsOut:String = "", extraVsBody:String = "",
                                            doubleSide:Boolean = false, extraFsIn:String = ""):ShaderMaterial
        {
            var existing:ShaderMaterial = _registry[key] as ShaderMaterial;
            if (existing != null) return existing;
            if (_keys.length >= MAX_PROGRAMS) {
                throw new Error("[NycFacadeMaterials] static G-buffer program budget exceeded (> "
                                + MAX_PROGRAMS + ") while adding '" + key + "'");
            }
            var m:ShaderMaterial = new ShaderMaterial();
            m.name = "GbCustom_" + key;
            m.side = doubleSide ? Material.DoubleSide : Material.FrontSide;
            m.vertexShader = buildVs(inst, boxAttrs, extraVsIn, extraVsOut, extraVsBody);
            m.fragmentShader = buildFs(fsBody, useNoise, (fsBody + batchLib).indexOf("uWindowWidth") >= 0, boxAttrs, batchLib, extraFsIn);
            var u:Object = {
                uPrevProj: { value: identityM4() },
                uPrevView: { value: identityM4() },
                uPrevModel: { value: identityM4() },
                uCamPos: { value: [0, 0, 0] },
                uInteriorGlow: { value: 0.78 },
                uRoadWetness: { value: 0.38 }
            };
            if (uniforms != null) {
                for (var k:String in uniforms) u[k] = uniforms[k];
            }
            if (useNoise) u["uNoise"] = { value: null };
            m.uniforms = u;
            m.samplers = samplers != null ? samplers : {};
            if (useNoise) m.samplers["uNoise"] = "repeat/linear/miplinear";
            m.lights = false;
            m.transparent = false;
            m.depthTest = true;
            m.depthWrite = true;
            // Material has no userData field in this kit; the GbCustom_ name prefix
            // (also documented in NycDeferred) marks per-material G-buffer templates.
            _registry[key] = m;
            _keys.push(key);
            return m;
        }

        // 1. Inner-island flat roofs: flatRoof() roofing felt rolls, tar laps,
        //    ponding rings and tar patches from tsl-materials.js:1065.
        public static function roofFlatMaterial():ShaderMaterial
        {
            var body:String =
                "vec2 wxz = vWorld.xz;\n" +
                "float cellSeed = floor(wxz.x / 40.0) + floor(wxz.y / 40.0) * 73.0;\n" +
                "vec4 look = buildingLookHash(cellSeed);\n" +
                "vec3 alb = flatRoof(look, wxz, dFdx(wxz), dFdy(wxz), uNoise);\n" +
                "nycWriteGb(alb, normalize(vNormalV), 0.88, 0.0, vec3(0.0), 1.0);\n";
            return makeTemplate("roof.flat.v1", false, body, null, null, true);
        }

        // 2. Weathered stone cornices (buildings.js corniceMat = weatheredStone(0xbfb39d), rough 0.78).
        public static function corniceStoneMaterial():ShaderMaterial
        {
            var body:String =
                "vec4 st = weatheredStone(vec3(0.5209956, 0.4507858, 0.3371636), vWorld, normalize(vNormalW), uNoise);\n" +
                "nycWriteGb(st.rgb, normalize(vNormalV), 0.78, 0.0, vec3(0.0), 1.0);\n";
            return makeTemplate("stone.cornice.v1", true, body, null, null, true);
        }

        // 3. Cedar barrel with staves and steel hoops (buildings.js woodMat, rough 0.78).
        public static function waterTowerBarrelMaterial():ShaderMaterial
        {
            var body:String =
                "float staveCoord = vUV.x * 28.0;\n" +
                "float staveSeam = filteredPulse(fract(staveCoord), 0.46, 0.54, fwidth(staveCoord));\n" +
                "vec3 staveTone = mix(vec3(0.2704978, 0.1247718, 0.05612849), vec3(0.1070231, 0.04817182, 0.01938236), staveSeam * 0.55);\n" +
                "float bandCoord = vUV.y * 5.0;\n" +
                "float isHoop = filteredPulse(fract(bandCoord), 0.42, 0.58, fwidth(bandCoord));\n" +
                "vec3 col = mix(staveTone, vec3(0.01370208, 0.01680738, 0.02121901), isHoop);\n" +
                "nycWriteGb(col, normalize(vNormalV), 0.78, 0.0, vec3(0.0), 1.0);\n";
            return makeTemplate("wt.barrel.v1", true, body, null, null, false);
        }

        // 4. Conical cap (roofCapMat 0x3b4045, rough 0.65, metal 0.3).
        public static function waterTowerCapMaterial():ShaderMaterial
        {
            var body:String =
                "nycWriteGb(vec3(0.04373503, 0.05126946, 0.05951124), normalize(vNormalV), 0.65, 0.3, vec3(0.0), 1.0);\n";
            return makeTemplate("wt.cap.v1", true, body, null, null, false);
        }

        // 5. Steel trestle legs & hoops (legMat 0x262b30, rough 0.45, metal 0.68).
        public static function waterTowerLegMaterial():ShaderMaterial
        {
            var body:String =
                "nycWriteGb(vec3(0.01938236, 0.02415763, 0.02955683), normalize(vNormalV), 0.45, 0.68, vec3(0.0), 1.0);\n";
            return makeTemplate("wt.leg.v1", true, body, null, null, false);
        }

        // 6. HVAC chiller with two exhaust fan wells on top and side louvers
        //    (buildings.js hvacMat, rough 0.52, metal 0.45). All descending
        //    smoothsteps routed through nycSmoothDown (GLSL ES UB avoidance).
        public static function hvacDetailMaterial():ShaderMaterial
        {
            var body:String =
                "vec2 u = vUV;\n" +
                "float isTop = step(0.7, normalize(vNormalW).y);\n" +
                "float fanDist = min(length(u - vec2(0.3, 0.5)), length(u - vec2(0.7, 0.5)));\n" +
                "float inFanWell = nycSmoothDown(0.19, 0.17, fanDist);\n" +
                "float fanCoord = fanDist * 16.0;\n" +
                "float fanRing = filteredPulse(fract(fanCoord), 0.4835, 0.5165, fwidth(fanCoord)) * inFanWell;\n" +
                "vec3 topCol = mix(vec3(0.2462013, 0.2788943, 0.3139887), vec3(0.01096009, 0.01444384, 0.01938236), inFanWell * 0.82 - fanRing * 0.45);\n" +
                "float inLouverBox = step(0.12, u.x) * step(u.x, 0.88) * step(0.18, u.y) * step(u.y, 0.82);\n" +
                "float slatCoord = u.y * 14.0;\n" +
                "float louverSlat = filteredPulse(fract(slatCoord), 0.45, 1.0, fwidth(slatCoord)) * inLouverBox;\n" +
                "float panelSeam = nycSmoothDown(0.03, 0.0, abs(fract(u.x * 3.0) - 0.5));\n" +
                "vec3 sideCol = mix(vec3(0.2015563, 0.23074, 0.2622507), vec3(0.02121901, 0.02732089, 0.03688945), max(louverSlat * 0.72, panelSeam * 0.35));\n" +
                "nycWriteGb(mix(sideCol, topCol, isTop), normalize(vNormalV), 0.52, 0.45, vec3(0.0), 1.0);\n";
            return makeTemplate("hvac.detail.v1", true, body, null, null, false);
        }

        // 7. Public facade G-buffer base for probes and batch 42 facade styles:
        //    exercises nycFacadeCell + buildingLookHash + distantWindowLight +
        //    canyonSkyAO through the full 6-MRT G-buffer entry point.
        public static function facadeBaseMaterial():ShaderMaterial
        {
            var body:String =
                "NycFacadeCell f = nycFacadeCell(vWorld, vLocalPos, normalize(vLocalNormal), normalize(vWorldNormalRaw), vBox, vWall, uWindowWidth, uFloorHeight, 1, 0.0);\n" +
                "float isWin = (1.0 - f.solid) * (1.0 - f.isRoof) * (1.0 - f.isGroundFloor) * (1.0 - f.coping);\n" +
                "vec2 cuv = f.cellUV;\n" +
                "float pane = filteredPulse(cuv.x, 0.16, 0.84, f.fw.x) * filteredPulse(cuv.y, 0.24, 0.92, f.fw.y) * isWin;\n" +
                "vec4 look = vLook;\n" +
                "vec3 stone = mix(vec3(0.54, 0.49, 0.41), vec3(0.62, 0.57, 0.49), look.x);\n" +
                "float litP = 0.36;\n" +
                "vec3 winLight = distantWindowLight(uInteriorGlow, f.cellId, f.fw, litP, f.boxSeed * 0.13 + f.cellId.x * 0.07, 0.78, nycLampHomeWarm(), nycLampHomeCool(), 1.0);\n" +
                "vec3 alb = mix(stone, vec3(0.02, 0.035, 0.055), pane);\n" +
                "float rough = mix(0.78, 0.14, pane);\n" +
                "float metal = mix(0.0, 0.72, pane);\n" +
                "vec3 em = winLight * pane;\n" +
                "float ao = canyonSkyAO(vWorld);\n" +
                "nycWriteGb(alb, normalize(vNormalV), rough, metal, em, ao);\n";
            return makeTemplate("facade.base.v1", false, body, {
                uWindowWidth: { value: 2.6 }, uFloorHeight: { value: 3.7 }
            }, null, false, true);
        }


        // Batch 42: surveyed facade style materials (styles 0..4 used by CityBuilder;
        // style 5 pale limestone/granite ready for批 44 stone towers and landmark boxes).
        // Footprint-local window layout: modeFlags=3 (boxLocal|footprintLocal), cornerPier
        // 1.2 m on pre-war styles, 0 on curtain walls (reference facades[] + materials[]).
        public static function facadeStyleMaterial(style:int):ShaderMaterial
        {
            var cached:ShaderMaterial = lookup("facade.style" + style + ".v1");
            if (cached != null) return cached;
            var m:ShaderMaterial = makeStyleFacade(style, "facade.style" + style + ".v1", 3);
            if (!_styleTagLogged) {
                _styleTagLogged = true;
                trace("[NycFacade] batch42 five surveyed G-buffer facades active (preWar homeInterior, curtain officeInterior, entrance, canyon/SSR rough-metal)");
            }
            return m;
        }

        // Landmark axis-aligned box twins (landmarks.js:105 boxLocalTwins + 641 facadeBoxes):
        // modeFlags=1 (boxLocal only, whole-bay layout between corners), seed from aBox.w.
        public static function facadeBoxMaterial(style:int):ShaderMaterial
        {
            var cached:ShaderMaterial = lookup("facade.box.style" + style + ".v1");
            if (cached != null) return cached;
            return makeStyleFacade(style, "facade.box.style" + style + ".v1", 1);
        }

        private static var _styleTagLogged:Boolean = false;

        private static function makeStyleFacade(style:int, key:String, modeFlags:int):ShaderMaterial
        {
            if (style < 0 || style > 5) throw new Error("[NycFacadeMaterials] unknown facade style " + style);
            var lib:String = style == 0 || style == 1 || style == 5
                ? NycShaderLib.FACADE_LIB_COMMON + NycShaderLib.FACADE_LIB_PREWAR
                : NycShaderLib.FACADE_LIB_COMMON + NycShaderLib.FACADE_LIB_CURTAIN;
            var u:Object;
            var fsBody:String;
            if (style == 0 || style == 1 || style == 5) {
                // buildings.js:162-179 & 219-229 exact parameter table (linear colors converted below).
                var stoneHex:int = style == 0 ? 0xd8cdb8 : (style == 1 ? 0xa45a45 : 0xdad0bc);
                var trimHex:int = style == 0 ? 0x9e937f : (style == 1 ? 0xcab9a0 : 0xa89e8a);
                var glassHex:int = style == 0 ? 0x1a2836 : (style == 1 ? 0x16222e : 0x1a2836);
                var brickShare:Number = style == 0 ? 0.55 : (style == 1 ? 1.0 : 0.0);
                var winW:Number = style == 0 ? 2.6 : (style == 1 ? 2.4 : 2.5);
                var flH:Number = style == 0 ? 3.7 : (style == 1 ? 3.5 : 3.6);
                var litP:Number = style == 0 ? 0.54 : (style == 1 ? 0.56 : 0.58);
                var warm:Number = style == 0 ? 0.80 : (style == 1 ? 0.86 : 0.82);
                var seed:Number = style == 0 ? 12.4 : (style == 1 ? 27.8 : 19.31);
                u = {
                    uStoneColor: { value: hexToLinearArray(stoneHex) },
                    uTrimColor: { value: hexToLinearArray(trimHex) },
                    uWindowGlassColor: { value: hexToLinearArray(glassHex) },
                    uLitProbability: { value: litP },
                    uWarmth: { value: warm },
                    uSeed: { value: seed },
                    uBrickShare: { value: brickShare },
                    uWindowWidth: { value: winW },
                    uFloorHeight: { value: flH }
                };
                var cornerPier:Number = 1.2;
                fsBody = "nycPreWarShade(" + modeFlags + ", " + cornerPier + ");\n";
            } else {
                var glassTintHex:int = style == 2 ? 0x1a3a52 : (style == 3 ? 0x242220 : 0x264664);
                var frameTintHex:int = style == 2 ? 0x3b4c5b : (style == 3 ? 0x3c3631 : 0xb0bcc8);
                var cWinW:Number = style == 2 ? 2.7 : (style == 3 ? 2.5 : 2.9);
                var cFlH:Number = style == 2 ? 3.9 : (style == 3 ? 3.8 : 4.1);
                var cLitP:Number = style == 2 ? 0.60 : (style == 3 ? 0.64 : 0.58);
                var cWarm:Number = style == 2 ? 0.52 : (style == 3 ? 0.72 : 0.48);
                var cRefl:Number = style == 2 ? 0.92 : (style == 3 ? 0.88 : 0.95);
                var cSeed:Number = style == 2 ? 63.5 : (style == 3 ? 81.9 : 94.3);
                u = {
                    uGlassTint: { value: hexToLinearArray(glassTintHex) },
                    uFrameTint: { value: hexToLinearArray(frameTintHex) },
                    uLitProbability: { value: cLitP },
                    uWarmth: { value: cWarm },
                    uReflectivity: { value: cRefl },
                    uSeed: { value: cSeed },
                    uWindowWidth: { value: cWinW },
                    uFloorHeight: { value: cFlH }
                };
                fsBody = "nycCurtainShade(" + modeFlags + ");\n";
            }
            return makeTemplate(key, false, fsBody, u, null, true, true, lib);
        }

        private static function hexToLinearArray(hex:int):Array
        {
            return [srgbToLinear(((hex >> 16) & 255) / 255.0),
                    srgbToLinear(((hex >> 8) & 255) / 255.0),
                    srgbToLinear((hex & 255) / 255.0)];
        }

        private static function srgbToLinear(c:Number):Number
        {
            return c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
        }

        private static function buildVs(inst:Boolean, boxAttrs:Boolean = false,
                                       extraVsIn:String = "", extraVsOut:String = "", extraVsBody:String = ""):String
        {
            var s:String = "#version 300 es\n" +
                "precision highp float;\n" +
                "layout(location = 0) in vec3 aPos;\n" +
                "layout(location = 1) in vec3 aNormal;\n" +
                "layout(location = 2) in vec2 aUV;\n";
            if (inst) {
                s += "layout(location = 3) in vec4 iXform;\n" +
                    "layout(location = 4) in vec4 iSize;\n" +
                    "layout(location = 5) in vec4 iColor;\n";
            }
            if (boxAttrs) {
                s += "in vec4 aBox;\nin vec4 aWall;\n" + NycShaderLib.HASH_PURE + NycShaderLib.LOOK_HASH +
                    "out vec4 vBox;\nout vec4 vWall;\nout vec4 vLook;\n";
            }
            if (extraVsIn != "") s += extraVsIn;
            if (extraVsOut != "") s += extraVsOut;
            s += "uniform mat4 modelMatrix;\nuniform mat4 modelViewMatrix;\nuniform mat4 projectionMatrix;\n" +
                "uniform mat4 uPrevProj;\nuniform mat4 uPrevView;\nuniform mat4 uPrevModel;\n" +
                "out vec3 vWorld;\nout vec3 vLocalPos;\nout vec3 vLocalNormal;\nout vec3 vWorldNormalRaw;\nout vec3 vNormalW;\n" +
                "out vec3 vNormalV;\nout vec3 vViewPos;\nout vec2 vUV;\nout vec3 vVel;\n" +
                "void main() {\n" +
                "  vec3 ln = aNormal;\n";
            if (inst) {
                s += "  float c = cos(iXform.w); float s = sin(iXform.w);\n" +
                    "  vec3 lp = aPos * iSize.xyz;\n" +
                    "  vec3 wp = vec3(iXform.x + lp.x * c + lp.z * s, iXform.y + lp.y, iXform.z - lp.x * s + lp.z * c);\n" +
                    "  ln = vec3(aNormal.x * c + aNormal.z * s, aNormal.y, -aNormal.x * s + aNormal.z * c);\n";
            } else {
                s += "  vec3 wp = aPos;\n";
            }
            s += "  vec4 world = modelMatrix * vec4(wp, 1.0);\n" +
                "  vWorld = world.xyz;\n" +
                "  vLocalPos = aPos;\n" +
                "  vLocalNormal = aNormal;\n" +
                "  vWorldNormalRaw = mat3(modelMatrix) * ln;\n" +
                "  vNormalW = normalize(vWorldNormalRaw);\n" +
                "  vec4 mv = modelViewMatrix * vec4(wp, 1.0);\n" +
                "  vViewPos = mv.xyz;\n" +
                "  vNormalV = mat3(modelViewMatrix) * ln;\n" +
                "  vUV = aUV;\n" +
                "  vec4 curClip = projectionMatrix * mv;\n" +
                "  vec4 prevViewP = uPrevView * uPrevModel * vec4(wp, 1.0);\n" +
                "  vec4 prevClip = uPrevProj * prevViewP;\n" +
                "  if (curClip.w > 1e-4 && prevClip.w > 1e-4) {\n" +
                "    vVel = vec3(curClip.xy / curClip.w - prevClip.xy / prevClip.w, mv.z - prevViewP.z);\n" +
                "  } else { vVel = vec3(0.0); }\n" +
                (boxAttrs ? "  vBox = aBox; vWall = aWall; vLook = buildingLookHash(aBox.w);\n" : "") +
                extraVsBody +
                "  gl_Position = curClip;\n}\n";
            return s;
        }

        private static function buildFs(fsBody:String, useNoise:Boolean, withCellUniforms:Boolean, boxAttrs:Boolean = false, batchLib:String = "", extraFsIn:String = ""):String
        {
            return "#version 300 es\n" +
                "precision highp float;\n" +
                "in vec3 vWorld;\nin vec3 vLocalPos;\nin vec3 vLocalNormal;\nin vec3 vWorldNormalRaw;\n" +
                "in vec3 vNormalW;\nin vec3 vNormalV;\nin vec3 vViewPos;\nin vec2 vUV;\nin vec3 vVel;\n" +
                (boxAttrs ? "in vec4 vBox;\nin vec4 vWall;\nin vec4 vLook;\n" : "") +
                extraFsIn +
                "uniform vec3 uCamPos;\nuniform float uInteriorGlow;\nuniform float uRoadWetness;\n" +
                (useNoise ? "uniform sampler2D uNoise;\n" : "") +
                "layout(location = 0) out vec4 o0;\n" +
                "layout(location = 1) out vec4 o1;\n" +
                "layout(location = 2) out vec4 o2;\n" +
                "layout(location = 3) out vec4 o3;\n" +
                "layout(location = 4) out vec4 o4;\n" +
                "layout(location = 5) out vec4 o5;\n" +
                NycShaderLib.COMMON + NycShaderLib.LOOK_HASH + NycShaderLib.MATERIAL_TOOLS + NycShaderLib.FACADE_CELL +
                "void nycWriteGb(vec3 albedo, vec3 normalV, float rough, float metal, vec3 emissive, float ao) {\n" +
                "  vec3 nv = normalize(normalV);\n" +
                "  vec3 viewDirV = normalize(-vViewPos);\n" +
                "  if (dot(nv, viewDirV) < 0.0) nv = -nv;\n" +
                "  vec2 oct = packNormalOct(nv);\n" +
                "  float mOut = metal > 0.0 ? max(metal, 1.0 / 255.0) : 0.0;\n" +
                "  o0 = vec4(emissive, 1.0);\n" +
                "  o1 = vec4(oct, 0.0, 0.0);\n" +
                "  o2 = vec4(vVel.xy, vVel.z, clamp(ao, 0.0, 1.0));\n" +
                "  o3 = vec4(sqrt(max(albedo, vec3(0.0))), 0.0);\n" +
                "  o4 = vec4(clamp(1.0 - rough, 0.0, 1.0), mOut, 0.0, 1.0);\n" +
                "  o5 = vec4(dot(oct, oct) * 0.5, 0.0, 0.0, 1.0);\n" +
                "}\n" +
                (withCellUniforms ? "uniform float uWindowWidth;\nuniform float uFloorHeight;\n" +
                    "vec4 aBoxUnused() { return vec4(0.0); }\nvec4 aWallUnused() { return vec4(0.0); }\n" : "") +
                batchLib + "void main() {\n" + fsBody + "}\n";
        }

        // ---- Batch 43: ground, storefront interiors, awnings/blade signs, LED ----
        // Ground/water samplers and custom per-vertex attributes; program count
        // stays bounded (11 existing + 10 batch-43 = 21 <= MAX_PROGRAMS 24).
        private static const SHOP_GB_VS_IN:String = "layout(location = 3) in vec4 aShopWall;\nlayout(location = 4) in vec4 aShop;\n";
        private static const SHOP_GB_VS_OUT:String = "out vec4 vShopWall;\nflat out vec4 vShop;\n";
        private static const SHOP_GB_FS_IN:String = "in vec4 vShopWall;\nflat in vec4 vShop;\n";
        private static const SHOP_GB_VS_BODY:String = "  vShopWall = aShopWall; vShop = aShop;\n";

        private static const AWN_GB_VS_IN:String = "layout(location = 6) in vec4 aAwnCol;\nlayout(location = 7) in vec4 aAwnStyle;\n";
        private static const AWN_GB_VS_OUT:String = "flat out vec4 vAwnCol;\nflat out vec4 vAwnStyle;\nout float vAwnPart;\n";
        private static const AWN_GB_FS_IN:String = "flat in vec4 vAwnCol;\nflat in vec4 vAwnStyle;\nin float vAwnPart;\n";
        private static const AWN_GB_VS_BODY:String = "  vAwnCol = aAwnCol; vAwnStyle = aAwnStyle; vAwnPart = iColor.x;\n";

        private static const BLD_GB_VS_IN:String = "layout(location = 6) in vec4 aBladeCol;\nlayout(location = 7) in vec4 aBladeInfo;\n";
        private static const BLD_GB_VS_OUT:String = "flat out vec4 vBladeCol;\nflat out vec4 vBladeInfo;\n";
        private static const BLD_GB_FS_IN:String = "flat in vec4 vBladeCol;\nflat in vec4 vBladeInfo;\n";
        private static const BLD_GB_VS_BODY:String = "  vBladeCol = aBladeCol; vBladeInfo = aBladeInfo;\n";

        public static function groundRoadMaterial():ShaderMaterial
        {
            return makeTemplate("ground.road.v1", false, NycGroundShaders.ROAD_BODY,
                { uAsphalt: null, uSkyHorizon: { value: [0.4, 0.5, 0.6] }, uSkyTop: { value: [0.2, 0.35, 0.6] } },
                { uAsphalt: "repeat/linear/miplinear" }, true, false,
                NycGroundShaders.BASE + NycGroundShaders.GROUND_COMMON);
        }

        public static function groundSidewalkMaterial():ShaderMaterial
        {
            return makeTemplate("ground.sidewalk.v1", false, NycGroundShaders.SIDEWALK_BODY,
                { uCrack: null, uConcrete: null },
                { uCrack: "repeat/linear/miplinear", uConcrete: "repeat/linear/miplinear" }, true, false,
                NycGroundShaders.BASE + NycGroundShaders.GROUND_COMMON);
        }

        public static function groundCurbMaterial():ShaderMaterial
        {
            return makeTemplate("ground.curb.v1", false, NycGroundShaders.CURB_BODY,
                null, null, true, false,
                NycGroundShaders.BASE + NycGroundShaders.GROUND_COMMON, "", "", "", true);
        }

        public static function groundLawnMaterial(meadow:Boolean = false):ShaderMaterial
        {
            if (meadow) {
                return makeTemplate("ground.meadow.v1", false, NycGroundShaders.LAWN_BODY,
                    { uMeadow: { value: 1.0 } }, null, true, false,
                    NycGroundShaders.BASE + NycGroundShaders.GRASS + NycGroundShaders.LAWN_LIB);
            }
            return makeTemplate("ground.lawn.v1", false, NycGroundShaders.LAWN_BODY,
                { uMeadow: { value: 0.0 } }, null, true, false,
                NycGroundShaders.BASE + NycGroundShaders.GRASS + NycGroundShaders.LAWN_LIB);
        }

        public static function groundMeadowMaterial():ShaderMaterial
        {
            return groundLawnMaterial(true);
        }

        public static function groundParkPathMaterial():ShaderMaterial
        {
            return makeTemplate("ground.parkpath.v1", false, NycGroundShaders.PARK_PATH_BODY,
                { uPathBase: { value: hexToLinearArray(0x77736b) } }, null, true, false,
                NycGroundShaders.BASE + NycGroundShaders.GRASS + NycGroundShaders.GROUND_COMMON + NycGroundShaders.PARK_PATH_LIB);
        }

        public static function groundParkMaterial():ShaderMaterial
        {
            return makeTemplate("ground.park.v1", false, NycGroundShaders.PARK_GROUND_BODY,
                { uParkA: null, uParkB: null },
                { uParkA: "clamp/linear/miplinear", uParkB: "clamp/linear/miplinear" }, true, false,
                NycGroundShaders.BASE + NycGroundShaders.GRASS + NycGroundShaders.GROUND_COMMON);
        }

        public static function storefrontMaterial():ShaderMaterial
        {
            return makeTemplate("storefront.v1", false, NycGroundShaders.STOREFRONT_BODY,
                { uShopLabel: null, uShopAtlas: null },
                { uShopLabel: "clamp/linear/miplinear", uShopAtlas: "clamp/linear/miplinear" }, true, false,
                NycGroundShaders.BASE + NycGroundShaders.STOREFRONT_LIB,
                SHOP_GB_VS_IN, SHOP_GB_VS_OUT, SHOP_GB_VS_BODY, false, "");
        }

        public static function awningMaterial():ShaderMaterial
        {
            return makeTemplate("awning.v1", true, NycGroundShaders.AWNING_BODY,
                { uShopLabel: null },
                { uShopLabel: "clamp/linear/miplinear" }, false, false,
                NycGroundShaders.BASE + NycGroundShaders.AWNING_LIB,
                AWN_GB_VS_IN, AWN_GB_VS_OUT, AWN_GB_VS_BODY, true, "");
        }

        public static function bladeMaterial():ShaderMaterial
        {
            return makeTemplate("blade.v1", true, NycGroundShaders.BLADE_BODY,
                { uBladeAtlas: null },
                { uBladeAtlas: "clamp/linear/miplinear" }, false, false,
                NycGroundShaders.BASE + NycGroundShaders.BLADE_LIB,
                BLD_GB_VS_IN, BLD_GB_VS_OUT, BLD_GB_VS_BODY, false, "");
        }

        // Forward unlit HDR Times Square LED screen. NycDeferred wraps it with
        // getLinearForwardVariant (fog + tone-map chain) and skips G-buffer.
        public static function billboardLedMaterial():ShaderMaterial
        {
            var key:String = "led.billboard.forward.v1";
            var existing:ShaderMaterial = lookup(key);
            if (existing != null) return existing;
            var m:ShaderMaterial = new ShaderMaterial();
            m.name = "NycBillboardLed_" + key;
            m.vertexShader = NycGroundShaders.LED_VS;
            m.fragmentShader = NycGroundShaders.LED_FS;
            m.uniforms = {
                uAdSheet: { value: null },
                uNycTime: { value: 0.0 },
                uInteriorGlow: { value: 0.24 }
            };
            m.samplers = { uAdSheet: "clamp/linear/miplinear" };
            m.lights = false;
            m.transparent = false;
            m.depthTest = true;
            m.depthWrite = true;
            m.side = Material.DoubleSide;
            _registry[key] = m;
            _keys.push(key); // note: forward material, not drawn in G-buffer (no GbCustom_ prefix)
            return m;
        }

        public static function srgbHexToLinearArray(hex:uint):Array
        {
            return hexToLinearArray(hex);
        }

        private static function identityM4():Vector.<Number>
        {
            var m:Vector.<Number> = new Vector.<Number>(16, false);
            m[0] = 1; m[5] = 1; m[10] = 1; m[15] = 1;
            return m;
        }
    }
}
