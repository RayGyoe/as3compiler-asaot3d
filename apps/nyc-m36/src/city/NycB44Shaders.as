// NycB44Shaders -- batch 44 self-contained G-buffer (6-MRT) GLSL ES 3.00 shaders
// for the offline-baked slop-newyork@3c90d3d boroughs / park / landmark / roof data.
//
// Why custom materials with m.name = "GbCustom_..." instead of registering every
// batch-44 look in NycFacadeMaterials._registry: NycFacadeMaterials.MAX_PROGRAMS is
// pinned at 24 by FacadeBaseProbe (18 templates already registered). Every shader
// below writes the exact same 6 MRT layout as NycFacadeMaterials.nycWriteGb, and
// NycDeferred routes by the "GbCustom_" name prefix and fills uPrevProj/uPrevView/
// uPrevModel/uCamPos/uInteriorGlow per draw.
//
// Attribute binding contract (NativeShaderRenderer._bindAttributes):
//   aPos/aNormal/aUV alias to position/normal/uv; any other GLSL attribute name must
//   exist as an identically named geometry attribute. All instance-step attributes
//   carry BufferAttribute.divisor = 1. No hardcoded layout(location) on attributes.
package city
{
    import asaot.three.materials.ShaderMaterial;
    import asaot.three.materials.Material;

    public class NycB44Shaders
    {
        private static var _cache:Object = {};

        public static function baseUniforms(extra:Object = null):Object
        {
            var u:Object = {
                uPrevProj: { value: identity16() },
                uPrevView: { value: identity16() },
                uPrevModel: { value: identity16() },
                uCamPos: { value: [0, 0, 0] },
                uInteriorGlow: { value: 0.78 },
                uRoadWetness: { value: 0.38 }
            };
            if (extra != null) for (var k:String in extra) u[k] = extra[k];
            return u;
        }

        private static function identity16():Array
        {
            return [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1];
        }

        public static function makeMat(key:String, vsMain:String, fsPre:String, fsBody:String,
                                       uniforms:Object = null, samplers:Object = null, side:int = 0):ShaderMaterial
        {
            if (_cache[key] != null) return _cache[key];
            var m:ShaderMaterial = new ShaderMaterial();
            m.name = "GbCustom_b44_" + key;
            m.side = side == 1 ? Material.DoubleSide : Material.FrontSide;
            m.transparent = false;
            m.depthTest = true;
            m.depthWrite = true;
            m.vertexShader = "#version 300 es\nprecision highp float;\n" + VS_COMMON_HEAD + vsMain + "\n}\n";
            m.fragmentShader = "#version 300 es\nprecision highp float;\n" + FS_COMMON_HEAD + fsPre + "\nvoid main() {\n" + fsBody + "\n}\n";
            m.uniforms = baseUniforms(uniforms);
            m.samplers = samplers != null ? samplers : {};
            _cache[key] = m;
            return m;
        }

        private static const VS_COMMON_HEAD:String =
            "uniform mat4 modelMatrix;\nuniform mat4 modelViewMatrix;\nuniform mat4 projectionMatrix;\nuniform mat4 viewMatrix;\n" +
            "uniform vec3 uCamPos;\n" +
            "uniform mat4 uPrevProj;\nuniform mat4 uPrevView;\nuniform mat4 uPrevModel;\n" +
            "out vec3 vWorld;\nout vec3 vViewPos;\nout vec3 vVel;\nout vec3 vNormalV;\n" +
            "vec3 b44Srgb(float r, float g, float b) {\n" +
            "  vec3 c = vec3(r, g, b);\n  return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(vec3(0.04045), c));\n}\n";

        // Tail of main() once world position `wp` and view-space normal `vNormalV` are computed.
        private static const COMMON_CLIP_AND_BODY:String =
            "  vWorld = wp;\n  vec4 mv = viewMatrix * vec4(wp, 1.0);\n  vViewPos = mv.xyz;\n" +
            "  vec4 curClip = projectionMatrix * mv;\n" +
            "  vec4 prevViewP = uPrevView * vec4(wp, 1.0);\n" +
            "  vec4 prevClip = uPrevProj * prevViewP;\n" +
            "  if (curClip.w > 1e-4 && prevClip.w > 1e-4) vVel = vec3(curClip.xy / curClip.w - prevClip.xy / prevClip.w, mv.z - prevViewP.z);\n" +
            "  else vVel = vec3(0.0);\n" +
            "  gl_Position = curClip;\n";

        public static function stdVs(extraVsIn:String = "", extraVsOut:String = "", extraAssign:String = "", needUV:Boolean = true):String
        {
            var s:String = "in vec3 aPos;\nin vec3 aNormal;\n";
            if (needUV) s += "in vec2 aUV;\nout vec2 vUV;\n";
            s += extraVsIn + extraVsOut + "\nvoid main() {\n" +
                "  vec3 wp = (modelMatrix * vec4(aPos, 1.0)).xyz;\n" +
                "  vec3 wn = normalize(mat3(modelMatrix) * aNormal);\n" +
                "  vNormalV = normalize(mat3(viewMatrix) * wn);\n" +
                (needUV ? "  vUV = aUV;\n" : "") + extraAssign + "\n" + COMMON_CLIP_AND_BODY;
            return s;
        }

        private static const FS_COMMON_HEAD:String =
            "uniform vec3 uCamPos;\nuniform float uInteriorGlow;\nuniform float uRoadWetness;\n" +
            "in vec3 vWorld;\nin vec3 vViewPos;\nin vec3 vVel;\nin vec3 vNormalV;\n" +
            "layout(location = 0) out vec4 o0;\nlayout(location = 1) out vec4 o1;\n" +
            "layout(location = 2) out vec4 o2;\nlayout(location = 3) out vec4 o3;\n" +
            "layout(location = 4) out vec4 o4;\nlayout(location = 5) out vec4 o5;\n" +
            NycShaderLib.COMMON +
            "vec3 b44Srgb(float r, float g, float b) {\n" +
            "  vec3 c = vec3(r, g, b);\n  return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)), step(vec3(0.04045), c));\n}\n" +
            "float b44Hash12(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }\n" +
            "float b44ValueNoise(vec2 p) {\n" +
            "  vec2 i = floor(p), f = fract(p);\n  vec2 u = f * f * (3.0 - 2.0 * f);\n" +
            "  float a = b44Hash12(i), b = b44Hash12(i + vec2(1.0, 0.0));\n" +
            "  float c = b44Hash12(i + vec2(0.0, 1.0)), d = b44Hash12(i + vec2(1.0, 1.0));\n" +
            "  return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);\n}\n" +
            "float b44Integral(float t, float lo, float hi) {\n" +
            "  return floor(t) * (hi - lo) + (clamp(fract(t), lo, hi) - lo);\n}\n" +
            "float b44Pulse(float x, float a, float b, float w) {\n" +
            "  float hw = max(w, 0.0001) * 0.5;\n" +
            "  return (b44Integral(x + hw, a, b) - b44Integral(x - hw, a, b)) / (hw * 2.0);\n}\n" +
            "float b44Band(float at, float footprint, float a, float b) {\n" +
            "  return clamp(min(at + footprint * 0.5, b) - max(at - footprint * 0.5, a), 0.0, footprint) / max(footprint, 1e-6);\n}\n" +
            "float b44LineAA(float v, float w) {\n" +
            "  float aa = max(fwidth(v), 1e-4);\n  return 1.0 - smoothstep(w - aa, w + aa, abs(v));\n}\n" +
            "void b44WriteGb(vec3 albedo, vec3 normalV, float rough, float metal, vec3 emissive, float ao) {\n" +
            "  vec3 nv = normalize(normalV);\n" +
            "  vec3 viewDirV = normalize(-vViewPos);\n" +
            "  if (dot(nv, viewDirV) < 0.0) nv = -nv;\n" +
            "  vec2 oct = packNormalOct(nv);\n" +
            "  float mOut = metal > 0.0 ? max(metal, 1.0 / 255.0) : 0.0;\n" +
            "  o0 = vec4(emissive, 1.0);\n  o1 = vec4(oct, 0.0, 0.0);\n" +
            "  o2 = vec4(vVel.xy, vVel.z, clamp(ao, 0.0, 1.0));\n" +
            "  o3 = vec4(sqrt(max(albedo, vec3(0.0))), 0.0);\n" +
            "  o4 = vec4(clamp(1.0 - rough, 0.0, 1.0), mOut, 0.0, 1.0);\n" +
            "  o5 = vec4(dot(oct, oct) * 0.5, 0.0, 0.0, 1.0);\n}\n" +
            "float b44Night() { return smoothstep(0.7, 1.45, uInteriorGlow); }\n";

        // ---------------------------------------------------------------- static PBR (per-vertex surf c/m)
        private static var _pbrUMats:Object = {};

        // Material-level PBR params from offline grouping (c = [r,g,b,rough], m = [metal,er,eg,eb]).
        // Geometry carries only position + normal + index (6 floats/vertex instead of 17),
        // avoiding hundreds of MB of per-vertex uniform-color Vector.<Number> copies on 32-bit.
        public static function staticPbrUniformMat(c:Array, m:Array):ShaderMaterial
        {
            var key:String = Number(c[0]).toFixed(4) + "," + Number(c[1]).toFixed(4) + "," + Number(c[2]).toFixed(4) + "," + Number(c[3]).toFixed(4) + "|" +
                Number(m[0]).toFixed(4) + "," + Number(m[1]).toFixed(4) + "," + Number(m[2]).toFixed(4) + "," + Number(m[3]).toFixed(4);
            if (_pbrUMats[key] != null) return _pbrUMats[key] as ShaderMaterial;
            var vs:String = stdVs("", "", "", false);
            var fsPre:String = "uniform vec4 uSurfC;\nuniform vec4 uSurfM;\n";
            var fsBody:String = "b44WriteGb(uSurfC.rgb, vNormalV, clamp(uSurfC.a, 0.04, 1.0), clamp(uSurfM.x, 0.0, 1.0), uSurfM.yzw, 1.0);";
            var mat:ShaderMaterial = makeMat("staticPbrU_" + _countPbrKeys() , vs, fsPre, fsBody,
                { uSurfC: { value: [Number(c[0]), Number(c[1]), Number(c[2]), Number(c[3])] },
                  uSurfM: { value: [Number(m[0]), Number(m[1]), Number(m[2]), Number(m[3])] } });
            mat.name = "GbCustom_b44_staticPbr";
            _pbrUMats[key] = mat;
            return mat;
        }

        private static function _countPbrKeys():int
        {
            var n:int = 0;
            for (var k:String in _pbrUMats) n++;
            return n;
        }

        // ---------------------------------------------------------------- borough land use carpet (boroughs.js:1050-1135)
        public static function landMat(zones:Array, lu:Object):ShaderMaterial
        {
            var z0s:String = "", z1s:String = "";
            var n:int = zones.length;
            for (var i:int = 0; i < n; i++) {
                var z:Array = zones[i] as Array;
                if (i > 0) { z0s += ", "; z1s += ", "; }
                z0s += "vec4(" + Number(z[0]).toFixed(6) + "," + Number(z[1]).toFixed(6) + "," + Number(z[2]).toFixed(3) + "," + Number(z[3]).toFixed(3) + ")";
                z1s += "vec4(" + Number(z[4]).toFixed(4) + "," + Number(z[5]).toFixed(4) + "," + Number(z[6]).toFixed(4) + "," + Number(z[7]).toFixed(4) + ")";
            }
            var luMinX:Number = Number(lu["minX"]), luMinZ:Number = Number(lu["minZ"]);
            var luSX:Number = 1.0 / (Number(lu["maxX"]) - luMinX), luSZ:Number = 1.0 / (Number(lu["maxZ"]) - luMinZ);
            var fsPre:String = "in vec3 vNormalW;\nuniform sampler2D uLandUse;\nuniform sampler2D uZone;\n" +
                "const int B44_ZN = " + n + ";\n" +
                "const vec4 B44_ZP0[" + n + "] = vec4[" + n + "](" + z0s + ");\n" +
                "const vec4 B44_ZP1[" + n + "] = vec4[" + n + "](" + z1s + ");\n" +
                "const vec4 B44_LUUV = vec4(" + luMinX.toFixed(2) + "," + luMinZ.toFixed(2) + "," + luSX.toFixed(8) + "," + luSZ.toFixed(8) + ");\n";
            var fsBody:String =
                "vec2 wp = vWorld.xz;\n" +
                "vec2 luUV = vec2(wp.x - B44_LUUV.x, wp.y - B44_LUUV.y) * vec2(B44_LUUV.z, B44_LUUV.w);\n" +
                "vec4 lu = texture(uLandUse, luUV);\n" +
                "float zid = floor(texture(uZone, luUV).r * 255.0 + 0.5);\n" +
                "vec4 zp0 = B44_ZP0[0], zp1 = B44_ZP1[0];\n" +
                "for (int k = 1; k < B44_ZN; k++) { if (abs(zid - float(k)) < 0.5) { zp0 = B44_ZP0[k]; zp1 = B44_ZP1[k]; } }\n" +
                "float dx = wp.x - zp0.z, dz = wp.y - zp0.w;\n" +
                "float gu = (dx * zp0.x + dz * zp0.y) / zp1.x;\n" +
                "float gv = (dz * zp0.x - dx * zp0.y) / zp1.y;\n" +
                "float fwU = fwidth(gu), fwV = fwidth(gv);\n" +
                "float hu = zp1.z * 0.5 / zp1.x, hv = zp1.w * 0.5 / zp1.y;\n" +
                "float swU = 2.2 / zp1.x, swV = 2.2 / zp1.y;\n" +
                "float inBlock = b44Pulse(gu, hu, 1.0 - hu, fwU) * b44Pulse(gv, hv, 1.0 - hv, fwV);\n" +
                "float inLots = b44Pulse(gu, hu + swU, 1.0 - hu - swU, fwU) * b44Pulse(gv, hv + swV, 1.0 - hv - swV, fwV);\n" +
                "float lotsU = max(floor(zp1.x / 8.5), 1.0);\n" +
                "float lotCoord = gu * lotsU;\n" +
                "vec2 lotId = vec2(floor(lotCoord), floor(gv) * 3.0 + floor(fract(gv) * 3.0));\n" +
                "float lotHash = b44Hash12(lotId + vec2(zp0.z * 0.013, zp0.w * 0.017));\n" +
                "float lotDetail = 1.0 - smoothstep(0.35, 1.1, max(fwU * lotsU, fwV * 3.0));\n" +
                "vec3 cTar = b44Srgb(0.30, 0.30, 0.29), cGreyRoof = b44Srgb(0.50, 0.495, 0.48);\n" +
                "vec3 cLightRoof = b44Srgb(0.72, 0.71, 0.69), cBrownRoof = b44Srgb(0.46, 0.34, 0.28);\n" +
                "vec3 roofVar = mix(mix(cTar, cGreyRoof, step(0.38, lotHash)), mix(cBrownRoof, cLightRoof, step(0.86, lotHash)), step(0.66, lotHash));\n" +
                "vec3 roofCol = mix(b44Srgb(0.43, 0.41, 0.39), roofVar, lotDetail);\n" +
                "float yardBand = b44Pulse(fract(gv), 0.36, 0.64, fwV);\n" +
                "float treeNoise = b44ValueNoise(wp * 0.11);\n" +
                "vec3 cTree = mix(b44Srgb(0.19, 0.26, 0.13), b44Srgb(0.30, 0.37, 0.19), treeNoise);\n" +
                "float yardAmount = clamp((yardBand * 0.85 + lu.b * 0.35) * smoothstep(0.25, 0.65, treeNoise + lu.b * 0.3), 0.0, 1.0);\n" +
                "vec3 lotsCol = mix(roofCol, cTree, yardAmount);\n" +
                "vec3 cAsphalt = b44Srgb(0.30, 0.30, 0.31), cSidewalk = b44Srgb(0.56, 0.55, 0.53);\n" +
                "vec3 urban = mix(cAsphalt, mix(cSidewalk, lotsCol, clamp(inLots / max(inBlock, 0.001), 0.0, 1.0)), inBlock);\n" +
                "float reachU = min(3.2 / zp1.x, hu * 0.9), reachV = min(3.2 / zp1.y, hv * 0.9);\n" +
                "float curbZone = b44Pulse(gu, hu - reachU, 1.0 - hu + reachU, fwU) * b44Pulse(gv, hv - reachV, 1.0 - hv + reachV, fwV);\n" +
                "float treeBand = max(curbZone - inLots, 0.0);\n" +
                "float crowns = smoothstep(0.42, 0.62, b44ValueNoise(wp * 0.16 + vec2(zp0.z, zp0.w) * 0.01));\n" +
                "float canopyFar = smoothstep(1.2, 4.0, max(fwU * zp1.x, fwV * zp1.y));\n" +
                "float streetTrees = treeBand * mix(crowns, 0.5, canopyFar) * (1.0 - lu.g);\n" +
                "urban = mix(urban, cTree * 1.12, streetTrees);\n" +
                "float indCell = b44Hash12(floor(wp / 26.0));\n" +
                "vec3 cIndustry = mix(b44Srgb(0.50, 0.49, 0.47), mix(b44Srgb(0.70, 0.69, 0.67), b44Srgb(0.52, 0.42, 0.35), step(0.82, indCell)), step(0.45, indCell));\n" +
                "float woods = smoothstep(0.35, 0.7, b44ValueNoise(wp * 0.045) + treeNoise * 0.35);\n" +
                "vec3 cPark = mix(b44Srgb(0.36, 0.45, 0.2), cTree, woods);\n" +
                "vec3 cCemetery = mix(b44Srgb(0.40, 0.48, 0.27), b44Srgb(0.66, 0.66, 0.64), step(0.8, b44Hash12(floor(wp * 0.5))) * 0.5);\n" +
                "float marshN = b44ValueNoise(wp * 0.02);\n" +
                "vec3 cMarsh = mix(mix(b44Srgb(0.47, 0.5, 0.31), b44Srgb(0.36, 0.43, 0.24), treeNoise), b44Srgb(0.22, 0.26, 0.28), smoothstep(0.47, 0.5, marshN) * (1.0 - smoothstep(0.5, 0.53, marshN)));\n" +
                "float park = lu.r;\n" +
                "float cemeteryMix = park * lu.b;\n" +
                "vec3 col = mix(urban, cIndustry, lu.g * (1.0 - lu.b * 0.6));\n" +
                "col = mix(col, cMarsh, lu.a);\n" +
                "col = mix(col, mix(cPark, cCemetery, smoothstep(0.4, 0.8, cemeteryMix)), park);\n" +
                "float slope = 1.0 - clamp(normalize(vNormalW).y, 0.0, 1.0);\n" +
                "float colCoord = (wp.y + wp.x * 0.35) / 3.4;\n" +
                "float colId = floor(colCoord), colFw = fwidth(colCoord);\n" +
                "float colDetail = 1.0 - smoothstep(0.3, 1.0, colFw);\n" +
                "float colHash = b44Hash12(vec2(colId, floor(vWorld.y / 13.0 + b44Hash12(vec2(colId, 7.0)) * 3.0)));\n" +
                "float joint = (1.0 - b44Pulse(fract(colCoord), 0.07, 0.93, colFw)) * colDetail;\n" +
                "float rockN = b44ValueNoise(vec2((wp.x + wp.y) * 0.12, vWorld.y * 0.05));\n" +
                "float rust = smoothstep(0.55, 0.85, b44ValueNoise(wp * 0.03 + vWorld.y * 0.02)) * 0.6;\n" +
                "vec3 rockBase = mix(mix(b44Srgb(0.25, 0.235, 0.22), b44Srgb(0.40, 0.37, 0.33), rockN), b44Srgb(0.42, 0.31, 0.23), rust);\n" +
                "vec3 rockCol = rockBase * mix(1.0, 0.82 + colHash * 0.3, colDetail) * (1.0 - joint * 0.45);\n" +
                "float ledges = smoothstep(0.6, 0.78, b44ValueNoise(vec2((wp.x + wp.y) * 0.08, vWorld.y * 0.3)) + treeNoise * 0.2);\n" +
                "vec3 rock = mix(rockCol, cTree * 0.9, ledges * 0.8);\n" +
                "col = mix(col, cTree, smoothstep(0.04, 0.12, slope));\n" +
                "col = mix(col, rock, smoothstep(0.28, 0.5, slope));\n" +
                "float flatG = 1.0 - smoothstep(0.1, 0.3, slope);\n" +
                "float street = (1.0 - inBlock) * (1.0 - park) * (1.0 - lu.a) * flatG;\n" +
                "float windowGlow = inLots * (step(0.9, lotHash) * lotDetail + (1.0 - lotDetail) * 0.1) * (1.0 - park) * flatG;\n" +
                "vec3 em = vec3(1.0, 0.62, 0.3) * (street * 0.55 + windowGlow * 0.18) * b44Night();\n" +
                "b44WriteGb(col, vNormalV, mix(0.9, 0.97, park), 0.0, em, 1.0);";
            var vs:String = stdVs("", "out vec3 vNormalW;\n", "  vNormalW = wn;", false);
            return makeMat("land", vs, fsPre, fsBody,
                { uLandUse: { value: null }, uZone: { value: null } },
                { uLandUse: "clamp/linear/miplinear", uZone: "clamp/nearest/none" });
        }

        public static function bulkMat():ShaderMaterial
        {
            var vs:String = stdVs("", "", "", false);
            var fsBody:String =
                "float courseV = vWorld.y / 0.85;\n" +
                "float course = b44Pulse(courseV, 0.0, 0.92, fwidth(courseV));\n" +
                "float n = b44ValueNoise(vec2((vWorld.x + vWorld.z) * 0.09, vWorld.y * 0.6));\n" +
                "vec3 stone = mix(b44Srgb(0.42, 0.41, 0.39), b44Srgb(0.55, 0.53, 0.50), n) * mix(0.8, 1.0, course);\n" +
                "float wet = 1.0 - smoothstep(-1.95, -1.0, vWorld.y);\n" +
                "b44WriteGb(mix(stone, b44Srgb(0.2, 0.22, 0.18), wet * 0.85), vNormalV, mix(0.9, 0.45, wet), 0.0, vec3(0.0), 1.0);";
            return makeMat("bulk", vs, "", fsBody);
        }

        public static function crownMat():ShaderMaterial
        {
            var vs:String = stdVs("", "out vec3 vNormalW;\nout vec2 vUvC;\n", "  vNormalW = wn; vUvC = aUV;\n", true);
            var fsPre:String = "in vec3 vNormalW;\nin vec2 vUvC;\n";
            var fsBody:String =
                "float isVertFace = 1.0 - step(0.70, abs(vNormalW.y));\n" +
                "float bayCoord = vUvC.x * 7.0;\n" +
                "float bayIdx = floor(bayCoord), bayUVx = fract(bayCoord);\n" +
                "float bayCenterNorm = ((bayIdx + 0.5) / 7.0 - 0.5) * 2.0;\n" +
                "float inInnerBays = step(abs(bayCenterNorm), 0.78);\n" +
                "float archProfile = 1.0 - bayCenterNorm * bayCenterNorm * 0.72;\n" +
                "float vBase = 0.14 + archProfile * 0.10, vApex = vBase + archProfile * 0.56;\n" +
                "float tY = clamp((vUvC.y - vBase) / max(0.04, vApex - vBase), 0.0, 1.0);\n" +
                "float halfTriOuter = 0.36 * (1.0 - tY), halfTriInner = 0.28 * (1.0 - tY * 1.06);\n" +
                "float distFromCenter = abs(bayUVx - 0.5);\n" +
                "float inYOuter = step(vBase, vUvC.y) * step(vUvC.y, vApex);\n" +
                "float inYInner = step(vBase + 0.035, vUvC.y) * step(vUvC.y, vApex - 0.035);\n" +
                "float outerTri = step(distFromCenter, halfTriOuter) * inYOuter * inInnerBays * isVertFace;\n" +
                "float innerGlass = step(distFromCenter, max(0.0, halfTriInner)) * inYInner * inInnerBays * isVertFace;\n" +
                "float radialSeam = b44LineAA(fract(vUvC.x * 14.0) - 0.5, 0.045) * isVertFace;\n" +
                "vec3 cSteel = b44Srgb(228.0/255.0, 237.0/255.0, 245.0/255.0), cSeam = b44Srgb(142.0/255.0, 155.0/255.0, 168.0/255.0);\n" +
                "vec3 cFrame = b44Srgb(40.0/255.0, 50.0/255.0, 60.0/255.0), cGlass = b44Srgb(22.0/255.0, 36.0/255.0, 50.0/255.0);\n" +
                "vec3 cGold = b44Srgb(1.0, 224.0/255.0, 148.0/255.0);\n" +
                "float glowAmt = clamp(uInteriorGlow * 0.85 + 0.28, 0.28, 1.0);\n" +
                "vec3 steelSurface = mix(cSteel, cSeam, radialSeam * 0.55);\n" +
                "vec3 glassCol = mix(cGlass, cGold, glowAmt * 0.78);\n" +
                "vec3 albedo = mix(mix(steelSurface, cFrame, outerTri), glassCol, innerGlass);\n" +
                "float rough = mix(0.10 + radialSeam * 0.18, 0.05, innerGlass);\n" +
                "float metal = mix(0.88, 0.15, outerTri);\n" +
                "float glowFactor = max(0.42, uInteriorGlow);\n" +
                "vec3 em = cGold * (innerGlass * 1.85 + outerTri * 0.18 + 0.08) * glowFactor;\n" +
                "b44WriteGb(albedo, vNormalV, rough, metal, em, 1.0);";
            return makeMat("crown", vs, fsPre, fsBody);
        }

        public static function metSignMat():ShaderMaterial
        {
            var vs:String = stdVs("", "", "", true);
            var fsPre:String = "in vec2 vUV;\nuniform sampler2D uMetLife;\n";
            var fsBody:String =
                "vec3 texC = texture(uMetLife, vec2(vUV.x, 1.0 - vUV.y)).rgb;\n" +
                "vec3 linC = mix(texC / 12.92, pow((texC + 0.055) / 1.055, vec3(2.4)), step(vec3(0.04045), texC));\n" +
                "b44WriteGb(linC, vNormalV, 0.55, 0.0, linC * (0.08 + uInteriorGlow * 0.55), 1.0);";
            return makeMat("metSign", vs, fsPre, fsBody,
                { uMetLife: { value: null } }, { uMetLife: "clamp/linear/none" });
        }

        public static function waterMat(harbourY:Number, parkBounds:Array):ShaderMaterial
        {
            var vs:String = stdVs("", "out vec3 vNormalW;\n", "  vNormalW = wn;", false);
            var fsPre:String = "in vec3 vNormalW;\nuniform sampler2D uWaterWave;\nuniform float uTime;\nuniform float uHarbourY;\nuniform vec4 uParkBounds;\n" +
                "uniform vec3 uCamRight;\nuniform vec3 uCamUp;\nuniform vec3 uCamBack;\n";
            var fsBody:String =
                "vec2 wp = vWorld.xz;\n" +
                "float inPark = step(uParkBounds.x, vWorld.x) * step(vWorld.x, uParkBounds.z) * step(uParkBounds.y, vWorld.z) * step(vWorld.z, uParkBounds.w);\n" +
                "float pond = max(smoothstep(uHarbourY + 1.0, uHarbourY + 2.0, vWorld.y), inPark);\n" +
                "float t = uTime;\n" +
                "vec2 q = wp * mix(1.0, 2.6, pond);\n" +
                "float gustA = b44ValueNoise(wp * 0.0047 + vec2(t * 0.011, t * -0.007));\n" +
                "float gustB = b44ValueNoise(wp * 0.0135 + vec2(t * -0.009, t * 0.013) + 31.7);\n" +
                "float gust = smoothstep(0.18, 0.82, gustA * 0.62 + gustB * 0.38);\n" +
                "float energy = mix(0.45, 1.3, gust) * mix(1.0, 0.42, pond);\n" +
                "vec2 slope = vec2(0.0);\nfloat variance = energy * energy * 0.0022;\nfloat crest = 0.0;\n" +
                "float Ls[4] = float[4](61.0, 23.3, 8.7, 3.3);\n" +
                "float rots[4] = float[4](0.0, 1.93, 4.07, 2.71);\n" +
                "float sigs[4] = float[4](0.052, 0.06, 0.064, 0.064);\n" +
                "for (int i = 0; i < 4; i++) {\n" +
                "  float L = Ls[i], c = cos(rots[i]), s = sin(rots[i]), sigma = sigs[i];\n" +
                "  float speed = (0.8 * sqrt(L / 9.0)) / L;\n" +
                "  vec2 uvW = vec2(q.x * c - q.y * s, q.x * s + q.y * c) / L + vec2(cos(0.3) * speed, sin(0.3) * speed) * t;\n" +
                "  vec4 tx = texture(uWaterWave, uvW);\n" +
                "  vec2 sw = (tx.rg - 0.5) * 10.0;\n" +
                "  float sz = tx.b * 5.0; sz = sz * sz;\n" +
                "  float sh = (tx.a - 0.5) * 8.0;\n" +
                "  float amp = energy * sigma;\n" +
                "  slope += vec2(sw.x * c + sw.y * s, sw.y * c - sw.x * s) * amp;\n" +
                "  variance += max(sz - dot(sw, sw), 0.0) * amp * amp;\n" +
                "  crest += sh * sigma;\n" +
                "}\n" +
                "float flatTop = smoothstep(0.5, 0.9, normalize(vNormalW).y);\n" +
                "vec3 waterNormal = normalize(mix(normalize(vNormalW), vec3(-slope.x, 1.0, -slope.y), flatTop));\n" +
                "vec3 waterNormalV = normalize(vec3(dot(waterNormal, uCamRight), dot(waterNormal, uCamUp), dot(waterNormal, uCamBack)));\n" +
                "float rough = clamp(pow(variance, 0.25) + pond * 0.05, 0.08, 0.65);\n" +
                "vec3 viewDir = normalize(uCamPos - vWorld);\n" +
                "float fresnel = pow(1.0 - clamp(dot(waterNormal, viewDir), 0.0, 1.0), 5.0) * 0.98 + 0.02;\n" +
                "float metal = clamp(fresnel * 1.6, 0.0, 0.9);\n" +
                "float silt = b44ValueNoise(wp * 0.0031 + 7.3);\n" +
                "vec3 body = mix(b44Srgb(22.0/255.0,45.0/255.0,44.0/255.0), b44Srgb(46.0/255.0,63.0/255.0,54.0/255.0), smoothstep(0.25, 0.85, silt));\n" +
                "vec3 lake = mix(b44Srgb(36.0/255.0,50.0/255.0,31.0/255.0), b44Srgb(51.0/255.0,64.0/255.0,42.0/255.0), silt);\n" +
                "float crestTint = smoothstep(0.6, 2.4, crest * 4.0) * 0.35 + 1.0;\n" +
                "vec3 albedo = mix(body, lake, pond) * crestTint;\n" +
                "b44WriteGb(albedo, waterNormalV, rough, metal, vec3(0.0), 1.0);";
            return makeMat("water", vs, fsPre, fsBody,
                { uWaterWave: { value: null }, uTime: { value: 0.0 }, uHarbourY: { value: harbourY },
                  uCamRight: { value: [1, 0, 0] }, uCamUp: { value: [0, 1, 0] }, uCamBack: { value: [0, 0, 1] },
                  uParkBounds: { value: [Number(parkBounds[0]), Number(parkBounds[1]), Number(parkBounds[2]), Number(parkBounds[3])] } },
                { uWaterWave: "repeat/linear/miplinear" }, 1);
        }

        public static function outerMat():ShaderMaterial
        {
            var vs:String =
                "in vec3 aPos;\nin vec3 aNormal;\n" +
                "in vec4 iXform;\nin vec4 iSize;\nin vec4 iColor;\n" +
                "flat out vec4 vBInfo;\nflat out vec4 vBCol;\nout vec3 vNormL;\nout vec3 vP;\n" +
                "void main() {\n" +
                "  float c = cos(iXform.w), s = sin(iXform.w);\n" +
                "  vec3 lp = aPos * iSize.xyz;\n" +
                "  vec3 wp = vec3(iXform.x + lp.x * c + lp.z * s, iXform.y + lp.y, iXform.z - lp.x * s + lp.z * c);\n" +
                "  vec3 ln = vec3(aNormal.x * c + aNormal.z * s, aNormal.y, -aNormal.x * s + aNormal.z * c);\n" +
                "  vNormalV = normalize(mat3(viewMatrix) * ln);\n  vNormL = aNormal;\n  vP = aPos;\n" +
                "  vBInfo = iSize; vBCol = iColor;\n" +
                COMMON_CLIP_AND_BODY;
            var fsPre:String =
                "in vec3 vP;\nflat in vec4 vBInfo;\nflat in vec4 vBCol;\nin vec3 vNormL;\n" +
                "float b44Pick(float st, float a, float b, float c, float d, float e) {\n" +
                "  return st < 0.5 ? a : (st < 1.5 ? b : (st < 2.5 ? c : (st < 3.5 ? d : e)));\n}\n";
            var fsBody:String =
                "float isRoof = step(0.5, vNormL.y);\n" +
                "float faceX = step(0.5, abs(vNormL.x));\n" +
                "float wallW = mix(vBInfo.x, vBInfo.z, faceX);\n" +
                "float u = (mix(vP.x, vP.z, faceX) + 0.5) * wallW + vBInfo.w * 3.7;\n" +
                "float y = vP.y * vBInfo.y;\n" +
                "float style = vBCol.w;\n" +
                "float bay = b44Pick(style, 3.0, 1.6, 4.8, 2.2, 2.6);\n" +
                "float floorH = b44Pick(style, 3.1, 3.7, 4.6, 3.3, 3.4);\n" +
                "float winW = b44Pick(style, 0.44, 0.88, 0.62, 0.96, 0.46);\n" +
                "float winH = b44Pick(style, 0.54, 0.74, 0.46, 0.44, 0.56);\n" +
                "float litProb = b44Pick(style, 0.32, 0.36, 0.14, 0.3, 0.3);\n" +
                "float glassy = b44Pick(style, 0.15, 1.0, 0.1, 0.35, 0.15);\n" +
                "float gu = u / bay, gv = y / floorH;\n" +
                "float fwU = fwidth(gu), fwV = fwidth(gv);\n" +
                "float winMask = b44Pulse(gu, 0.5 - winW * 0.5, 0.5 + winW * 0.5, fwU) * b44Pulse(gv, 0.42 - winH * 0.5, 0.42 + winH * 0.5, fwV) * (1.0 - isRoof) * step(1.0, gv) * (1.0 - step(vBInfo.y - 1.2, y));\n" +
                "float cellHash = b44Hash12(floor(vec2(gu, gv)) + vec2(vBInfo.w * 0.61, vBInfo.w * 1.37));\n" +
                "float far = smoothstep(0.35, 1.2, max(fwU, fwV));\n" +
                "float lit = mix(step(cellHash, litProb), litProb, far);\n" +
                "float bHash = fract(vBInfo.w * 0.1373);\n" +
                "float grime = b44ValueNoise(vec2(u * 0.45, y * 0.05 + vBInfo.w));\n" +
                "float fwY = fwidth(y);\n" +
                "float parapet = smoothstep(-fwY, fwY, y - (vBInfo.y - 0.85)) * (1.0 - isRoof);\n" +
                "vec3 wallBase = vBCol.rgb * (0.84 + bHash * 0.3) * mix(0.78, 1.0, smoothstep(0.0, 9.0, y));\n" +
                "vec3 wallCol = mix(wallBase * mix(0.86, 1.07, grime), wallBase * mix(0.62, 1.3, step(0.55, bHash)), parapet);\n" +
                "float storefront = (1.0 - step(4.2, y)) * (1.0 - isRoof);\n" +
                "float frameMask = b44Pulse(gu, 0.45 - winW * 0.5, 0.55 + winW * 0.5, fwU) * b44Pulse(gv, 0.36 - winH * 0.5, 0.45 + winH * 0.5, fwV) * (1.0 - isRoof) * step(1.0, gv) * (1.0 - step(vBInfo.y - 1.2, y));\n" +
                "float frame = max(frameMask - winMask, 0.0);\n" +
                "vec3 cFrame = vec3(1.0, 0.98, 0.94) * b44Pick(style, 0.58, 0.04, 0.05, 0.34, 0.5);\n" +
                "float winHash = b44Hash12(floor(vec2(gu, gv)) + vec2(vBInfo.w * 1.91, 5.3));\n" +
                "float blinds = mix(step(0.84, winHash), 0.16, far) * (1.0 - glassy);\n" +
                "vec3 cGlass = mix(mix(vec3(0.012, 0.014, 0.017), vec3(0.05, 0.065, 0.08), glassy), b44Srgb(0.56, 0.53, 0.47), blinds);\n" +
                "vec3 roofCol = mix(b44Srgb(0.30, 0.30, 0.31), b44Srgb(0.66, 0.66, 0.65), step(0.72, bHash));\n" +
                "vec3 col = mix(wallCol, cFrame, frame);\n" +
                "col = mix(col, cGlass, winMask);\n" +
                "col = mix(col, vec3(0.09, 0.085, 0.08), storefront * 0.65);\n" +
                "col = mix(col, roofCol, isRoof);\n" +
                "float rough = mix(mix(0.86, 0.5, frame), mix(0.14, 0.06, glassy), winMask);\n" +
                "float metal = winMask * glassy * 0.6;\n" +
                "vec3 warm = mix(vec3(1.0, 0.66, 0.36), vec3(0.92, 0.86, 0.76), step(0.78, cellHash));\n" +
                "float dimmer = mix(fract(cellHash * 13.7) * 0.75 + 0.25, 0.62, far);\n" +
                "float shop = storefront * step(0.35, b44Hash12(vec2(floor(gu), vBInfo.w))) * 0.8;\n" +
                "vec3 em = warm * (winMask * lit * dimmer + shop) * (b44Night() * 0.95 + uInteriorGlow * 0.1);\n" +
                "b44WriteGb(col, vNormalV, rough, metal, em, 1.0);";
            return makeMat("outer", vs, fsPre, fsBody);
        }

        // ---------------------------------------------------------------- Fire escapes (fire-escapes.js:203-306 verbatim logic)
        public static function feMat():ShaderMaterial
        {
            var vs:String =
                "in vec3 aPos;\nin vec3 aNormal;\nin vec4 aPart;\nin vec3 aBars;\n" +
                "in vec4 feOrigin;\nin vec4 escapeSize;\nin vec4 escapePlace;\n" +
                "out vec4 vPart;\nout vec3 vPattern;\nout vec2 vEscapeView;\nout float vStyle;\nout vec3 vPaint;\n" +
                "void main() {\n" +
                "  float level = aPart.x + escapePlace.z;\n" +
                "  float storey = escapeSize.x, landings = escapeSize.y, climb = escapeSize.z, width = escapeSize.w;\n" +
                "  float onFlight = step(abs(aPart.y - 1.0), 0.5), onHighest = step(abs(aPart.y - 3.0), 0.5);\n" +
                "  float turn = mod(level, 2.0) * onFlight * -2.0 + 1.0;\n" +
                "  float height = aPos.y + aPart.w * mix(storey, climb, onHighest);\n" +
                "  vec3 localP = vec3(aPos.x * turn + aPart.z * (width - 3.4) * 0.5, height + level * storey, (aPos.z - 0.17) * turn + 0.17);\n" +
                "  float last = landings - 1.0;\n" +
                "  float isOnHighest = onHighest;\n" +
                "  float shown = mix(mix(step(level, last - onFlight + 0.5), step(level, 0.5), step(abs(aPart.y - 2.0), 0.5)), isOnHighest * step(0.1, climb), isOnHighest);\n" +
                "  vec3 offL = (localP - aPos) * shown;\n" +
                "  float cs = escapePlace.x, sn = escapePlace.y;\n" +
                "  vec3 turnedOff = vec3(offL.x * cs + offL.z * sn, offL.y, offL.z * cs - offL.x * sn);\n" +
                "  vec3 baseWorld = vec3(aPos.x * cs + aPos.z * sn, aPos.y, aPos.z * cs - aPos.x * sn) + feOrigin.xyz;\n" +
                "  vec3 wp = baseWorld + turnedOff;\n" +
                "  vec3 wnL = vec3(aNormal.x * turn, aNormal.y, aNormal.z * turn);\n" +
                "  vec3 wn = vec3(wnL.x * cs + wnL.z * sn, wnL.y, wnL.z * cs - wnL.x * sn);\n" +
                "  vNormalV = normalize(mat3(viewMatrix) * wn);\n" +
                "  float kind = aBars.z;\n" +
                "  float across = mix(mix(aBars.x, localP.x, step(abs(kind - 1.0), 0.5) + step(abs(kind - 5.0), 0.5)), height, step(abs(kind - 4.0), 0.5));\n" +
                "  vPattern = vec3(across, aBars.y, kind);\n" +
                "  vec3 toCamL = uCamPos - wp;\n" +
                "  float tx = toCamL.x * cs - toCamL.z * sn, tz = toCamL.x * sn + toCamL.z * cs;\n" +
                "  float onSide = step(abs(kind - 2.0), 0.5) + step(abs(kind - 6.0), 0.5), onDeck = step(abs(kind - 3.0), 0.5);\n" +
                "  float upright = step(abs(kind - 4.0), 0.5) + step(abs(kind - 7.0), 0.5);\n" +
                "  vEscapeView = vec2(mix(mix(tx, tz, onSide + onDeck), toCamL.y, upright), mix(mix(tz, tx, onSide), toCamL.y, onDeck));\n" +
                "  vStyle = escapePlace.w;\n" +
                "  float ph = fract(escapePlace.w * 7.31);\n" +
                "  vec3 pal[12] = vec3[12](b44Srgb(27.0/255.0,29.0/255.0,31.0/255.0),b44Srgb(34.0/255.0,37.0/255.0,39.0/255.0),b44Srgb(21.0/255.0,25.0/255.0,26.0/255.0),b44Srgb(30.0/255.0,31.0/255.0,32.0/255.0),b44Srgb(27.0/255.0,29.0/255.0,31.0/255.0),b44Srgb(34.0/255.0,37.0/255.0,39.0/255.0),b44Srgb(21.0/255.0,25.0/255.0,26.0/255.0),b44Srgb(35.0/255.0,48.0/255.0,42.0/255.0),b44Srgb(51.0/255.0,40.0/255.0,31.0/255.0),b44Srgb(84.0/255.0,41.0/255.0,31.0/255.0),b44Srgb(93.0/255.0,96.0/255.0,97.0/255.0),b44Srgb(143.0/255.0,134.0/255.0,114.0/255.0));\n" +
                "  int pi = int(clamp(floor(ph * 12.0), 0.0, 11.0));\n" +
                "  vPaint = pal[pi];\n" +
                COMMON_CLIP_AND_BODY;
            var fsPre:String =
                "in vec4 vPart;\nin vec3 vPattern;\nin vec2 vEscapeView;\nin float vStyle;\nin vec3 vPaint;\n" +
                "float feRow(float u, float period, float w, float d, float fu, float slope) {\n" +
                "  float halfW = min(slope * (d * 0.5) / period + (w * 0.5) / period, 0.5);\n" +
                "  return b44Pulse(fract(u / period + 0.5), 0.5 - halfW, halfW + 0.5, fu / period);\n}\n";
            var fsBody:String =
                "float u = vPattern.x, v = vPattern.y, id = vPattern.z;\n" +
                "float fu = max(fwidth(u), 0.0001), fv = max(fwidth(v), 0.0001);\n" +
                "float slope = min(abs(vEscapeView.x) / max(abs(vEscapeView.y), 0.001), 20.0);\n" +
                "float alpha = 1.0;\n" +
                "if (id > 6.5) {\n" +
                "  float deep = min(slope * 0.29, 0.4);\n" +
                "  float steps = b44Band(v, fv, -deep - 0.02, deep - 0.02) * 0.8;\n" +
                "  float posts = b44Pulse(fract(u / 1.2), 0.0, 0.03, fu / 1.2) * b44Band(v, fv, 0.0, 0.86);\n" +
                "  alpha = max(max(steps, b44Band(v, fv, -0.105, 0.065)), max(b44Band(v, fv, 0.837, 0.883), posts));\n" +
                "} else if (id > 3.5 && id < 4.5) {\n" +
                "  alpha = feRow(u, 0.3, 0.022, 0.022, fu, slope);\n" +
                "} else if (id > 2.5 && id < 3.5) {\n" +
                "  alpha = feRow(u, 0.07, 0.035, 0.01, fu, slope);\n" +
                "} else if (id > 0.5) {\n" +
                "  float rails = max(b44Band(v, fv, 0.09 - 0.012, 0.09 + 0.012), b44Band(v, fv, 0.77 - 0.009, 0.77 + 0.009));\n" +
                "  float fine = max(fu, fv), ornament = 0.0, upTo = 0.95;\n" +
                "  if (vStyle > 0.72) {\n" +
                "    float x = abs(fract(u / 0.5) - 0.5) * 0.5, y = v - 0.43;\n" +
                "    ornament = b44Band(abs(abs(y) - x * 1.36) * 0.59, fine, -0.009, 0.009) * step(abs(y), 0.34);\n" +
                "  } else if (vStyle > 0.45) {\n" +
                "    float ring = abs(length(vec2((fract(u / 0.16) - 0.5) * 0.16, v - 0.86))) - 0.068;\n" +
                "    ornament = b44Band(abs(ring), fine, -0.008, 0.008);\n" +
                "    upTo = 0.77;\n" +
                "  }\n" +
                "  alpha = max(max(feRow(u, 0.125, 0.014, 0.013, fu, slope) * b44Band(v, fv, 0.0, upTo), rails), ornament);\n" +
                "  if (id > 4.5) alpha = max(alpha, max(b44Band(v, fv, -0.09, 0.0), b44Band(v, fv, 0.95 - 0.024, 0.95)));\n" +
                "}\n" +
                "if (alpha < 0.42) discard;\n" +
                "b44WriteGb(vPaint, vNormalV, 0.62, 0.0, vec3(0.0), 1.0);";
            var feM:ShaderMaterial = makeMat("fireEscape", vs, fsPre, fsBody, null, null, 1);
            feM.side = Material.DoubleSide;
            return feM;
        }

        // Roof equipment instanced material: kind selects unit/cornice/shed/hvac vs barrel vs cap vs legs.
        // kind passed via uniform uKind (each part type owns one shared material instance).
        public static function roofInstMat(kind:int, rough:Number, metal:Number):ShaderMaterial
        {
            var vs:String =
                "in vec3 aPos;\nin vec3 aNormal;\nin vec2 aUV;\nin vec4 iPos;\nin vec4 iSize;\n" +
                "out vec3 vLocalP;\nout vec2 vUV;\nout vec3 vNormalW;\n" +
                "void main() {\n" +
                "  vec3 lp = aPos * iSize.xyz;\n" +
                "  float c = cos(iPos.w), s = sin(iPos.w);\n" +
                "  vec3 wp = vec3(iPos.x + lp.x * c + lp.z * s, iPos.y + lp.y, iPos.z - lp.x * s + lp.z * c);\n" +
                "  vec3 wnL = vec3(aNormal.x / max(iSize.x, 0.001), aNormal.y / max(iSize.y, 0.001), aNormal.z / max(iSize.z, 0.001));\n" +
                "  wnL = normalize(wnL);\n" +
                "  vec3 wn = vec3(wnL.x * c + wnL.z * s, wnL.y, wnL.z * c - wnL.x * s);\n" +
                "  vNormalV = normalize(mat3(viewMatrix) * wn);\n" +
                "  vLocalP = aPos; vUV = aUV; vNormalW = wn;\n" +
                COMMON_CLIP_AND_BODY;
            var fsPre:String = "in vec3 vLocalP;\nin vec2 vUV;\nin vec3 vNormalW;\n";
            var fsBody:String;
            if (kind == 1) {
                // Cedar barrel: 12 staves, iron hoops.
                fsBody =
                    "float ang = atan(vLocalP.x, vLocalP.z) / 6.2831853 + 0.5;\n" +
                    "float st = abs(fract(ang * 14.0) - 0.5);\n" +
                    "float seam = 1.0 - smoothstep(0.03, 0.11, st);\n" +
                    "vec3 wood = mix(b44Srgb(142.0/255.0,99.0/255.0,67.0/255.0), b44Srgb(92.0/255.0,62.0/255.0,38.0/255.0), seam * 0.55 + (1.0 - vUV.y) * 0.18);\n" +
                    "float h1 = 1.0 - smoothstep(0.016, 0.026, abs(vUV.y - 0.18));\n" +
                    "float h2 = 1.0 - smoothstep(0.016, 0.026, abs(vUV.y - 0.50));\n" +
                    "float h3 = 1.0 - smoothstep(0.016, 0.026, abs(vUV.y - 0.82));\n" +
                    "float hoop = max(max(h1, h2), h3);\n" +
                    "vec3 col = mix(wood, b44Srgb(31.0/255.0,35.0/255.0,40.0/255.0), hoop);\n" +
                    "b44WriteGb(col, vNormalV, mix(0.78, 0.4, hoop), hoop * 0.5, vec3(0.0), 1.0);";
            } else {
                var cols:String;
                if (kind == 2) cols = "b44WriteGb(b44Srgb(59.0/255.0,64.0/255.0,69.0/255.0) * (0.9 + n * 0.2), vNormalV, 0.65, 0.30, vec3(0.0), 1.0);";
                else if (kind == 3) cols = "b44WriteGb(b44Srgb(38.0/255.0,43.0/255.0,48.0/255.0), vNormalV, 0.45, 0.68, vec3(0.0), 1.0);";
                else if (kind == 4) cols = "b44WriteGb(mix(b44Srgb(150.0/255.0,147.0/255.0,140.0/255.0), b44Srgb(182.0/255.0,179.0/255.0,172.0/255.0), n), vNormalV, 0.86, 0.0, vec3(0.0), 1.0);";
                else if (kind == 5) cols = "b44WriteGb(mix(b44Srgb(122.0/255.0,126.0/255.0,129.0/255.0), b44Srgb(156.0/255.0,158.0/255.0,160.0/255.0), n), vNormalV, 0.52, 0.55, vec3(0.0), 1.0);";
                else cols = "b44WriteGb(mix(b44Srgb(96.0/255.0,92.0/255.0,80.0/255.0), b44Srgb(130.0/255.0,124.0/255.0,108.0/255.0), n), vNormalV, 0.82, 0.0, vec3(0.0), 1.0);";
                fsBody = "float n = b44ValueNoise(vWorld.xz * 0.7 + vWorld.y * 0.4);\n" + cols;
            }
            return makeMat("roofInst" + kind, vs, fsPre, fsBody, {});
        }
    }
}
