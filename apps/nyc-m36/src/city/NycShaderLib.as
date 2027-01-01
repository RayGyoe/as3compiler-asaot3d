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
            "    int col = k % 4, row = k / 4;\n" +
            "    int x0 = int(floor(fx));\n" +
            "    float tx = fx - floor(fx);\n" +
            "    int wx0 = ((x0 % 256) + 256) % 256;\n" +
            "    int wx1 = (wx0 + 1) % 256;\n" +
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
            "    if (envBlend <= 0.001) return a;\n" +
            "    return mix(a, samplePmremAtlas(envB, dir, rough), envBlend);\n" +
            "}\n" +
            "vec3 nycAerialFog(sampler2D envA, sampler2D envB, float envBlend, float fogDensity, float fogHeight,\n" +
            "                  vec3 hazeSunDir, vec3 hazeSunColor, vec3 col, vec3 wp, vec3 camPos, int hasEnv, vec3 fallbackCol) {\n" +
            "    vec3 toFrag = wp - camPos;\n" +
            "    float dist = length(toFrag);\n" +
            "    vec3 dir = toFrag / max(dist, 0.001);\n" +
            "    vec3 horizonDir = normalize(vec3(dir.x, max(dir.y, 0.015), dir.z));\n" +
            "    vec3 skyColor = (hasEnv != 0) ? nycPmremBlend(envA, envB, envBlend, horizonDir, 0.0) : fallbackCol;\n" +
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
