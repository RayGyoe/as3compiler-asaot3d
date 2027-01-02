// NycTreeShaders -- batch 45 GLSL ES 3.00 port of slop-newyork@3c90d3d trees.js
// and tsl-materials.js createTreeMaterial / createTreeImpostorMaterial.
//
// Routing: trees use FoliageLightingModel (their own lighting model) -> forward in
// the reference deferred.js, so these materials are ordinary forward ShaderMaterials
// (opaque, depthWrite=true, DoubleSide, alphaTest=0.5 discard), never "GbCustom_".
// Linear forward variant integration (NycDeferred):
//   - material name starts with "tree" (forward-named, isDeferredMesh=false)
//   - FS outputs linear HDR into fragColor and carries uLinearForwardOut so the
//     variant wrapper applies aerial fog only (no double sRGB or tone mapping)
//   - VS provides out vec3 vNycViewPos set to the true displaced view-space position
//   - FS includes NycSunShadow.PCSS_GLSL (uCsmMap0 present -> CSM auto-filled)
package city
{
    import asaot.three.materials.ShaderMaterial;
    import asaot.three.materials.Material;

    public class NycTreeShaders
    {
        private static var _geoMain:ShaderMaterial = null;
        private static var _geoShadow:ShaderMaterial = null;
        private static var _impMats:Array = [];

        // TSL smoothstep uses t = clamp((x-e0)/(e1-e0),0,1) which is exact for
        // descending edges too (GLSL smoothstep with e0>e1 is undefined in ES 3.00).
        private static const HELPERS:String =
            "float b45SStep(float e0, float e1, float x) {\n" +
            "  float d = e1 - e0;\n" +
            "  float t = clamp((x - e0) / (abs(d) < 1e-6 ? 1e-6 : d), 0.0, 1.0);\n" +
            "  return t * t * (3.0 - 2.0 * t);\n" +
            "}\n" +
            "vec3 b45TurnYaw(vec3 v, float yaw) {\n" +
            "  float c = cos(yaw), s = sin(yaw);\n" +
            "  return vec3(v.x*c + v.z*s, v.y, v.z*c - v.x*s);\n" +
            "}\n" +
            "vec3 b45TurnBackYaw(vec3 v, float yaw) {\n" +
            "  float c = cos(yaw), s = sin(yaw);\n" +
            "  return vec3(v.x*c - v.z*s, v.y, v.x*s + v.z*c);\n" +
            "}\n" +
            "float b45Gust(vec4 place, float tSec) {\n" +
            "  float g = sin(tSec * 0.5 - dot(place.xz, vec2(0.86, 0.51)) * 0.045) * 0.5 + 0.5;\n" +
            "  return g * g * 0.7 + 0.3;\n" +
            "}\n" +
            "vec3 b45Sway(float height, float strength, float phase, float tSec) {\n" +
            "  float h = height / 11.0;\n" +
            "  float lean = (sin(tSec * 0.85 + phase) * 0.45 + 0.55) * strength * 0.2;\n" +
            "  float rock = sin(tSec * 0.67 + phase * 1.7) * 0.06 * strength;\n" +
            "  return vec3(0.86 * lean - 0.51 * rock, 0.0, 0.51 * lean + 0.86 * rock) * (h * h);\n" +
            "}\n";

        private static const GEO_POS_FUNC:String =
            "vec3 b45GeoWorldPos(vec3 pos, vec3 nrm, vec4 at, vec4 af, vec4 aData, vec4 place, vec4 scl, float tSec, vec3 viewPos, out vec3 crownN) {\n" +
            "  crownN = normalize(b45TurnYaw(nrm / scl.xyz, place.w));\n" +
            "  float treeDist = length(place.xyz + vec3(0.0, 6.0, 0.0) - viewPos);\n" +
            "  float gone = b45SStep(floor(af.w), fract(af.w) * 100.0, treeDist);\n" +
            "  vec3 shape = mix(pos, af.xyz, gone);\n" +
            "  float phase = fract(aData.w) * 6.2832;\n" +
            "  float strength = b45Gust(place, tSec);\n" +
            "  vec3 sway = b45Sway(shape.y, strength, phase, tSec);\n" +
            "  float bob = sin(tSec * 2.1 + shape.x * 0.9 + shape.z * 0.7 + phase) * 0.05 * at.z * strength;\n" +
            "  float flutter = sin(tSec * 8.0 + at.w * 37.0 + shape.y * 2.0) * 0.03 * at.x * at.z * (strength + 0.25);\n" +
            "  return b45TurnYaw(shape * scl.xyz, place.w) + place.xyz + sway + vec3(0.0, bob, 0.0) + crownN * flutter;\n" +
            "}\n";

        private static const LIGHT_HELPERS:String =
            "float b45Noise2(sampler2D nt, vec2 p) { return noise2D(nt, p); }\n" +
            "vec3 b45Fresnel(vec3 f0, float dotVH) { float x = clamp(1.0 - dotVH, 0.0, 1.0); float x5 = x*x*x*x*x; return mix(f0, vec3(1.0), x5); }\n" +
            "vec3 b45GGX(vec3 L, vec3 V, vec3 N, vec3 f0, float rough) {\n" +
            "  float nl = clamp(dot(N, L), 0.0, 1.0);\n" +
            "  float nv = clamp(dot(N, V), 1e-4, 1.0);\n" +
            "  vec3 H = normalize(L + V);\n" +
            "  float nh = clamp(dot(N, H), 0.0, 1.0);\n" +
            "  float a = max(rough * rough, 0.002);\n" +
            "  float a2 = a * a;\n" +
            "  float den = nh * nh * (a2 - 1.0) + 1.0;\n" +
            "  float D = a2 / (3.14159265 * den * den + 1e-7);\n" +
            "  float k = (rough + 1.0) * (rough + 1.0) * 0.125;\n" +
            "  float G = (nl / (nl * (1.0 - k) + k + 1e-5)) * (nv / (nv * (1.0 - k) + k + 1e-5));\n" +
            "  return f0 * (D * G / (4.0 * nv * max(nl, 1e-4))) * nl;\n" +
            "}\n" +
            "#define B45_PMREM_SLICE_A(TEX, K, FX, FY, OUTV) { \\\n" +
            "  float x0f = floor(FX); float tx = FX - x0f; \\\n" +
            "  int wx0 = int(mod(mod(x0f, 256.0) + 256.0, 256.0)); int wx1 = int(mod(mod(x0f + 1.0, 256.0) + 256.0, 256.0)); \\\n" +
            "  int y0 = int(floor(FY)); int y1 = min(y0 + 1, 127); float ty = FY - floor(FY); \\\n" +
            "  int col = (K) % 4; int row = (K) / 4; \\\n" +
            "  vec3 c00 = texelFetch(TEX, ivec2(col * 256 + wx0, row * 128 + y0), 0).rgb; \\\n" +
            "  vec3 c10 = texelFetch(TEX, ivec2(col * 256 + wx1, row * 128 + y0), 0).rgb; \\\n" +
            "  vec3 c01 = texelFetch(TEX, ivec2(col * 256 + wx0, row * 128 + y1), 0).rgb; \\\n" +
            "  vec3 c11 = texelFetch(TEX, ivec2(col * 256 + wx1, row * 128 + y1), 0).rgb; \\\n" +
            "  OUTV = mix(mix(c00, c10, tx), mix(c01, c11, tx), ty); \\\n" +
            "}\n" +
            "vec3 b45TreeEnvIrr(vec3 dir) {\n" +
            "  vec3 d = normalize(dir);\n" +
            "  float ang = atan(d.z, d.x + 1e-9);\n" +
            "  float u = ang * 0.15915494309 + 0.5;\n" +
            "  float t = acos(clamp(d.y, -1.0, 1.0)) * 0.31830988618;\n" +
            "  float fx = u * 256.0 - 0.5;\n" +
            "  float fyc = clamp(t * 128.0 - 0.5, 0.0, 127.0);\n" +
            "  vec3 a; B45_PMREM_SLICE_A(uTreeEnvA, 15, fx, fyc, a);\n" +
            "\n" +
            "  vec3 b; B45_PMREM_SLICE_A(uTreeEnvB, 15, fx, fyc, b);\n" +
            "  return mix(a, b, clamp(uTreeEnvBlend, 0.0, 1.0));\n" +
            "}\n" +
            "#undef B45_PMREM_SLICE_A\n" +
            "vec3 b45TreeLight(vec3 albedo, vec3 Nw, vec3 NcrownW, vec3 wp, float viewDepth, float rough, float ao, float selfLightMul, float translStrength, float brightness, float isLeaf, vec3 tint) {\n" +
            "  vec3 Vw = normalize(uTreeViewPos - wp);\n" +
            "  vec3 Lw = normalize(uTreeSunDir);\n" +
            "  float dotNL = clamp(dot(Nw, Lw), 0.0, 1.0);\n" +
            "  float sh = 1.0; if (uCsmMisc.x > 0.5 || uCsmData0.w > 0.5) sh = nycSunCsmFactor(wp + normalize(NcrownW) * (isLeaf * 0.35), Nw, viewDepth);\n" +
            "  vec3 lightCol = uTreeLightColor * sh * selfLightMul;\n" +
            "  vec3 scatter = normalize(Lw + Nw * 0.3);\n" +
            "  float through = pow(clamp(dot(Vw, -scatter), 0.0, 1.0), 3.0);\n" +
            "  vec3 trans = tint * vec3(1.0, 1.2, 0.45) * (brightness * 1.5) * (ao * 0.8 + 0.2) * isLeaf * translStrength;\n" +
            "  vec3 directDiffuse = lightCol * trans * through + dotNL * lightCol * (albedo / NYC_PI);\n" +
            "  vec3 spec = lightCol * b45GGX(Lw, Vw, Nw, vec3(0.04), rough);\n" +
            "  float hemiW = clamp(Nw.y * 0.5 + 0.5, 0.0, 1.0);\n" +
            "  vec3 hemiIrr = mix(uTreeHemiGround, uTreeHemiSky, hemiW);\n" +
            "  vec3 envIrr = b45TreeEnvIrr(Nw) * NYC_PI * uTreeEnvIntensity * uTreeEnvOn;\n" +
            "  vec3 indirect = (hemiIrr + envIrr) * (albedo / NYC_PI) * ao;\n" +
            "  return max(directDiffuse + spec + indirect, vec3(0.0));\n" +
            "}\n";

        private static const B45_CSM_GLSL:String =
            "uniform sampler2D uCsmMap0; uniform sampler2D uCsmMap1; uniform sampler2D uShadeTex;\n" +
            "uniform mat4 uCsmMat0; uniform mat4 uCsmMat1;\n" +
            "uniform vec4 uCsmData0; uniform vec4 uCsmData1;\n" +
            "uniform vec4 uCsmMisc; uniform vec4 uShadeMapRect;\n" +
            "float b45CsmIgn(vec2 p) { return fract(52.9829189 * fract(dot(p, vec2(0.06711056, 0.00583715)))); }\n" +
            "vec2 b45CsmVogel(float fi, float n, float phi) { float r = sqrt((fi + 0.5) / n); float a = fi * 2.399963229728653 + phi; return vec2(cos(a), sin(a)) * r; }\n" +
            "float b45CsmD0(vec2 uv) { return textureLod(uCsmMap0, vec2(uv.x, 1.0 - uv.y), 0.0).r; }\n" +
            "float b45CsmD1(vec2 uv) { return textureLod(uCsmMap1, vec2(uv.x, 1.0 - uv.y), 0.0).r; }\n" +
            "#define B45_CSM_PCF(M, COORD, PX, DFETCH, OUT) { vec3 r0 = vec3(M[0][0], M[1][0], M[2][0]); vec3 r1 = vec3(M[0][1], M[1][1], M[2][1]); vec3 r2 = vec3(M[0][2], M[1][2], M[2][2]); vec3 uvS = vec3(max(length(r0), 1e-6), max(length(r1), 1e-6), max(length(r2), 1e-6)); float turn = b45CsmIgn(PX) * 6.283185307179586; float tx = 1.0 / (uvS.x * 2048.0); float rad = tx * 3.0; float acc = 0.0; for (int k = 0; k < 12; k++) { vec2 of = b45CsmVogel(float(k), 12.0, turn) * rad; float d = DFETCH(clamp(COORD.xy + of * uvS.xy, vec2(0.001), vec2(0.999))); acc += step(COORD.z - tx * 1.5, d); } float ins = step(0.0, COORD.x) * step(COORD.x, 1.0) * step(0.0, COORD.y) * step(COORD.y, 1.0) * step(COORD.z, 1.0); OUT = mix(1.0, acc / 12.0, ins); }\n" +
            "float nycSunCsmFactor(vec3 wp, vec3 N, float viewDepth) {\n" +
            "  float sh = 1.0;\n" +
            "  vec3 sp = wp + N * uCsmMisc.z;\n" +
            "  if (uCsmMisc.x > 0.5) {\n" +
            "    if (viewDepth >= uCsmData1.x && viewDepth < uCsmData1.y) { vec4 sc = uCsmMat1 * vec4(sp, 1.0); float c = 1.0; B45_CSM_PCF(uCsmMat1, sc.xyz, gl_FragCoord.xy, b45CsmD1, c); sh = mix(c, sh, smoothstep(uCsmData1.z, uCsmData1.y, viewDepth)); }\n" +
            "    if (viewDepth >= uCsmData0.x && viewDepth < uCsmData0.y) { vec4 sc = uCsmMat0 * vec4(sp, 1.0); float c = 1.0; B45_CSM_PCF(uCsmMat0, sc.xyz, gl_FragCoord.xy, b45CsmD0, c); sh = mix(c, sh, smoothstep(uCsmData0.z, uCsmData0.y, viewDepth)); }\n" +
            "    sh = mix(1.0, sh, uCsmMisc.y);\n" +
            "  }\n" +
            "  float h = textureLod(uShadeTex, (sp.xz - uShadeMapRect.xy) / uShadeMapRect.zw, 0.0).r;\n" +
            "  float lit = smoothstep(h - 1.5, h + 1.5, sp.y + 3.0);\n" +
            "  float distLit = mix(1.0, lit, smoothstep(uCsmData1.w * 0.85, uCsmData1.w, viewDepth));\n" +
            "  return sh * mix(1.0, distLit, step(0.5, uCsmData0.w));\n" +
            "}\n" +
            "#undef B45_CSM_PCF\n";

        private static function commonFsLib():String
        {
            return NycShaderLib.COMMON + "\n" + NycShaderLib.PMREM_ATLAS + "\n" +
                NycShaderLib.AERIAL_FOG + "\n" + B45_CSM_GLSL + "\n";
        }

        private static function lightUniformsGlsl():String
        {
            return "uniform vec3 uTreeViewPos; uniform vec3 uTreeSunDir; uniform vec3 uTreeLightColor;\n" +
                "uniform vec3 uTreeHemiSky; uniform vec3 uTreeHemiGround;\n" +
                "#ifndef NYC_FWD_N37_DECLS\nuniform sampler2D uTreeEnvA; uniform sampler2D uTreeEnvB;\n#else\n#define uTreeEnvA uN37EnvA\n#define uTreeEnvB uN37EnvB\n#endif\n" +
                "uniform float uTreeEnvBlend; uniform float uTreeEnvIntensity; uniform float uTreeEnvOn;\n";
        }

        public static function geoMaterial():ShaderMaterial
        {
            if (_geoMain != null) return _geoMain;
            var vs:String = "#version 300 es\nprecision highp float;\n" +
                "layout(location = 0) in vec3 aPos;\n" +
                "layout(location = 1) in vec3 aNormal;\n" +
                "layout(location = 2) in vec2 aUV;\n" +
                "layout(location = 3) in vec4 aTree;\n" +
                "layout(location = 4) in vec4 aTreeFar;\n" +
                "layout(location = 5) in vec4 aTreeData;\n" +
                "layout(location = 6) in vec4 aTreePlace;\n" +
                "layout(location = 7) in vec4 aTreeScale;\n" +
                "uniform mat4 viewMatrix; uniform mat4 projectionMatrix;\n" +
                "uniform float uTime; uniform vec3 uTreeViewPos;\n" +
                HELPERS + GEO_POS_FUNC +
                "out vec3 vWorld; out vec3 vCrownNW; out vec2 vUV; out vec4 vTree; out vec4 vData;\n" +
                "out float vViewDepth; out vec3 vNycViewPos;\n" +
                "void main() {\n" +
                "  vec3 cn;\n" +
                "  vec3 wp = b45GeoWorldPos(aPos, aNormal, aTree, aTreeFar, aTreeData, aTreePlace, aTreeScale, uTime, uTreeViewPos, cn);\n" +
                "  vec4 mv = viewMatrix * vec4(wp, 1.0);\n" +
                "  vWorld = wp; vCrownNW = cn; vUV = aUV; vTree = aTree; vData = aTreeData;\n" +
                "  vViewDepth = -mv.z; vNycViewPos = mv.xyz;\n" +
                "  gl_Position = projectionMatrix * mv;\n" +
                "}\n";
            var fs:String = "#version 300 es\nprecision highp float;\n" +
                commonFsLib() + lightUniformsGlsl() + HELPERS + LIGHT_HELPERS +
                "uniform sampler2D uLeafAtlas; uniform sampler2D uLeafNormals; uniform sampler2D uNoise;\n" +
                "uniform float uLinearForwardOut;\n" +
                "in vec3 vWorld; in vec3 vCrownNW; in vec2 vUV; in vec4 vTree; in vec4 vData; in float vViewDepth;\n" +
                "out vec4 fragColor;\n" +
                "void main() {\n" +
                "  if (uLinearForwardOut < 0.0) discard;\n" +
                "  vec4 leaf = texture(uLeafAtlas, vUV);\n" +
                "  float isLeaf = vTree.x;\n" +
                "  float crownAO = vTree.y;\n" +
                "  float rnd = fract(vData.w);\n" +
                "  float species = floor(vData.w);\n" +
                "  float alpha = mix(gl_FrontFacing ? 1.0 : 0.0, leaf.a, isLeaf);\n" +
                "  if (alpha < 0.5) discard;\n" +
                "  vec3 albedo = vec3(0.0);\n" +
                "  if (isLeaf > 0.5) {\n" +
                "    vec3 base = vData.xyz * (leaf.r * 1.4);\n" +
                "    float warm = b45SStep(0.62, 1.0, leaf.g) * 0.55;\n" +
                "    float cool = b45SStep(0.38, 0.0, leaf.g) * 0.45;\n" +
                "    vec3 leafCol = mix(mix(base, base * vec3(1.25, 1.08, 0.5), warm), base * vec3(0.8, 0.92, 1.05), cool);\n" +
                "    albedo = mix(leafCol, vec3(0.0684782, 0.043735, 0.0251869), leaf.b) * (crownAO * 0.45 + 0.55);\n" +
                "  } else {\n" +
                "    vec2 bu = vUV;\n" +
                "    float n1 = b45Noise2(uNoise, vec2(bu.x * 5.0, bu.y * 1.1) + vec2(rnd * 17.0));\n" +
                "    float n2 = b45Noise2(uNoise, bu * vec2(3.2, 1.9) + vec2(rnd * 31.0));\n" +
                "    float ridge = 1.0 - abs(n1 - 0.5) * 2.0;\n" +
                "    vec3 furrowed = mix(vec3(0.0273209, 0.0193824, 0.0137021), vec3(0.1070231, 0.0802198, 0.0561285), b45SStep(0.35, 0.9, ridge));\n" +
                "    vec3 planeBark = mix(mix(vec3(0.1274377, 0.1119324, 0.0703601), vec3(0.2961383, 0.2622507, 0.1714411), b45SStep(0.56, 0.66, n2)), vec3(0.0684782, 0.0497066, 0.0307134), b45SStep(0.3, 0.22, n2));\n" +
                "    albedo = mix(furrowed, planeBark, step(species, 0.5)) * (crownAO * 0.4 + 0.6);\n" +
                "  }\n" +
                "  float rough = mix(0.93, 0.72 - leaf.r * 0.1, isLeaf);\n" +
                "  vec3 cn = normalize(vCrownNW);\n" +
                "  vec2 dx = dFdx(vUV), dy = dFdy(vUV);\n" +
                "  vec3 px = dFdx(vWorld), py = dFdy(vWorld);\n" +
                "  float handed = sign(dx.x * dy.y - dy.x * dx.y);\n" +
                "  vec3 rightV = (px * dy.y - py * dx.y) * handed;\n" +
                "  vec3 upV = -(py * dx.x - px * dy.x) * handed;\n" +
                "  vec2 lean = (texture(uLeafNormals, vUV).rg * 2.0 - 1.0) * isLeaf * 0.9;\n" +
                "  vec3 Nw = normalize(cn + rightV / max(length(rightV), 1e-6) * lean.x + upV / max(length(upV), 1e-6) * lean.y);\n" +
                "  float ao = crownAO * 0.75 + 0.25;\n" +
                "  vec3 c = b45TreeLight(albedo, Nw, cn, vWorld, vViewDepth, rough, ao, 1.0, 1.0, leaf.r, isLeaf, vData.xyz);\n" +
                "  fragColor = vec4(c, 1.0);\n" +
                "}\n";
            var u:Object = baseUniforms();
            u["uLeafAtlas"] = { value: null };
            u["uLeafNormals"] = { value: null };
            u["uNoise"] = { value: null };
            _geoMain = makeTreeMat("B45TreeGeo", vs, fs, u);
            _geoMain.side = Material.DoubleSide;
            trimToShaderSources(_geoMain);
            NycTreeTex.bindInto(_geoMain, "uLeafAtlas", "tLeafAtlas", "clamp/linear/miplinear");
            NycTreeTex.bindInto(_geoMain, "uLeafNormals", "tLeafNormals", "clamp/linear/miplinear");
            return _geoMain;
        }

        // Re-bind leaf textures (e.g. if material was constructed before NycTreeTex finished).
        public static function bindLoadedTextures(tablesNoise:Object):void
        {
            if (_geoMain != null) {
                NycTreeTex.bindInto(_geoMain, "uLeafAtlas", "tLeafAtlas", "clamp/linear/miplinear");
                NycTreeTex.bindInto(_geoMain, "uLeafNormals", "tLeafNormals", "clamp/linear/miplinear");
                _geoMain.samplers["uNoise"] = "repeat/linear/none";
                if (tablesNoise != null) _geoMain.uniforms["uNoise"]["value"] = tablesNoise;
            }
            if (_geoShadow != null) {
                NycTreeTex.bindInto(_geoShadow, "uMap", "tLeafAtlas", "clamp/linear/miplinear");
            }
            for (var k:int = 0; k < _impMats.length; k++) {
                var im:ShaderMaterial = _impMats[k] as ShaderMaterial;
                if (im != null) {
                    NycTreeTex.bindInto(im, "uAlb", "impAlb" + k, "clamp/linear/miplinear");
                    NycTreeTex.bindInto(im, "uSurf", "impSurf" + k, "clamp/linear/miplinear");
                    im.samplers["uNoise"] = "repeat/linear/none";
                    if (tablesNoise != null) im.uniforms["uNoise"]["value"] = tablesNoise;
                }
            }
        }

        public static function geoShadowMaterial():ShaderMaterial
        {
            if (_geoShadow != null) return _geoShadow;
            var vs:String = "#version 300 es\nprecision highp float;\n" +
                "layout(location = 0) in vec3 aPos;\n" +
                "layout(location = 1) in vec3 aNormal;\n" +
                "layout(location = 2) in vec2 aUV;\n" +
                "layout(location = 3) in vec4 aTree;\n" +
                "layout(location = 4) in vec4 aTreeFar;\n" +
                "layout(location = 5) in vec4 aTreeData;\n" +
                "layout(location = 6) in vec4 aTreePlace;\n" +
                "layout(location = 7) in vec4 aTreeScale;\n" +
                "uniform mat4 uLightMVP; uniform float uTime; uniform vec3 uTreeViewPos;\n" +
                HELPERS + GEO_POS_FUNC +
                "out float vNdcZ; out vec2 vUV; out float vLeaf;\n" +
                "void main() {\n" +
                "  vec3 cn;\n" +
                "  vec3 wp = b45GeoWorldPos(aPos, aNormal, aTree, aTreeFar, aTreeData, aTreePlace, aTreeScale, uTime, uTreeViewPos, cn);\n" +
                "  vec4 p = uLightMVP * vec4(wp, 1.0);\n" +
                "  vNdcZ = p.z; vUV = aUV; vLeaf = aTree.x;\n" +
                "  gl_Position = p;\n" +
                "}\n";
            var fs:String = "#version 300 es\nprecision highp float;\n" +
                "uniform sampler2D uMap;\n" +
                "in float vNdcZ; in vec2 vUV; in float vLeaf;\n" +
                "out vec4 fragColor;\n" +
                "void main() {\n" +
                "  float a = mix(1.0, texture(uMap, vUV).a, vLeaf);\n" +
                "  if (a < 0.5) discard;\n" +
                "  fragColor = vec4(vNdcZ, 0.0, 0.0, 1.0);\n" +
                "}\n";
            var u:Object = { uLightMVP: { value: identity16() }, uTime: { value: 0.0 }, uTreeViewPos: { value: [0, 0, 0] }, uMap: { value: null }, uShadowPass: { value: 0.0 } };
            _geoShadow = new ShaderMaterial();
            _geoShadow.name = "B45TreeGeoShadow";
            _geoShadow.side = Material.DoubleSide;
            _geoShadow.transparent = false;
            _geoShadow.depthTest = true;
            _geoShadow.depthWrite = true;
            _geoShadow.vertexShader = vs;
            _geoShadow.fragmentShader = fs;
            _geoShadow.uniforms = u;
            _geoShadow.samplers = { uMap: "clamp/linear/miplinear" };
            NycTreeTex.bindInto(_geoShadow, "uMap", "tLeafAtlas", "clamp/linear/miplinear");
            trimToShaderSources(_geoShadow);
            return _geoShadow;
        }

        private static function arrOf(o:Object):Array
        {
            var a:Array = o as Array;
            if (a != null) return a;
            var out:Array = [];
            if (o == null) return out;
            var n:int = int(o["length"]);
            for (var i:int = 0; i < n; i++) out.push(o[i]);
            return out;
        }

        public static function impMaterial(k:int, meta:Object):ShaderMaterial
        {
            if (_impMats[k] != null) return _impMats[k];
            var cArr:Array = arrOf(meta["center"]);
            var hh:Array = arrOf(meta["halfHeights"]);
            var rf:Array = arrOf(meta["rowData"]); // [ [h, foot], ... ]
            var ts:Array = arrOf(meta["tileSize"]);
            var outl:Array = arrOf(meta["outlines"]); // 4 rows x 4 widths
            var foots:Array = [arrOf(rf[0] as Object)[1], arrOf(rf[1] as Object)[1], arrOf(rf[2] as Object)[1], arrOf(rf[3] as Object)[1]];

            var vs:String = "#version 300 es\nprecision highp float;\n" +
                "layout(location = 0) in vec3 aPos;\n" +
                "layout(location = 1) in vec4 aTreeData;\n" +
                "layout(location = 2) in vec4 aTreePlace;\n" +
                "layout(location = 3) in vec4 aTreeScale;\n" +
                "uniform mat4 viewMatrix; uniform mat4 projectionMatrix; uniform mat4 uLightMVP;\n" +
                "uniform float uTime; uniform vec3 uTreeViewPos; uniform vec3 uCutoffs; uniform vec2 uFade;\n" +
                "uniform vec3 uMiddle; uniform float uHalfWidth; uniform vec4 uHalfH; uniform vec4 uRowFoot;\n" +
                "uniform vec4 uOut0; uniform vec4 uOut1; uniform vec4 uOut2; uniform vec4 uOut3;\n" +
                "uniform float uShadowPass;\n" +
                HELPERS +
                "float comp1(vec4 v, int i) { return i == 0 ? v.x : (i == 1 ? v.y : (i == 2 ? v.z : v.w)); }\n" +
                "float outW(int r, int at) { vec4 o = r == 0 ? uOut0 : (r == 1 ? uOut1 : (r == 2 ? uOut2 : uOut3)); return comp1(o, at); }\n" +
                "out vec4 vView; out float vAcross; out float vShown; out vec4 vData; out float vImpYaw; out vec3 vImpScale;\n" +
                "out vec3 vWorld; out float vViewDepth; out vec3 vNycViewPos; out float vShadowNdcZ;\n" +
                "void main() {\n" +
                "  bool persp = (uShadowPass < 0.5);\n" +
                "  vec3 backward = persp ? vec3(viewMatrix[0][2], viewMatrix[1][2], viewMatrix[2][2]) : normalize(vec3(uLightMVP[0][2], uLightMVP[1][2], uLightMVP[2][2]));\n" +
                "  vec3 toCamera = persp ? (b45TurnBackYaw((uTreeViewPos - aTreePlace.xyz) / aTreeScale.xyz - uMiddle, aTreePlace.w)) : (b45TurnBackYaw(backward, aTreePlace.w) / aTreeScale.xyz);\n" +
                "  vec3 forward = normalize(toCamera);\n" +
                "  float flatL = max(length(toCamera.xz), 1e-6);\n" +
                "  vec3 right = vec3(toCamera.z, 0.0, -toCamera.x) / flatL;\n" +
                "  vec3 up = cross(forward, right);\n" +
                "  float turn = atan(toCamera.x, toCamera.z) * (12.0 / 6.283185307179586) + 12.0;\n" +
                "  float row = clamp(atan(toCamera.y, flatL) * (3.0 / 1.2), 0.0, 3.0);\n" +
                "  int lower = int(floor(row));\n" +
                "  int upper = int(min(floor(row) + 1.0, 3.0));\n" +
                "  float aH = comp1(uHalfH, lower), bH = comp1(uHalfH, upper);\n" +
                "  float aF = comp1(uRowFoot, lower), bF = comp1(uRowFoot, upper);\n" +
                "  int at = int(aPos.z + 0.5);\n" +
                "  float across = aPos.x * max(outW(lower, at), outW(upper, at));\n" +
                "  float height = mix(min(aF - aH, bF - bH), max(aF + aH, bF + bH), aPos.y);\n" +
                "  float foot = uMiddle.y;\n" +
                "  vView = vec4(mod(floor(turn), 12.0), fract(turn), row, height);\n" +
                "  vAcross = across * 0.5 + 0.5;\n" +
                "  vec3 point = uMiddle + right * (across * uHalfWidth) + up * (height - length(forward.xz) * foot);\n" +
                "  float behind = clamp((point.y - 1.0) / max(forward.y, 0.05), -uHalfWidth, uHalfWidth + 0.5);\n" +
                "  vec3 placed = persp ? point : (point - forward * behind);\n" +
                "  float distanceM = length(aTreePlace.xyz + vec3(0.0, 6.0, 0.0) - uTreeViewPos);\n" +
                "  vShown = clamp((distanceM - uFade.x) / (uFade.y - uFade.x), 0.0, 1.0);\n" +
                "  int ti = int(aTreeScale.w + 0.5);\n" +
                "  float cutoff = ti == 0 ? uCutoffs.x : (ti == 1 ? uCutoffs.y : uCutoffs.z);\n" +
                "  float grown = b45SStep(cutoff, cutoff * 0.85, distanceM);\n" +
                "  vec3 sway = b45Sway(max(placed.y, 0.0), b45Gust(aTreePlace, uTime), fract(aTreeData.w) * 6.2832, uTime);\n" +
                "  vec3 wp = (b45TurnYaw(placed * aTreeScale.xyz, aTreePlace.w) + sway) * grown + aTreePlace.xyz;\n" +
                "  vWorld = wp; vData = aTreeData; vImpYaw = aTreePlace.w; vImpScale = aTreeScale.xyz;\n" +
                "  if (persp) {\n" +
                "    vec4 mv = viewMatrix * vec4(wp, 1.0);\n" +
                "    vNycViewPos = mv.xyz; vViewDepth = -mv.z; vShadowNdcZ = 0.0;\n" +
                "    gl_Position = projectionMatrix * mv;\n" +
                "  } else {\n" +
                "    vec4 cp = uLightMVP * vec4(wp, 1.0);\n" +
                "    vShadowNdcZ = cp.z; vNycViewPos = wp; vViewDepth = 0.0;\n" +
                "    gl_Position = cp;\n" +
                "  }\n" +
                "}\n";

            var fs:String = "#version 300 es\nprecision highp float;\n" +
                commonFsLib() + lightUniformsGlsl() + HELPERS + LIGHT_HELPERS +
                "uniform sampler2D uAlb; uniform sampler2D uSurf; uniform sampler2D uNoise;\n" +
                "uniform vec4 uHalfH; uniform vec4 uRowFoot; uniform vec2 uPictureSize;\n" +
                "uniform float uHalfWidth; uniform float uShadowPass; uniform float uLinearForwardOut;\n" +
                "in vec4 vView; in float vAcross; in float vShown; in vec4 vData; in float vImpYaw; in vec3 vImpScale;\n" +
                "in vec3 vWorld; in float vViewDepth; in float vShadowNdcZ;\n" +
                "out vec4 fragColor;\n" +
                "vec3 b45srgbToLinear(vec3 c) { return mix(c / 12.92, pow(max(c + vec3(0.055), vec3(0.0)) / 1.055, vec3(2.4)), step(vec3(0.04045), c)); }\n" +
                "float hComp(float r) { int i = int(r + 0.5); return i == 0 ? uHalfH.x : (i == 1 ? uHalfH.y : (i == 2 ? uHalfH.z : uHalfH.w)); }\n" +
                "float fComp(float r) { int i = int(r + 0.5); return i == 0 ? uRowFoot.x : (i == 1 ? uRowFoot.y : (i == 2 ? uRowFoot.z : uRowFoot.w)); }\n" +
                "#define B45_TILE_UVCOL(C, R, AT) ((vec2(C, R) + clamp(AT, texel, vec2(1.0) - texel)) / vec2(12.0, 4.0))\n" +
                "void main() {\n" +
                "  float r0 = floor(vView.z);\n" +
                "  float between = fract(vView.z);\n" +
                "  vec2 texel = vec2(0.5) / uPictureSize;\n" +
                "  float perMetre = uPictureSize.y / (hComp(floor(vView.z)) * 2.0);\n" +
                "  vec2 dx = vec2(dFdx(vAcross) * uPictureSize.x, dFdx(vView.w) * perMetre);\n" +
                "  vec2 dy = vec2(dFdy(vAcross) * uPictureSize.x, dFdy(vView.w) * perMetre);\n" +
                "  float level = max(log2(max(max(dot(dx, dx), dot(dy, dy)), 1e-6)) * 0.5, 0.0);\n" +
                "  float view0 = floor(vView.x + 0.5), view1 = mod(view0 + 1.0, 12.0);\n" +
                "  float rr0 = r0, rr1 = min(r0 + 1.0, 3.0);\n" +
                "  float halfR0 = hComp(rr0), footR0 = fComp(rr0);\n" +
                "  float halfR1 = hComp(rr1), footR1 = fComp(rr1);\n" +
                "  vec2 at0 = vec2(vAcross, 0.5 - (vView.w - footR0) / (halfR0 * 2.0));\n" +
                "  vec2 at1 = vec2(vAcross, 0.5 - (vView.w - footR1) / (halfR1 * 2.0));\n" +
                "  float in0 = step(0.0, at0.y) * step(at0.y, 1.0);\n" +
                "  float in1 = step(0.0, at1.y) * step(at1.y, 1.0);\n" +
                "  vec4 a00 = textureLod(uAlb, B45_TILE_UVCOL(view0, rr0, at0), level);\n" +
                "  vec4 a01 = textureLod(uAlb, B45_TILE_UVCOL(view1, rr0, at0), level);\n" +
                "  vec4 a10 = textureLod(uAlb, B45_TILE_UVCOL(view0, rr1, at1), level);\n" +
                "  vec4 a11 = textureLod(uAlb, B45_TILE_UVCOL(view1, rr1, at1), level);\n" +
                "  a00.rgb = b45srgbToLinear(a00.rgb); a01.rgb = b45srgbToLinear(a01.rgb);\n" +
                "  a10.rgb = b45srgbToLinear(a10.rgb); a11.rgb = b45srgbToLinear(a11.rgb);\n" +
                "  float share0 = 1.0 - between, share1 = between * step(0.02, between);\n" +
                "  vec2 w0 = vec2(a00.a * (1.0 - vView.y), a01.a * vView.y) * (in0 * share0);\n" +
                "  vec2 w1 = vec2(a10.a * (1.0 - vView.y), a11.a * vView.y) * (in1 * share1);\n" +
                "  vec4 sum = vec4(a00.rgb * w0.x + a01.rgb * w0.y + a10.rgb * w1.x + a11.rgb * w1.y, w0.x + w0.y + w1.x + w1.y);\n" +
                "  float solid = max(a00.a, a01.a) * in0 * share0 + max(a10.a, a11.a) * in1 * share1;\n" +
                "  vec4 albedo = vec4(sum.rgb / max(sum.a, 1e-4), mix(sum.a, solid, 0.25));\n" +
                "  float piece = b45SStep(0.1, 0.9, b45Noise2(uNoise, vec2(vAcross * uHalfWidth * 2.0, vView.w) * 3.0)) * 0.7;\n" +
                "  float shownMix = b45SStep(piece, piece + 0.3, vShown);\n" +
                "  float shown = (vShown < 1.0) ? shownMix : 1.0;\n" +
                "  float alpha = albedo.a * shown;\n" +
                "  float rrN = floor(vView.z + 0.5);\n" +
                "  float halfRN = hComp(rrN), footRN = fComp(rrN);\n" +
                "  vec2 atN = vec2(vAcross, 0.5 - (vView.w - footRN) / (halfRN * 2.0));\n" +
                "  vec4 sA = textureLod(uSurf, B45_TILE_UVCOL(view0, rrN, atN), level);\n" +
                "  vec4 sB = textureLod(uSurf, B45_TILE_UVCOL(view1, rrN, atN), level);\n" +
                "  vec4 surf = (albedo.a > 0.4) ? mix(sA, sB, vView.y) : vec4(0.5);\n" +
                "  float isLeaf = b45SStep(0.1, 0.3, surf.a);\n" +
                "  float crownAO = mix(0.6, clamp((surf.a - 0.3) / 0.7, 0.0, 1.0), isLeaf);\n" +
                "  vec3 alb = albedo.rgb * mix(vec3(1.0), vData.xyz * 2.0, isLeaf);\n" +
                "  float rough = mix(0.93, 0.65, isLeaf);\n" +
                "  vec3 Nw = normalize(b45TurnYaw((surf.xyz * 2.0 - 1.0) / vImpScale, vImpYaw));\n" +
                "  float ao = crownAO * 0.75 + 0.25;\n" +
                "  float selfSh = b45SStep(0.0, 0.8, crownAO) * 0.65 + 0.08;\n" +
                "  float farSide = b45SStep(0.3, -0.8, dot(normalize(uTreeViewPos - vWorld), normalize(uTreeSunDir)));\n" +
                "  float exactLightColMul = selfSh * (1.0 - 0.6 * farSide);\n" +
                "  vec3 c = b45TreeLight(alb, Nw, Nw, vWorld, vViewDepth, rough, ao, exactLightColMul, 1.0, 0.6, isLeaf, vData.xyz);\n" +
                "  if (alpha < 0.5 || uLinearForwardOut < -1.0) discard;\n" +
                "  fragColor = (uShadowPass > 0.5) ? vec4(vShadowNdcZ, 0.0, 0.0, 1.0) : vec4(c, 1.0);\n" +
                "}\n";

            var u:Object = baseUniforms();
            u["uAlb"] = { value: null }; u["uSurf"] = { value: null }; u["uNoise"] = { value: null };
            u["uMiddle"] = { value: [Number(cArr[0]), Number(cArr[1]), Number(cArr[2])] };
            u["uHalfWidth"] = { value: Number(meta["halfWidth"]) };
            u["uHalfH"] = { value: [Number(hh[0]), Number(hh[1]), Number(hh[2]), Number(hh[3])] };
            u["uRowFoot"] = { value: [Number(foots[0]), Number(foots[1]), Number(foots[2]), Number(foots[3])] };
            u["uPictureSize"] = { value: [Number(ts[0]), Number(ts[1])] };
            u["uOut0"] = { value: arr4(arrOf(outl[0] as Object)) };
            u["uOut1"] = { value: arr4(arrOf(outl[1] as Object)) };
            u["uOut2"] = { value: arr4(arrOf(outl[2] as Object)) };
            u["uOut3"] = { value: arr4(arrOf(outl[3] as Object)) };
            var m:ShaderMaterial = makeTreeMat("B45TreeImp" + k, vs, fs, u);
            m.side = Material.DoubleSide;
            NycTreeTex.bindInto(m, "uAlb", "impAlb" + k, "clamp/linear/miplinear");
            NycTreeTex.bindInto(m, "uSurf", "impSurf" + k, "clamp/linear/miplinear");
            trimToShaderSources(m);
            _impMats[k] = m;
            return m;
        }

        private static function arr4(a:Array):Array
        {
            return [Number(a[0]), Number(a[1]), Number(a[2]), Number(a[3])];
        }

        private static function makeTreeMat(name:String, vs:String, fs:String, u:Object):ShaderMaterial
        {
            var m:ShaderMaterial = new ShaderMaterial();
            m.name = name;
            m.side = Material.DoubleSide;
            m.transparent = false;
            m.depthTest = true;
            m.depthWrite = true;
            m.vertexShader = vs;
            m.fragmentShader = fs;
            m.uniforms = u;
            m.samplers = {
                uLeafAtlas: "clamp/linear/miplinear", uLeafNormals: "clamp/linear/miplinear",
                uAlb: "clamp/linear/miplinear", uSurf: "clamp/linear/miplinear",
                uNoise: "repeat/linear/none",
                uTreeEnvA: "clamp/linear/miplinear", uTreeEnvB: "clamp/linear/linearmiplinear"
            };
            NycSunShadow.addUniformSlots(m.uniforms);
            NycSunShadow.addSamplerSlots(m.samplers);
            m.samplers["uTreeEnvA"] = "clamp/nearest/none";
            m.samplers["uTreeEnvB"] = "clamp/nearest/none";
            // noiseTable is only consulted by impostor/leaf shaders; default to fallback so raw draw is safe.
            if (u["uNoise"] != null && u["uNoise"]["value"] == null) u["uNoise"]["value"] = NycTreeTex.fallback();
            if (u["uTreeEnvA"]["value"] == null) u["uTreeEnvA"]["value"] = NycTreeTex.fallback();
            if (u["uTreeEnvB"]["value"] == null) u["uTreeEnvB"]["value"] = NycTreeTex.fallback();
            return m;
        }

        private static function baseUniforms():Object
        {
            return {
                uTime: { value: 0.0 },
                uTreeViewPos: { value: [0, 0, 0] },
                uCutoffs: { value: [1150, 1150, 1150] },
                uFade: { value: [52, 59] },
                uShadowPass: { value: 0.0 },
                uLinearForwardOut: { value: 1.0 },
                uTreeSunDir: { value: [0, 1, 0] },
                uTreeLightColor: { value: [1, 1, 1] },
                uTreeHemiSky: { value: [0.2, 0.2, 0.2] },
                uTreeHemiGround: { value: [0.1, 0.1, 0.1] },
                uTreeEnvA: { value: null }, uTreeEnvB: { value: null },
                uTreeEnvBlend: { value: 0.0 }, uTreeEnvIntensity: { value: 1.0 }, uTreeEnvOn: { value: 0.0 },
                uLightMVP: { value: identity16() }
            };
        }

        public static function impShadowMaterial(k:int, meta:Object):ShaderMaterial
        {
            var base:ShaderMaterial = impMaterial(k, meta);
            var sm:ShaderMaterial = new ShaderMaterial();
            sm.name = "B45TreeImpShadow" + k;
            sm.side = Material.DoubleSide;
            sm.transparent = false;
            sm.depthTest = true;
            sm.depthWrite = true;
            sm.vertexShader = base.vertexShader;
            // Dedicated minimal shadow FS: alpha-test albedo coverage only, output NDC depth.
            // Avoids sampling CSM/PMREM/surf/noise in the shadow pass (fewer samplers, no lighting work).
            var fs:String = "#version 300 es\nprecision highp float;\n" +
                "uniform sampler2D uAlb;\n" +
                "uniform vec4 uHalfH; uniform vec4 uRowFoot; uniform vec2 uPictureSize;\n" +
                "in vec4 vView; in float vAcross; in float vShadowNdcZ;\n" +
                "out vec4 fragColor;\n" +
                "float hSh(float r) { int i = int(r + 0.5); return i == 0 ? uHalfH.x : (i == 1 ? uHalfH.y : (i == 2 ? uHalfH.z : uHalfH.w)); }\n" +
                "float fSh(float r) { int i = int(r + 0.5); return i == 0 ? uRowFoot.x : (i == 1 ? uRowFoot.y : (i == 2 ? uRowFoot.z : uRowFoot.w)); }\n" +
                "vec2 uvSh(float c, float r, vec2 at) { vec2 tx = vec2(0.5) / uPictureSize; return (vec2(c, r) + clamp(at, tx, vec2(1.0) - tx)) / vec2(12.0, 4.0); }\n" +
                "void main() {\n" +
                "  float r0 = floor(vView.z);\n" +
                "  float share0 = 1.0 - fract(vView.z);\n" +
                "  float v0 = floor(vView.x + 0.5), v1 = mod(v0 + 1.0, 12.0);\n" +
                "  float r1 = min(r0 + 1.0, 3.0);\n" +
                "  vec2 at0 = vec2(vAcross, 0.5 - (vView.w - fSh(r0)) / (hSh(r0) * 2.0));\n" +
                "  vec2 at1 = vec2(vAcross, 0.5 - (vView.w - fSh(r1)) / (hSh(r1) * 2.0));\n" +
                "  float in0 = step(0.0, at0.y) * step(at0.y, 1.0);\n" +
                "  float in1 = step(0.0, at1.y) * step(at1.y, 1.0);\n" +
                "  float a00 = textureLod(uAlb, uvSh(v0, r0, at0), 0.0).a;\n" +
                "  float a01 = textureLod(uAlb, uvSh(v1, r0, at0), 0.0).a;\n" +
                "  float a10 = textureLod(uAlb, uvSh(v0, r1, at1), 0.0).a;\n" +
                "  float a11 = textureLod(uAlb, uvSh(v1, r1, at1), 0.0).a;\n" +
                "  float wa = mix(a00, a01, vView.y) * in0 * share0;\n" +
                "  float wb = mix(a10, a11, vView.y) * in1 * (1.0 - share0);\n" +
                "  if (wa + wb < 0.25) discard;\n" +
                "  fragColor = vec4(vShadowNdcZ, 0.0, 0.0, 1.0);\n" +
                "}\n";
            sm.fragmentShader = fs;
            sm.uniforms = {};
            for (var uk:String in base.uniforms) sm.uniforms[uk] = { value: (base.uniforms[uk] as Object).value };
            sm.uniforms["uHalfH"] = { value: [(base.uniforms["uHalfH"]["value"] as Array)[0], (base.uniforms["uHalfH"]["value"] as Array)[1], (base.uniforms["uHalfH"]["value"] as Array)[2], (base.uniforms["uHalfH"]["value"] as Array)[3]] };
            sm.uniforms["uRowFoot"] = { value: [(base.uniforms["uRowFoot"]["value"] as Array)[0], (base.uniforms["uRowFoot"]["value"] as Array)[1], (base.uniforms["uRowFoot"]["value"] as Array)[2], (base.uniforms["uRowFoot"]["value"] as Array)[3]] };
            sm.uniforms["uPictureSize"] = { value: [(base.uniforms["uPictureSize"]["value"] as Array)[0], (base.uniforms["uPictureSize"]["value"] as Array)[1]] };
            sm.uniforms["uShadowPass"] = { value: 1.0 };
            sm.samplers = { uAlb: "clamp/linear/miplinear" };
            NycTreeTex.bindInto(sm, "uAlb", "impAlb" + k, "clamp/linear/miplinear");
            trimToShaderSources(sm);
            return sm;
        }

        // Outer borough crown/trunks and street-tree pit pieces: simple forward Lambert+GGX+hemi
        // + CSM + aerial fog through the same linear forward wrapper (uLinearForwardOut=1).
        public static function simpleForwardMaterial(matName:String, baseColor:Array = null, rough:Number = 0.85, useInstColor:Boolean = false, yawInst:Boolean = true, fullM4:Boolean = false):ShaderMaterial
        {
            var attrs:String;
            var body:String;
            if (fullM4) {
                attrs = "layout(location = 0) in vec3 aPos;\nlayout(location = 1) in vec3 aNormal;\n" +
                    "layout(location = 4) in vec4 iM0;\nlayout(location = 5) in vec4 iM1;\nlayout(location = 6) in vec4 iM2;\nlayout(location = 7) in vec4 iM3;\n";
                body = "  vec3 wp = (iM0 * aPos.x + iM1 * aPos.y + iM2 * aPos.z + iM3).xyz;\n" +
                    "  vec3 nw = normalize(mat3(iM0.xyz, iM1.xyz, iM2.xyz) * aNormal);\n" +
                    "  vec4 mv = viewMatrix * vec4(wp, 1.0);\n" +
                    "  vWorld = wp; vN = nw; vCol = uBaseColor; vViewDepth = -mv.z; vNycViewPos = mv.xyz;\n" +
                    "  gl_Position = projectionMatrix * mv;\n" +
                    "  if (length(iM3.xz - uTreeViewPos.xz) > 950.0) gl_Position = vec4(2.0, 2.0, 2.0, 1.0);\n";
            } else {
                attrs = "layout(location = 0) in vec3 aPos;\nlayout(location = 1) in vec3 aNormal;\n" +
                    "layout(location = 2) in vec4 iPlace;\nlayout(location = 3) in vec4 iScale;\n" +
                    (useInstColor ? "layout(location = 4) in vec4 iColor;\n" : "");
                body = "  vec3 wp = b45TurnYaw(aPos * iScale.xyz, iPlace.w) + iPlace.xyz;\n" +
                    "  vec3 nw = normalize(b45TurnYaw(aNormal / max(iScale.xyz, vec3(1e-4)), iPlace.w));\n" +
                    "  vec3 col = " + (useInstColor ? "iColor.rgb" : "uBaseColor") + ";\n" +
                    "  vec4 mv = viewMatrix * vec4(wp, 1.0);\n" +
                    "  vWorld = wp; vN = nw; vCol = col; vViewDepth = -mv.z; vNycViewPos = mv.xyz;\n" +
                    "  gl_Position = projectionMatrix * mv;\n";
            }
            var vs:String = "#version 300 es\nprecision highp float;\n" + attrs +
                "uniform mat4 viewMatrix; uniform mat4 projectionMatrix; uniform vec3 uTreeViewPos; uniform vec3 uBaseColor;\n" +
                HELPERS +
                "out vec3 vWorld; out vec3 vN; out vec3 vCol; out float vViewDepth; out vec3 vNycViewPos;\n" +
                "void main() {\n" + body + "}\n";
            var fs:String = "#version 300 es\nprecision highp float;\n" +
                commonFsLib() + lightUniformsGlsl() + HELPERS + LIGHT_HELPERS +
                "uniform float uLinearForwardOut;\n" +
                "in vec3 vWorld; in vec3 vN; in vec3 vCol; in float vViewDepth;\n" +
                "out vec4 fragColor;\n" +
                "void main() {\n" +
                "  vec3 Nw = normalize(vN);\n" +
                "  vec3 c = b45TreeLight(vCol, Nw, Nw, vWorld, vViewDepth, " + rough.toFixed(3) + ", 1.0, 1.0, 1.0, 0.0, 0.0, vec3(1.0));\n" +
                "  fragColor = vec4(c, 1.0);\n" +
                "}\n";
            var bc:Array = baseColor != null ? baseColor : [1, 1, 1];
            var u:Object = baseUniforms();
            u["uBaseColor"] = { value: [bc[0], bc[1], bc[2]] };
            u["uNoise"] = { value: NycTreeTex.fallback() };
            u["uTreeEnvA"]["value"] = NycTreeTex.fallback();
            u["uTreeEnvB"]["value"] = NycTreeTex.fallback();
            delete u["uLeafAtlas"]; delete u["uAlb"]; delete u["uSurf"]; delete u["uShadowPass"];
            var m:ShaderMaterial = makeTreeMat(matName, vs, fs, u);
            m.samplers = {
                uTreeEnvA: "clamp/nearest/none", uTreeEnvB: "clamp/nearest/none"
            };
            NycSunShadow.addSamplerSlots(m.samplers);
            m.side = Material.FrontSide;
            trimToShaderSources(m);
            return m;
        }

        public static function trimToShaderSources(m:ShaderMaterial):void
        {
            if (m == null) return;
            var src:String = (m.vertexShader || "") + "\n" + (m.fragmentShader || "");
            for (var uk:String in m.uniforms) {
                if (src.indexOf(uk) < 0) delete m.uniforms[uk];
            }
            for (var sk:String in m.samplers) {
                if (src.indexOf(sk) < 0) { delete m.samplers[sk]; continue; }
                if (m.uniforms[sk] == null) m.uniforms[sk] = { value: NycTreeTex.fallback() };
                else if (m.uniforms[sk]["value"] == null) m.uniforms[sk]["value"] = NycTreeTex.fallback();
            }
        }

        private static function identity16():Array
        {
            return [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1];
        }
    }
}
