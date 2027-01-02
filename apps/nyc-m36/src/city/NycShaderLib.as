// NycShaderLib -- shared GLSL ES 3.00 function fragments for nyc-m36 roadmap v2
// (batch 35, aligned to slop-newyork@3c90d3d tsl-materials.js, three@0.188.0
// nodes/tsl packing, lights_physical_pars_fragment.glsl.js, PMREMUtils.js and
// city-light.js createLookUp).
//
// Sampler contract (must match how NycTables builds the textures):
//  * Texture row 0 of uploaded data sits at texture coordinate v = 0 (verified on
//    D3D12 and WebGL2 by the native-mip-region probe).
//  * textureLod() sampling MUST use sampler mip filter MIPNEAREST or MIPLINEAR --
//    passing MIPNONE sets D3D SamplerDesc MaxLOD = 0 which clamps explicit
//    textureLod() back to level 0 (see Context3DNative_setSamplerStateAtStage).
//  * UBO blocks must declare `layout(std140)` explicitly (GLSL ES default is `shared`).
//  * Depth helpers never assume a global NDC convention: pass (zScale, zBias) so
//    standard clip z = d*zScale + zBias. D3D12: (1, 0); WebGL2: (2, -1).
package city
{
    public class NycShaderLib
    {
        // Pure-ALU hash2D/hashWrapped shared by COMMON and vertex-shader includes
        // (COMMON itself defines bumpNormal/lineAA which use fragment-only derivatives).
        public static const HASH_PURE:String =
            "#ifndef NYC_SHADER_HASH_PURE\n" +
            "#define NYC_SHADER_HASH_PURE\n" +
            "float hashWrapped(vec2 q) { return fract(sin(dot(q, vec2(12.9898, 78.233))) * 43758.5453); }\n" +
            "float hash2D(vec2 p) { return hashWrapped(fract(vec2(p) * (1.0 / 1024.0)) * 1024.0); }\n" +
            "#endif\n";

        // Pure-ALU buildingLook (tsl-materials:1055) shared by VS and FS (no derivatives/texture
        // calls, safe inside vertex shaders that compute per-building variation from aBox.w).
        public static const LOOK_HASH:String =
            "#ifndef NYC_SHADER_LOOK_HASH\n" +
            "#define NYC_SHADER_LOOK_HASH\n" +
            "vec4 buildingLookHash(float seed) {\n" +
            "    return vec4(hash2D(vec2(seed, 3.1)), hash2D(vec2(seed, 17.7)), hash2D(vec2(seed, 41.3)), hash2D(vec2(seed, 89.9)));\n" +
            "}\n" +
            "#endif\n";


        // Constants and small helpers shared by material + deferred shaders.
        public static const COMMON:String =
            "#ifndef NYC_SHADER_COMMON\n" +
            "#define NYC_SHADER_COMMON\n" +
            "const float NYC_PI = 3.141592653589793;\n" +
            "const float NYC_NOISE_TABLE = 256.0;\n" +
            "const float NYC_NOISE_SCALE = 1.0 / 255.0;\n" +
            "const float NYC_SLOPE_RANGE = 1.5;\n" +

            // Descending smoothstep: GLSL ES 3.00 declares smoothstep(e0,e1,x) with e0 >= e1
            // undefined, whereas TSL/three define t = clamp((x-e0)/(e1-e0),0,1). Keep exact
            // descending semantics without UB via 1 - smoothstep(e1, e0, x).
            "float nycSmoothDown(float e0, float e1, float x) { return 1.0 - smoothstep(e1, e0, x); }\n" +

            // tsl-materials.js: hash2D wraps input into [0,1024) exactly before sin(dot(...)).
            HASH_PURE +

            // Noise table texture stores 0..255 byte lattice values in RGBA16F so all 4
            // channels have identical lane order on D3D12/WebGL2/Metal; scale by 1/255 here.
            "vec4 tableCell(sampler2D nt, vec2 i) {\n" +
            "    return textureLod(nt, fract(i * (1.0 / NYC_NOISE_TABLE)) + vec2(0.5 / NYC_NOISE_TABLE), 0.0) * NYC_NOISE_SCALE;\n" +
            "}\n" +
            "vec4 tableNoise(sampler2D nt, vec2 p) {\n" +
            "    vec2 pv = p; vec2 i = floor(pv); vec2 f = pv - i;\n" +
            "    vec2 u = f * f * (3.0 - f * 2.0);\n" +
            "    vec2 uv = fract(i * (1.0 / NYC_NOISE_TABLE)) + (u + 0.5) * (1.0 / NYC_NOISE_TABLE);\n" +
            "    return textureLod(nt, uv, 0.0) * NYC_NOISE_SCALE;\n" +
            "}\n" +
            "float noise2D(sampler2D nt, vec2 p) { return tableNoise(nt, p).x; }\n" +
            "vec4 tableNoiseFiltered(sampler2D nt, vec2 p, vec2 gx, vec2 gy) {\n" +
            "    vec2 pv = p; vec2 i = floor(pv); vec2 f = pv - i;\n" +
            "    vec2 u = f * f * (3.0 - f * 2.0);\n" +
            "    vec2 uv = fract(i * (1.0 / NYC_NOISE_TABLE)) + (u + 0.5) * (1.0 / NYC_NOISE_TABLE);\n" +
            "    return textureGrad(nt, uv, vec2(gx) * (1.0 / NYC_NOISE_TABLE), vec2(gy) * (1.0 / NYC_NOISE_TABLE)) * NYC_NOISE_SCALE;\n" +
            "}\n" +
            "vec4 tableNoiseFine(sampler2D nt, vec2 p) {\n" +
            "    vec2 pv = p; vec2 i = floor(pv); vec2 f = pv - i;\n" +
            "    vec2 u = f * f * (3.0 - f * 2.0);\n" +
            "    vec4 a = tableCell(nt, i), b = tableCell(nt, i + vec2(1.0, 0.0));\n" +
            "    vec4 c = tableCell(nt, i + vec2(0.0, 1.0)), d = tableCell(nt, i + vec2(1.0, 1.0));\n" +
            "    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);\n" +
            "}\n" +

            // Mikkelsen surface-gradient bump mapping (call with uniform control flow).
            // posView replaces TSL positionView, normalView replaces TSL normalView.
            "vec3 bumpNormal(float height, vec3 posView, vec3 normalView) {\n" +
            "    float h = height;\n" +
            "    vec3 dpdx = dFdx(posView); vec3 dpdy = dFdy(posView);\n" +
            "    vec3 r1 = cross(dpdy, normalView); vec3 r2 = cross(normalView, dpdx);\n" +
            "    float det = dot(dpdx, r1);\n" +
            "    vec3 grad = sign(det) * (dFdx(h) * r1 + dFdy(h) * r2);\n" +
            "    return normalize(abs(det) * normalView - grad);\n" +
            "}\n" +

            // Ground slope unpack / sloped view normal / GGX slope variance widening (LEAN).
            "vec4 groundTile(vec4 s) {\n" +
            "    vec4 t = s;\n" +
            "    vec2 slope = (t.xy * (255.0 / 127.0) - (128.0 / 127.0)) * NYC_SLOPE_RANGE;\n" +
            "    return vec4(slope, t.z, max(t.w * (NYC_SLOPE_RANGE * NYC_SLOPE_RANGE) - dot(slope, slope), 0.0) * 0.5);\n" +
            "}\n" +
            "vec3 slopedNormal(vec3 n, vec2 slope, mat4 cameraViewMatrix) {\n" +
            "    return normalize(n - (cameraViewMatrix * vec4(slope.x, 0.0, slope.y, 0.0)).xyz);\n" +
            "}\n" +
            "float widenedRoughness(float micro, float variance) { return sqrt(sqrt(pow(micro, 4.0) + variance * 2.0)); }\n" +

            "float crackCover(float dist, float halfWidth, float px) {\n" +
            "    float drawn = max(halfWidth, px * 0.6);\n" +
            "    return nycSmoothDown(drawn + px * 0.6 + 0.0005, drawn - px * 0.6 - 0.0005, dist) * clamp(halfWidth / drawn, 0.0, 1.0);\n" +
            "}\n" +
            "float lineAA(float coord, float halfWidth) {\n" +
            "    float c = coord, hw = halfWidth;\n" +
            "    float aa = max(fwidth(c), 0.0001);\n" +
            "    float effHw = max(hw, aa * 0.5);\n" +
            "    return nycSmoothDown(effHw + aa, effHw - aa, abs(c)) * min(1.0, hw / effHw);\n" +
            "}\n" +
            "float gridLine(float coord, float period, float halfWidth) {\n" +
            "    float p = period, g = coord / p;\n" +
            "    float d = 0.5 - abs(fract(g) - 0.5);\n" +
            "    float aa = max(fwidth(g), 0.0001);\n" +
            "    float hw = halfWidth / p;\n" +
            "    float effHw = max(hw, aa * 0.5);\n" +
            "    return nycSmoothDown(effHw + aa, effHw - aa, d) * min(1.0, hw / effHw);\n" +
            "}\n" +
            "float nycPulseIntegral(float t, float lo, float hi) { return floor(t) * (hi - lo) + (clamp(fract(t), lo, hi) - lo); }\n" +
            "float filteredPulse(float x, float a, float b, float w) {\n" +
            "    float p = x, lo = a, hi = b;\n" +
            "    float hw = max(w, 0.0001) * 0.5;\n" +
            "    return (nycPulseIntegral(p + hw, lo, hi) - nycPulseIntegral(p - hw, lo, hi)) / (hw * 2.0);\n" +
            "}\n" +
            "float boxCoverage(float x, float a, float b, float s) {\n" +
            "    float xv = x, sv = max(s, 0.001);\n" +
            "    return clamp(min(xv + sv, b) - max(xv - sv, a), 0.0, 2.0 * sv) / (2.0 * sv);\n" +
            "}\n" +

            // three@0.188.0 packNormalToOctahedral / unpackOctahedralToNormal verbatim
            // (zero counts as positive on signNotZero so -Z pole does not collapse).
            "vec2 packNormalOct(vec3 normal) {\n" +
            "    vec2 p = normal.xy / (abs(normal.x) + abs(normal.y) + abs(normal.z));\n" +
            "    vec2 signNotZero = vec2(p.x >= 0.0 ? 1.0 : -1.0, p.y >= 0.0 ? 1.0 : -1.0);\n" +
            "    return normal.z < 0.0 ? (1.0 - abs(p.yx)) * signNotZero : p;\n" +
            "}\n" +
            "vec3 unpackNormalOct(vec2 encoded) {\n" +
            "    vec3 normal = vec3(encoded, 1.0 - abs(encoded.x) - abs(encoded.y));\n" +
            "    float t = max(-normal.z, 0.0);\n" +
            "    normal.x += normal.x >= 0.0 ? -t : t;\n" +
            "    normal.y += normal.y >= 0.0 ? -t : t;\n" +
            "    return normalize(normal);\n" +
            "}\n" +

            // Depth helpers (standard depth d in [0,1]; reversed-depth reference callers
            // map d_std = 1.0 - d_ref before calling). zScale/zBias map d -> NDC z.
            "bool isBgDepth(float d) { return d >= 0.99999; }\n" +
            "vec3 viewPosFromDepthZ(vec2 uv, float d, mat4 projInv, float zScale, float zBias) {\n" +
            "    vec4 p = projInv * vec4(uv * 2.0 - 1.0, d * zScale + zBias, 1.0);\n" +
            "    return p.xyz / p.w;\n" +
            "}\n" +
            "vec3 viewPosFromDepthWebGL(vec2 uv, float d, mat4 projInv) { return viewPosFromDepthZ(uv, d, projInv, 2.0, -1.0); }\n" +
            "vec3 viewPosFromDepthD3D(vec2 uv, float d, mat4 projInv) { return viewPosFromDepthZ(uv, d, projInv, 1.0, 0.0); }\n" +
            "float linearDistZ(float d, float nearZ, float farZ, float zScale, float zBias) {\n" +
            "    float zn = d * zScale + zBias;\n" +
            "    return (2.0 * nearZ * farZ) / (farZ + nearZ - zn * (farZ - nearZ));\n" +
            "}\n" +
            "float linearDistWebGL(float d, float nearZ, float farZ) { return linearDistZ(d, nearZ, farZ, 2.0, -1.0); }\n" +
            "float linearDistD3D(float d, float nearZ, float farZ) { return linearDistZ(d, nearZ, farZ, 1.0, 0.0); }\n" +

            // city-light.js createLookUp: integer cell lookup, 0 outside map bounds.
            "float lookupHeightMap(sampler2D hm, vec2 minXZ, float cell, vec2 worldXZ) {\n" +
            "    ivec2 sz = textureSize(hm, 0);\n" +
            "    ivec2 at = ivec2(floor((worldXZ - minXZ) / cell));\n" +
            "    bool inside = at.x >= 0 && at.y >= 0 && at.x < sz.x && at.y < sz.y;\n" +
            "    return inside ? texelFetch(hm, clamp(at, ivec2(0), sz - ivec2(1)), 0).r : 0.0;\n" +
            "}\n" +
            "#endif\n";

        // three r188 lights_physical_pars_fragment.glsl.js DFG + EnvironmentBRDF +
        // Fdez-Aguera computeMultiscattering (non-iridescence branch verbatim).
        public static const ENV_BRDF:String =
            "#ifndef NYC_SHADER_ENV_BRDF\n" +
            "#define NYC_SHADER_ENV_BRDF\n" +
            "vec2 sampleDfgLut(sampler2D dfgLut, float roughness, float dotNV) {\n" +
            "    return textureLod(dfgLut, vec2(roughness, dotNV), 0.0).rg;\n" +
            "}\n" +
            "vec3 environmentBRDF(sampler2D dfgLut, vec3 normal, vec3 viewDir, vec3 specularColor, float specularF90, float roughness) {\n" +
            "    float dotNV = clamp(dot(normal, viewDir), 0.0, 1.0);\n" +
            "    vec2 fab = sampleDfgLut(dfgLut, roughness, dotNV);\n" +
            "    return specularColor * fab.x + specularF90 * fab.y;\n" +
            "}\n" +
            "void computeMultiscattering(vec2 fab, vec3 specularColor, float specularF90, inout vec3 singleScatter, inout vec3 multiScatter) {\n" +
            "    vec3 Fr = specularColor;\n" +
            "    vec3 FssEss = Fr * fab.x + specularF90 * fab.y;\n" +
            "    float Ess = fab.x + fab.y;\n" +
            "    float Ems = 1.0 - Ess;\n" +
            "    vec3 Favg = Fr + (1.0 - Fr) * 0.047619;\n" +
            "    vec3 Fms = FssEss * Favg / (vec3(1.0) - Ems * Favg);\n" +
            "    singleScatter += FssEss;\n" +
            "    multiScatter += Fms * Ems;\n" +
            "}\n" +
            "#endif\n";

        // 16-slice prefiltered equirectangular IBL atlas (1024x512 RGBA16F, 4x4 tiles
        // of 256x128; tile k is reference pmremTexture(env, dir, k/15), row 0 = zenith):
        //   u = atan(d.z, d.x)/(2*PI) + 0.5; t = acos(clamp(d.y,-1,1))/PI.
        // Manual bilinear with periodic in-tile longitude wrap + in-tile latitude clamp
        // (never bleeds neighbouring tiles) and linear blend between adjacent slices.
        // LOD helper roughnessToMip is PMREMUtils.js exact formula for mip-chain users.
        public static const PMREM_ATLAS:String =
            "#ifndef NYC_SHADER_PMREM_ATLAS\n" +
            "#define NYC_SHADER_PMREM_ATLAS\n" +
            "float roughnessToMip(float roughness, float maxLod) {\n" +
            "    float r = clamp(roughness, 0.0, 1.0);\n" +
            "    return maxLod * r * (2.0 - r);\n" +
            "}\n" +
            "vec3 nycPmremFetchTile(sampler2D atlas, int col, int row, int ix, int iy) {\n" +
            "    return texelFetch(atlas, ivec2(col * 256 + ix, row * 128 + iy), 0).rgb;\n" +
            "}\n" +
            "vec3 nycPmremSampleSlice(sampler2D atlas, int k, float fx, float fyc) {\n" +
            "    int col = k & 3, row = k >> 2;\n" +
            "    int x0 = int(floor(fx));\n" +
            "    float tx = fx - floor(fx);\n" +
            "    int wx0 = x0 & 255;\n" +
            "    int wx1 = (wx0 + 1) & 255;\n" +
            "    int y0 = int(floor(fyc));\n" +
            "    int y1 = min(y0 + 1, 127);\n" +
            "    float ty = fyc - floor(fyc);\n" +
            "    vec3 c00 = nycPmremFetchTile(atlas, col, row, wx0, y0);\n" +
            "    vec3 c10 = nycPmremFetchTile(atlas, col, row, wx1, y0);\n" +
            "    vec3 c01 = nycPmremFetchTile(atlas, col, row, wx0, y1);\n" +
            "    vec3 c11 = nycPmremFetchTile(atlas, col, row, wx1, y1);\n" +
            "    return mix(mix(c00, c10, tx), mix(c01, c11, tx), ty);\n" +
            "}\n" +
            "vec3 samplePmremAtlas(sampler2D atlas, vec3 dir, float roughness) {\n" +
            "    vec3 d = normalize(dir);\n" +
            "    float u = (dot(d.xz, d.xz) > 1e-12 ? atan(d.z, d.x) : 0.0) / (2.0 * NYC_PI) + 0.5;\n" +
            "    float t = acos(clamp(d.y, -1.0, 1.0)) / NYC_PI;\n" +
            "    float fx = u * 256.0 - 0.5;\n" +
            "    float fyc = clamp(t * 128.0 - 0.5, 0.0, 127.0);\n" +
            "    float rf = clamp(roughness, 0.0, 1.0) * 15.0;\n" +
            "    int k0 = int(floor(rf));\n" +
            "    int k1 = min(k0 + 1, 15);\n" +
            "    float tr = clamp(rf - float(k0), 0.0, 1.0);\n" +
            "    return mix(nycPmremSampleSlice(atlas, k0, fx, fyc), nycPmremSampleSlice(atlas, k1, fx, fyc), tr);\n" +
            "}\n" +
            "#endif\n";

        // Convenience concatenation for deferred + material shaders.
        // lighting.js createAerialFogNode() verbatim, with preset PMREM atlas A/B blend for
        // 2 s transitions (pure function params so callers never collide on uniform names).
        // Requires COMMON (NYC_PI) + PMREM_ATLAS (samplePmremAtlas) included before it.
        public static const AERIAL_FOG:String =
            "#ifndef NYC_SHADER_AERIAL_FOG\n" +
            "#define NYC_SHADER_AERIAL_FOG\n" +
            "vec3 nycPmremBlend(sampler2D envA, sampler2D envB, float envBlend, vec3 dir, float rough) {\n" +
            "    vec3 a = samplePmremAtlas(envA, dir, rough);\n" +
            "    vec3 outB = a;\n" +
            "    if (envBlend > 0.001) outB = mix(a, samplePmremAtlas(envB, dir, rough), envBlend);\n" +
            "    return outB;\n" +
            "}\n" +
            "vec3 nycAerialFog(sampler2D envA, sampler2D envB, float envBlend, float fogDensity, float fogHeight,\n" +
            "                  vec3 hazeSunDir, vec3 hazeSunColor, vec3 col, vec3 wp, vec3 camPos, int hasEnv, vec3 fallbackCol) {\n" +
            "    vec3 toFrag = wp - camPos;\n" +
            "    float dist = length(toFrag);\n" +
            "    vec3 dir = toFrag / max(dist, 0.001);\n" +
            "    vec3 horizonDir = normalize(vec3(dir.x, max(dir.y, 0.015), dir.z));\n" +
            "    vec3 skyColor = fallbackCol;\n" +
            "    if (hasEnv != 0) skyColor = nycPmremBlend(envA, envB, envBlend, horizonDir, 0.0);\n" +
            "    float H = fogHeight;\n" +
            "    float ya = max(wp.y, 0.0);\n" +
            "    float yb = max(camPos.y, 0.0);\n" +
            "    float dy = yb - ya;\n" +
            "    float ea = exp(-ya / H);\n" +
            "    float eb = exp(-yb / H);\n" +
            "    float meanDensity = abs(dy) > 1.0 ? ((ea - eb) * H / dy) : ea;\n" +
            "    float tau = fogDensity * dist * meanDensity;\n" +
            "    float factor = 1.0 - exp(-tau * tau);\n" +
            "    float g = 0.7;\n" +
            "    float k = (1.0 + g * g) - dot(dir, hazeSunDir) * (2.0 * g);\n" +
            "    float phase = inversesqrt(max(k * k * k, 1e-12)) * ((1.0 - g * g) / (4.0 * NYC_PI));\n" +
            "    vec3 inscatter = hazeSunColor * phase * (1.0 - exp(-tau)) * (1.0 - factor);\n" +
            "    return mix(col, skyColor, factor) + inscatter;\n" +
            "}\n" +
            "#endif\n";
        // Batch 41: tsl-materials.js lines 251-317, 1055-1115, 3690-3712 utility layer
        // and roof/stone bases. Requires COMMON before it (nycSmoothDown, hash2D,
        // tableCell/tableNoise/tableNoiseFiltered, filteredPulse). All smoothsteps
        // with reversed edges use nycSmoothDown (never GLSL UB smoothstep(e0>e1)).
        public static const MATERIAL_TOOLS:String =
            "#ifndef NYC_SHADER_MATERIAL_TOOLS\n" +
            "#define NYC_SHADER_MATERIAL_TOOLS\n" +
            // boxCoverage (tsl-materials:251 Share of [x-s,x+s] covered by [a,b]): exact box-filter integral.
            "float intervalCoverage(float x, float a, float b, float s) {\n" +
            "    float xv = x, sv = max(s, 0.001);\n" +
            "    return clamp((min(xv + sv, b) - max(xv - sv, a)) / (sv * 2.0), 0.0, 1.0);\n" +
            "}\n" +
            // Dave Hoskins hash without sine (tsl-materials:263 roomCell / hash42).
            "vec4 roomCell(vec2 i) {\n" +
            "    vec4 p = fract(i.xyxy * vec4(0.1031, 0.1030, 0.0973, 0.1099));\n" +
            "    p += dot(p, p.wzxy + 33.33);\n" +
            "    return fract((p.xxyz + p.yzzw) * p.zywx);\n" +
            "}\n" +
            "vec4 hash42(vec2 i) { return roomCell(i); }\n" +
            // LAMPS linear colors (sRGB hex converted via three ColorManagement piecewise curve).
            "vec3 nycLampHomeWarm() { return vec3(1.0, 0.6724432, 0.381326); }\n" + // 0xffd6a6
            "vec3 nycLampHomeCool() { return vec3(0.8796224, 0.8468732, 0.8069523); }\n" + // 0xf1ede8
            "vec3 nycLampOfficeWarm() { return vec3(1.0, 0.6724432, 0.3712377); }\n" + // 0xffd6a4
            "vec3 nycLampOfficeCool() { return vec3(0.7605245, 0.8307699, 0.9386857); }\n" + // 0xe2ebf8
            // homeInterior:391 / officeInterior:461 litRooms warm/cool assignment.
            "vec3 nycHomeLampTone(float roomW, float moreW, float warmth) {\n" +
            "    vec3 warmMix = mix(nycLampHomeWarm(), vec3(1.0, 0.5972018, 0.3139887), roomW * 0.7);\n" + // 0xffcb98
            "    return mix(nycLampHomeCool(), warmMix, step(1.0 - warmth, moreW));\n" +
            "}\n" +
            "vec3 nycOfficeLampTone(float storeyY, float roomY, float warmth) {\n" +
            "    return mix(nycLampOfficeCool(), nycLampOfficeWarm(), step(1.0 - warmth, storeyY * 0.75 + roomY * 0.25));\n" +
            "}\n" +
            // distantWindowLight (tsl-materials:278-301): neighbouring-scale cross-fade window clusters.
            "vec3 nycDwlCluster(vec2 grid, vec2 fw, float probability, float seed, float warmth,\n" +
            "                   vec3 lampWarm, vec3 lampCool, float wide, float size) {\n" +
            "    vec2 p = grid / size;\n" +
            "    vec2 width = fw / size;\n" +
            "    vec4 rnd = roomCell(floor(vec2(p.x / wide, p.y)) + vec2(seed, 73.0));\n" +
            "    float coverage = filteredPulse(fract(p.x), 0.25, 0.75, width.x) * filteredPulse(fract(p.y), 0.25, 0.75, width.y);\n" +
            "    return mix(lampCool, lampWarm, step(1.0 - warmth, rnd.y)) * step(1.0 - probability, rnd.x) * (rnd.z + 0.5) * coverage * 4.0;\n" +
            "}\n" +
            "vec3 distantWindowLight(float uInteriorGlow, vec2 grid, vec2 fw, float probability, float seed,\n" +
            "                        float warmth, vec3 lampWarm, vec3 lampCool, float wide) {\n" +
            "    vec3 mean = mix(lampCool, lampWarm, warmth) * probability;\n" +
            "    vec3 light = mean;\n" +
            "    if (uInteriorGlow > 0.5) {\n" +
            "        float level = log2(max(max(fw.x, fw.y) * 4.0, 2.0));\n" +
            "        float scale = exp2(floor(level));\n" +
            "        vec3 clustered = mix(nycDwlCluster(grid, fw, probability, seed, warmth, lampWarm, lampCool, wide, scale),\n" +
            "                             nycDwlCluster(grid, fw, probability, seed, warmth, lampWarm, lampCool, wide, scale * 2.0),\n" +
            "                             smoothstep(0.0, 1.0, fract(level)));\n" +
            "        light = mix(mean, clustered, smoothstep(0.5, 1.2, uInteriorGlow));\n" +
            "    }\n" +
            "    return light;\n" +
            "}\n" +
            // canyonSkyAONode (tsl-materials:304-317), GEO.centralPark.bounds verbatim:
            // minX=-845.1, maxX=-13.6, minZ=-5491.2, maxZ=-1397.5 (world frame verified vs heightmap origin).
            "float canyonSkyAO(vec3 wp) {\n" +
            "    const float cpMinX = -845.1, cpMaxX = -13.6, cpMinZ = -5491.2, cpMaxZ = -1397.5;\n" +
            "    float inParkX = smoothstep(cpMinX - 10.0, cpMinX + 20.0, wp.x) * (1.0 - smoothstep(cpMaxX - 20.0, cpMaxX + 10.0, wp.x));\n" +
            "    float inParkZ = smoothstep(cpMinZ - 10.0, cpMinZ + 30.0, wp.z) * (1.0 - smoothstep(cpMaxZ - 30.0, cpMaxZ + 10.0, wp.z));\n" +
            "    float inPark = inParkX * inParkZ;\n" +
            "    float heightOpenness = smoothstep(0.0, 68.0, wp.y);\n" +
            "    float streetCrevice = smoothstep(0.0, 7.5, wp.y) * 0.22 + 0.78;\n" +
            "    float canyonAO = mix(0.44, 1.0, heightOpenness) * streetCrevice;\n" +
            "    return mix(canyonAO, 1.0, inPark);\n" +
            "}\n" +
            // flatRoof (tsl-materials:1065-1101): pickNode = reduce(mix(acc, v, step(i/n, t))).
            "vec3 nycRoofCoat(float kind) {\n" +
            "    vec3 c = vec3(0.2746773, 0.2746773, 0.2581829);\n" + // 0x8f8f8b
            "    c = mix(c, vec3(0.3371636, 0.3371636, 0.3139887), step(1.0 / 7.0, kind));\n" + // 0x9d9d98
            "    c = mix(c, vec3(0.1221388, 0.1221388, 0.1119324), step(2.0 / 7.0, kind));\n" + // 0x62625e
            "    c = mix(c, vec3(0.1529262, 0.1356333, 0.1094617), step(3.0 / 7.0, kind));\n" + // 0x6d675d
            "    c = mix(c, vec3(0.06301002, 0.06301002, 0.06124605), step(4.0 / 7.0, kind));\n" + // 0x474746
            "    c = mix(c, vec3(0.2050787, 0.1811642, 0.1441285), step(5.0 / 7.0, kind));\n" + // 0x7d766a
            "    c = mix(c, vec3(0.456411, 0.4507858, 0.4178851), step(6.0 / 7.0, kind));\n" + // 0xb4b3ad
            "    return c;\n" +
            "}\n" +
            "vec3 flatRoof(vec4 look, vec2 xz, vec2 gx, vec2 gy, sampler2D nt) {\n" +
            "    vec2 p = xz;\n" +
            "    vec2 foot = abs(gx) + abs(gy);\n" +
            "    float px = max(foot.x, foot.y);\n" +
            "    float turned = step(0.5, fract(look.y * 7.3));\n" +
            "    float across = mix(p.x, p.y, turned);\n" +
            "    float along = mix(p.y, p.x, turned);\n" +
            "    float fwAcross = mix(foot.x, foot.y, turned);\n" +
            "    float fwAlong = mix(foot.y, foot.x, turned);\n" +
            "    float kind = fract(look.x * 13.7);\n" +
            "    vec3 coat = nycRoofCoat(kind);\n" +
            "    float gravel = step(5.0 / 7.0, kind) * (1.0 - step(6.0 / 7.0, kind));\n" +
            "    float roll = floor(across);\n" +
            "    vec4 rollCell = tableCell(nt, vec2(roll, floor(look.z * 199.0)));\n" +
            "    float lengths = along / 10.0 + rollCell.y;\n" +
            "    float rollTone = (tableCell(nt, vec2(roll, floor(lengths))).z - 0.5) * (1.0 - smoothstep(0.4, 1.0, px));\n" +
            "    float seam = max(filteredPulse(fract(across), 0.0, 0.055, fwAcross), filteredPulse(fract(lengths), 0.0, 0.006, fwAlong / 10.0));\n" +
            "    vec4 broad = tableNoise(nt, p * 0.11 + look.xy * 97.0);\n" +
            "    vec4 mid = tableNoiseFiltered(nt, p * 0.9, gx * 0.9, gy * 0.9);\n" +
            "    float grain = tableNoiseFiltered(nt, p * 11.0, gx * 11.0, gy * 11.0).x - 0.5;\n" +
            "    float pondField = broad.y * 0.75 + mid.y * 0.25;\n" +
            "    float pond = smoothstep(0.6, 0.66, pondField);\n" +
            "    float rim = pond * (1.0 - smoothstep(0.66, 0.72, pondField));\n" +
            "    vec2 cell = floor(p / 6.0);\n" +
            "    vec4 ca = tableCell(nt, cell + vec2(31.0, 173.0));\n" +
            "    vec4 cb = tableCell(nt, cell + vec2(97.0, 11.0));\n" +
            "    vec2 q = abs(p - (cell + ca.xy * 0.4 + 0.3) * 6.0) - (cb.xy * 1.1 + 0.35);\n" +
            "    float patchRect = nycSmoothDown(px * 0.5, px * (-0.5), max(q.x, q.y)) * step(0.67, ca.z);\n" +
            "    float worn = (broad.x - 0.5) * 0.5 + (mid.x - 0.5) * 0.3 + rollTone * 0.22 * (1.0 - gravel) + grain * (gravel * 0.5 + 0.2);\n" +
            "    vec3 surface = coat * (worn + 1.0) * (1.0 - pond * 0.22) * (rim * 0.16 + 1.0);\n" +
            "    vec3 laps = mix(surface, vec3(0.03310477, 0.03189603, 0.02842604), seam * 0.5 * (1.0 - gravel));\n" +
            "    return mix(laps, mix(vec3(0.02732089, 0.02732089, 0.02624122), vec3(0.2541521, 0.2541521, 0.2383976), step(0.8, cb.z)), patchRect * 0.8);\n" +
            "}\n" +
            // createWeatheredStoneMaterial stone() (tsl-materials:3695-3710): rgb = linear albedo, a = grain.y.
            "vec4 weatheredStone(vec3 cBase, vec3 wp, vec3 nW, sampler2D nt) {\n" +
            "    float upright = nycSmoothDown(0.7, 0.4, abs(nW.y));\n" +
            "    vec2 q = mix(wp.xz, vec2(wp.x + wp.z, wp.y), upright);\n" +
            "    vec2 gx = dFdx(q), gy = dFdy(q);\n" +
            "    vec4 broad = tableNoise(nt, q * vec2(0.31, 0.43));\n" +
            "    vec4 mid = tableNoise(nt, q * 1.9);\n" +
            "    vec4 grain = tableNoiseFiltered(nt, q * 31.0, gx * 31.0, gy * 31.0);\n" +
            "    vec4 streak = tableNoise(nt, vec2(q.x * 2.3, wp.y * 0.09));\n" +
            "    float dirt = smoothstep(0.5, 0.9, streak.x * 0.8 + broad.y * 0.3) * 0.18 * upright\n" +
            "        + nycSmoothDown(2.4, 0.1, wp.y) * 0.18 * upright\n" +
            "        + smoothstep(0.55, 0.8, broad.z) * 0.14 * (1.0 - upright);\n" +
            "    float tone = (broad.x - 0.5) * 0.18 + (mid.x - 0.5) * 0.12 + (grain.x - 0.5) * 0.2 + 1.0;\n" +
            "    return vec4(cBase * tone * max(vec3(1.0) - vec3(1.0, 0.96, 0.88) * dirt, vec3(0.2)), grain.y);\n" +
            "}\n" +
            "#endif\n";

        // Batch 41: facadeCell / entrancePlace / WALL_KINDS (tsl-materials:550-661).
        // Vertex attributes per roadmap batch 41:
        //   aBox  = vec4(wallWidth (or box x), height/boxH, exposedHeight (or box z), seed + tone)
        //   aWall = vec4(along01 (footprintLocal wall.x), metresBelowTop (wall.y), wallKind (wall.z), 0)
        // modeFlags: bit 0 = boxLocal, bit 1 = footprintLocal. Requires COMMON before it.
        public static const FACADE_CELL:String =
            "#ifndef NYC_SHADER_FACADE_CELL\n" +
            "#define NYC_SHADER_FACADE_CELL\n" +
            "const float NYC_WALL_SHOP = 0.0;\n" +
            "const float NYC_WALL_FRONT = 1.0;\n" +
            "const float NYC_WALL_REAR = 2.0;\n" +
            "const float NYC_WALL_LOTLINE = 3.0;\n" +
            "float nycEntranceWidth(float wallW) { return wallW / max(floor(wallW / 28.0 + 0.5), 1.0); }\n" +
            "float nycEntranceX(float wallS, float wallW) { float w = nycEntranceWidth(wallW); return (fract(wallS / w) - 0.5) * w; }\n" +
            "float nycFacadeAlongZ(vec3 nW) { return step(abs(nW.z) - 0.0001, abs(nW.x)); }\n" +
            "struct NycFacadeCell {\n" +
            "    float isRoof; float uCoord; float vCoord; float gridU; float gridV;\n" +
            "    vec2 cellId; vec2 cellUV; vec2 fw; float bayWidth;\n" +
            "    float isGroundFloor; float solid; float back; float blank; float tone;\n" +
            "    float wallS; float wallW; float wallH; float exposedHeight; float fromTop;\n" +
            "    float boxSeed; float partial; float coping; float kind; float floor0; float nearDoor;\n" +
            "};\n" +
            "NycFacadeCell nycFacadeCell(vec3 wp, vec3 localPos, vec3 localNormal, vec3 facadeWorldNormal,\n" +
            "                            vec4 aBox, vec4 aWall, float windowWidth, float floorHeight, int modeFlags, float cornerPier) {\n" +
            "    bool boxLocal = (modeFlags & 1) != 0;\n" +
            "    bool footprintLocal = (modeFlags & 2) != 0;\n" +
            "    vec3 nWall = boxLocal ? localNormal : facadeWorldNormal;\n" +
            "    vec3 nW = abs(nWall);\n" +
            "    float isRoof = step(0.75, nW.y);\n" +
            "    float alongZ = boxLocal ? step(nW.z, nW.x) : nycFacadeAlongZ(facadeWorldNormal);\n" +
            "    float uCoord = mix(wp.x, wp.z, alongZ);\n" +
            "    float bayWidth = windowWidth;\n" +
            "    float gridU = uCoord / bayWidth;\n" +
            "    float inPier = 0.0;\n" +
            "    float kind = NYC_WALL_FRONT;\n" +
            "    float tone = 0.5;\n" +
            "    float wallS = 0.0, wallW = 1.0, wallH = 1.0, exposedHeight = 1.0, fromTop = 0.0;\n" +
            "    float boxSeed = 0.0, nearDoor = 1.0;\n" +
            "    if (boxLocal) {\n" +
            "        float wallWidth = footprintLocal ? aBox.x : mix(aBox.x, aBox.z, alongZ);\n" +
            "        if (footprintLocal) kind = aWall.z;\n" +
            "        tone = (fract(aBox.w) - 0.1) / 0.8;\n" +
            "        boxSeed = floor(aBox.w);\n" +
            "        float wallSeed = floor(aBox.w + dot(nWall, vec3(17.0, 0.0, 37.0)));\n" +
            "        float along = footprintLocal ? aWall.x : (mix(localPos.x, localPos.z, alongZ) + 0.5);\n" +
            "        wallW = wallWidth;\n" +
            "        float flip = mix(step(nWall.z, 0.0), step(0.0, nWall.x), alongZ);\n" +
            "        wallS = mix(along, 1.0 - along, flip) * wallWidth;\n" +
            "        wallH = aBox.y;\n" +
            "        exposedHeight = footprintLocal ? aBox.z : aBox.y;\n" +
            "        fromTop = footprintLocal ? aWall.y : (0.5 - localPos.y) * aBox.y;\n" +
            "        if (cornerPier > 0.0) {\n" +
            "            float pier = min(cornerPier, wallWidth * 0.2);\n" +
            "            float inner = wallWidth - pier * 2.0;\n" +
            "            float bays = max(floor(inner / windowWidth + 0.497), 1.0);\n" +
            "            float s = along * wallWidth;\n" +
            "            bayWidth = inner / bays;\n" +
            "            gridU = (s - pier) / bayWidth + wallSeed;\n" +
            "            inPier = 1.0 - step(pier, s) * step(s, wallWidth - pier);\n" +
            "        } else {\n" +
            "            float bays = max(floor(wallWidth / windowWidth + 0.497), 1.0);\n" +
            "            bayWidth = wallWidth / bays;\n" +
            "            gridU = along * bays + wallSeed;\n" +
            "        }\n" +
            "        if (footprintLocal) {\n" +
            "            float fromCentre = (0.5 - fract(gridU)) * bayWidth * (1.0 - flip * 2.0);\n" +
            "            float doorX = nycEntranceX(wallS, wallW);\n" +
            "            nearDoor = max(step(abs(doorX + fromCentre), bayWidth * 0.5 + 0.9), step(wallW, 6.0));\n" +
            "        }\n" +
            "        uCoord = gridU * bayWidth;\n" +
            "    }\n" +
            "    float vCoord = footprintLocal ? (aBox.y + 0.22 - aWall.y) : wp.y;\n" +
            "    float gridV = vCoord / floorHeight;\n" +
            "    vec2 cellId = vec2(floor(gridU), floor(gridV));\n" +
            "    vec2 cellUV = vec2(fract(gridU), fract(gridV));\n" +
            "    vec2 fw = vec2(fwidth(gridU), fwidth(gridV));\n" +
            "    float floor0 = step(0.0, gridV) * (1.0 - step(1.0, gridV));\n" +
            "    float wall = 1.0 - isRoof;\n" +
            "    float isGroundFloor = floor0 * (1.0 - step(NYC_WALL_SHOP + 0.5, kind));\n" +
            "    float blank = step(NYC_WALL_LOTLINE - 0.5, kind) * wall;\n" +
            "    float back = step(NYC_WALL_REAR - 0.5, kind) * wall;\n" +
            "    float baseWall = (floor0 - isGroundFloor) * (1.0 - back) * wall * nearDoor;\n" +
            "    float partial = 0.0, coping = 0.0;\n" +
            "    if (boxLocal) {\n" +
            "        float top = vCoord + fromTop;\n" +
            "        float floorBase = floor(gridV) * floorHeight;\n" +
            "        float belowTop = step(floorBase + floorHeight, top + 0.05);\n" +
            "        float whole = footprintLocal ? belowTop : step(top - wallH - 0.05, floorBase) * belowTop;\n" +
            "        partial = (1.0 - whole) * wall;\n" +
            "        coping = (1.0 - step(0.32, fromTop)) * wall;\n" +
            "    }\n" +
            "    float solid = max(max(inPier * (1.0 - isGroundFloor), blank), max(partial, baseWall));\n" +
            "    NycFacadeCell f;\n" +
            "    f.isRoof = isRoof; f.uCoord = uCoord; f.vCoord = vCoord; f.gridU = gridU; f.gridV = gridV;\n" +
            "    f.cellId = cellId; f.cellUV = cellUV; f.fw = fw; f.bayWidth = bayWidth;\n" +
            "    f.isGroundFloor = isGroundFloor; f.solid = solid; f.back = back; f.blank = blank; f.tone = tone;\n" +
            "    f.wallS = wallS; f.wallW = wallW; f.wallH = wallH; f.exposedHeight = exposedHeight; f.fromTop = fromTop;\n" +
            "    f.boxSeed = boxSeed; f.partial = partial; f.coping = coping; f.kind = kind; f.floor0 = floor0; f.nearDoor = nearDoor;\n" +
            "    return f;\n" +
            "}\n" +
            "#endif\n";

        // Batch 42: parallax interiors, home/office room shells, building entrance,
        // pre-war masonry + ghost signs and curtain-wall surface shaders
        // (tsl-materials.js:333-548, 1000-1051, 1116-1266, 1267-1665). Fragment-only
        // (uses derivatives; never concatenate into a vertex shader). Insert via
        // NycFacadeMaterials.makeTemplate(..., batchLib) after FACADE_CELL.
        public static const FACADE_LIB_COMMON:String =
            "\n" +
            "#ifndef NYC_SHADER_FACADE_LIB_COMMON\n" +
            "#define NYC_SHADER_FACADE_LIB_COMMON\n" +
            "\n" +
            "float nycPickF2(float t, float a, float b) {\n" +
            "    return mix(a, b, step(0.5, t));\n" +
            "}\n" +
            "float nycPickF3(float t, float a, float b, float c) {\n" +
            "    return mix(mix(a, b, step(1.0 / 3.0, t)), c, step(2.0 / 3.0, t));\n" +
            "}\n" +
            "vec3 nycPickV3_5(float t, vec3 c0, vec3 c1, vec3 c2, vec3 c3, vec3 c4) {\n" +
            "    vec3 r = mix(c0, c1, step(1.0 / 5.0, t));\n" +
            "    r = mix(r, c2, step(2.0 / 5.0, t));\n" +
            "    r = mix(r, c3, step(3.0 / 5.0, t));\n" +
            "    return mix(r, c4, step(4.0 / 5.0, t));\n" +
            "}\n" +
            "vec3 nycPickV3_6(float t, vec3 c0, vec3 c1, vec3 c2, vec3 c3, vec3 c4, vec3 c5) {\n" +
            "    vec3 r = mix(c0, c1, step(1.0 / 6.0, t));\n" +
            "    r = mix(r, c2, step(2.0 / 6.0, t));\n" +
            "    r = mix(r, c3, step(3.0 / 6.0, t));\n" +
            "    r = mix(r, c4, step(4.0 / 6.0, t));\n" +
            "    return mix(r, c5, step(5.0 / 6.0, t));\n" +
            "}\n" +
            "vec3 nycPickV3_7(float t, vec3 c0, vec3 c1, vec3 c2, vec3 c3, vec3 c4, vec3 c5, vec3 c6) {\n" +
            "    vec3 r = mix(c0, c1, step(1.0 / 7.0, t));\n" +
            "    r = mix(r, c2, step(2.0 / 7.0, t));\n" +
            "    r = mix(r, c3, step(3.0 / 7.0, t));\n" +
            "    r = mix(r, c4, step(4.0 / 7.0, t));\n" +
            "    r = mix(r, c5, step(5.0 / 7.0, t));\n" +
            "    return mix(r, c6, step(6.0 / 7.0, t));\n" +
            "}\n" +
            "\n" +
            "// tsl-materials.js:333 interiorSlope (rayWorld from camera to glass).\n" +
            "vec2 nycInteriorSlope(vec3 wp, vec3 camPos, vec3 fwn, float alongZ) {\n" +
            "    vec3 rayWorld = normalize(wp - camPos);\n" +
            "    float tSign = mix(-sign(fwn.z), sign(fwn.x), alongZ);\n" +
            "    float dirX = dot(rayWorld, vec3(-fwn.z, 0.0, fwn.x) * tSign);\n" +
            "    float dirY = rayWorld.y;\n" +
            "    float dirZ = max(abs(dot(rayWorld, fwn)), 0.05);\n" +
            "    return vec2(dirX, dirY) / dirZ;\n" +
            "}\n" +
            "\n" +
            "struct NycRoomHit {\n" +
            "    vec2 slope;\n" +
            "    vec2 steep;\n" +
            "    float width;\n" +
            "    float height;\n" +
            "    vec2 origin;\n" +
            "    vec3 at;\n" +
            "    float z;\n" +
            "    float back;\n" +
            "    float ceiling;\n" +
            "    float ground;\n" +
            "    float corners;\n" +
            "    vec4 room;\n" +
            "    vec4 more;\n" +
            "    vec4 paneR;\n" +
            "};\n" +
            "\n" +
            "NycRoomHit nycRoomBehind(vec2 slope, vec2 grid, float cellV, float bayWidth, float floorHeight,\n" +
            "                         float seed, float bays, float phase, float height, float depth) {\n" +
            "    NycRoomHit h;\n" +
            "    h.slope = slope;\n" +
            "    h.steep = max(abs(slope), vec2(0.001));\n" +
            "    h.height = height;\n" +
            "    float up = step(0.0, slope.y);\n" +
            "    float across = (grid.x + phase) / bays;\n" +
            "    vec2 cell = floor(grid);\n" +
            "    vec2 key = vec2(floor(across), cell.y) + vec2(seed);\n" +
            "    h.width = bayWidth * bays;\n" +
            "    vec2 origin = vec2((fract(across) - 0.5) * h.width, cellV * floorHeight);\n" +
            "    h.origin = origin;\n" +
            "    float toSide = (h.width * 0.5 - origin.x * sign(slope.x)) / h.steep.x;\n" +
            "    float toFlat = mix(origin.y, height - origin.y, up) / h.steep.y;\n" +
            "    h.z = min(min(toSide, toFlat), depth);\n" +
            "    h.at = vec3(origin + slope * h.z, h.z);\n" +
            "    h.back = step(depth, h.z);\n" +
            "    float flatHit = step(toFlat, toSide) * (1.0 - h.back);\n" +
            "    h.ceiling = flatHit * up;\n" +
            "    h.ground = flatHit - h.ceiling;\n" +
            "    float side = 1.0 - (h.back + flatHit);\n" +
            "    vec3 openD = clamp(vec3(h.width * 0.5 - abs(h.at.x), min(h.at.y, height - h.at.y), depth - h.z) * 1.6\n" +
            "                       + vec3(side, flatHit, h.back), vec3(0.0), vec3(1.0));\n" +
            "    h.corners = openD.x * openD.y * openD.z * 0.4 + 0.6;\n" +
            "    h.room = roomCell(key);\n" +
            "    h.more = roomCell(key + vec2(101.0, 57.0));\n" +
            "    h.paneR = roomCell(cell + vec2(seed) + vec2(31.0, 173.0));\n" +
            "    return h;\n" +
            "}\n" +
            "\n" +
            "struct NycRoomResult { vec3 day; vec3 light; };\n" +
            "\n" +
            "float nycBand(float p, float a, float b, float w) {\n" +
            "    return boxCoverage(p, a, b, w * 0.5);\n" +
            "}\n" +
            "float nycRow(float p, float period, float share, float w) {\n" +
            "    return filteredPulse(fract(p / period), 0.0, share, w / period);\n" +
            "}\n" +
            "\n" +
            "// tsl-materials.js:378 homeInterior (apartment: ceiling light / floor lamp, door, picture, sofa, bookcase, drapes or shade).\n" +
            "NycRoomResult nycHomeInterior(vec2 slope, vec2 grid, float cellV, float bayWidth, float floorHeight,\n" +
            "                              float seed, vec2 paneUV, vec2 paneSize, vec2 foot, float warmth, float probability) {\n" +
            "    vec4 storey = roomCell(vec2(floor(grid.y) + 19.0, seed));\n" +
            "    float bays = step(0.5, storey.x) + 2.0;\n" +
            "    float depth = 4.8;\n" +
            "    NycRoomHit h = nycRoomBehind(slope, grid, cellV, bayWidth, floorHeight, seed, bays,\n" +
            "                                 floor(storey.y * bays), floorHeight * 0.93, depth);\n" +
            "    vec4 roomR = h.room, more = h.more, rp = h.paneR;\n" +
            "    vec3 at = h.at;\n" +
            "\n" +
            "    float lit = step(1.0 - probability, roomR.x);\n" +
            "    vec3 tone = mix(nycLampHomeCool(), mix(nycLampHomeWarm(), vec3(1.0000000, 0.59720179, 0.31398871), roomR.w * 0.7), step(1.0 - warmth, more.w));\n" +
            "    vec3 lamps = tone * (lit * (roomR.z * roomR.z * 0.85 + 0.25) + 0.012);\n" +
            "\n" +
            "    vec2 shift = h.slope * 0.1;\n" +
            "    float u = paneUV.x + shift.x / paneSize.x;\n" +
            "    float v = paneUV.y + shift.y / paneSize.y;\n" +
            "    float fu = foot.x / paneSize.x;\n" +
            "    float fv = foot.y / paneSize.y;\n" +
            "    float hasShade = step(0.42, roomR.w);\n" +
            "    float drawn = mix(0.1, 0.3, more.z) + step(0.86, rp.x) * 0.3;\n" +
            "    float drapes = max(nycBand(u, -9.0, drawn, fu), nycBand(u, 1.0 - drawn, 9.0, fu));\n" +
            "    float pulled = mix(mix(0.12, 0.6, more.z), rp.y, step(0.6, rp.x)) * step(roomR.w, 0.9);\n" +
            "    float cover = mix(drapes, nycBand(v, 1.0 - pulled, 9.0, fv), hasShade);\n" +
            "\n" +
            "    NycRoomResult res;\n" +
            "    res.day = vec3(0.0);\n" +
            "    res.light = vec3(0.0);\n" +
            "\n" +
            "    if (cover < 1.0) {\n" +
            "        float mirror = step(0.5, more.w) * 2.0 - 1.0;\n" +
            "        vec3 shell = mix(mix(vec3(0.81484657, 0.74540421, 0.62396039), vec3(0.58407842, 0.45641102, 0.29613827), roomR.y), mix(vec3(0.34670406, 0.43415364, 0.39157248), vec3(0.43415364, 0.25415209, 0.17464740), more.x), step(0.72, more.z));\n" +
            "        if (h.back > 0.5) {\n" +
            "            float across = at.x * mirror;\n" +
            "            float door = nycBand(across, 0.7, 1.6, foot.x) * nycBand(at.y, 0.0, 2.1, foot.y);\n" +
            "            float picture = nycBand(across, -1.5, -0.4, foot.x) * nycBand(at.y, 1.35, 2.1, foot.y);\n" +
            "            shell = mix(mix(shell, vec3(0.14412847, 0.088655586, 0.051269458), door), mix(vec3(0.025186860, 0.057805430, 0.093058963), vec3(0.32314321, 0.11443537, 0.039546235), rp.w), picture);\n" +
            "        } else if (h.ground > 0.5) {\n" +
            "            float rug = nycBand(at.x, h.width * (-0.28), h.width * 0.28, foot.x) * nycBand(at.z, 1.4, 3.6, foot.y / h.steep.y);\n" +
            "            shell = mix(mix(vec3(0.10461648, 0.046665086, 0.019382361), vec3(0.25415209, 0.12743768, 0.054480276), roomR.y), mix(vec3(0.19461783, 0.043735029, 0.031896033), vec3(0.080219820, 0.13843162, 0.19461783), more.x), rug * 0.85);\n" +
            "        } else if (h.ceiling > 0.5) {\n" +
            "            shell = vec3(0.79129794, 0.74540421, 0.65837482);\n" +
            "        }\n" +
            "\n" +
            "        float stand = mix(1.7, 3.0, more.x);\n" +
            "        if (stand < h.z) {\n" +
            "            vec2 f = h.origin + h.slope * stand;\n" +
            "            float acrossF = f.x * mirror;\n" +
            "            float sofa = nycBand(acrossF, -1.3, 0.5, foot.x) * nycBand(f.y, 0.0, 0.82, foot.y);\n" +
            "            float bookcase = nycBand(acrossF, 1.5, 2.3, foot.x) * nycBand(f.y, 0.0, 1.95, foot.y) * step(0.5, more.y);\n" +
            "            shell = mix(shell, mix(vec3(0.070360096, 0.10224173, 0.12213877), vec3(0.15292615, 0.068478170, 0.034339807), roomR.w), max(sofa, bookcase));\n" +
            "        }\n" +
            "\n" +
            "        vec3 lampAt = mix(vec3(mirror * 0.95, 1.55, stand), vec3(0.0, h.height - 0.35, depth * 0.5), step(0.45, more.y));\n" +
            "        vec3 toLamp = at - lampAt;\n" +
            "        vec2 lampSeen = (h.origin + h.slope * lampAt.z) - lampAt.xy;\n" +
            "        float bulb = nycBand(lampSeen.x, -0.2, 0.2, foot.x) * nycBand(lampSeen.y, -0.14, 0.14, foot.y) * step(lampAt.z, h.z);\n" +
            "        float falloff = 1.9 / (dot(toLamp, toLamp) * 0.75 + 1.0) + 0.16;\n" +
            "        shell *= h.corners;\n" +
            "        res.day = shell * (1.1 / (at.z * at.z * 0.3 + 1.0) + 0.12);\n" +
            "        res.light = shell * (falloff + bulb * 3.0);\n" +
            "    }\n" +
            "    if (cover > 0.0) {\n" +
            "        float pleats = sin(u * 44.0 + rp.z * 6.0) * 0.22 * nycSmoothDown(0.045, 0.015, fu) + 0.9;\n" +
            "        vec3 cloth = mix(mix(mix(vec3(0.65140564, 0.56471151, 0.41254261), vec3(0.14702727, 0.20155625, 0.23839757), step(0.5, more.x)), vec3(0.29613827, 0.11697067, 0.068478170), step(0.8, more.x)) * pleats,\n" +
            "                         vec3(0.77582222, 0.70837578, 0.56471151), hasShade);\n" +
            "        res.day = mix(res.day, cloth, cover);\n" +
            "        res.light = mix(res.light, cloth * mix(0.2, mix(0.28, 0.5, v), hasShade), cover);\n" +
            "    }\n" +
            "    res.light *= lamps;\n" +
            "    return res;\n" +
            "}\n" +
            "\n" +
            "// tsl-materials.js:437 officeInterior (open-plan ceiling lights, carpet, desks/screens, blinds).\n" +
            "NycRoomResult nycOfficeInterior(vec2 slope, vec2 grid, float cellV, float bayWidth, float floorHeight,\n" +
            "                                float seed, vec2 paneUV, vec2 paneSize, vec2 foot, float warmth, float probability) {\n" +
            "    vec4 storey = roomCell(vec2(floor(grid.y) + 19.0, seed));\n" +
            "    float bays = step(0.5, storey.x) * 2.0 + 3.0;\n" +
            "    float depth = 8.5;\n" +
            "    NycRoomHit h = nycRoomBehind(slope, grid, cellV, bayWidth, floorHeight, seed, bays,\n" +
            "                                 floor(storey.y * bays), floorHeight * 0.97, depth);\n" +
            "    vec4 roomR = h.room, more = h.more, rp = h.paneR;\n" +
            "    vec3 at = h.at;\n" +
            "\n" +
            "    float lit = step(1.0 - probability * (storey.z * storey.z * 2.25 + 0.25), roomR.x);\n" +
            "    vec3 tone = mix(nycLampOfficeCool(), nycLampOfficeWarm(), step(1.0 - warmth, storey.y * 0.75 + roomR.y * 0.25));\n" +
            "    vec3 lamps = tone * (lit * (roomR.z * 0.6 + 0.35) + 0.015);\n" +
            "\n" +
            "    float v = paneUV.y + h.slope.y * 0.08 / paneSize.y;\n" +
            "    float pulled = mix(max(more.w - 0.45, 0.03), rp.y * rp.y, step(0.7, rp.x));\n" +
            "    float cover = nycBand(v, 1.0 - pulled, 9.0, foot.y / paneSize.y);\n" +
            "\n" +
            "    NycRoomResult res;\n" +
            "    res.day = vec3(0.0);\n" +
            "    res.light = vec3(0.0);\n" +
            "\n" +
            "    if (cover < 1.0) {\n" +
            "        vec3 shell = vec3(0.53947949, 0.52099557, 0.47932018);\n" +
            "        float lamplight = mix(0.85, 0.4, at.z / depth);\n" +
            "        float deep = foot.y / h.steep.y;\n" +
            "        if (h.ceiling > 0.5) {\n" +
            "            float panels = nycRow(at.x + more.z, 2.4, 0.26, foot.x) * mix(nycRow(at.z, 2.4, 0.5, deep), 1.0, step(0.5, storey.w));\n" +
            "            shell = vec3(0.58407842, 0.57112483, 0.53327640);\n" +
            "            lamplight += panels * 3.4;\n" +
            "        } else {\n" +
            "            if (h.back > 0.5) {\n" +
            "                vec3 accent = mix(mix(vec3(0.10946171, 0.17464740, 0.23074005), vec3(0.33245154, 0.17464740, 0.080219820), step(0.35, more.x)), vec3(0.18447499, 0.22322796, 0.14412847), step(0.7, more.x));\n" +
            "                float doors = nycRow(at.x + more.z * 3.0, 4.2, 0.22, foot.x) * nycBand(at.y, 0.0, 2.1, foot.y);\n" +
            "                shell = mix(mix(shell, mix(accent, vec3(0.26225066, 0.15896084, 0.084376212), step(0.6, roomR.y)), step(0.4, more.y)), vec3(0.068478170, 0.057805430, 0.051269458), doors);\n" +
            "            } else if (h.ground > 0.5) {\n" +
            "                shell = mix(vec3(0.074213568, 0.084376212, 0.095307467), vec3(0.14412847, 0.12213877, 0.099898728), storey.w);\n" +
            "            }\n" +
            "            float deskH = 0.74;\n" +
            "            float toDesk = (h.origin.y - deskH) / h.steep.y;\n" +
            "            if (h.slope.y < 0.0 && toDesk > 0.0 && toDesk < h.z) {\n" +
            "                vec2 deskP = h.origin + h.slope * toDesk;\n" +
            "                float desks = nycRow(deskP.x + more.w, 3.0, 0.94, foot.x) * nycRow(toDesk - 0.9, 2.6, 0.55, deep);\n" +
            "                shell = mix(shell, mix(vec3(0.48514994, 0.33245154, 0.18782077), vec3(0.68668531, 0.67244316, 0.63075714), step(0.5, storey.w)), desks);\n" +
            "            }\n" +
            "            vec2 sP = h.origin + h.slope * 1.6;\n" +
            "            if (h.z > 1.6 && sP.y < 1.5 && sP.y > 0.5) {\n" +
            "                float slot = (sP.x + more.w) / 1.5;\n" +
            "                vec4 things = roomCell(vec2(floor(slot) + seed, seed + floor(grid.y) + 211.0));\n" +
            "                float screens = filteredPulse(fract(slot), 0.2, 0.62, foot.x / 1.5) * nycBand(sP.y, deskH, things.x * 0.3 + 1.0, foot.y)\n" +
            "                    * step(0.3, things.y);\n" +
            "                shell = mix(shell, vec3(0.042311411, 0.048171824, 0.057805430), screens);\n" +
            "            }\n" +
            "        }\n" +
            "        shell *= h.corners;\n" +
            "        res.day = shell * (1.1 / (at.z * 0.35 + 1.0));\n" +
            "        res.light = shell * lamplight;\n" +
            "    }\n" +
            "    if (cover > 0.0) {\n" +
            "        float slats = filteredPulse(fract(v * paneSize.y / 0.07), 0.0, 0.3, foot.y / 0.07) * (-0.45) + 1.13;\n" +
            "        vec3 cloth = vec3(0.55201140, 0.53327640, 0.47932018) * slats;\n" +
            "        res.day = mix(res.day, cloth, cover);\n" +
            "        res.light = mix(res.light, cloth * 0.42, cover);\n" +
            "    }\n" +
            "    res.light *= lamps;\n" +
            "    return res;\n" +
            "}\n" +
            "\n" +
            "// tsl-materials.js:516 interiorBehind (traced only where glazing coverage > 0; far cross-fade to window clusters).\n" +
            "NycRoomResult nycInteriorBehind(bool isHome, float coverage, vec2 grid, float cellV, float bayWidth, float floorHeight,\n" +
            "                                vec2 paneUV, vec2 paneShare, float boxSeed, float uSeed, float warmth, float probability,\n" +
            "                                vec2 slope, vec2 fw, float glow) {\n" +
            "    NycRoomResult res;\n" +
            "    res.day = vec3(0.0);\n" +
            "    res.light = vec3(0.0);\n" +
            "    if (coverage > 0.0) {\n" +
            "        float own = floor(uSeed) + boxSeed;\n" +
            "        float far = smoothstep(0.3, 0.8, max(fw.x, fw.y));\n" +
            "        if (far < 1.0) {\n" +
            "            vec2 footM = fw * vec2(bayWidth, floorHeight);\n" +
            "            if (isHome) {\n" +
            "                res = nycHomeInterior(slope, grid, cellV, bayWidth, floorHeight, own, paneUV, vec2(bayWidth, floorHeight) * paneShare, footM, warmth, probability);\n" +
            "            } else {\n" +
            "                res = nycOfficeInterior(slope, grid, cellV, bayWidth, floorHeight, own, paneUV, vec2(bayWidth, floorHeight) * paneShare, footM, warmth, probability);\n" +
            "            }\n" +
            "        }\n" +
            "        if (far > 0.0) {\n" +
            "            vec3 distDay = isHome ? vec3(0.22322796, 0.19120168, 0.14412847) : vec3(0.20155625, 0.20155625, 0.18782077);\n" +
            "            float distLight = isHome ? 0.34 : 0.36;\n" +
            "            float wide = isHome ? 1.0 : 3.0;\n" +
            "            vec3 lw = isHome ? nycLampHomeWarm() : nycLampOfficeWarm();\n" +
            "            vec3 lc = isHome ? nycLampHomeCool() : nycLampOfficeCool();\n" +
            "            res.day = mix(res.day, distDay, far);\n" +
            "            res.light = mix(res.light, distantWindowLight(glow, grid, fw, probability, own, warmth, lw, lc, wide) * distLight, far);\n" +
            "        }\n" +
            "    }\n" +
            "    return res;\n" +
            "}\n" +
            "\n" +
            "// tsl-materials.js:1000 createBuildingEntrance. Call outside non-uniform branches (uses fwidth at top).\n" +
            "struct NycEntrance {\n" +
            "    float mask;\n" +
            "    vec3 color;\n" +
            "    vec3 emissive;\n" +
            "    float roughness;\n" +
            "    float relief;\n" +
            "};\n" +
            "\n" +
            "NycEntrance nycBuildingEntrance(NycFacadeCell f, vec3 trimCol, vec3 fwn, bool localEntrance, bool modern, float glow, float alongZ) {\n" +
            "    NycEntrance e;\n" +
            "    float width = localEntrance ? nycEntranceWidth(f.wallW) : 28.0;\n" +
            "    float horizontal = localEntrance ? f.wallS : f.uCoord * mix(sign(fwn.z), -sign(fwn.x), alongZ);\n" +
            "    float grid = horizontal / width;\n" +
            "    float x = localEntrance ? nycEntranceX(f.wallS, f.wallW) : (fract(grid) - 0.5) * width;\n" +
            "    float y = f.vCoord - 0.22;\n" +
            "    vec2 fwE = vec2(fwidth(horizontal), fwidth(f.vCoord));\n" +
            "    float doubleDoor = step(modern ? 5.0 : 18.0, width);\n" +
            "    float halfWidth = min(mix(0.56, 0.95, doubleDoor), width * 0.5 - 0.28);\n" +
            "    float height = localEntrance ? min(2.48, f.vCoord + f.fromTop - 0.74) : 2.48;\n" +
            "    float grounded = localEntrance ? 1.0 - step(0.35, f.vCoord + f.fromTop - f.wallH) : 1.0;\n" +
            "    e.mask = nycBand(x, -(halfWidth + 0.20), halfWidth + 0.20, fwE.x)\n" +
            "        * nycBand(y, 0.0, height + 0.20, fwE.y) * grounded * step(NYC_WALL_SHOP + 0.5, f.kind)\n" +
            "        * (1.0 - max(max(f.back, f.isRoof), f.coping)) * step(1.3, width) * step(1.7, height);\n" +
            "\n" +
            "    e.color = vec3(0.0);\n" +
            "    e.emissive = vec3(0.0);\n" +
            "    e.roughness = 0.0;\n" +
            "    e.relief = 0.0;\n" +
            "    if (e.mask > 0.001) {\n" +
            "        float recess = nycBand(x, -(halfWidth + 0.07), halfWidth + 0.07, fwE.x)\n" +
            "            * nycBand(y, 0.06, height + 0.07, fwE.y);\n" +
            "        float leaf = nycBand(x, -halfWidth, halfWidth, fwE.x) * nycBand(y, 0.10, height, fwE.y);\n" +
            "        float leafX = mix(x, abs(x) - halfWidth * 0.5, doubleDoor);\n" +
            "        float leafWidth = mix(halfWidth, halfWidth * 0.5, doubleDoor);\n" +
            "        float inset = nycBand(leafX, -(leafWidth - 0.10), leafWidth - 0.10, fwE.x);\n" +
            "        float glass = inset * nycBand(y, height * 0.48, height - 0.16, fwE.y) * leaf;\n" +
            "        float panel = inset * nycBand(y, 0.25, height * 0.40, fwE.y) * leaf;\n" +
            "        float handleX = mix(halfWidth - 0.13, 0.12, doubleDoor);\n" +
            "        float handle = nycBand(mix(x, abs(x), doubleDoor), handleX - 0.02, handleX + 0.02, fwE.x)\n" +
            "            * nycBand(y, 0.98, 1.34, fwE.y) * leaf;\n" +
            "        float seam = nycBand(x, -0.018, 0.018, fwE.x) * doubleDoor * leaf;\n" +
            "        float glazing = glass * (1.0 - max(handle, seam));\n" +
            "        float choice = hash2D(vec2(f.boxSeed, floor(grid)));\n" +
            "        vec3 paint = modern ? vec3(0.021219010, 0.026241222, 0.031896033) : mix(vec3(0.066625939, 0.038204372, 0.023153366), vec3(0.019382361, 0.046665086, 0.033104767), step(0.5, choice));\n" +
            "        vec3 painted = mix(mix(paint, paint * 0.62, panel), vec3(0.0069954102, 0.0097212173, 0.011612245), seam);\n" +
            "        vec3 doorColor = mix(mix(painted, vec3(0.016807376, 0.029556834, 0.025186860), glazing), vec3(0.38132601, 0.38132601, 0.32777810), handle);\n" +
            "        e.color = mix(mix(trimCol * 0.85, vec3(0.0051815167, 0.0074990320, 0.0074990320), recess), doorColor, leaf);\n" +
            "        e.emissive = vec3(1.0000000, 0.67244316, 0.35153260) * glazing * 0.09 * glow;\n" +
            "        e.roughness = mix(mix(0.72, 0.43, leaf), 0.16, max(glazing, handle));\n" +
            "        e.relief = recess * (-0.025) + leaf * 0.009 - panel * 0.004 + handle * 0.012;\n" +
            "    }\n" +
            "    return e;\n" +
            "}\n" +
            "#endif\n";

        public static const FACADE_LIB_PREWAR:String =
            "\n" +
            "float nycGhostLetters(float su, float sv, float signW, float signH, vec2 signFw, float tone, float v0, float v1, float lineNo) {\n" +
            "    float glyphW = signH * ((v1 - v0) * 0.64);\n" +
            "    float n = floor(signW * 0.86 / glyphW);\n" +
            "    float gx = (su * signW - (signW - n * glyphW) * 0.5) / glyphW;\n" +
            "    float fy = (sv - v0) / (v1 - v0);\n" +
            "    float wx = signFw.x * signW / glyphW;\n" +
            "    float wy = signFw.y / (v1 - v0);\n" +
            "    float fx = fract(gx);\n" +
            "    float h1 = hash2D(vec2(floor(gx) + lineNo * 31.0, tone * 91.0));\n" +
            "    float h2 = hash2D(vec2(floor(gx) + lineNo * 31.0 + 7.0, tone * 53.0));\n" +
            "    float verticals = max(\n" +
            "        max(filteredPulse(fx, 0.1, 0.28, wx) * step(0.22, h1), filteredPulse(fx, 0.41, 0.59, wx) * step(h1, 0.22)),\n" +
            "        filteredPulse(fx, 0.72, 0.9, wx) * step(0.45, h2)\n" +
            "    );\n" +
            "    float bars = max(\n" +
            "        max(filteredPulse(fy, 0.0, 0.17, wy) * step(0.35, fract(h1 * 7.0)), filteredPulse(fy, 0.42, 0.58, wy) * step(0.5, fract(h2 * 5.0))),\n" +
            "        filteredPulse(fy, 0.83, 1.0, wy) * step(0.4, fract(h1 * 3.0))\n" +
            "    ) * filteredPulse(fx, 0.1, 0.9, wx);\n" +
            "    float inText = boxCoverage(gx, 0.0, n, wx * 0.5) * boxCoverage(fy, 0.0, 1.0, wy * 0.5) * step(0.1, fract(h2 * 11.0));\n" +
            "    return max(verticals, bars) * inText;\n" +
            "}\n" +
            "\n" +
            "uniform vec3 uStoneColor;\n" +
            "uniform vec3 uTrimColor;\n" +
            "uniform vec3 uWindowGlassColor;\n" +
            "uniform float uLitProbability;\n" +
            "uniform float uWarmth;\n" +
            "uniform float uSeed;\n" +
            "uniform float uBrickShare;\n" +
            "\n" +
            "struct NycMasonry { vec3 colour; float rough; float relief; };\n" +
            "\n" +
            "float nycJoints(float x, float y, float l, float h, float jointW, vec2 w) {\n" +
            "    float jx = jointW / l * 0.5;\n" +
            "    float jy = jointW / h * 0.5;\n" +
            "    return 1.0 - filteredPulse(fract(x), jx, 1.0 - jx, w.x / l) * filteredPulse(fract(y), jy, 1.0 - jy, w.y / h);\n" +
            "}\n" +
            "\n" +
            "NycMasonry nycMasonry(float u, float v, vec2 footUV, float isRoof, float windowOpening, float uFloorHeight,\n" +
            "                      float gridV, float front, float back, float isBrick, float blank, float tone, vec4 look,\n" +
            "                      vec3 tBrick, vec3 tMortar, vec3 tStone) {\n" +
            "    NycMasonry m;\n" +
            "    m.colour = vec3(0.0);\n" +
            "    m.rough = 0.8;\n" +
            "    m.relief = 0.0;\n" +
            "    vec2 foot = max(footUV, vec2(0.0001));\n" +
            "    vec2 gx = vec2(dFdx(u), dFdx(v));\n" +
            "    vec2 gy = vec2(dFdy(u), dFdy(v));\n" +
            "    if (isRoof < 0.5 && windowOpening < 1.0) {\n" +
            "        vec4 broad = tableNoise(uNoise, vec2(u * 0.16, v * 0.11) + look.xy * 61.0);\n" +
            "        vec4 grain = tableNoiseFiltered(uNoise, vec2(u, v) * vec2(4.9, 9.0), gx * vec2(4.9, 9.0), gy * vec2(4.9, 9.0));\n" +
            "        float fine = 1.0 - smoothstep(0.006, 0.012, max(foot.x, foot.y));\n" +
            "        float weather = (broad.x - 0.5) * 0.2;\n" +
            "        if (isBrick > 0.5) {\n" +
            "            float rowB = v / 0.0677;\n" +
            "            float course = floor(rowB);\n" +
            "            float brickL = mix(0.203, 0.1015, step(4.5, mod(course, 6.0)));\n" +
            "            float colB = u / brickL + mod(course, 2.0) * 0.5;\n" +
            "            float each = 1.0 - smoothstep(0.5, 1.0, max(foot.x / 0.203, foot.y / 0.0677));\n" +
            "            vec4 cell = vec4(0.5);\n" +
            "            if (each > 0.0) cell = tableCell(uNoise, vec2(floor(colB), course));\n" +
            "            float mortar = nycJoints(colB, rowB, brickL, 0.0677, 0.01, foot) * 0.95;\n" +
            "            float shade = ((cell.x - 0.5) * 0.34 - step(0.93, cell.y) * 0.3) * each + (grain.x - 0.5) * 0.22 + weather + 1.0;\n" +
            "            float warmB = (cell.z - 0.5) * 0.14 * each;\n" +
            "            vec3 brick = tBrick;\n" +
            "            if (back > 0.5) {\n" +
            "                brick = mix(mix(vec3(0.14995979, 0.054480276, 0.036889450), vec3(0.22696587, 0.084376212, 0.049706566), fract(tone * 7.31)),\n" +
            "                            mix(vec3(0.27467731, 0.20155625, 0.12213877), vec3(0.36625260, 0.27467731, 0.16826940), fract(tone * 5.17)), step(0.58, tone));\n" +
            "            }\n" +
            "            brick *= vec3(warmB + 1.0, 1.0, 1.0 - warmB) * shade;\n" +
            "            float parged = 0.0;\n" +
            "            if (blank > 0.5) {\n" +
            "                float patchM = smoothstep(0.6, 0.76, broad.y);\n" +
            "                parged = max(step(0.74, fract(tone * 3.7)), patchM * 0.85);\n" +
            "            }\n" +
            "            m.colour = mix(mix(brick, tMortar * (weather + 1.0), mortar), vec3(0.27467731, 0.25818285, 0.23074005) * (weather + 1.0), parged);\n" +
            "            m.rough = 0.86;\n" +
            "            if (fine > 0.0) {\n" +
            "                float relief = nycJoints(colB, rowB, brickL, 0.0677, 0.01, foot * 2.0) * (-0.005) + cell.w * 0.0012 + grain.y * 0.001;\n" +
            "                m.relief = relief * fine * (1.0 - parged);\n" +
            "            }\n" +
            "        } else {\n" +
            "            float blockH = uFloorHeight / 6.0;\n" +
            "            float rowS = v / blockH;\n" +
            "            float courseS = floor(rowS);\n" +
            "            float colS = u / 1.24 + mod(courseS, 2.0) * 0.5;\n" +
            "            float eachS = 1.0 - smoothstep(0.35, 0.8, max(foot.x, foot.y));\n" +
            "            vec4 cellS = tableCell(uNoise, vec2(floor(colS), courseS + 57.0));\n" +
            "            float rustic = step(gridV, 1.0) * front;\n" +
            "            float wide = mix(0.012, 0.075, rustic);\n" +
            "            float joint = nycJoints(colS, rowS, 1.24, blockH, wide, foot);\n" +
            "            float shadeS = (cellS.x - 0.5) * 0.11 * eachS + (grain.x - 0.5) * 0.1 + weather * 0.8 + 1.0;\n" +
            "            float warmS = (cellS.y - 0.5) * 0.05 * eachS;\n" +
            "            m.colour = tStone * shadeS * vec3(warmS + 1.0, 1.0, 1.0 - warmS) * (1.0 - joint * 0.5);\n" +
            "            float reliefS = nycJoints(colS, rowS, 1.24, blockH, wide, foot * 2.0) * mix(-0.004, -0.02, rustic) + grain.y * 0.0012 * fine;\n" +
            "            m.rough = 0.76;\n" +
            "            m.relief = reliefS;\n" +
            "        }\n" +
            "    }\n" +
            "    return m;\n" +
            "}\n" +
            "\n" +
            "// Pre-war masonry facade FS (createPreWarBuildingMaterial): writes all 6 G-buffer MRTs.\n" +
            "void nycPreWarShade(int modeFlags, float cornerPier) {\n" +
            "    NycFacadeCell f = nycFacadeCell(vWorld, vLocalPos, normalize(vLocalNormal), normalize(vWorldNormalRaw),\n" +
            "                                    vBox, vWall, uWindowWidth, uFloorHeight, modeFlags, cornerPier);\n" +
            "    vec3 fwn = normalize(vWorldNormalRaw);\n" +
            "    float alongZ = nycFacadeAlongZ(normalize(vLocalNormal));\n" +
            "    bool footprintLocal = (modeFlags & 2) != 0;\n" +
            "    float isRoof = f.isRoof;\n" +
            "    float uCoord = f.uCoord;\n" +
            "    float vCoord = f.vCoord;\n" +
            "    float gridV = f.gridV;\n" +
            "    vec2 cellId = f.cellId;\n" +
            "    vec2 cellUV = f.cellUV;\n" +
            "    vec2 fw = f.fw;\n" +
            "    float isGroundFloor = f.isGroundFloor;\n" +
            "    float solid = f.solid;\n" +
            "    float back = f.back;\n" +
            "    float blank = f.blank;\n" +
            "    float tone = f.tone;\n" +
            "    float coping = f.coping;\n" +
            "    float wallS = f.wallS, wallW = f.wallW, wallH = f.wallH, exposedHeight = f.exposedHeight, fromTop = f.fromTop, boxSeed = f.boxSeed;\n" +
            "    float openM = 1.0 - solid;\n" +
            "    float front = 1.0 - back;\n" +
            "\n" +
            "    vec4 look = vLook;\n" +
            "    float dress = fract(look.w * 9.7);\n" +
            "    float piers = footprintLocal ? step(0.66, fract(look.z * 5.7)) * front : 0.0;\n" +
            "    float effHalfX = footprintLocal ? mix(nycPickF3(fract(look.y * 3.9), 0.25, 0.28, 0.21), 0.15, piers) : 0.25;\n" +
            "    float effHalfY = footprintLocal ? mix(nycPickF2(fract(look.x * 6.1), 0.21, 0.17), 0.19, piers) : 0.21;\n" +
            "\n" +
            "    float wallX = filteredPulse(cellUV.x, effHalfX, 1.0 - effHalfX, fw.x) * openM;\n" +
            "    float wallY = filteredPulse(cellUV.y, effHalfY, 1.0 - effHalfY, fw.y);\n" +
            "    float fascia = footprintLocal ? 0.0 : isGroundFloor * filteredPulse(cellUV.y, 0.86, 1.0, fw.y);\n" +
            "    float acRand = roomCell(cellId + vec2(uSeed * 1.3 + 7.1, 91.7)).x;\n" +
            "    float hasAC = step(0.88, acRand) * (1.0 - f.floor0) * (1.0 - isRoof) * openM;\n" +
            "    float inACBox = boxCoverage(cellUV.x, 0.31, 0.69, fw.x * 0.5) * boxCoverage(cellUV.y, effHalfY, effHalfY + 0.22, fw.y * 0.5) * hasAC;\n" +
            "\n" +
            "    float windowOpening = wallX * wallY * (1.0 - isRoof) * (1.0 - fascia);\n" +
            "    vec2 slope = nycInteriorSlope(vWorld, uCamPos, fwn, alongZ);\n" +
            "    vec2 glassUV = cellUV + slope * 0.2 / vec2(f.bayWidth, uFloorHeight);\n" +
            "    float small = smoothstep(0.25, 0.6, max(fw.x, fw.y));\n" +
            "    float inFrame = mix(boxCoverage(glassUV.x, effHalfX, 1.0 - effHalfX, fw.x * 0.5)\n" +
            "        * boxCoverage(glassUV.y, effHalfY, 1.0 - effHalfY, fw.y * 0.5), 0.92, small);\n" +
            "    vec2 winUV = clamp((glassUV - vec2(effHalfX, effHalfY)) / (vec2(1.0) - vec2(effHalfX, effHalfY) * 2.0), vec2(0.0), vec2(1.0));\n" +
            "    float barX = boxCoverage(glassUV.x, 0.5 - 0.008, 0.5 + 0.008, fw.x * 0.5);\n" +
            "    float uprights = max(barX * step(0.5, fract(look.w * 5.3)) * (1.0 - piers),\n" +
            "                         boxCoverage(abs(glassUV.x - 0.5) + 0.37, 0.5 - 0.009, 0.5 + 0.009, fw.x * 0.5) * piers);\n" +
            "    float grille = f.floor0 * step(0.45, fract(look.y * 8.3)) * filteredPulse(fract(uCoord / 0.13), 0.0, 0.14, fw.x * f.bayWidth / 0.13);\n" +
            "    float sashMask = max(max(boxCoverage(glassUV.y - 0.02, 0.5 - 0.011, 0.5 + 0.011, fw.y * 0.5), uprights), footprintLocal ? grille : 0.0);\n" +
            "    float glazing = mix(boxCoverage(glassUV.x, effHalfX + 0.024, 1.0 - 0.024 - effHalfX, fw.x * 0.5)\n" +
            "        * boxCoverage(glassUV.y, effHalfY + 0.017, 1.0 - 0.017 - effHalfY, fw.y * 0.5) * (1.0 - sashMask), 0.76, small) * windowOpening * (1.0 - inACBox);\n" +
            "    vec2 behindGrid = vec2(floor(f.gridU) + glassUV.x, floor(gridV) + glassUV.y);\n" +
            "    vec2 paneShare = footprintLocal ? (vec2(1.0) - vec2(effHalfX, effHalfY) * 2.0) : vec2(0.54);\n" +
            "    NycRoomResult roomR = nycInteriorBehind(true, glazing, behindGrid, glassUV.y, f.bayWidth, uFloorHeight,\n" +
            "                                            winUV, paneShare, boxSeed, uSeed, uWarmth, uLitProbability * 0.62, slope, fw, uInteriorGlow);\n" +
            "    NycEntrance entrance = nycBuildingEntrance(f, uTrimColor, fwn, modeFlags != 0, false, uInteriorGlow, alongZ);\n" +
            "\n" +
            "    float COURSE = 0.968;\n" +
            "    float coursePhase = fract(gridV / 6.0);\n" +
            "    float stringCourse = max(filteredPulse(coursePhase, COURSE, 1.0, fw.y / 6.0),\n" +
            "                             footprintLocal ? boxCoverage(gridV, 0.93, 1.0, fw.y * 0.5) : 0.0) * front * (1.0 - isRoof);\n" +
            "    float spandrel = wallX * (1.0 - wallY) * piers * step(1.0, gridV) * (1.0 - stringCourse) * (1.0 - isRoof);\n" +
            "\n" +
            "    float brickOnly = step(0.99, uBrickShare);\n" +
            "    vec3 reds = nycPickV3_6(look.y, uStoneColor, vec3(0.19461783, 0.059511238, 0.038204372), vec3(0.26635560, 0.088655586, 0.057805430), vec3(0.13013648, 0.039546235, 0.028426040), vec3(0.32314321, 0.12213877, 0.064803267), vec3(0.23074005, 0.080219820, 0.049706566));\n" +
            "    vec3 buffs = nycPickV3_7(look.y, vec3(0.45078578, 0.33245154, 0.18782077), vec3(0.35153260, 0.23455058, 0.12213877), vec3(0.40197778, 0.35153260, 0.26225066), vec3(0.27467731, 0.088655586, 0.054480276), vec3(0.56471151, 0.50888132, 0.39157248), vec3(0.18116424, 0.088655586, 0.049706566), vec3(0.31854678, 0.17788842, 0.10224173));\n" +
            "    vec3 stoneTone = mix(mix(uStoneColor, vec3(0.45078578, 0.42326767, 0.36130678), look.y * 0.75), uTrimColor, brickOnly);\n" +
            "    vec3 tBrick = mix(buffs, reds, brickOnly);\n" +
            "    vec3 tMortar = mix(vec3(0.076185381, 0.066625939, 0.057805430), vec3(0.36625260, 0.32777810, 0.26635560), step(0.3, fract(look.z * 9.1)));\n" +
            "    float isBrick = max(step(look.x, uBrickShare) * (1.0 - step(gridV, 1.0) * step(0.4, look.z)), back);\n" +
            "\n" +
            "    // Derivatives computed at top-level (uniform control flow) for bump and roof.\n" +
            "    vec2 footUV = vec2(fwidth(uCoord), fwidth(vCoord));\n" +
            "    float fwUCoord = footUV.x;\n" +
            "    float maxFoot = max(footUV.x, footUV.y);\n" +
            "    vec2 roofGx = vec2(dFdx(vWorld.x), dFdx(vWorld.z));\n" +
            "    vec2 roofGy = vec2(dFdy(vWorld.x), dFdy(vWorld.z));\n" +
            "    vec3 roofCol = flatRoof(look, vWorld.xz, roofGx, roofGy, uNoise);\n" +
            "    NycMasonry masonryM = nycMasonry(uCoord, vCoord, footUV, isRoof, windowOpening, uFloorHeight,\n" +
            "                                     gridV, front, back, isBrick, blank, tone, look, tBrick, tMortar, stoneTone);\n" +
            "    vec3 roof = mix(vec3(0.0), roofCol, isRoof);\n" +
            "\n" +
            "    // --- color ---\n" +
            "    float oneMinusEffX = 1.0 - effHalfX;\n" +
            "    float oneMinusEffY = 1.0 - effHalfY;\n" +
            "    vec3 acColor = vec3(0.0);\n" +
            "    if (inACBox > 0.0) {\n" +
            "        vec2 acUV = clamp(vec2((cellUV.x - 0.31) / 0.38, (cellUV.y - effHalfY) / 0.22), vec2(0.0), vec2(1.0));\n" +
            "        float acGrille = smoothstep(0.08, 0.16, acUV.x) * (1.0 - smoothstep(0.84, 0.92, acUV.x))\n" +
            "            * smoothstep(0.14, 0.22, acUV.y) * (1.0 - smoothstep(0.84, 0.92, acUV.y));\n" +
            "        float acSlats = fract(acUV.y * 6.0);\n" +
            "        vec3 acPlastic = mix(vec3(0.87136712, 0.85499261, 0.80695226), vec3(0.59061884, 0.56471151, 0.50288646), fract(acRand * 7.3));\n" +
            "        acColor = acPlastic * mix(1.0, mix(0.38, 0.75, acSlats), acGrille);\n" +
            "    }\n" +
            "    float streak = tableNoise(uNoise, vec2(uCoord * 1.7, vCoord * 0.06) + look.zw * 31.0).x;\n" +
            "    float streaks = mix(0.5, smoothstep(0.35, 0.85, streak), 1.0 - smoothstep(0.5, 1.0, fwUCoord * 1.7));\n" +
            "    float sootDirt = streaks * mix(0.24, 0.1, smoothstep(10.0, 160.0, vCoord)) + nycSmoothDown(1.8, 0.2, vCoord) * 0.22;\n" +
            "\n" +
            "    float lintelShadow = smoothstep(oneMinusEffY - 0.14, oneMinusEffY, glassUV.y) * 0.58;\n" +
            "    float jambShadow = (1.0 - smoothstep(0.0, 0.08, min(glassUV.x - effHalfX, oneMinusEffX - glassUV.x))) * 0.35;\n" +
            "    vec3 dressed = stoneTone * 0.94;\n" +
            "    vec2 wallFw = fw * vec2(f.bayWidth, uFloorHeight);\n" +
            "    vec3 masonryWeathered = masonryM.colour;\n" +
            "    float courses = stringCourse;\n" +
            "    float panels = spandrel;\n" +
            "    float bricks = isBrick;\n" +
            "\n" +
            "    if (windowOpening < 1.0 && isRoof < 0.5) {\n" +
            "        float acUnderShadow = boxCoverage(cellUV.x, 0.29, 0.71, fw.x * 0.5)\n" +
            "            * boxCoverage(cellUV.y, effHalfY - 0.09, effHalfY, fw.y * 0.5) * hasAC * 0.42;\n" +
            "        float sillSpan = boxCoverage(cellUV.x, effHalfX - 0.045, oneMinusEffX + 0.045, fw.x * 0.5) * openM * (1.0 - fascia) * (1.0 - piers);\n" +
            "        float isSillTop = boxCoverage(cellUV.y, effHalfY - 0.032, effHalfY, fw.y * 0.5) * sillSpan;\n" +
            "        float isSillUnderShadow = boxCoverage(cellUV.y, effHalfY - 0.075, effHalfY - 0.032, fw.y * 0.5) * sillSpan;\n" +
            "        float overWindow = boxCoverage(cellUV.y, oneMinusEffY, oneMinusEffY + 0.058, fw.y * 0.5) * sillSpan * front;\n" +
            "        float soldiers = footprintLocal ? step(0.35, dress) * step(dress, 0.7) : 0.0;\n" +
            "        float surround = footprintLocal ? step(0.7, dress) * front * sillSpan * boxCoverage(cellUV.y, effHalfY, oneMinusEffY + 0.04, fw.y * 0.5) : 0.0;\n" +
            "        float lintel = max(overWindow * bricks * (1.0 - soldiers), surround);\n" +
            "        float onEnd = overWindow * bricks * soldiers;\n" +
            "        float frieze = footprintLocal\n" +
            "            ? boxCoverage(fromTop, 0.42, 1.0, fw.y * uFloorHeight * 0.5) * front * step(0.5, fract(look.x * 11.3)) * (1.0 - isRoof) : 0.0;\n" +
            "        float ledgeShade = smoothstep(COURSE - 0.02, COURSE, coursePhase) * step(coursePhase, COURSE) * 0.3 * front\n" +
            "            + ((modeFlags & 1) != 0 ? boxCoverage(fromTop, 0.32, 0.5, fw.y * uFloorHeight * 0.5) * 0.3 : 0.0);\n" +
            "\n" +
            "        float signW = max(min(wallW - 3.0, 18.0), 0.1);\n" +
            "        float signH = max(min(min(min(wallH * 0.3, signW * 0.42), 6.5), exposedHeight - 1.8), 0.1);\n" +
            "        float hasSign = blank * (1.0 - step(0.74, fract(tone * 3.7)))\n" +
            "            * step(0.8, fract(tone * 13.7 + boxSeed * 0.618)) * step(5.0, signW) * step(2.6, signH);\n" +
            "        float su = (wallS - (wallW - signW) * 0.5) / signW;\n" +
            "        float sv = (fromTop - 1.2) / signH;\n" +
            "        vec2 signFw = vec2(wallFw.x / signW, wallFw.y / signH);\n" +
            "        float panelM = boxCoverage(su, 0.0, 1.0, signFw.x * 0.5) * boxCoverage(sv, 0.0, 1.0, signFw.y * 0.5) * hasSign;\n" +
            "        vec4 signPaint = vec4(0.0);\n" +
            "        if (panelM > 0.001) {\n" +
            "            float pal = fract(tone * 29.3);\n" +
            "            vec3 groundC = mix(mix(vec3(0.65140564, 0.58407842, 0.42326767), vec3(0.23839757, 0.040915197, 0.024157632), step(0.5, pal)), vec3(0.024157632, 0.033104767, 0.051269458), step(0.8, pal));\n" +
            "            vec3 inkC = mix(mix(vec3(0.14702727, 0.023153366, 0.014443844), vec3(0.72305513, 0.64447968, 0.46778380), step(0.5, pal)), vec3(0.66538730, 0.52711513, 0.23839757), step(0.8, pal));\n" +
            "            float border = 1.0 - filteredPulse(su, 0.02, 0.98, signFw.x) * filteredPulse(sv, 0.045, 0.955, signFw.y);\n" +
            "            float letters = max(nycGhostLetters(su, sv, signW, signH, signFw, tone, 0.14, 0.56, 0.0),\n" +
            "                                nycGhostLetters(su, sv, signW, signH, signFw, tone, 0.66, 0.86, 1.0));\n" +
            "            float flake = smoothstep(0.5, 0.74, tableNoise(uNoise, vec2(wallS * 0.7, fromTop * 1.1) + tone * 31.0).x);\n" +
            "            float coverS = mix(0.34, 0.66, fract(tone * 7.7)) * (1.0 - flake * 0.9) * panelM;\n" +
            "            signPaint = vec4(mix(groundC, inkC, max(letters, border)), coverS);\n" +
            "        }\n" +
            "\n" +
            "        vec3 wallTint = mix(masonryWeathered, signPaint.xyz, signPaint.w);\n" +
            "        float trimMix = max(max(max(courses, lintel), max(isSillTop, fascia)), max(coping, frieze));\n" +
            "        vec3 trimmed = mix(wallTint, dressed, trimMix);\n" +
            "        if (footprintLocal && (frieze + onEnd + panels > 0.0)) {\n" +
            "            float blocksD = filteredPulse(fract(uCoord / 0.34), 0.0, 0.55, wallFw.x / 0.34);\n" +
            "            float dentils = boxCoverage(fromTop, 0.42, 0.68, wallFw.y * 0.5);\n" +
            "            trimmed *= 1.0 - frieze * (dentils * (1.0 - blocksD) * 0.55 + boxCoverage(fromTop, 0.68, 0.76, wallFw.y * 0.5) * 0.3);\n" +
            "            float uprightD = filteredPulse(fract(uCoord / 0.0677), 0.0, 0.14, wallFw.x / 0.0677);\n" +
            "            trimmed = mix(trimmed, mix(tBrick * 0.9, tMortar, uprightD), onEnd);\n" +
            "            vec3 panelC = nycPickV3_6(fract(look.w * 3.3), vec3(0.043735029, 0.035601315, 0.026241222), vec3(0.049706566, 0.10224173, 0.080219820), stoneTone * 0.85, vec3(0.023153366, 0.026241222, 0.029556834), trimmed * 0.82, trimmed * 0.82);\n" +
            "            float pyP = fract(cellUV.y + effHalfY);\n" +
            "            float heightP = effHalfY * 2.0;\n" +
            "            float moulding = boxCoverage(cellUV.x, effHalfX + 0.05, oneMinusEffX - 0.05, fw.x * 0.5) * boxCoverage(pyP, heightP * 0.2, heightP * 0.8, fw.y * 0.5);\n" +
            "            float edgeP = boxCoverage(cellUV.x, effHalfX + 0.02, oneMinusEffX - 0.02, fw.x * 0.5);\n" +
            "            trimmed = mix(trimmed, panelC * mix(1.12, 0.84, moulding) * mix(0.6, 1.0, edgeP), panels);\n" +
            "        }\n" +
            "        masonryWeathered = mix(trimmed, vec3(0.068478170, 0.054480276, 0.036889450), sootDirt)\n" +
            "            * (1.0 - ledgeShade) * (1.0 - isSillUnderShadow * 0.42) * (1.0 - acUnderShadow);\n" +
            "    }\n" +
            "\n" +
            "    float pooledDirt = (1.0 - smoothstep(0.0, 0.32, winUV.y)) * 0.36;\n" +
            "    float upperGrime = clamp(0.52 + sootDirt * 0.35 + pooledDirt, 0.0, 0.90);\n" +
            "    float recessShade = 1.0 - max(lintelShadow, jambShadow);\n" +
            "    vec3 upperGlassBase = mix(roomR.day * vec3(0.46778380, 0.56471151, 0.52099557), uWindowGlassColor, upperGrime);\n" +
            "    vec3 glassCol = upperGlassBase * recessShade;\n" +
            "    vec3 frameCol = vec3(0.0);\n" +
            "    if (windowOpening > 0.0) {\n" +
            "        frameCol = nycPickV3_5(look.w, vec3(0.58407842, 0.55201140, 0.46778380), vec3(0.035601315, 0.029556834, 0.024157632), vec3(0.019382361, 0.029556834, 0.024157632), vec3(0.26635560, 0.27889426, 0.29177065), vec3(0.068478170, 0.034339807, 0.019382361)) * recessShade;\n" +
            "    }\n" +
            "    vec3 wallOrRoof = mix(masonryWeathered, roof, isRoof);\n" +
            "    vec3 masonryTone = mix(stoneTone, tBrick, isBrick * front);\n" +
            "    vec3 reveal = mix(masonryTone * mix(0.6, 0.34, step(oneMinusEffY, glassUV.y)), dressed * 0.8, step(glassUV.y, effHalfY));\n" +
            "    vec3 iron = vec3(0.0085681256, 0.0097212173, 0.010329823);\n" +
            "    vec3 withFrames = mix(wallOrRoof, mix(reveal, mix(frameCol, iron, footprintLocal ? grille : 0.0), inFrame), windowOpening);\n" +
            "    vec3 withGlass = mix(withFrames, glassCol, clamp(glazing / max(windowOpening, 0.001), 0.0, 1.0) * windowOpening);\n" +
            "    vec3 alb = mix(mix(withGlass, acColor, inACBox), entrance.color, entrance.mask);\n" +
            "\n" +
            "    // --- roughness / metalness ---\n" +
            "    float pooledRough = (1.0 - smoothstep(0.0, 0.32, winUV.y)) * 0.3;\n" +
            "    float glassRough = 0.1 + pooledRough;\n" +
            "    float roughWall = mix(mix(masonryM.rough, 0.55, spandrel), 0.45, windowOpening * inFrame);\n" +
            "    float rough = mix(mix(mix(roughWall, glassRough, glazing), entrance.roughness, entrance.mask), 0.88, isRoof);\n" +
            "    float metal = glazing * 0.06;\n" +
            "\n" +
            "    // --- normal (bumpNormal called at uniform control flow) ---\n" +
            "    float camDist = length(vWorld - uCamPos);\n" +
            "    float detailFade = (1.0 - smoothstep(16.0, 150.0, camDist)) * (1.0 - isRoof) * (1.0 - smoothstep(0.03, 0.1, maxFoot));\n" +
            "    vec2 ramp = fw * 2.0;\n" +
            "    float totalHeight = 0.0;\n" +
            "    if (detailFade > 0.0) {\n" +
            "        float inX = filteredPulse(cellUV.x, effHalfX, 1.0 - effHalfX, ramp.x) * openM * (1.0 - fascia);\n" +
            "        float inY = filteredPulse(cellUV.y, effHalfY, 1.0 - effHalfY, ramp.y);\n" +
            "        float isWindow = inX * inY;\n" +
            "        float sillLedge = filteredPulse(cellUV.y, effHalfY - 0.032, effHalfY, ramp.y) * inX * 0.016;\n" +
            "        float corniceLedge = filteredPulse(coursePhase, COURSE, 1.0, ramp.y / 6.0) * front * 0.03;\n" +
            "        float acBoxB = filteredPulse(cellUV.x, 0.31, 0.69, ramp.x) * filteredPulse(cellUV.y, effHalfY, effHalfY + 0.22, ramp.y) * hasAC;\n" +
            "        float acLouverHeight = fract((cellUV.y - effHalfY) / 0.22 * 6.0) * 0.012 * (1.0 - smoothstep(0.012, 0.025, maxFoot));\n" +
            "        float wallHeight = masonryM.relief * (1.0 - max(coping, spandrel)) + spandrel * (-0.018) + 0.03 + sillLedge + corniceLedge + coping * 0.024;\n" +
            "        totalHeight = mix(wallHeight, acLouverHeight * acBoxB, isWindow);\n" +
            "    }\n" +
            "    float bHeight = mix(totalHeight, entrance.relief, entrance.mask) * detailFade;\n" +
            "    vec3 nrmV = bumpNormal(bHeight, vViewPos, normalize(vNormalV));\n" +
            "\n" +
            "    // --- emissive ---\n" +
            "    vec3 em = roomR.light;\n" +
            "    if (glazing > 0.0) {\n" +
            "        vec3 viewDirE = normalize(uCamPos - vWorld);\n" +
            "        float fresnel = pow(clamp(1.0 - abs(dot(viewDirE, fwn)), 0.0, 1.0), 1.8);\n" +
            "        float transmission = 1.0 - fresnel * 0.82;\n" +
            "        em *= transmission * glazing * uInteriorGlow * 0.76;\n" +
            "    }\n" +
            "    em = mix(em, entrance.emissive, entrance.mask);\n" +
            "    nycWriteGb(alb, nrmV, rough, metal, em, 1.0);\n" +
            "}\n";

        public static const FACADE_LIB_CURTAIN:String =
            "\n" +
            "uniform vec3 uGlassTint;\n" +
            "uniform vec3 uFrameTint;\n" +
            "uniform float uLitProbability;\n" +
            "uniform float uWarmth;\n" +
            "uniform float uReflectivity;\n" +
            "uniform float uSeed;\n" +
            "uniform mat4 viewMatrix;\n" +
            "\n" +
            "void nycCurtainShade(int modeFlags) {\n" +
            "    float mullionThickness = 0.075;\n" +
            "    float spandrelRatio = 0.20;\n" +
            "    NycFacadeCell f = nycFacadeCell(vWorld, vLocalPos, normalize(vLocalNormal), normalize(vWorldNormalRaw),\n" +
            "                                    vBox, vWall, uWindowWidth, uFloorHeight, modeFlags, 0.0);\n" +
            "    vec3 fwn = normalize(vWorldNormalRaw);\n" +
            "    vec3 normalGeom = normalize(vNormalW);\n" +
            "    float alongZ = nycFacadeAlongZ(normalize(vLocalNormal));\n" +
            "    float isRoof = f.isRoof, vCoord = f.vCoord, gridV = f.gridV, solid = f.solid, coping = f.coping;\n" +
            "    vec2 cellId = f.cellId, cellUV = f.cellUV, fw = f.fw;\n" +
            "\n" +
            "    vec2 winUV = clamp(vec2((cellUV.x - mullionThickness) / max(0.01, 1.0 - 2.0 * mullionThickness),\n" +
            "                            (cellUV.y - spandrelRatio) / max(0.01, 1.0 - spandrelRatio - mullionThickness)),\n" +
            "                       vec2(0.0), vec2(1.0));\n" +
            "    float isGlassPane = filteredPulse(cellUV.x, mullionThickness * 0.5, 1.0 - mullionThickness * 0.5, fw.x)\n" +
            "        * filteredPulse(cellUV.y, spandrelRatio + 0.015, 1.0 - mullionThickness * 0.5, fw.y)\n" +
            "        * (1.0 - isRoof) * (1.0 - solid) * (1.0 - coping);\n" +
            "    vec2 slope = nycInteriorSlope(vWorld, uCamPos, fwn, alongZ);\n" +
            "    NycRoomResult roomR = nycInteriorBehind(false, isGlassPane, vec2(f.gridU, f.gridV), f.cellUV.y, f.bayWidth, uFloorHeight,\n" +
            "                                            winUV, vec2(0.8), f.boxSeed, uSeed, uWarmth, uLitProbability * 0.65, slope, fw, uInteriorGlow);\n" +
            "    NycEntrance entrance = nycBuildingEntrance(f, uFrameTint, fwn, modeFlags != 0, true, uInteriorGlow, alongZ);\n" +
            "    float floorIdx = floor(gridV);\n" +
            "    float isMechFloor = (1.0 - step(1.0, mod(floorIdx + uSeed, 16.0))) * step(4.0, floorIdx);\n" +
            "    vec4 look = vLook;\n" +
            "    vec3 frameTone = uFrameTint * (look.x * 0.5 + 0.72);\n" +
            "    vec3 glassTone = mix(uGlassTint, mix(vec3(0.015208514, 0.033104767, 0.028426040), vec3(0.024157632, 0.019382361, 0.014443844), step(0.5, look.z)), look.y * 0.6);\n" +
            "\n" +
            "    float fwVCoord = fwidth(vCoord);\n" +
            "    vec2 roofGx = vec2(dFdx(vWorld.x), dFdx(vWorld.z));\n" +
            "    vec2 roofGy = vec2(dFdy(vWorld.x), dFdy(vWorld.z));\n" +
            "    float louverStripes = filteredPulse(fract(vCoord / 0.28), 0.0, 0.5, fwVCoord / 0.28);\n" +
            "    vec3 roofCol = flatRoof(look, vWorld.xz, roofGx, roofGy, uNoise);\n" +
            "    vec3 roof = mix(vec3(0.0), roofCol, isRoof);\n" +
            "\n" +
            "    // --- color ---\n" +
            "    float pooledDirt = (1.0 - smoothstep(spandrelRatio, spandrelRatio + 0.22, cellUV.y)) * 0.32;\n" +
            "    float grime = clamp(0.56 + pooledDirt, 0.0, 0.92);\n" +
            "    vec3 glazedBase = mix(roomR.day * vec3(0.46778380, 0.56471151, 0.52099557), glassTone, grime);\n" +
            "    vec3 glassColor = glazedBase + vec3(0.45641102, 0.55201140, 0.60382734) * uReflectivity * 0.3;\n" +
            "    vec3 spandrelDark = frameTone * 0.52;\n" +
            "    vec3 frameBase = mix(frameTone, spandrelDark, filteredPulse(cellUV.y, 0.0, spandrelRatio, fw.y));\n" +
            "    vec3 facadeCol = mix(frameBase, glassColor, isGlassPane * (1.0 - isMechFloor));\n" +
            "    vec3 mechCol = mix(frameTone * 0.36, frameTone * 0.76, louverStripes);\n" +
            "    vec3 finalWall = mix(facadeCol, mechCol, isMechFloor * (1.0 - isRoof));\n" +
            "    vec3 withCap = mix(finalWall, mix(frameTone, vec3(0.58407842, 0.61720656, 0.65140564), 0.45), coping);\n" +
            "    vec3 alb = mix(mix(withCap, roof, isRoof), entrance.color, entrance.mask);\n" +
            "\n" +
            "    // --- roughness / metalness ---\n" +
            "    float isFrameR = 1.0 - filteredPulse(cellUV.x, mullionThickness, 1.0 - mullionThickness, fw.x)\n" +
            "        * filteredPulse(cellUV.y, spandrelRatio, 1.0, fw.y);\n" +
            "    float sillDirt = (1.0 - smoothstep(spandrelRatio, spandrelRatio + 0.18, cellUV.y)) * 0.18;\n" +
            "    float glassOrFrame = mix(0.05 + sillDirt, 0.54, max(max(isFrameR, isRoof), solid));\n" +
            "    float rough = mix(mix(mix(glassOrFrame, 0.36, coping), entrance.roughness, entrance.mask), 0.88, isRoof);\n" +
            "    float metal = 0.72 * (1.0 - isRoof);\n" +
            "\n" +
            "    // --- normal (bump + per-pane thermal bend, all view space, uniform flow for bumpNormal) ---\n" +
            "    float camDist = length(vWorld - uCamPos);\n" +
            "    float detailFade = (1.0 - smoothstep(18.0, 140.0, camDist)) * (1.0 - isRoof) * (1.0 - smoothstep(0.03, 0.1, max(fw.x, fw.y)));\n" +
            "    vec2 ramp = max(fw * 2.0, vec2(0.02));\n" +
            "    float inPaneN = filteredPulse(cellUV.x, mullionThickness + 0.01, 0.99 - mullionThickness, ramp.x)\n" +
            "        * filteredPulse(cellUV.y, spandrelRatio + 0.01, 0.99 - mullionThickness, ramp.y)\n" +
            "        * (1.0 - solid) * (1.0 - coping);\n" +
            "    float mullionRelief = (1.0 - inPaneN) * 0.014 + coping * 0.01;\n" +
            "    vec2 tilt = (roomCell(cellId + vec2(uSeed, 3.7)).xy - 0.5) * 0.012\n" +
            "        + (cellUV - 0.5) * vec2(0.014, 0.01);\n" +
            "    tilt *= inPaneN * (1.0 - isRoof) * (1.0 - smoothstep(0.15, 0.6, max(fw.x, fw.y)));\n" +
            "    vec3 alongW = normalize(cross(vec3(0.0, 1.0, 0.0), normalGeom) + vec3(1e-5, 0.0, 0.0));\n" +
            "    vec3 upV = mat3(viewMatrix) * vec3(0.0, 1.0, 0.0);\n" +
            "    vec3 alongV = mat3(viewMatrix) * alongW;\n" +
            "    vec3 bend = normalize(alongV) * tilt.x + normalize(upV) * tilt.y;\n" +
            "    vec3 bNrmV = normalize(bumpNormal(mix(mullionRelief, entrance.relief, entrance.mask) * detailFade, vViewPos, normalize(vNormalV)) + bend);\n" +
            "\n" +
            "    // --- emissive ---\n" +
            "    float inPaneE = filteredPulse(cellUV.x, mullionThickness + 0.015, 1.0 - mullionThickness - 0.015, fw.x)\n" +
            "        * filteredPulse(cellUV.y, spandrelRatio + 0.02, 1.0 - mullionThickness * 0.5, fw.y);\n" +
            "    float paneMask = inPaneE * (1.0 - isRoof) * (1.0 - isMechFloor) * (1.0 - solid) * (1.0 - coping);\n" +
            "    vec3 viewDirE = normalize(uCamPos - vWorld);\n" +
            "    float fresnel = pow(clamp(1.0 - abs(dot(viewDirE, normalGeom)), 0.0, 1.0), 2.0);\n" +
            "    float transmission = 1.0 - fresnel * 0.75;\n" +
            "    vec3 emission = roomR.light * transmission * paneMask * uInteriorGlow * 0.72;\n" +
            "    vec3 em = mix(emission, entrance.emissive, entrance.mask);\n" +
            "    nycWriteGb(alb, bNrmV, rough, metal, em, 1.0);\n" +
            "}\n";

        public static function commonWithEnv():String
        {
            return COMMON + ENV_BRDF;
        }

        public static function all():String
        {
            return COMMON + ENV_BRDF + PMREM_ATLAS;
        }
    }
}
