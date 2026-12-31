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
            "float hashWrapped(vec2 q) { return fract(sin(dot(q, vec2(12.9898, 78.233))) * 43758.5453); }\n" +
            "float hash2D(vec2 p) { return hashWrapped(fract(vec2(p) * (1.0 / 1024.0)) * 1024.0); }\n" +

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
