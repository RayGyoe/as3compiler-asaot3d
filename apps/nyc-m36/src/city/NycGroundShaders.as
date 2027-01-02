// NycGroundShaders -- batch 43 GLSL ES 3.00 ports of reference ground, storefront,
// storefront-details and LED billboard materials (slop-newyork@3c90d3d).
// Conventions:
//  * All smoothstep calls go through b43ss (exact Hermite curve, safe for e0 > e1).
//  * Texture sRGB data (shop interiors RGB, PNG colours) is decoded manually because
//    our RGBA8 uploads are UNORM8, not hardware SRGB8.
//  * textureLod / textureGrad / tableNoise* (texelLod/Grad) are used inside branches;
//    fwidth/dFdx/dFdy/bumpNormal run at top-level uniform control flow only.
//  * Functions rely on NycShaderLib.COMMON and MATERIAL_TOOLS which
//    NycFacadeMaterials.buildFs emits before batchLib.
package city
{
    public class NycGroundShaders
    {
        public static const BASE:String =
            "#ifndef NYC_B43_BASE\n" +
            "#define NYC_B43_BASE\n" +
            "uniform mat4 viewMatrix;\n" +
            "float b43ss(float e0, float e1, float x) {\n" +
            "  float d = e1 - e0; if (abs(d) < 1e-7) d = d < 0.0 ? -1e-7 : 1e-7;\n" +
            "  float t = clamp((x - e0) / d, 0.0, 1.0); return t * t * (3.0 - 2.0 * t);\n" +
            "}\n" +
            "float nycSrgbToLinear(float c) { return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4); }\n" +
            "vec3 b43SrgbToLin(vec3 c) { return vec3(nycSrgbToLinear(c.r), nycSrgbToLinear(c.g), nycSrgbToLinear(c.b)); }\n" +
            "vec3 b43Hex(uint h) { return b43SrgbToLin(vec3(float((h >> 16u) & 255u), float((h >> 8u) & 255u), float(h & 255u)) / 255.0); }\n" +
            "float b43Band(float p, float a, float b, float w) { return boxCoverage(p, a, b, w * 0.5); }\n" +
            "float b43WetFilm(float w) { return smoothstep(0.2, 0.7, w); }\n" +
            "float b43WaterMirror(vec3 wp) { return pow(1.0 - clamp(normalize(uCamPos - wp).y, 0.0, 1.0), 5.0) * 0.98 + 0.02; }\n" +
            "vec3 b43WetMasks(float field, float drainage, float w) {\n" +
            "  float level = mix(0.86, 0.56, clamp((w - 0.1) / 0.55, 0.0, 1.0)) + drainage;\n" +
            "  float damp = b43ss(level - 0.09, level - 0.015, field);\n" +
            "  float puddle = b43ss(level, level + 0.022, field) * smoothstep(0.1, 0.22, w);\n" +
            "  float film = b43WetFilm(w) * (b43ss(0.25, 0.6, field) * 0.4 + 0.6);\n" +
            "  return vec3(damp, puddle, film);\n" +
            "}\n" +
            "float b43ShopNight(float ig) { return smoothstep(0.5, 1.4, ig); }\n" +
            "float b43LabelA(sampler2D tex, float row, float u, float vDown, float lod) {\n" +
            "  return textureLod(tex, vec2(clamp(u, 0.0, 1.0), (row + clamp(vDown, 0.0, 1.0)) / 32.0), clamp(lod, 0.0, 5.0)).a;\n" +
            "}\n" +
            "vec3 b43InkOn(vec3 canvasColor) { return mix(b43Hex(0xf6f0e2u), b43Hex(0x1b1a19u), step(0.32, dot(canvasColor, vec3(0.2126, 0.7152, 0.0722)))); }\n" +
"float b43LabelLod(float fwX, float textW) {\n" +
            "  return clamp(log2(max(max(fwX, 1e-5) * 640.0 / max(textW, 0.01), 1e-4)), 0.0, 5.0);\n" +
            "}\n" +
            "#endif\n";

        public static const GRASS:String =
            "#ifndef NYC_B43_GRASS\n" +
            "#define NYC_B43_GRASS\n" +
            "vec2 b43GrassLattice(vec2 v, float c, float sn, float fx, float fy) {\n" +
            "  return vec2(v.x * c - v.y * sn, v.x * sn + v.y * c) * vec2(fx, fy);\n" +
            "}\n" +
            "vec4 b43GrassLayer(vec2 p, vec2 gx, vec2 gy, float c, float sn, float fx, float fy) {\n" +
            "  return tableNoiseFiltered(uNoise, b43GrassLattice(p, c, sn, fx, fy), b43GrassLattice(gx, c, sn, fx, fy), b43GrassLattice(gy, c, sn, fx, fy));\n" +
            "}\n" +
            "vec4 b43GrassBlades(vec2 p, vec2 gx, vec2 gy) {\n" +
            "  vec4 tuft = b43GrassLayer(p, gx, gy, 0.71, 0.7, 9.0, 7.0);\n" +
            "  vec2 bent = p + (tuft.zw - 0.5) * 0.035;\n" +
            "  float nearG = b43ss(0.08, 0.04, min(length(gx), length(gy)));\n" +
            "  vec4 la = b43GrassLayer(bent, gx, gy, 0.92, 0.39, 105.0, 15.0);\n" +
            "  vec4 lb = b43GrassLayer(bent, gx, gy, 0.47, 0.88, 90.0, 12.0);\n" +
            "  float litB = mix(la.x, lb.y, smoothstep(0.35, 0.65, tuft.x)) * 0.65 + max(la.y, lb.x) * 0.35;\n" +
            "  vec2 blades = mix(vec2(0.5), vec2(litB, la.z), nearG);\n" +
            "  return vec4(blades.x * 0.7 + tuft.x * 0.3, blades.x + tuft.x * 0.6, tuft.y, blades.y);\n" +
            "}\n" +
            "vec3 b43GrassColor(vec2 p, vec4 turf, float meadow, float foot) {\n" +
            "  vec4 macro = tableNoise(uNoise, p * 0.045), mid = tableNoise(uNoise, p * 0.31 + 19.0);\n" +
            "  float vigour = macro.x * 0.55 + mid.x * 0.45;\n" +
            "  vec3 grass = mix(b43Hex(0x2c3a18u), mix(b43Hex(0x4c6029u), b43Hex(0x55692cu), meadow), vigour * 0.7 + turf.z * 0.3);\n" +
            "  grass = mix(grass, b43Hex(0x2f4a22u), b43ss(0.45, 0.85, mid.y) * 0.45);\n" +
            "  float straw = b43ss(0.52, 0.8, macro.y * 0.6 + mid.z * 0.4) * 0.55 + b43ss(0.72, 0.95, turf.w) * 0.35;\n" +
            "  grass = mix(grass, b43Hex(0x857b48u), straw * 0.6);\n" +
            "  float bare = b43ss(0.6, 0.84, macro.z * 0.55 + mid.w * 0.3 + turf.z * 0.15) * mix(0.75, 0.4, meadow);\n" +
            "  grass = mix(grass, b43Hex(0x574a35u), bare);\n" +
            "  float along = (p.x * 0.94 + p.y * 0.34) / 5.0;\n" +
            "  grass *= (filteredPulse(fract(along), 0.0, 0.5, max(foot / 5.0, 0.12)) * 0.1 - 0.05) * meadow + 1.0;\n" +
            "  return grass * (turf.x * 1.5 + 0.32);\n" +
            "}\n" +
            "#endif\n";

        public static const GROUND_COMMON:String =
            "#ifndef NYC_B43_GROUND_COMMON\n" +
            "#define NYC_B43_GROUND_COMMON\n" +
            "uniform sampler2D uCrack;\n" +
"uniform sampler2D uAsphalt;\n" +
"uniform sampler2D uConcrete;\n" +
"uniform sampler2D uParkA;\n" +
"uniform sampler2D uParkB;\n" +
"uniform vec3 uSkyHorizon;\n" +
"uniform vec3 uSkyTop;\n" +
            "vec2 b43CrackFamily(float u, float v, float fu, float fv, float spacing, float seed, float sealedShare, float runShare) {\n" +
            "  float band = floor(u / spacing);\n" +
            "  vec4 line = tableCell(uNoise, vec2(band, seed));\n" +
            "  float course = (tableNoise(uNoise, vec2(v * 0.22, band * 7.13 + seed)).x - 0.5) * (spacing * 0.1)\n" +
            "    + (tableNoise(uNoise, vec2(v * 3.1, band * 3.71 + seed + 0.5)).y - 0.5) * 0.04\n" +
            "    + (tableNoise(uNoise, vec2(v * 17.0, band * 1.37 + seed + 0.25)).z - 0.5) * 0.012;\n" +
            "  float dist = abs(u - (band + line.x * 0.6 + 0.2) * spacing - course);\n" +
            "  float pour = tableNoise(uNoise, vec2(v * 5.3, band * 2.9 + seed + 0.6)).y;\n" +
            "  float run = b43ss(0.5 - runShare * 0.5, 0.56 - runShare * 0.5, tableNoise(uNoise, vec2(v * 0.14, band * 5.31 + seed + 0.75)).w);\n" +
            "  float sealed = step(1.0 - sealedShare, line.y);\n" +
            "  float halfWidth = mix(line.z * 0.002 + 0.001, (line.z * 0.016 + 0.012) * (pour * 0.9 + 0.55), sealed);\n" +
            "  float across = fu + fv * 0.3;\n" +
            "  float effWidth = max(halfWidth, across * 0.6);\n" +
            "  float cover = (1.0 - b43ss(effWidth, effWidth + across, dist)) * (halfWidth / effWidth) * run;\n" +
            "  return vec2(cover * (1.0 - sealed), cover * sealed);\n" +
            "}\n" +
            "vec3 b43RoadCracks(vec2 wxz, vec2 foot, float worn, vec2 gxW, vec2 gyW) {\n" +
            "  float crackRange = 0.03;\n" +
            "  vec3 outC = vec3(0.0);\n" +
            "  vec2 uvA = wxz / 3.0;\n" +
            "  vec2 uvB = vec2(wxz.x * 0.94 - wxz.y * 0.34, wxz.x * 0.34 + wxz.y * 0.94) / 9.6;\n" +
            "  vec4 chunks = textureGrad(uCrack, uvA, gxW / 3.0, gyW / 3.0);\n" +
            "  vec2 gxB = vec2(gxW.x * 0.94 - gxW.y * 0.34, gxW.x * 0.34 + gxW.y * 0.94) / 9.6;\n" +
            "  vec2 gyB = vec2(gyW.x * 0.94 - gyW.y * 0.34, gyW.x * 0.34 + gyW.y * 0.94) / 9.6;\n" +
            "  vec4 slabs = textureGrad(uCrack, uvB, gxB, gyB);\n" +
            "  float px = min(foot.x, foot.y);\n" +
            "  float inSpan = float(px < 0.3);\n" +
            "  vec2 alongX = b43CrackFamily(wxz.y, wxz.x, foot.y, foot.x, 7.5, 11.0, 0.8, 0.4);\n" +
            "  vec2 alongZ = b43CrackFamily(wxz.x, wxz.y, foot.x, foot.y, 6.5, 151.0, 0.8, 0.4);\n" +
            "  vec2 xyBase = max(alongX, alongZ);\n" +
            "  float wander = crackCover(slabs.y * (crackRange * 3.2), min((slabs.w + worn * 0.2 - 0.55) * 0.016, 0.0035), px);\n" +
            "  float broken = b43ss(0.72, 1.15, worn * 0.75 + (slabs.w - 0.5) * 1.2);\n" +
            "  float fatigue = crackCover(chunks.x * crackRange, min((broken - chunks.w * 0.6) * 0.007, 0.0025), px);\n" +
            "  float inDetail = float(px < 0.04);\n" +
            "  outC.x = inSpan * max(xyBase.x, max(wander, fatigue) * inDetail);\n" +
            "  outC.y = inSpan * xyBase.y;\n" +
            "  outC.z = inSpan * (chunks.z - 0.5) * broken * inDetail;\n" +
            "  return outC;\n" +
            "}\n" +
            "vec3 b43RoadWear(vec2 wxz, float px, vec4 pa, vec4 pb, float worn) {\n" +
            "  vec2 pCell = floor(wxz / 11.0);\n" +
            "  float hasPatch = step(0.5, pa.x), trench = step(0.6, pa.y), alongX = step(0.5, pa.z);\n" +
            "  vec2 pCentre = (pCell + 0.5 + (vec2(pa.w, pb.x) - 0.5) * mix(0.4, 0.08, trench)) * 11.0;\n" +
            "  vec2 cutHalf = vec2(pb.y * 1.8 + 0.6, pb.z * 1.4 + 0.5);\n" +
            "  float trenchLong = pb.w * 2.0 + 2.4, trenchNarrow = fract(pa.x * 7.31 + pb.w * 3.17) * 0.25 + 0.3;\n" +
            "  vec2 trenchHalf = mix(vec2(trenchNarrow, trenchLong), vec2(trenchLong, trenchNarrow), alongX);\n" +
            "  vec2 pHalf = mix(cutHalf, trenchHalf, trench);\n" +
            "  vec2 pq = abs(wxz - pCentre) - pHalf;\n" +
            "  float patchDist = max(pq.x, pq.y);\n" +
            "  vec2 hCell = floor(wxz / 7.0);\n" +
            "  vec4 ha = tableCell(uNoise, hCell + vec2(53.0, 211.0));\n" +
            "  vec2 hCentre = (hCell + ha.xy * 0.6 + 0.2) * 7.0;\n" +
            "  float hRadius = ha.w * 0.24 + 0.12;\n" +
            "  float hDist = length(wxz - hCentre) * ((tableNoise(uNoise, wxz * 6.0).w - 0.5) * 0.5 + 1.0);\n" +
            "  float pothole = b43ss(hRadius + px, hRadius * 0.35, hDist) * float(ha.z >= (0.975 - worn * 0.12));\n" +
            "  return vec3(patchDist, pothole, hasPatch);\n" +
            "}\n" +
            "float b43PuddleField(float wx, float wz) {\n" +
            "  float nMacro = tableNoise(uNoise, vec2(wx * 0.095, wz * 0.075)).x;\n" +
            "  float nMid = tableNoise(uNoise, vec2(wx * 0.25 + 19.4, wz * 0.22 + 11.8)).y;\n" +
            "  float nDetail = tableNoise(uNoise, vec2(wx * 0.68 - 7.3, wz * 0.68 + 29.1)).z;\n" +
            "  float spawnPool = b43ss(4.2, 1.4, length(vec2(wx - 1.6, wz - 122.8))) * 0.10;\n" +
            "  return nMacro * 0.52 + nMid * 0.34 + nDetail * 0.14 + spawnPool;\n" +
            "}\n" +
            "float b43RoadWorn(vec2 wxz) { return smoothstep(0.5, 0.78, tableNoise(uNoise, wxz * 0.045 + 71.0).x); }\n" +
            "vec3 b43ParkAsphalt(vec3 base, vec2 p, vec2 gx, vec2 gy, vec2 foot) {\n" +
            "  float grain = tableNoiseFiltered(uNoise, p * 38.0, gx * 38.0, gy * 38.0).x\n" +
            "    + tableNoiseFiltered(uNoise, p * 9.0, gx * 9.0, gy * 9.0).y * 0.5 - 0.75;\n" +
            "  vec4 broad = tableNoise(uNoise, p * 0.13), mid = tableNoise(uNoise, p * 0.9);\n" +
            "  float wear = (broad.x - 0.5) * 0.24 + (mid.y - 0.5) * 0.14;\n" +
            "  float stain = b43ss(0.6, 0.8, broad.z * 0.6 + mid.z * 0.4) * 0.2;\n" +
            "  vec3 cracks = b43RoadCracks(p, foot, b43ss(0.5, 0.7, broad.w), gx, gy);\n" +
            "  return base * (wear + grain * 0.35 + 1.0) * (1.0 - stain) * (1.0 - cracks.x * 0.6) * (1.0 - cracks.y * 0.35);\n" +
            "}\n" +
            "#endif\n";

        public static const ROAD_BODY:String =
            "vec2 wxzR = vWorld.xz;\n" +
            "vec2 gxR = dFdx(wxzR), gyR = dFdy(wxzR);\n" +
            "vec2 footR = vec2(fwidth(wxzR.x), fwidth(wxzR.y));\n" +
            "float pixelSizeR = length(footR);\n" +
            "float detailR = b43ss(240.0, 22.0, length(vWorld - uCamPos));\n" +
            "float wornR = b43RoadWorn(wxzR);\n" +
            "vec2 pCellR = floor(wxzR / 11.0);\n" +
            "vec4 patchAR = tableCell(uNoise, pCellR), patchBR = tableCell(uNoise, pCellR + vec2(101.0, 37.0));\n" +
            "vec3 wearR = b43RoadWear(wxzR, pixelSizeR, patchAR, patchBR, wornR);\n" +
            "float patchDistR = wearR.x, potholeR = wearR.y, hasPatchR = wearR.z;\n" +
            "float patchCoverR = b43ss(pixelSizeR, -pixelSizeR, patchDistR) * hasPatchR;\n" +
            "float sealWidthR = max(0.022, pixelSizeR * 0.75);\n" +
            "float patchSealR = (1.0 - b43ss(sealWidthR, sealWidthR + pixelSizeR, abs(patchDistR))) * (0.022 / sealWidthR) * hasPatchR;\n" +
            "float patchFreshR = step(0.55, patchBR.x);\n" +
            "vec3 cracksR = b43RoadCracks(wxzR, footR, wornR, gxR, gyR) * (1.0 - patchCoverR);\n" +
            "float crackR = cracksR.x, tarSnakeR = cracksR.y;\n" +
            "float a1R = 0.35, s1R = sin(a1R), c1R = cos(a1R);\n" +
            "float a2R = 1.92, s2R = sin(a2R), c2R = cos(a2R);\n" +
            "vec2 uv1R = vec2(wxzR.x * c1R - wxzR.y * s1R, wxzR.x * s1R + wxzR.y * c1R) / 1.5;\n" +
            "vec2 uv2R = vec2(wxzR.x * c2R - wxzR.y * s2R, wxzR.x * s2R + wxzR.y * c2R) * (0.83 / 1.5);\n" +
            "vec4 t1R = groundTile(textureGrad(uAsphalt, uv1R, vec2(gxR.x * c1R - gxR.y * s1R, gxR.x * s1R + gxR.y * c1R) / 1.5, vec2(gyR.x * c1R - gyR.y * s1R, gyR.x * s1R + gyR.y * c1R) / 1.5));\n" +
            "vec4 t2R = groundTile(textureGrad(uAsphalt, uv2R, vec2(gxR.x * c2R - gxR.y * s2R, gxR.x * s2R + gxR.y * c2R) * (0.83 / 1.5), vec2(gyR.x * c2R - gyR.y * s2R, gyR.x * s2R + gyR.y * c2R) * (0.83 / 1.5)));\n" +
            "vec4 layer1R = vec4(t1R.x * c1R + t1R.y * s1R, t1R.y * c1R - t1R.x * s1R, t1R.zw);\n" +
            "vec4 layer2R = vec4(t2R.x * c2R + t2R.y * s2R, t2R.y * c2R - t2R.x * s2R, t2R.zw);\n" +
            "vec4 stonesR = mix(layer1R, layer2R, smoothstep(0.42, 0.58, tableNoise(uNoise, wxzR * 1.1 + 41.0).x));\n" +
            "float exposureR = (tableNoise(uNoise, wxzR * 0.31 + 9.0).y * 0.5 + 0.6 + wornR * 0.25)\n" +
            "  * (1.0 - patchCoverR * patchFreshR * 0.55) * (1.0 - max(patchSealR, tarSnakeR) * 0.85);\n" +
            "vec2 oilCellR = floor(wxzR / 2.5);\n" +
            "vec4 oilR = tableCell(uNoise, oilCellR + vec2(17.0, 233.0));\n" +
            "vec2 oilCentreR = (oilCellR + oilR.yz * 0.6 + 0.2) * 2.5;\n" +
            "float oilDistR = length(wxzR - oilCentreR) * ((tableNoise(uNoise, wxzR * 5.0).z - 0.5) * 0.8 + 1.0);\n" +
            "float oilRadiusR = oilR.w * 0.25 + 0.1;\n" +
            "float oilDripR = b43ss(oilRadiusR + pixelSizeR, oilRadiusR * 0.3, oilDistR) * (fract(oilR.x * 5.37) * 0.6 + 0.4) * step(0.66, oilR.x);\n" +
            "vec2 mhCellR = floor(wxzR / 14.0);\n" +
            "vec4 mhR = tableCell(uNoise, mhCellR + vec2(71.0, 149.0));\n" +
            "vec2 mhCentreR = (mhCellR + mhR.xy * 0.6 + 0.2) * 14.0;\n" +
            "vec2 mhOffsetR = wxzR - mhCentreR;\n" +
            "float mhDistR = length(mhOffsetR);\n" +
            "float pxR = pixelSizeR, aaR = max(pxR, 0.002);\n" +
            "float insideR = b43ss(aaR * 0.5 + 0.4, aaR * (-0.5) + 0.4, mhDistR);\n" +
            "float frameR = b43ss(0.33, aaR + 0.33, mhDistR), rimR = b43ss(0.285, aaR + 0.285, mhDistR);\n" +
            "float seamR = 1.0 - b43ss(0.004, aaR + 0.004, abs(mhDistR - 0.33));\n" +
            "float turnR = mhR.w * 6.2831853, ctR = cos(turnR), stR = sin(turnR);\n" +
            "vec2 qR = vec2(mhOffsetR.x * ctR - mhOffsetR.y * stR, mhOffsetR.x * stR + mhOffsetR.y * ctR);\n" +
            "vec2 bossR = abs(fract(qR / 0.05) - 0.5);\n" +
            "float waffleR = b43ss(aaR / 0.05 * 0.5 + 0.32, 0.32 - aaR / 0.05 * 0.5, max(bossR.x, bossR.y));\n" +
            "float ringEdgeR = aaR / 0.045 * 0.5;\n" +
            "float ringR = b43ss(ringEdgeR + 0.28, 0.28 - ringEdgeR, abs(fract(mhDistR / 0.045) - 0.5));\n" +
            "float spokeAngleR = fract(atan(qR.y, qR.x) * (12.0 / 6.2831853));\n" +
            "float spokeDistR = (0.5 - abs(spokeAngleR - 0.5)) * mhDistR * (6.2831853 / 12.0);\n" +
            "float spokeR = b43ss(aaR * 0.5 + 0.008, aaR * (-0.5) + 0.008, spokeDistR);\n" +
            "float ringsR = max(ringR, spokeR * step(0.06, mhDistR));\n" +
            "float patternR = mix(waffleR, ringsR, step(0.5, fract(mhR.w * 13.7)));\n" +
            "float raisedR = mix(0.5, patternR, b43ss(0.02, 0.008, pxR));\n" +
            "float pickR = 1.0 - b43ss(0.012, aaR + 0.012, min(length(qR - vec2(0.24, 0.0)), length(qR + vec2(0.24, 0.0))));\n" +
            "float polishedR = max(raisedR, max(rimR, frameR * 0.85)) * (1.0 - seamR) * (1.0 - pickR);\n" +
            "float mhReliefR = polishedR * 0.004 - seamR * 0.008 - pickR * 0.012;\n" +
            "vec3 manholeR = vec3(insideR, polishedR, mhReliefR) * float(mhR.z >= 0.66) * float(mhDistR < pxR + 0.4);\n" +
            "float isManholeR = manholeR.x, mhPolishR = manholeR.y;\n" +
            "float puddleFieldR = b43PuddleField(vWorld.x, vWorld.z) + potholeR * 0.45 - (stonesR.z - 0.3) * 0.012 + crackR * 0.012;\n" +
            "vec3 wetR = b43WetMasks(puddleFieldR, 0.0, uRoadWetness);\n" +
            "float dampR = wetR.x, puddleR = wetR.y, filmR = wetR.z;\n" +
            "vec3 viewDirR = normalize(uCamPos - vWorld);\n" +
            "float waterFresnelR = b43WaterMirror(vWorld);\n" +
            "vec3 cBinderR = b43Hex(0x383838u), cStoneR = b43Hex(0x94918cu), cSealantR = b43Hex(0x343537u), cIronR = b43Hex(0x7a7875u), cGrimeR = b43Hex(0x3b3631u);\n" +
            "vec4 wideToneR = tableNoise(uNoise, vec2(vWorld.x * 0.11, vWorld.z * 0.11));\n" +
            "vec4 blotchR = tableNoise(uNoise, vec2(vWorld.x * 0.52, vWorld.z * 0.52) + 41.0);\n" +
            "float oilyStainR = b43ss(0.55, 0.9, wideToneR.w * 0.55 + blotchR.w * 0.45) * detailR;\n" +
            "float toneR = (stonesR.z - 0.3) * (exposureR * 1.15) + 0.3 + (wideToneR.z - 0.5) * 0.1 + (blotchR.x - 0.5) * 0.05 + wornR * 0.04;\n" +
            "vec3 baseAsphaltR = mix(cBinderR, cStoneR, max(toneR, 0.0)) * (1.0 - oilyStainR * 0.2) * (cracksR.z * 0.2 + 1.0);\n" +
            "vec3 patchColR = baseAsphaltR * mix(mix(1.12, 1.4, patchBR.w), 0.52, patchFreshR);\n" +
            "vec3 repairedR = mix(baseAsphaltR, patchColR, patchCoverR) * (1.0 - patchSealR * 0.5) * (1.0 - oilDripR * 0.45) * (1.0 - potholeR * 0.4);\n" +
            "vec3 sealedCrackedR = mix(repairedR, cSealantR, tarSnakeR) * (1.0 - crackR * 0.8);\n" +
            "float wetDarkeningR = min(mix(mix(1.0, 0.72, dampR), 0.5, puddleR), mix(1.0, 0.5, filmR));\n" +
            "vec3 albR = mix(sealedCrackedR, mix(cGrimeR, cIronR, mhPolishR), isManholeR) * wetDarkeningR;\n" +
            "float microR = 0.58 + wornR * 0.06 + (tableNoise(uNoise, wxzR * 0.7 + 5.0).w - 0.5) * 0.1;\n" +
            "float asphaltRoughR = widenedRoughness(microR, stonesR.w * exposureR * exposureR * (1.0 - filmR));\n" +
            "float dryRoughR = mix(asphaltRoughR, 0.45, max(patchSealR, tarSnakeR)) - oilDripR * 0.15 - patchCoverR * patchFreshR * 0.06 + potholeR * 0.1 + crackR * 0.1;\n" +
            "float roadRoughR = mix(dryRoughR, mix(0.88, 0.56, mhPolishR), isManholeR);\n" +
            "float roughR = mix(mix(mix(roadRoughR, 0.42, filmR), 0.34, dampR * 0.85), 0.1, puddleR);\n" +
            "float waterMetalR = clamp(waterFresnelR * 1.6, 0.0, 0.85) * max(puddleR, max(dampR * 0.35, filmR * 0.7));\n" +
            "float metalR = mix(waterMetalR, mhPolishR, isManholeR * (1.0 - puddleR));\n" +
            "float coarseFadeR = b43ss(0.12, 0.035, pxR);\n" +
            "float rampR = max(0.012, pxR * 2.0);\n" +
            "float swellR = (tableNoiseFine(uNoise, wxzR * 0.55 + 23.0).x - 0.5) * 0.02 * b43ss(1.2, 0.5, pxR) * float(pxR < 1.2)\n" +
            "  + (tableNoiseFine(uNoise, wxzR * 1.9).y - 0.5) * 0.005 * b43ss(0.4, 0.15, pxR) * float(pxR < 0.4);\n" +
            "float ripplesR = (tableNoiseFine(uNoise, wxzR * 3.6 + 61.0).z - 0.5) * 0.004 * b43ss(0.3, 0.1, pxR) * float(pxR < 0.3);\n" +
            "float snakeBeadR = tarSnakeR * 0.0018, crackGrooveR = crackR * 0.003 * b43ss(0.03, 0.006, pxR);\n" +
            "float patchStepR = b43ss(rampR, -rampR, patchDistR) * hasPatchR * 0.004;\n" +
            "float sealBeadR = (1.0 - b43ss(0.0, max(0.03, rampR), abs(patchDistR))) * hasPatchR * 0.0015;\n" +
            "float heightR = swellR + ripplesR + snakeBeadR - crackGrooveR + patchStepR + sealBeadR - potholeR * 0.03;\n" +
            "float drylandR = 1.0 - puddleR;\n" +
            "float bHeightR = mix(heightR, manholeR.z - 0.004, isManholeR) * drylandR;\n" +
            "vec3 bNrmR = bumpNormal(bHeightR, vViewPos, normalize(vNormalV));\n" +
            "vec2 slopeR = stonesR.xy * exposureR * (1.0 - max(filmR * 0.78, dampR * 0.95)) * (1.0 - isManholeR) * drylandR;\n" +
            "vec3 nvR = slopedNormal(bNrmR, slopeR, viewMatrix);\n" +
            "float roadFresnelR = pow(clamp(1.0 - abs(viewDirR.y), 0.0, 1.0), 2.3);\n" +
            "vec3 skyMirrorR = mix(uSkyHorizon, uSkyTop, 0.40) * 0.10;\n" +
            "float tsDistR = clamp(1.0 - length(vec2(vWorld.x + 212.0, vWorld.z + 45.0)) / 145.0, 0.0, 1.0);\n" +
            "vec3 neonColR = mix(b43Hex(0xff2a85u), b43Hex(0x2ad4ffu), tableNoise(uNoise, vec2(vWorld.x * 0.15, vWorld.z * 0.15)).x) * 0.32;\n" +
            "vec3 reflectColR = mix(skyMirrorR, mix(skyMirrorR, neonColR, tsDistR * 0.65), float(tsDistR > 0.0));\n" +
            "vec3 emR = reflectColR * max(puddleR, filmR * 0.35) * roadFresnelR * uInteriorGlow * 0.07;\n" +
            "nycWriteGb(albR, nvR, roughR, metalR, emR, 1.0);\n";

        public static const SIDEWALK_BODY:String =
            "vec2 wxzS = vWorld.xz;\n" +
            "vec2 gxS = dFdx(wxzS), gyS = dFdy(wxzS);\n" +
            "float pixelSizeS = length(fwidth(wxzS));\n" +
            "vec4 wideS = tableNoise(uNoise, wxzS * 0.14 + vec2(7.4, -13.1)), broadS = tableNoise(uNoise, wxzS * 0.43);\n" +
            "vec4 handS = tableNoise(uNoise, wxzS * 2.9), fingersS = tableNoise(uNoise, wxzS * 7.1 + 3.7);\n" +
            "float swFieldS = wideS.x * 0.65 + broadS.w * 0.35;\n" +
            "vec3 swWetS = b43WetMasks(swFieldS + (fingersS.w - 0.5) * 0.03, 0.06, uRoadWetness);\n" +
            "float swPuddleS = swWetS.y * b43ss(0.5, 0.9, vNormalW.y);\n" +
            "float swFresnelS = b43WaterMirror(vWorld);\n" +
            "float flagSizeS = 1.524;\n" +
            "vec2 flagCoordS = wxzS / flagSizeS, flagIdS = floor(flagCoordS);\n" +
            "vec4 flagAS = tableCell(uNoise, flagIdS), flagBS = tableCell(uNoise, flagIdS + vec2(91.0, 47.0));\n" +
            "float flagHashS = flagAS.x;\n" +
            "vec2 flagLocalS = fract(flagCoordS) - 0.5;\n" +
            "float edgeDistS = (0.5 - max(abs(flagLocalS.x), abs(flagLocalS.y))) * flagSizeS;\n" +
            "vec4 stretchS = tableCell(uNoise, floor(flagCoordS / vec2(2.0, 3.0)) + vec2(33.0, 173.0));\n" +
            "float replacedS = step(0.8, stretchS.x) * step(0.25, flagHashS);\n" +
            "float jointsS = max(gridLine(vWorld.x, flagSizeS, 0.003), gridLine(vWorld.z, flagSizeS, 0.003));\n" +
            "float jointGrimeS = max(gridLine(vWorld.x, flagSizeS, 0.018), gridLine(vWorld.z, flagSizeS, 0.018));\n" +
            "float tooledBandS = max(max(gridLine(vWorld.x, flagSizeS, 0.045), gridLine(vWorld.z, flagSizeS, 0.045)) - jointGrimeS, 0.0);\n" +
            "float gumCellS = 0.32;\n" +
            "vec2 gumCoordS = wxzS / gumCellS, gumIdS = floor(gumCoordS);\n" +
            "float gumDensS = (b43ss(0.3, 0.8, wideS.y) * 0.5 + 0.16) * (1.0 - replacedS * 0.8);\n" +
            "vec4 gaS = tableCell(uNoise, gumIdS + vec2(7.0, 131.0));\n" +
            "float gumRadS = gaS.w * gaS.w * 0.014 + 0.007;\n" +
            "float gumWobS = (noise2D(uNoise, gumCoordS * 9.0) - 0.5) * 0.35 + 1.0;\n" +
            "float gumDistS = length(fract(gumCoordS) - (gaS.yz * 0.6 + 0.2)) * gumCellS * gumWobS;\n" +
            "float gumAAS = max(pixelSizeS, 0.001);\n" +
            "float gumS = b43ss(gumRadS + gumAAS, gumRadS - gumAAS * 0.5, gumDistS) * b43ss(0.04, 0.015, pixelSizeS)\n" +
            "  * float(gaS.x >= 1.0 - gumDensS) * float(pixelSizeS < 0.04);\n" +
            "float gumAgeS = tableCell(uNoise, gumIdS + vec2(19.0, 71.0)).x;\n" +
            "vec4 crackMapS = textureGrad(uCrack, wxzS / 3.0 + flagBS.zw, gxS / 3.0, gyS / 3.0);\n" +
            "float crackS = crackCover(crackMapS.y * 0.03, min(crackMapS.w * 0.006 + flagBS.x * 0.002 - 0.0022, 0.0025), pixelSizeS)\n" +
            "  * step(0.83, flagAS.w) * (1.0 - replacedS);\n" +
            "float acrossS = step(0.5, flagBS.y);\n" +
            "vec2 tUvS = mix(flagLocalS * flagSizeS, flagLocalS.yx * flagSizeS, acrossS) / 1.5 + flagAS.yz;\n" +
            "vec2 tgxS = mix(gxS, gxS.yx, acrossS) / 1.5, tgyS = mix(gyS, gyS.yx, acrossS) / 1.5;\n" +
            "vec4 ctS = groundTile(textureGrad(uConcrete, tUvS, tgxS, tgyS));\n" +
            "vec4 concreteTileS = vec4(mix(ctS.xy, ctS.yx, acrossS), ctS.zw);\n" +
            "vec2 spCellS = floor(wxzS / 1.9);\n" +
            "vec4 spS = tableCell(uNoise, spCellS + vec2(151.0, 29.0));\n" +
            "float spDS = length(wxzS - (spCellS + spS.yz * 0.6 + 0.2) * 1.9) * ((fingersS.w - 0.5) * 0.9 + (handS.w - 0.5) * 0.8 + 1.0);\n" +
            "float spRadS = spS.w * spS.w * 0.3 + 0.05;\n" +
            "float spillS = b43ss(spRadS * 1.1, spRadS * 0.8, spDS) * (b43ss(0.0, spRadS, spDS) * 0.25 + 0.75) * (fract(spS.x * 9.7) * 0.7 + 0.3)\n" +
            "  * step(0.68, spS.x) * (1.0 - replacedS * 0.7);\n" +
            "float detailS = b43ss(190.0, 16.0, length(vWorld - uCamPos));\n" +
            "vec3 cConcreteAS = b43Hex(0xa9a398u), cConcreteBS = b43Hex(0x8b877fu), cDirtS = b43Hex(0x3d382fu), cGumOldS = b43Hex(0x77756fu), cGumNewS = b43Hex(0x34332fu);\n" +
            "float stainS = b43ss(0.45, 0.85, broadS.y * 0.6 + handS.x * 0.25 + fingersS.z * 0.15) * mix(0.24, 0.06, replacedS);\n" +
            "float mottleS = (handS.y * 0.6 + fingersS.y * 0.4 - 0.5) * 0.1 * b43ss(0.15, 0.05, pixelSizeS);\n" +
            "float flagToneS = ((flagHashS - 0.5) * 0.18 + 1.0) * mix(1.0, 1.07, replacedS);\n" +
            "float dirtS = (b43ss(0.3, 0.0, edgeDistS + handS.z * 0.28) * 0.16 + jointGrimeS * (fingersS.x * 0.35 + 0.1)) * mix(1.0, 0.4, replacedS);\n" +
            "vec3 concreteS = mix(cConcreteBS, cConcreteAS, broadS.x * 0.6 + flagBS.x * 0.4) * flagToneS * (1.0 - stainS) * (mottleS + 1.0)\n" +
            "  * ((concreteTileS.z - 0.5) * mix(1.15, 0.6, replacedS) + 1.0) * (tooledBandS * 0.06 + 1.0) * (1.0 - spillS * 0.28);\n" +
            "vec3 withGumS = mix(mix(concreteS, cDirtS, dirtS), mix(cGumNewS, cGumOldS, gumAgeS), gumS * mix(0.9, 0.45, gumAgeS));\n" +
            "vec3 withJointsS = mix(withGumS, cDirtS, max(jointsS * 0.75 * detailS, crackS * 0.8));\n" +
            "vec3 albS = withJointsS * min(mix(1.0, 0.62, max(swWetS.x, swPuddleS)), mix(1.0, 0.62, swWetS.z));\n" +
            "float dryRoughS = widenedRoughness(0.88 - flagHashS * 0.06 - tooledBandS * 0.1, concreteTileS.w) - gumS * 0.25 - spillS * 0.12;\n" +
            "float roughS = mix(mix(dryRoughS, 0.45, max(swWetS.z, swWetS.x * 0.7)), 0.2, swPuddleS);\n" +
            "float metalS = clamp(swFresnelS * 1.6, 0.0, 0.85) * max(swPuddleS, swWetS.z * 0.65);\n" +
            "float camDistS = length(vWorld - uCamPos), detailNS = b43ss(140.0, 14.0, camDistS), rampPxS = pixelSizeS * 2.0;\n" +
            "float grooveS = (1.0 - b43ss(0.003, max(0.012, rampPxS), edgeDistS)) * 0.006 * b43ss(0.02, 0.006, pixelSizeS);\n" +
            "float tiltAngleS = flagBS.x * 6.2831853, tiltSlopeS = flagBS.y * 0.012 * (1.0 - replacedS);\n" +
            "float tiltS = dot(flagLocalS, vec2(cos(tiltAngleS), sin(tiltAngleS))) * flagSizeS * tiltSlopeS * b43ss(0.0, max(0.06, pixelSizeS * 3.0), edgeDistS);\n" +
            "float grainS = (tableNoiseFine(uNoise, wxzS * 4.5).x - 0.5) * 0.003 * float(camDistS < 140.0);\n" +
            "float hS = (grainS + tiltS - grooveS - crackS * 0.0015 + gumS * 0.0008) * detailNS * (1.0 - swPuddleS);\n" +
            "vec3 bNS = bumpNormal(hS, vViewPos, normalize(vNormalV));\n" +
            "vec2 slS = concreteTileS.xy * mix(1.0, 0.7, replacedS) * (1.0 - max(gumS, jointsS)) * (1.0 - swPuddleS)\n" +
            "  * (1.0 - max(swWetS.z * 0.78, swWetS.x * 0.95)) * b43ss(0.5, 0.9, vNormalW.y);\n" +
            "nycWriteGb(albS, slopedNormal(bNS, slS, viewMatrix), roughS, metalS, vec3(0.0), 1.0);\n";

        public static const CURB_BODY:String =
            "vec3 wpC = vWorld;\n" +
            "float topFaceC = b43ss(0.5, 0.85, vNormalW.y);\n" +
            "vec2 qC = mix(vec2(wpC.x + wpC.z, wpC.y), wpC.xz, topFaceC);\n" +
            "vec2 gxC = vec2(dFdx(qC.x), dFdx(qC.y)), gyC = vec2(dFdy(qC.x), dFdy(qC.y));\n" +
            "float grainPxC = min(length(gxC), length(gyC));\n" +
            "vec4 c75 = mix(vec4(0.5), tableNoiseFiltered(uNoise, qC * 75.0, gxC * 75.0, gyC * 75.0), b43ss(3.0 / 75.0, 1.5 / 75.0, grainPxC));\n" +
            "vec4 c190 = mix(vec4(0.5), tableNoiseFiltered(uNoise, qC * 190.0, gxC * 190.0, gyC * 190.0), b43ss(3.0 / 190.0, 1.5 / 190.0, grainPxC));\n" +
            "float speckleC = (c75.x - 0.5) * 0.5 + (c190.x - 0.5) * 0.45 - (b43ss(0.7, 0.9, c75.y) - 0.05) * 0.35;\n" +
            "float stoneIdC = tableCell(uNoise, floor(wpC.xz / 1.5)).x - 0.5;\n" +
            "vec3 stoneC = b43Hex(0x7d7c79u) * (speckleC + stoneIdC * 0.2 + (tableNoise(uNoise, wpC.xz * 0.7).x - 0.5) * 0.24 + 1.0);\n" +
            "float jointsC = max(gridLine(wpC.x, 1.5, 0.005), gridLine(wpC.z, 1.5, 0.005));\n" +
            "float scuffsC = b43ss(0.55, 0.8, tableNoise(uNoise, vec2(qC.x * 0.9, wpC.y * 14.0)).z) * 0.45 * (1.0 - topFaceC);\n" +
            "float wfC = b43WetFilm(uRoadWetness);\n" +
            "vec3 albC = mix(stoneC * 0.7, stoneC, topFaceC) * (1.0 - scuffsC) * (1.0 - jointsC * 0.45) * mix(1.0, 0.65, wfC);\n" +
            "float pxC = length(fwidth(wpC));\n" +
            "float hC = (tableNoiseFine(uNoise, wpC.xz * 11.0).x - 0.5) * 0.0022 * b43ss(0.05, 0.01, pxC) * float(pxC < 0.05);\n" +
            "nycWriteGb(albC, bumpNormal(hC, vViewPos, normalize(vNormalV)), mix(0.72, 0.42, wfC), b43WaterMirror(wpC) * wfC * topFaceC * 0.6, vec3(0.0), 1.0);\n";

        public static const LAWN_LIB:String =
            "uniform float uMeadow;\n";

        public static const LAWN_BODY:String =
            "vec2 pL = vWorld.xz, gxL = dFdx(pL), gyL = dFdy(pL);\n" +
            "vec4 turfL = b43GrassBlades(pL, gxL, gyL);\n" +
            "vec3 albL = b43GrassColor(pL, turfL, uMeadow, length(fwidth(pL)));\n" +
            "float pxL = length(fwidth(pL));\n" +
            "float hL = turfL.y * 0.012 * b43ss(0.05, 0.008, pxL);\n" +
            "nycWriteGb(albL, bumpNormal(hL, vViewPos, normalize(vNormalV)), 0.86, 0.0, vec3(0.0), 1.0);\n";

        public static const PARK_PATH_LIB:String =
            "uniform vec3 uPathBase;\n";

        public static const PARK_PATH_BODY:String =
            "vec2 pPP = vWorld.xz, gxPP = dFdx(pPP), gyPP = dFdy(pPP);\n" +
            "vec3 albPP = b43ParkAsphalt(uPathBase, pPP, gxPP, gyPP, abs(gxPP) + abs(gyPP));\n" +
            "nycWriteGb(albPP, normalize(vNormalV), 0.88, 0.0, vec3(0.0), 1.0);\n";

        public static const PARK_GROUND_BODY:String =
            "vec2 pG = vWorld.xz, gxG = dFdx(pG), gyG = dFdy(pG), footG = abs(gxG) + abs(gyG);\n" +
            "float widthG = max(footG.x, footG.y), nearG = b43ss(0.05, 0.008, widthG);\n" +
            "vec4 raggedG = tableNoise(uNoise, pG * 2.3);\n" +
            "vec2 uvPark = vec2(0.8211287752879282 + 0.0009647853352629335 * pG.x, 1.3384952995647674 + 0.000243486729973282 * pG.y);\n" +
            "vec2 gxuP = vec2(gxG.x * 0.000964785335, gxG.y * 0.00024348673), gyuP = vec2(gyG.x * 0.000964785335, gyG.y * 0.00024348673);\n" +
            "vec4 aG = (textureGrad(uParkA, uvPark, gxuP, gyuP) - 0.5) * 6.0, bG = (textureGrad(uParkB, uvPark, gxuP, gyuP) - 0.5) * 6.0;\n" +
"float inSdfG = float(uvPark.x > 0.002 && uvPark.x < 0.998 && uvPark.y > 0.002 && uvPark.y < 0.998);\n" +
            "float blurG = min(widthG, 2.4);\n" +
            "float roadG = b43ss(-0.5, 0.5, (aG.x + (raggedG.x - 0.5) * 0.05) / max(blurG, 0.04)) * inSdfG;\n" +
            "float pathG = b43ss(-0.5, 0.5, (aG.y + (raggedG.x - 0.5) * 0.12) / max(blurG, 0.04)) * inSdfG;\n" +
            "float dirtG = b43ss(-0.5, 0.5, (aG.z + (raggedG.x - 0.5) * 0.7) / max(blurG, 0.5)) * inSdfG;\n" +
            "float rockG = b43ss(-0.5, 0.5, (aG.w + (raggedG.x - 0.5) * 0.9) / max(blurG, 0.12)) * inSdfG;\n" +
            "float plazaG = b43ss(-0.5, 0.5, bG.x / max(blurG, 0.04)) * inSdfG;\n" +
            "float meadowG = b43ss(-0.5, 0.5, (bG.y + (raggedG.x - 0.5) * 0.8) / max(blurG, 1.2)) * inSdfG;\n" +
            "float woodG = b43ss(-0.5, 0.5, (bG.z + (raggedG.x - 0.5) * 2.5) / max(blurG, 1.5)) * inSdfG;\n" +
            "float courtG = b43ss(-0.5, 0.5, bG.w / max(blurG, 0.05)) * inSdfG;\n" +
            "float asphaltG = max(roadG, pathG), pavedG = max(asphaltG, max(plazaG, courtG));\n" +
            "vec4 turfG = b43GrassBlades(pG, gxG, gyG);\n" +
            "vec3 colG = b43GrassColor(pG, turfG, meadowG, widthG);\n" +
            "float reliefG = turfG.y * 0.012 * nearG;\n" +
            "vec4 leavesG = tableNoiseFiltered(uNoise, pG * 17.0, gxG * 17.0, gyG * 17.0);\n" +
            "vec4 patchG = tableNoise(uNoise, pG * 0.21 + 43.0);\n" +
            "vec3 litterG = mix(b43Hex(0x37301fu), b43Hex(0x62553au), leavesG.x * 0.6 + patchG.x * 0.4) * (leavesG.y * 0.5 + 0.72);\n" +
            "vec3 greenG = b43Hex(0x2d3d1bu) * (turfG.x * 1.2 + 0.45);\n" +
            "colG = mix(colG, mix(litterG, greenG, smoothstep(0.42, 0.62, patchG.y * 0.7 + leavesG.z * 0.3)), woodG);\n" +
            "vec4 gritG = tableNoiseFiltered(uNoise, pG * 23.0, gxG * 23.0, gyG * 23.0), dampG = tableNoise(uNoise, pG * 0.4 + 9.0);\n" +
            "colG = mix(colG, mix(b43Hex(0x6f5b41u), b43Hex(0x9a8362u), dampG.x * 0.7 + gritG.x * 0.3) * (gritG.y * 0.3 + 0.85), dirtG);\n" +
            "reliefG = mix(reliefG, gritG.x * 0.004 * nearG, dirtG);\n" +
            "vec2 qG = vec2(pG.x * 0.8 + pG.y * 0.6, pG.y * 0.8 - pG.x * 0.6);\n" +
            "vec2 qxG = vec2(gxG.x * 0.8 + gxG.y * 0.6, gxG.y * 0.8 - gxG.x * 0.6), qyG = vec2(gyG.x * 0.8 + gyG.y * 0.6, gyG.y * 0.8 - gyG.x * 0.6);\n" +
            "vec4 folG = tableNoiseFiltered(uNoise, qG * vec2(0.7, 6.0), qxG * vec2(0.7, 6.0), qyG * vec2(0.7, 6.0));\n" +
            "vec4 grainG = tableNoiseFiltered(uNoise, qG * 21.0, qxG * 21.0, qyG * 21.0), stainG = tableNoise(uNoise, pG * 0.37 + 5.0);\n" +
            "vec3 stoneG = mix(b43Hex(0x4b4b4au), b43Hex(0x8a877fu), folG.x * 0.45 + stainG.x * 0.35 + grainG.x * 0.2);\n" +
            "stoneG = mix(stoneG, b43Hex(0x5c6143u), b43ss(0.62, 0.85, stainG.y * 0.7 + grainG.y * 0.3) * 0.5) * (grainG.z * 0.3 + 0.85);\n" +
            "colG = mix(colG, stoneG, rockG);\n" +
            "reliefG = mix(reliefG, (folG.x * 0.05 + grainG.x * 0.006) * b43ss(0.12, 0.02, widthG), rockG);\n" +
            "colG = mix(colG, b43ParkAsphalt(mix(b43Hex(0x77736bu), b43Hex(0x4b4c4eu), roadG / max(asphaltG, 0.001)), pG, gxG, gyG, footG), asphaltG);\n" +
            "reliefG *= (1.0 - asphaltG);\n" +
            "vec4 broadG4 = tableNoise(uNoise, pG * 0.35); float broadG2 = broadG4.x;\n" +
            "float rowG = floor(pG.y / 0.6);\n" +
            "vec2 slabG = vec2(pG.x / 0.6 + mod(rowG, 2.0) * 0.5, pG.y / 0.6);\n" +
            "float jointG = max(filteredPulse(fract(slabG.x), 0.0, 0.02, footG.x / 0.6), filteredPulse(fract(slabG.y), 0.0, 0.02, footG.y / 0.6));\n" +
            "float toneG = (tableCell(uNoise, floor(slabG)).x - 0.5) * b43ss(0.5, 0.15, widthG) + 0.5;\n" +
            "vec3 brickG = mix(b43Hex(0x77736au), b43Hex(0x928d82u), toneG) * (broadG2 * 0.2 + 0.9) * (1.0 - jointG * 0.45);\n" +
            "vec3 surfG = mix(b43Hex(0x5f5a52u), b43Hex(0x6e4a3bu), b43ss(0.35, 0.65, tableNoise(uNoise, pG * 0.02).x)) * (broadG4.y * 0.2 + 0.9);\n" +
            "float overG = max(plazaG, courtG) * (1.0 - asphaltG);\n" +
            "colG = mix(colG, mix(surfG, brickG, plazaG / max(max(plazaG, courtG), 0.001)), overG);\n" +
            "reliefG *= (1.0 - overG);\n" +
            "nycWriteGb(colG, bumpNormal(reliefG, vViewPos, normalize(vNormalV)), 0.87, 0.0, vec3(0.0), 1.0);\n";

        public static const STOREFRONT_LIB:String =
            "#ifndef NYC_B43_STOREFRONT\n" +
            "#define NYC_B43_STOREFRONT\n" +
            "uniform sampler2D uShopAtlas;\n" +
            "uniform sampler2D uShopLabel;\n" +
            "in vec4 vShopWall;\n" +
            "flat in vec4 vShop;\n" +
            "vec3 b43Pick4c(float t, vec3 a, vec3 b, vec3 c, vec3 d) {\n" +
            "  vec3 r = a; r = mix(r, b, step(0.25, t)); r = mix(r, c, step(0.5, t)); r = mix(r, d, step(0.75, t)); return r;\n" +
            "}\n" +
            "vec3 b43Pick5c(float t, vec3 a, vec3 b, vec3 c, vec3 d, vec3 e) {\n" +
            "  vec3 r = a; r = mix(r, b, step(0.2, t)); r = mix(r, c, step(0.4, t)); r = mix(r, d, step(0.6, t)); r = mix(r, e, step(0.8, t)); return r;\n" +
            "}\n" +
            "vec3 b43Pick6c(float t, vec3 a, vec3 b, vec3 c, vec3 d, vec3 e, vec3 f) {\n" +
            "  vec3 r = a; r = mix(r, b, step(1.0/6.0, t)); r = mix(r, c, step(2.0/6.0, t));\n" +
            "  r = mix(r, d, step(3.0/6.0, t)); r = mix(r, e, step(4.0/6.0, t)); r = mix(r, f, step(5.0/6.0, t)); return r;\n" +
            "}\n" +
            "float b43Pick4f(float t, float a, float b, float c, float d) {\n" +
            "  float r = a; r = mix(r, b, step(0.25, t)); r = mix(r, c, step(0.5, t)); r = mix(r, d, step(0.75, t)); return r;\n" +
            "}\n" +
            "float b43Pick6f(float t, float a, float b, float c, float d, float e, float f) {\n" +
            "  float r = a; r = mix(r, b, step(1.0/6.0, t)); r = mix(r, c, step(2.0/6.0, t));\n" +
            "  r = mix(r, d, step(3.0/6.0, t)); r = mix(r, e, step(4.0/6.0, t)); r = mix(r, f, step(5.0/6.0, t)); return r;\n" +
            "}\n" +
            "vec3 b43FrameCol(float t, vec3 paint) {\n" +
            "  vec3 r = b43Hex(0xa3a7a9u); r = mix(r, b43Hex(0xa3a7a9u), step(1.0/6.0, t));\n" +
            "  r = mix(r, b43Hex(0x3b3027u), step(2.0/6.0, t)); r = mix(r, b43Hex(0x1b1d1fu), step(3.0/6.0, t));\n" +
            "  r = mix(r, paint, step(4.0/6.0, t)); r = mix(r, paint, step(5.0/6.0, t)); return r;\n" +
            "}\n" +
            "vec3 b43BaseCol(float t, vec3 frameColor) {\n" +
            "  vec3 r = b43Hex(0x1d1e21u); r = mix(r, b43Hex(0x6f6c67u), step(0.25, t));\n" +
            "  r = mix(r, frameColor * 0.85, step(0.5, t)); r = mix(r, b43Hex(0xc6bfadu), step(0.75, t)); return r;\n" +
            "}\n" +
            "vec2 b43At(float x, float y, vec2 slope, float depth) { return vec2(x, y) + slope * depth; }\n" +
            "float b43Bars(float pX, float fwX, float from, float to, float size, float halfW) {\n" +
            "  float pitch = (to - from) / max(floor((to - from) / size + 0.5), 1.0);\n" +
            "  float bar = halfW / pitch;\n" +
            "  return filteredPulse(fract((pX - from) / pitch + 0.5), 0.5 - bar, 0.5 + bar, fwX / pitch);\n" +
            "}\n" +
            "// 40-slice DataArrayTexture flattened to an 8x5 2D atlas (cells 512x256 at L0,\n" +
            "// per-slice exact mip chain L=0..8). Manual sRGB decode of .rgb (flipY=false layout).\n" +
            "vec4 b43Picture(sampler2D atlasTex, float layer, float u, float v, float sizeW, float sizeH, float texels, vec2 w) {\n" +
            "  float lod = clamp(0.5 * log2(max((w.x * (512.0 / sizeW)) * (w.y * (texels / sizeH)), 1e-6)), 0.0, 8.0);\n" +
            "  float s = floor(layer);\n" +
            "  float col = mod(s, 8.0), row = floor(s / 8.0);\n" +
            "  float lc = min(8.0, ceil(lod));\n" +
            "  float cw = max(2.0, 512.0 / exp2(lc)), ch = max(1.0, 256.0 / exp2(lc));\n" +
            "  float uF = clamp(fract(u / sizeW), 0.5 / cw, 1.0 - 0.5 / cw);\n" +
            "  float vF = clamp(clamp(v, 0.0, 1.0), 0.5 / ch, 1.0 - 0.5 / ch);\n" +
            "  vec2 uv = (vec2(col, row) + vec2(uF, vF)) * vec2(0.125, 0.2);\n" +
            "  vec4 t = textureLod(atlasTex, uv, lod);\n" +
            "  return vec4(b43SrgbToLin(t.rgb), t.a);\n" +
            "}\n" +
                        "void b43Storefront(vec4 wall, vec4 shop, float y, vec2 fw, vec3 nrmW, out vec3 outCol, out vec3 outEm, out vec3 outFin) {\n" +
            "  float x = wall.x, width = wall.y, top = wall.z;\n" +
            "  float mask = step(2.4, width);\n" +
            "  outCol = vec3(0.07, 0.068, 0.064); outEm = vec3(0.0); outFin = vec3(0.55, 0.0, 0.0);\n" +
            "  if (mask > 0.001) {\n" +
            "    vec2 id = vec2(shop.x, 0.0);\n" +
            "    float lit = shop.z;\n" +
            "    vec4 rc = roomCell(id + vec2(3.0, 17.0));\n" +
            "    float choice = rc.x, style = rc.y, signPick = rc.z, gatePick = rc.w;\n" +
            "    float night = b43ShopNight(uInteriorGlow);\n" +
            "    vec3 ray = vWorld - uCamPos;\n" +
            "    vec3 n = normalize(nrmW);\n" +
            "    float inward = max(abs(dot(ray, n)), 0.1);\n" +
            "    vec2 slope = vec2(dot(ray, vec3(n.z, 0.0, -n.x)), ray.y) / inward;\n" +
            "    vec2 steep = max(abs(slope), vec2(0.001));\n" +
            "    float right = step(0.0, slope.x), up = step(0.0, slope.y);\n" +
            "    vec2 p = b43At(x, y, slope, 0.16);\n" +
            "    float x0 = 0.2, x1 = width - 0.2;\n" +
            "    float behind = b43Band(x, x0, x1, fw.x) * b43Band(y, -9.0, 2.9, fw.y);\n" +
            "    float front = behind * b43Band(p.x, x0, x1, fw.x) * b43Band(p.y, -9.0, 2.9, fw.y);\n" +
            "    float doorRight = step(0.5, choice);\n" +
            "    float doorX = mix(x0, x1 - 1.3, doorRight);\n" +
            "    float spanA = mix(doorX + 1.3, x0, doorRight), spanB = mix(x1, doorX, doorRight);\n" +
            "    float inEntry = b43Band(p.x, doorX, doorX + 1.3, fw.x) * b43Band(p.y, -9.0, 2.5, fw.y) * front;\n" +
            "    float inDisplay = b43Band(p.x, spanA, spanB, fw.x) * front;\n" +
            "    float display = b43Band(p.x, spanA + 0.05, spanB - 0.05, fw.x) * b43Band(p.y, 0.6, 2.46, fw.y) * front * (1.0 - b43Bars(p.x, fw.x, spanA, spanB, 2.1, 0.026));\n" +
            "    float transom = b43Band(p.x, x0 + 0.04, x1 - 0.04, fw.x) * b43Band(p.y, 2.55, 2.85, fw.y) * front * (1.0 - b43Bars(p.x, fw.x, x0, x1, 1.25, 0.02));\n" +
            "    float bulkhead = inDisplay * b43Band(p.y, -9.0, 0.56, fw.y);\n" +
            "    float dark = 1.0 - lit, vacant = dark * step(gatePick, 0.25);\n" +
            "    float closeAt = mix(0.55, 1.35, fract(gatePick * 7.31));\n" +
            "    float lowered = max(vacant, dark * b43ss(closeAt - 0.06, closeAt + 0.06, uInteriorGlow));\n" +
            "    float gateBottom = mix(2.9, 0.22, lowered);\n" +
            "    float gate = front * b43Band(p.y, gateBottom, 9.0, fw.y);\n" +
            "    float basePick = fract(style * 13.7);\n" +
            "    vec3 light = mix(b43Hex(0xffe0b8u), b43Hex(0xe9f1f2u), step(0.5, fract(choice * 11.3)));\n" +
            "    vec3 surface = vec3(0.0), emission = vec3(0.0), finish = vec3(0.4, 0.0, 0.0);\n" +
            "    float entryGlass = 0.0;\n" +
            "    float panes = max(display, transom) * (1.0 - gate);\n" +
            "    if (panes < 1.0) {\n" +
            "      vec3 paint = b43Pick4c(fract(style * 7.7), b43Hex(0x24432fu), b43Hex(0x5c1f1du), b43Hex(0x1f2c46u), b43Hex(0xcfc6aeu));\n" +
            "      vec3 frameColor = b43FrameCol(style, paint);\n" +
            "      float frameRough = b43Pick6f(style, 0.34, 0.34, 0.38, 0.42, 0.56, 0.56);\n" +
            "      float frameMetal = b43Pick6f(style, 0.85, 0.85, 0.75, 0.55, 0.0, 0.0);\n" +
            "      vec3 base = b43BaseCol(basePick, frameColor);\n" +
            "      surface = frameColor; finish = vec3(frameRough, frameMetal, 0.0);\n" +
            "      if (inEntry > 0.001) {\n" +
            "        float deep = mix(0.05, 0.95, step(0.35, fract(choice * 5.7)));\n" +
            "        vec2 o = vec2(p.x - doorX, p.y);\n" +
            "        float toSide = mix(o.x, 1.3 - o.x, right) / steep.x;\n" +
            "        float toFlat = max(mix(o.y - 0.22, 2.5 - o.y, up), 0.0) / steep.y;\n" +
            "        float z = min(min(toSide, toFlat), deep);\n" +
            "        vec2 e = o + slope * z;\n" +
            "        float leaf = b43Band(e.x, 0.12, 1.18, fw.x) * b43Band(e.y, 0.24, 2.36, fw.y);\n" +
            "        if (z >= deep) {\n" +
            "          float handle = b43Band(e.x, 1.0, 1.04, fw.x) * b43Band(e.y, 0.95, 1.45, fw.y);\n" +
            "          float kickplate = leaf * b43Band(e.y, 0.24, 0.44, fw.y);\n" +
            "          float pane = b43Band(e.x, 0.21, 1.09, fw.x) * b43Band(e.y, 0.48, 2.27, fw.y) * (1.0 - handle);\n" +
            "          entryGlass = max(pane, b43Band(e.x, 0.12, 1.18, fw.x) * b43Band(e.y, 2.41, 2.47, fw.y));\n" +
            "          surface = mix(mix(frameColor * 0.6, frameColor, leaf), b43Hex(0x9a9c98u), max(handle, kickplate));\n" +
            "        } else if (toSide < toFlat) {\n" +
            "          entryGlass = b43Band(z, 0.06, deep - 0.05, fw.x) * b43Band(e.y, 0.6, 2.44, fw.y);\n" +
            "          surface = mix(frameColor * 0.7, base * 0.7, b43Band(e.y, -9.0, 0.56, fw.y));\n" +
            "        } else if (up > 0.5) {\n" +
            "          float spot = length(vec2(e.x - 0.65, z - 0.45));\n" +
            "          surface = vec3(0.42);\n" +
            "          emission = b43Hex(0xffdfb0u) * (b43ss(0.1, 0.07, spot) * 2.0 + 0.12) * lit * night;\n" +
            "        } else {\n" +
            "          float mosaic = max(filteredPulse(fract(e.x / 0.16), 0.0, 0.06, fw.x / 0.16), filteredPulse(fract(z / 0.16), 0.0, 0.06, (fw.y / steep.y) / 0.16));\n" +
            "          surface = mix(b43Hex(0x55524cu), b43Hex(0x2c2a28u), mosaic);\n" +
            "          finish = vec3(0.6, 0.0, 0.0);\n" +
            "        }\n" +
            "        entryGlass *= inEntry;\n" +
            "        surface = mix(surface, surface * 0.45, (z / deep) * step(0.5, deep));\n" +
            "      }\n" +
            "      if (bulkhead > 0.001) {\n" +
            "        float fine = 1.0 - b43ss(0.004, 0.015, max(fw.x, fw.y));\n" +
            "        float speckle = (noise2D(uNoise, p * 70.0) - 0.5) * fine * step(basePick, 0.5);\n" +
            "        float size = mix(0.9, 0.15, step(0.75, basePick));\n" +
            "        float joints = max(filteredPulse(fract(p.x / size), 0.0, 0.008 / size, fw.x / size), filteredPulse(fract(p.y / mix(2.0, 0.15, step(0.75, basePick))), 0.0, 0.008 / mix(2.0, 0.15, step(0.75, basePick)), fw.y / mix(2.0, 0.15, step(0.75, basePick))));\n" +
            "        float splash = b43ss(0.5, 0.2, p.y) * (noise2D(uNoise, vec2(p.x * 2.3, p.y * 1.1) + id) * 0.5 + 0.12);\n" +
            "        vec3 panel = mix(mix(base * (speckle * 0.7 + 1.0), base * 0.45 + 0.03, joints), b43Hex(0x57524au), splash);\n" +
            "        surface = mix(surface, panel, bulkhead);\n" +
            "        float bRough = b43Pick4f(basePick, 0.16, 0.3, frameRough, 0.32) + splash * 0.4;\n" +
            "        float bMetal = b43Pick4f(basePick, 0.02, 0.02, frameMetal, 0.02);\n" +
            "        finish = mix(finish, vec3(bRough, bMetal, 0.0), bulkhead);\n" +
            "      }\n" +
            "      surface *= mix(0.5, 1.0 - b43ss(2.35, 2.9, p.y) * 0.45, front);\n" +
            "      if (gate > 0.001) {\n" +
            "        float slats = filteredPulse(fract((p.y - gateBottom) / 0.095), 0.0, 0.2, fw.y / 0.095);\n" +
            "        float gateFinish = fract(gatePick * 3.3);\n" +
            "        vec3 steel = b43Pick6c(gateFinish, b43Hex(0x8b8e8du), b43Hex(0x8b8e8du), b43Hex(0x74777au), b43Hex(0x2f4a3au), b43Hex(0x6e2a24u), b43Hex(0x2c3f5cu));\n" +
            "        float rise = p.y - gateBottom;\n" +
            "        float grime = b43ss(1.2, 0.0, rise) * 0.3 + noise2D(uNoise, vec2(p.x * 0.8, p.y * 3.0) + id) * 0.15;\n" +
            "        vec3 ribbed = mix(steel, steel * 0.55, slats) * (1.0 - grime);\n" +
            "        float wallM = b43Band(p.y, 0.45, 2.3, fw.y) * b43Band(p.x, 0.3, width - 0.3, fw.x);\n" +
            "        vec2 whereP = p + id * 17.0;\n" +
            "        float patchArea = b43ss(0.5, 0.58, noise2D(uNoise, whereP * vec2(0.9, 1.6))) * b43Band(p.y, 0.8, 2.0, fw.y);\n" +
            "        float scribble = noise2D(uNoise, whereP * vec2(4.5, 7.5));\n" +
            "        float tag = (1.0 - b43ss(0.03, 0.055, abs(scribble - 0.5))) * patchArea * step(0.3, fract(gatePick * 11.7)) * (1.0 - b43ss(0.01, 0.03, max(fw.x, fw.y)));\n" +
            "        float blob = noise2D(uNoise, whereP * vec2(0.9, 1.5) + 5.3);\n" +
            "        float piece = step(0.67, fract(gatePick * 5.9));\n" +
            "        float fillB = b43ss(0.62, 0.65, blob) * piece;\n" +
            "        float outline = max(b43ss(0.57, 0.6, blob) * piece - fillB, 0.0);\n" +
            "        vec3 tagCol = b43Pick5c(fract(gatePick * 31.7), b43Hex(0x111111u), b43Hex(0x111111u), b43Hex(0xeeeeeeu), b43Hex(0x2a62c9u), b43Hex(0xc22a2au));\n" +
            "        vec3 pieceCol = b43Pick5c(fract(gatePick * 23.1), b43Hex(0xe0478fu), b43Hex(0x3fa7e0u), b43Hex(0xf2c230u), b43Hex(0x5bc85bu), b43Hex(0xeeeeeeu));\n" +
            "        vec3 painted = mix(mix(mix(ribbed, pieceCol, fillB * wallM), b43Hex(0x121212u), outline * wallM), tagCol, tag * wallM);\n" +
            "        surface = mix(surface, mix(painted, b43Hex(0x3a3c3du), b43Band(rise, 0.0, 0.07, fw.y)), gate);\n" +
            "        finish = mix(finish, vec3(0.48, mix(0.6, 0.1, step(0.5, gateFinish)), slats * (-0.008)), gate);\n" +
            "      }\n" +
            "      if (behind < 1.0) {\n" +
            "        float signTop = top - 0.08;\n" +
            "        float signPanel = b43Band(x, 0.08, width - 0.08, fw.x) * b43Band(y, 3.0, signTop, fw.y);\n" +
            "        vec3 signBg = b43Pick6c(signPick, b43Hex(0x121314u), b43Hex(0x173a2au), b43Hex(0x7c1518u), b43Hex(0x15274bu), b43Hex(0xe4dac2u), b43Hex(0x2a2a2eu));\n" +
            "        float lightSign = step(4.0 / 6.0, signPick) * (1.0 - step(5.0 / 6.0, signPick));\n" +
            "        float inkPick = step(0.5, fract(signPick * 13.1));\n" +
            "        vec3 ink = mix(mix(b43Hex(0xd8b25cu), b43Hex(0xf2efe6u), inkPick), mix(b43Hex(0x1b1b1bu), b43Hex(0x9c1c1cu), inkPick), lightSign);\n" +
            "        float glows = lit * step(0.35, fract(signPick * 5.3)) * night;\n" +
            "        float lettered = 1.0 - shop.w;\n" +
            "        float border = signPanel * step(0.5, fract(signPick * 3.7)) * lettered * (1.0 - b43Band(x, 0.13, width - 0.13, fw.x) * b43Band(y, 3.045, signTop - 0.045, fw.y));\n" +
            "        float textW = max(min(min(signTop - 3.05, 0.7) * 8.0, width * 0.9), 0.05);\n" +
            "        float textH = textW / 8.0;\n" +
            "        vec2 signUV = vec2((x - width * 0.5) / textW + 0.5, (y - (signTop + 3.0) * 0.5) / textH + 0.5);\n" +
            "        float signLod = log2(max(max(fw.x * 640.0 / textW, fw.y * 80.0 / textH), 1e-5));\n" +
            "        float signMask = b43Band(signUV.x, 0.0, 1.0, fw.x / textW) * b43Band(signUV.y, 0.0, 1.0, fw.y / textH) * (1.0 - b43ss(4.0, 6.0, signLod)) * lettered;\n" +
            "        float signInk = 0.0;\n" +
            "        if (signMask > 0.001) {\n" +
            "          float row = floor(shop.y * 32.0);\n" +
            "          signInk = b43LabelA(uShopLabel, row, signUV.x, 1.0 - signUV.y, clamp(signLod, 0.0, 5.0)) * signMask;\n" +
            "        }\n" +
            "        float weather = (noise2D(uNoise, vec2(x * 1.3, y * 0.5) + id) - 0.5) * 0.22 + 1.0;\n" +
            "        float hood = b43Band(y, 2.9, 3.0, fw.y);\n" +
            "        vec3 signFace = mix(signBg * weather, ink, max(signInk, border));\n" +
            "        vec3 face = mix(mix(frameColor * weather, mix(frameColor, b43Hex(0x7d8082u), 0.6), hood), signFace, signPanel);\n" +
            "        surface = mix(face, surface, behind);\n" +
            "        finish = mix(vec3(mix(frameRough, 0.5, signPanel), mix(frameMetal, 0.05, signPanel), hood * 0.012 + signInk * 0.006), finish, behind);\n" +
            "        emission = mix(mix(ink * signInk * 1.6, signBg * (1.0 - signInk) * signPanel * 0.8, lightSign) * glows, emission, behind);\n" +
            "      }\n" +
            "    }\n" +
            "    float seen = clamp(max(panes, entryGlass * (1.0 - gate)), 0.0, 1.0);\n" +
            "    outCol = surface; outEm = emission; outFin = finish;\n" +
            "    if (seen > 0.001) {\n" +
            "      float trade = mod(floor(shop.y * 32.0), 16.0);\n" +
            "      float depth = mix(4.2, 6.4, fract(choice * 3.3));\n" +
            "      float toSide = mix(x, width - x, right) / steep.x;\n" +
            "      float toFlat = max(mix(y - 0.22, 3.15 - y, up), 0.0) / steep.y;\n" +
            "      float z = min(min(toSide, toFlat), depth);\n" +
            "      vec2 hit = b43At(x, y, slope, z);\n" +
            "      vec2 farF = fw * (1.0 + z / inward);\n" +
            "      vec3 room = vec3(0.0);\n" +
            "      if (toFlat < min(toSide, depth)) {\n" +
            "        float across = farF.y / steep.y;\n" +
            "        float lamps = filteredPulse(fract(hit.x / 2.1), 0.0, 0.5, farF.x / 2.1) * filteredPulse(fract(z / 1.7), 0.0, 0.16, across / 1.7);\n" +
            "        float a = filteredPulse(fract(hit.x / 0.8), 0.0, 0.5, farF.x / 0.8), b = filteredPulse(fract(z / 0.8), 0.0, 0.5, across / 0.8);\n" +
            "        vec3 checker = mix(b43Hex(0xb9b4a6u), b43Hex(0x4a4c4cu), (a + b - a * b * 2.0) * step(0.5, basePick));\n" +
            "        vec3 planks = mix(b43Hex(0x7a5536u), b43Hex(0x3d2918u), max(filteredPulse(fract(hit.x / 0.14), 0.0, 0.07, farF.x / 0.14), filteredPulse(fract(z / 1.9), 0.0, 0.01, across / 1.9)));\n" +
            "        room = mix(mix(checker, planks, step(0.5, fract(style * 5.1))) * 0.7, mix(b43Hex(0xbab7aeu), vec3(4.0), lamps), up);\n" +
            "      } else {\n" +
            "        float side = step(toSide, depth);\n" +
            "        float u = mix(hit.x, z, side), v = clamp((3.15 - hit.y) / (3.15 - 0.22), 0.0, 1.0);\n" +
            "        vec4 wp = b43Picture(uShopAtlas, trade + 0.0, u, v, 5.3333333, 3.2, 256.0, vec2(mix(farF.x, farF.x / max(steep.x, 0.1), side), farF.y));\n" +
            "        room = wp.rgb * mix(1.0, 0.8, side);\n" +
            "      }\n" +
            "      room *= mix(1.1, 0.62, z / depth);\n" +
            "      if (z > 2.1) {\n" +
            "        vec2 sP = b43At(x, y, slope, 2.1);\n" +
            "        float v = (clamp((0.22 + 2.0 - sP.y) / 2.0, 0.02, 0.98) + mod(trade, 2.0)) * 0.5;\n" +
            "        float u = sP.x - max(width - 5.3333333, 0.0) * fract(choice * 17.9);\n" +
            "        vec4 lay = b43Picture(uShopAtlas, floor(trade * 0.5) + 32.0, u, v, 5.3333333, 2.0, 128.0, fw * (1.0 + 2.1 / inward));\n" +
            "        float share = b43Band(u, 0.0, 5.3333333, fw.x);\n" +
            "        room = room * (1.0 - lay.a * share) + lay.rgb * share;\n" +
            "      }\n" +
            "      vec2 dP = b43At(x, y, slope, 0.4);\n" +
            "      float shown = b43Band(dP.x, spanA + 0.02, spanB - 0.02, fw.x);\n" +
            "      if (shown > 0.001) {\n" +
            "        float v = clamp((0.55 + 2.0 - dP.y) / 2.0, 0.01, 0.99);\n" +
            "        float span = spanB - spanA, fit = mix(1.0, max(floor(span / 5.3333333 + 0.4), 1.0) * 5.3333333 / max(span, 0.001), step(4.2, span));\n" +
            "        vec4 lay = b43Picture(uShopAtlas, trade + 16.0, (dP.x - spanA) * fit, v, 5.3333333, 2.0, 256.0, fw * (1.0 + 0.4 / inward));\n" +
            "        room = room * (1.0 - lay.a * shown) + lay.rgb * shown;\n" +
            "      }\n" +
            "      float grazing = clamp(1.0 - inward / length(ray), 0.0, 1.0);\n" +
            "      float through = 0.9 - grazing * grazing * grazing * 0.72;\n" +
            "      float shine = b43ss(0.7, 1.0, max(max(room.r, room.g), room.b)) * 1.2 + 1.0;\n" +
            "      vec3 interior = room * light * through;\n" +
            "      vec3 glow = interior * shine * (lit * 0.62 + 0.012) * max(uInteriorGlow, 0.62);\n" +
            "      float dust = b43ss(0.95, 0.55, p.y) * 0.14;\n" +
            "      outCol = mix(surface, interior * mix(0.16, 0.3, lit) + dust * 0.12, seen);\n" +
            "      outEm = mix(emission, glow, seen);\n" +
            "      outFin = mix(finish, vec3(dust + 0.06, 0.02, 0.0), seen);\n" +
            "    }\n" +
            "  }\n" +
            "}\n" +
            "#endif\n";

        public static const STOREFRONT_BODY:String =
            "vec2 fwSh = vec2(fwidth(vShopWall.x), fwidth(vWorld.y));\n" +
            "vec3 cSh, eSh, fSh;\n" +
            "b43Storefront(vShopWall, vShop, vWorld.y, fwSh, vWorldNormalRaw, cSh, eSh, fSh);\n" +
            "float dfSh = 1.0 - smoothstep(18.0, 140.0, length(vWorld - uCamPos));\n" +
            "nycWriteGb(cSh, bumpNormal(fSh.z * dfSh, vViewPos, normalize(vNormalV)), fSh.x, fSh.y, eSh, 1.0);\n";

        public static const AWNING_LIB:String =
            "flat in vec4 vAwnCol;\nflat in vec4 vAwnStyle;\nin float vAwnPart;\nuniform sampler2D uShopLabel;\n";

        public static const AWNING_BODY:String =
            "vec4 aColV = vAwnCol, stV = vAwnStyle;\n" +
            "float partA = vAwnPart, slopeA = step(partA, 0.5), valanceA = step(0.5, partA) * step(partA, 1.5);\n" +
            "float alongA = (0.5 - vUV.x) * stV.w;\n" +
            "float cellHA = mix(0.24, 0.6, slopeA), cellWA = min(cellHA * 8.0, stV.w * 0.92);\n" +
            "float v0A = mix(0.02, 0.24, slopeA), textVA = (vUV.y - v0A) / mix(0.96, 0.46, slopeA);\n" +
            "float textUA = alongA / max(cellWA, 0.01) + 0.5;\n" +
            "float insideA = step(0.0, textUA) * step(textUA, 1.0) * step(0.0, textVA) * step(textVA, 1.0);\n" +
            "float shownA = max(valanceA, slopeA * (1.0 - stV.y));\n" +
            "float lodA = clamp(log2(max(fwidth(alongA) * 640.0 / max(cellWA, 0.01), 1e-4)), 0.0, 5.0);\n" +
            "float letterA = b43LabelA(uShopLabel, stV.x, textUA, textVA, lodA) * insideA * shownA;\n" +
            "vec3 canvasCA = aColV.rgb;\n" +
            "vec3 inkA = b43InkOn(canvasCA);\n" +
            "float stripeA = stV.y * step(0.5, fract(vUV.x * stV.w / 0.6)) * (1.0 - valanceA);\n" +
            "vec3 canvasM = mix(canvasCA, b43Hex(0xece3cdu), stripeA);\n" +
            "float soiledA = 1.0 - b43ss(0.55, 1.0, vUV.y) * 0.14;\n" +
            "vec3 albA = mix(canvasM * soiledA, inkA, letterA);\n" +
            "vec3 emA = mix(canvasCA * 0.5, inkA * 1.1, letterA) * (stV.z * b43ShopNight(uInteriorGlow));\n" +
            "nycWriteGb(albA, normalize(vNormalV), 0.82, 0.0, emA, 1.0);\n";

        public static const BLADE_LIB:String =
            "flat in vec4 vBladeCol;\nflat in vec4 vBladeInfo;\nuniform sampler2D uBladeAtlas;\n";

        public static const BLADE_BODY:String =
            "float bFace = step(0.5, abs(vLocalNormal.z));\n" +
            "vec3 bSignC = vBladeCol.rgb;\n" +
            "float bRow = floor(vBladeInfo.x + 0.5), bLit = vBladeInfo.y;\n" +
            "float bLod = clamp(log2(max(max(fwidth(vUV.x) * 128.0, fwidth(vUV.y) * 192.0), 1e-4)), 0.0, 10.0);\n" +
            "float bLetters = textureLod(uBladeAtlas, vec2((bRow + clamp(vUV.x, 0.01, 0.99)) / 32.0, clamp(1.0 - vUV.y, 0.01, 0.99)), bLod).a;\n" +
            "vec3 bPrint = mix(bSignC, b43InkOn(bSignC), bLetters);\n" +
            "vec3 bAlb = mix(b43Hex(0x1a1b1du), bPrint, bFace);\n" +
            "vec3 bEm = bPrint * bFace * bLit * b43ShopNight(uInteriorGlow) * 0.9;\n" +
            "nycWriteGb(bAlb, normalize(vNormalV), 0.45, 0.1, bEm, 1.0);\n";

        // Forward unlit HDR LED screen shader. NycDeferred's getLinearForwardVariant
        // keeps it linear (it defines nycSrgbToLinear below, setting uN37SrgbIn=0),
        // applies aerial fog and hands HDR radiance to NycPost (bloom + tonemap).
        public static const LED_VS:String =
            "layout(location = 0) in vec3 aPos;\n" +
            "in vec3 aNormal;\nin vec2 aUV;\nin float aChannel;\n" +
            "uniform mat4 modelViewMatrix;\nuniform mat4 projectionMatrix;\n" +
            "out vec2 vUV;\nout vec3 vLedNV;\nout vec3 vLedVP;\nflat out float vChannel;\n" +
            "void main() {\n" +
            "  vUV = aUV; vChannel = aChannel;\n" +
            "  vLedNV = mat3(modelViewMatrix) * aNormal;\n" +
            "  vec4 mv = modelViewMatrix * vec4(aPos, 1.0);\n" +
            "  vLedVP = mv.xyz;\n" +
            "  gl_Position = projectionMatrix * mv;\n" +
            "}\n";

        public static const LED_FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "uniform sampler2D uAdSheet;\n" +
            "uniform float uNycTime;\n" +
            "uniform float uInteriorGlow;\n" +
            "in vec2 vUV;\nin vec3 vLedNV;\nin vec3 vLedVP;\nflat in float vChannel;\n" +
            "out vec4 fragColor;\n" +
            "float nycSrgbToLinear(float c) { return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4); }\n" +
            "vec3 b43LedHex(uint h) { return vec3(nycSrgbToLinear(float((h >> 16u) & 255u) / 255.0), nycSrgbToLinear(float((h >> 8u) & 255u) / 255.0), nycSrgbToLinear(float(h & 255u) / 255.0)); }\n" +
            "float b43LedSs(float e0, float e1, float x) { float d = e1 - e0; if (abs(d) < 1e-7) d = d < 0.0 ? -1e-7 : 1e-7; float t = clamp((x - e0) / d, 0.0, 1.0); return t * t * (3.0 - 2.0 * t); }\n" +
            "const float B43_TAU = 6.28318530718;\n" +
            "const float B43_PIX = 1.0 / 512.0;\n" +
            "float b43Hash(float n) { return fract(sin(n) * 43758.5453); }\n" +
            "float b43Hash2(vec2 p) { return b43Hash(dot(p, vec2(12.9898, 78.233))); }\n" +
            "vec2 b43Turn(vec2 p, float a) { return vec2(p.x * cos(a) - p.y * sin(a), p.x * sin(a) + p.y * cos(a)); }\n" +
            "float b43Saturate(float x) { return clamp(x, 0.0, 1.0); }\n" +
            "float b43EaseOut(float x) { return pow(1.0 - b43Saturate(x), 3.0); }\n" +
            "float b43Enter(float t, float from, float seconds) { return b43EaseOut((t - from) / seconds); }\n" +
            "float b43Fill(float d, float soft) { return b43LedSs(max(soft, 1e-6), -max(soft, 1e-6), d); }\n" +
            "float b43BoxDist(vec2 p, vec2 halfS, float radius) { vec2 q = abs(p) - halfS + radius; return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius; }\n" +
            "float b43BoxDist0(vec2 p, vec2 halfS) { return b43BoxDist(p, halfS, 0.0); }\n" +
            "float b43Segment(vec2 p, vec2 a, vec2 b) { vec2 pa = p - a, ba = b - a; return length(pa - ba * b43Saturate(dot(pa, ba) / dot(ba, ba))); }\n" +
            "float b43SpotNoise(vec2 p) {\n" +
            "  vec2 i = floor(p), f = fract(p); vec2 u = f * f * (3.0 - 2.0 * f);\n" +
            "  return mix(mix(b43Hash2(i), b43Hash2(i + vec2(1.0, 0.0)), u.x), mix(b43Hash2(i + vec2(0.0, 1.0)), b43Hash2(i + vec2(1.0, 1.0)), u.x), u.y);\n" +
            "}\n" +
            "float b43Fbm(vec2 p, int octaves) {\n" +
            "  float sum = 0.0, gain = 0.5; vec2 q = p;\n" +
            "  for (int i = 0; i < 5; i++) { if (i >= octaves) break; sum += b43SpotNoise(q) * gain; q = b43Turn(q, 0.6) * 2.03 + 17.3; gain *= 0.5; }\n" +
            "  return sum;\n" +
            "}\n" +
            "vec3 b43SPick3(float idx, uint a, uint b, uint c) { vec3 r = b43LedHex(a); r = mix(r, b43LedHex(b), step(0.5, idx)); r = mix(r, b43LedHex(c), step(1.5, idx)); return r; }\n" +
            "vec3 b43SPick4(float idx, uint a, uint b, uint c, uint d) { vec3 r = b43LedHex(a); r = mix(r, b43LedHex(b), step(0.5, idx)); r = mix(r, b43LedHex(c), step(1.5, idx)); r = mix(r, b43LedHex(d), step(2.5, idx)); return r; }\n" +
            "vec3 b43SPick5(float idx, uint a, uint b, uint c, uint d, uint e) { vec3 r = b43SPick4(idx, a, b, c, d); r = mix(r, b43LedHex(e), step(3.5, idx)); return r; }\n" +
            "vec3 b43SPick6(float idx, uint a, uint b, uint c, uint d, uint e, uint f) { vec3 r = b43SPick5(idx, a, b, c, d, e); r = mix(r, b43LedHex(f), step(4.5, idx)); return r; }\n" +
            "// Lockup rects on the 2048x2048 lettering sheet, exported from Chrome's 2D canvas.\n" +
            "vec4 b43LetterRect(int id) {\n" +
            "  if (id == 0) return vec4(8.0, 8.0, 457.0, 260.0);\n" +          // candy
            "  if (id == 1) return vec4(481.0, 8.0, 489.0, 240.0);\n" +        // perfume
            "  if (id == 2) return vec4(986.0, 8.0, 622.0, 240.0);\n" +        // hour
            "  if (id == 3) return vec4(8.0, 284.0, 746.0, 220.0);\n" +        // cola
            "  if (id == 4) return vec4(770.0, 284.0, 901.0, 220.0);\n" +      // move
            "  if (id == 5) return vec4(8.0, 520.0, 696.0, 190.0);\n" +        // airline
            "  if (id == 6) return vec4(720.0, 520.0, 517.0, 190.0);\n" +      // phone
            "  if (id == 7) return vec4(8.0, 726.0, 1168.0, 190.0);\n" +       // series
            "  if (id == 8) return vec4(1192.0, 726.0, 831.0, 170.0);\n" +     // gilded
            "  if (id == 9) return vec4(8.0, 932.0, 1030.0, 130.0);\n" +       // watch
            "  if (id == 10) return vec4(1054.0, 932.0, 275.0, 130.0);\n" +    // phoneClock
            "  if (id == 11) return vec4(8.0, 1078.0, 786.0, 130.0);\n" +      // quote0
            "  if (id == 12) return vec4(810.0, 1078.0, 786.0, 130.0);\n" +    // quote1
            "  if (id == 13) return vec4(8.0, 1224.0, 786.0, 130.0);\n" +      // quote2
            "  if (id == 14) return vec4(810.0, 1224.0, 607.0, 120.0);\n" +    // moveBrand
            "  if (id == 15) return vec4(1433.0, 1224.0, 552.0, 110.0);\n" +   // index
            "  if (id == 16) return vec4(8.0, 1370.0, 781.0, 92.0);\n" +       // airlineLine
            "  if (id == 17) return vec4(805.0, 1370.0, 494.0, 92.0);\n" +     // phoneLine
            "  if (id == 18) return vec4(1315.0, 1370.0, 450.0, 88.0);\n" +    // colaLine
            "  if (id == 19) return vec4(8.0, 1478.0, 872.0, 84.0);\n" +       // candyLine
            "  if (id == 20) return vec4(896.0, 1478.0, 877.0, 72.0);\n" +     // seriesLine
            "  if (id == 21) return vec4(8.0, 1578.0, 1121.0, 64.0);\n" +      // musicalLine
            "  if (id == 22) return vec4(8.0, 1658.0, 917.0, 60.0);\n" +       // watchLine
            "  return vec4(941.0, 1658.0, 781.0, 60.0);\n" +                  // perfumeLine (23)
            "}\n" +
            "float b43Letters(int id, vec2 p, vec2 center, float maxWidth, float maxHeight, float pixel) {\n" +
            "  vec4 rc = b43LetterRect(id);\n" +
            "  float w = rc.z, hPx = rc.w;\n" +
            "  float h = min(maxHeight, maxWidth * (hPx / w));\n" +
            "  vec2 q = (p - center) / vec2(h * (w / hPx), h) + 0.5;\n" +
            "  float inside = step(abs(q.x - 0.5), 0.5) * step(abs(q.y - 0.5), 0.5);\n" +
            "  vec2 uvT = vec2((q.x * w + rc.x) / 2048.0, ((1.0 - q.y) * hPx + rc.y) / 2048.0);\n" +
            "  float lod = clamp(log2(max(pixel / max(h, 1e-5) * hPx, 1e-4)), 0.0, 11.0);\n" +
            "  return textureLod(uAdSheet, uvT, lod).r * inside;\n" +
            "}\n" +
            
            "vec3 b43SpotCola(vec2 p, float aspect, float t, float wide, float px) {\n" +
            "  vec3 col = mix(b43LedHex(0xe3101fu), b43LedHex(0x5e0009u), b43LedSs(0.1, 1.05, length(p - vec2(aspect * (-0.2) * wide, 0.0))));\n" +
            "  for (int b = 0; b < 2; b++) {\n" +
            "    float size = b == 0 ? 7.0 : 13.0, speed = b == 0 ? 0.09 : 0.15, light = b == 0 ? 0.1 : 0.07;\n" +
            "    vec2 q = vec2(p.x, p.y - t * speed) * size; vec2 cell = floor(q);\n" +
            "    float r = b43Hash2(cell + size) * 0.26 + 0.08;\n" +
            "    float wobble = sin(t * 2.0 + b43Hash2(cell) * B43_TAU) * 0.08;\n" +
            "    vec2 d = fract(q) - 0.5 - vec2((b43Hash2(cell + 3.1) - 0.5) * 0.35 + wobble, 0.0);\n" +
            "    float rim = b43LedSs(r * 0.55, r, length(d)) * b43Fill(length(d) - r, size * B43_PIX);\n" +
            "    float glint = b43LedSs(r * 0.35, 0.0, length(d - vec2(r * (-0.4), r * 0.4)));\n" +
            "    col += vec3(1.0, 0.6, 0.5) * (rim * (light * 1.3) + glint * (light * 5.0));\n" +
            "  }\n" +
            "  float scale = mix(0.72, 1.0, wide);\n" +
            "  vec2 middle = vec2(aspect * (-0.26) * wide, mix(-0.1, -0.01, wide));\n" +
            "  vec2 b = b43Turn(p - middle, sin(t * 0.7) * 0.03 + (-0.07)) / scale;\n" +
            "  b.y += (b43Enter(t, 0.0, 0.9) - 1.0) * (-1.2);\n" +
            "  float y = b.y;\n" +
            "  float r = mix(0.043, 0.132, b43LedSs(0.33, 0.06, y)) - exp(-pow((y + 0.17) / 0.075, 2.0)) * 0.018 - b43LedSs(-0.42, -0.47, y) * 0.02;\n" +
            "  float s = clamp(b.x / r, -1.0, 1.0);\n" +
            "  float roundV = sqrt(max(1.0 - s * s, 0.0));\n" +
            "  float angle = asin(s);\n" +
            "  float body = b43Fill(abs(b.x) - r, B43_PIX) * b43Fill(abs(y + 0.01) - 0.46, B43_PIX);\n" +
            "  float filled = b43LedSs(0.24, 0.235, y + sin(b.x * 60.0 + t * 3.0) * 0.002);\n" +
            "  vec3 drink = mix(b43LedHex(0x9a1a05u), b43LedHex(0x140302u), b43LedSs(0.25, 0.9, roundV));\n" +
            "  vec3 glass = mix(col * 0.75 + vec3(0.05), drink, filled);\n" +
            "  vec2 beads = vec2(angle * 0.13 + 0.4, y) * 46.0; vec2 bead = floor(beads);\n" +
            "  vec2 beadAt = fract(beads) - 0.5 - (vec2(b43Hash2(bead), b43Hash2(bead + 7.7)) - 0.5) * 0.4;\n" +
            "  float beadSize = b43Hash2(bead + 1.3) * 0.36;\n" +
            "  float wet = b43LedSs(beadSize, beadSize * 0.6, length(beadAt)) * step(0.12, beadSize);\n" +
            "  glass += wet * (b43LedSs(-0.1, 0.3, dot(beadAt, vec2(0.6, -0.8))) * 0.35 + 0.03);\n" +
            "  glass += vec3(1.0, 0.95, 0.9) * (b43LedSs(0.1, 0.0, abs(s + 0.62)) * 0.55 + b43LedSs(0.05, 0.0, abs(s - 0.78)) * 0.8);\n" +
            "  float label = b43Fill(abs(y + 0.04) - 0.085, B43_PIX);\n" +
            "  float across = angle / 3.14159265359 + 0.5 + sin(t * 0.5) * 0.18;\n" +
            "  float wave = sin(across * 9.0 + 1.0) * 0.012 + (-0.095);\n" +
            "  vec3 paper = mix(b43LedHex(0xc4061au), vec3(0.95), b43Fill(abs(y - wave) - 0.01, B43_PIX));\n" +
            "  paper = mix(paper, vec3(0.97), b43Letters(3, vec2((across - 0.5) * 0.5, y), vec2(0.0, -0.02), 0.32, 0.09, px / max(scale, 0.1)));\n" +
            "  paper *= roundV * 0.75 + 0.3;\n" +
            "  paper += b43LedSs(0.12, 0.0, abs(s + 0.62)) * 0.25;\n" +
            "  glass = mix(glass, paper, label);\n" +
            "  float cap = b43Fill(abs(y - 0.435) - 0.022, B43_PIX);\n" +
            "  glass = mix(glass, mix(b43LedHex(0x8c0a14u), b43LedHex(0xff5a5au), pow(roundV, 2.0) * (sin(angle * 18.0) * 0.25 + 0.75)), cap);\n" +
            "  col = mix(col, glass, body);\n" +
            "  float inn = b43Enter(t, 0.7, 0.8);\n" +
            "  float right = aspect * 0.2, slide = (1.0 - inn) * 0.2;\n" +
            "  float name = b43Letters(3, p, vec2(right * wide, mix(0.36, 0.06, wide) - slide), mix(aspect * 0.9, aspect * 0.52, wide), 0.3, px);\n" +
            "  float line = b43Letters(18, p, vec2(right * wide, mix(0.265, -0.13, wide) - slide), mix(aspect * 0.7, aspect * 0.42, wide), 0.1, px);\n" +
            "  return mix(col, vec3(1.0, 0.97, 0.92), max(name, line) * inn);\n" +
            "}\n" +

            "vec3 b43WatchGold(float shade) { return mix(b43LedHex(0x5a3a12u), b43LedHex(0xffe2a0u), b43Saturate(shade)); }\n" +
            "void b43WatchHand(inout vec3 dial, vec2 q, float angle, float reach, float width, float light, float part, float px) {\n" +
            "  vec2 along = vec2(sin(angle), cos(angle));\n" +
            "  float side = q.x * along.y - q.y * along.x, up = dot(q, along);\n" +
            "  float wideH = mix(width, width * 0.35, b43Saturate(up / reach));\n" +
            "  float sh0 = b43Fill(max(abs(side + 0.018) - wideH, max(up - reach, -up - 0.16)), 0.025);\n" +
            "  dial *= 1.0 - sh0 * 0.55;\n" +
            "  float sh = b43Fill(max(abs(side) - wideH, max(up - reach, -up - 0.16)), part);\n" +
            "  dial = mix(dial, b43WatchGold(step(0.0, side) * 0.5 + 0.3 + pow(abs(sin(angle - light)), 4.0) * 0.4), sh);\n" +
            "}\n" +
            "vec3 b43SpotWatch(vec2 p, float aspect, float t, float seed, float wide, float px) {\n" +
            "  vec3 base = b43SPick3(floor(seed * 3.0), 0x0b2c5eu, 0x0c3b2au, 0x3d0a16u);\n" +
            "  float radius = mix(aspect * 0.4, min(aspect * 0.36, 0.62), wide);\n" +
            "  vec2 center = vec2(aspect * (-0.32) * wide, mix(-0.13, -0.08, wide));\n" +
            "  vec2 q = b43Turn(p - center, t * 0.012 - 0.06) / radius;\n" +
            "  float d = length(q), a = atan(q.x, q.y), light = t * 0.55 + 0.6;\n" +
            "  float brushed = b43Hash(floor(a * 160.0)) * 0.12 + 0.94, fans = pow(abs(cos(a - light)), 7.0);\n" +
            "  vec3 dial = base * (fans * 3.4 + 0.32) * brushed * (b43LedSs(1.25, 0.3, d) * 0.6 + 0.5);\n" +
            "  float part = 1.0 / 300.0;\n" +
            "  float minute = mod(a + B43_TAU / 120.0, B43_TAU / 60.0) - B43_TAU / 120.0;\n" +
            "  minute *= d;\n" +
            "  dial = mix(dial, vec3(0.8), b43Fill(abs(minute) - 0.0035, part) * b43Fill(abs(d - 0.94) - 0.022, part));\n" +
            "  float sector = floor((a + B43_TAU / 24.0) / (B43_TAU / 12.0)), from = a - sector * (B43_TAU / 12.0);\n" +
            "  vec2 hour = vec2(sin(from), cos(from)) * d;\n" +
            "  float quarter = step(abs(sin(sector * (B43_TAU / 6.0))), 0.1);\n" +
            "  vec2 baton = vec2(mix(0.017, 0.028, quarter), 0.095);\n" +
            "  dial *= 1.0 - b43Fill(b43BoxDist0(hour - vec2(0.012, 0.788), baton), 0.02) * 0.6;\n" +
            "  float facet = sign(hour.x) * sin(sector * (B43_TAU / 12.0) + light) * 0.4 + 0.55;\n" +
            "  dial = mix(dial, b43WatchGold(facet), b43Fill(b43BoxDist0(hour - vec2(0.0, 0.8), baton), part));\n" +
            "  b43WatchHand(dial, q, float(B43_TAU * 10.133 / 12.0), 0.52, 0.036, light, part, px);\n" +
            "  b43WatchHand(dial, q, float(B43_TAU * 8.0 / 60.0), 0.8, 0.028, light, part, px);\n" +
            "  b43WatchHand(dial, q, floor(t * 8.0) / 8.0 * (B43_TAU / 60.0) + 3.4, 0.9, 0.009, light, part, px);\n" +
            "  dial = mix(dial, b43WatchGold(0.7), b43Fill(d - 0.045, part));\n" +
            "  dial = mix(dial, vec3(0.9, 0.85, 0.7), b43Letters(9, q, vec2(0.0, 0.36), 0.52, 0.09, px / max(radius, 0.1)));\n" +
            "  float bevel = (d - 1.09) / 0.09;\n" +
            "  float shine = pow(abs(cos((a - light * 1.4) * 1.5 + bevel * 0.7)), 5.0);\n" +
            "  vec3 rim = b43WatchGold(shine * 0.9 + bevel * sin(a + 0.7) * 0.25 + 0.22);\n" +
            "  vec3 col = mix(b43LedHex(0x030406u), base * 0.35, b43LedSs(1.3, 0.2, length(p - vec2(aspect * 0.3, 0.2))));\n" +
            "  col = mix(col, rim, b43Fill(d - 1.18, part));\n" +
            "  col = mix(col, dial, b43Fill(d - 1.0, part));\n" +
            "  float inn = b43Enter(t, 0.8, 1.5);\n" +
            "  float x = aspect * 0.29 * wide, width = mix(aspect * 0.86, aspect * 0.36, wide);\n" +
            "  float name = b43Letters(9, p, vec2(x, mix(0.4, 0.05, wide)), width, 0.15, px);\n" +
            "  float line = b43Letters(22, p, vec2(x, mix(0.335, -0.06, wide)), width * 0.8, 0.06, px);\n" +
            "  return mix(col, vec3(0.95, 0.82, 0.55), max(name, line * 0.8) * inn);\n" +
            "}\n" +

            "vec3 b43SpotStreetwear(vec2 p, float aspect, float t, float seed, float wide, float px) {\n" +
            "  float beat = floor(t / 1.5) + floor(seed * 4.0), look = mod(beat, 4.0);\n" +
            "  vec3 ground = b43SPick4(look, 0xe8ff1fu, 0x0a0a0au, 0xff3b14u, 0xf2f2eeu);\n" +
            "  vec3 ink = b43SPick4(look, 0x0a0a0au, 0xf2f2eeu, 0x0a0a0au, 0x1a2bffu);\n" +
            "  float rows = mix(7.0, 4.0, wide), y = (p.y + 0.5) * rows, row = floor(y);\n" +
            "  float longL = (901.0 / 220.0) * 1.02;\n" +
            "  float way = mod(row, 2.0) * 2.0 - 1.0, kick = exp(fract(t / 1.5) * (-7.0)) * 0.6;\n" +
            "  float x = p.x * rows + way * (t * 0.5 - kick) + row * 1.7;\n" +
            "  float type = b43Letters(4, vec2((fract(x / longL) - 0.5) * longL, fract(y) - 0.5), vec2(0.0, 0.0), longL, 1.0, px * rows);\n" +
            "  float outlined = step(0.5, mod(row + beat, 3.0));\n" +
            "  vec3 col = mix(ground, ink, type * mix(0.16, 1.0, outlined));\n" +
            "  vec2 tag = p / (b43Enter(fract(t / 1.5), 0.0, 0.2) * 0.06 + 0.94);\n" +
            "  float halfS = min(aspect * mix(0.4, 0.23, wide), 0.46);\n" +
            "  col = mix(col, ink, b43Fill(b43BoxDist0(tag, vec2(halfS, halfS * 0.26)), B43_PIX));\n" +
            "  return mix(col, ground, b43Letters(14, tag, vec2(0.0, 0.0), halfS * 1.8, halfS * 0.44, px));\n" +
            "}\n" +

            "float b43Cloth(vec2 at, float t) {\n" +
            "  vec2 q = b43Turn(at, 0.5) * 2.6;\n" +
            "  for (int i = 1; i <= 4; i++) { float fi = float(i); q += sin(q.yx * (0.75 * fi) + vec2(t * 0.32, t * (-0.24)) + (fi * 1.7 + 0.4)) * (0.95 / fi); }\n" +
            "  return sin(q.x * 1.4 + q.y * 0.6) * 0.5 + sin(q.y * 2.6 + q.x) * 0.14;\n" +
            "}\n" +
            "vec3 b43SpotPerfume(vec2 p, float aspect, float t, float seed, float wide, float px) {\n" +
            "  vec3 dye = b43SPick4(floor(seed * 4.0), 0xc21a4au, 0x6a2bd0u, 0xd8742au, 0x0f8f8au);\n" +
            "  float e = 0.006, h = b43Cloth(p, t);\n" +
            "  vec3 normal = normalize(vec3((h - b43Cloth(p + vec2(e, 0.0), t)) / e, (h - b43Cloth(p + vec2(0.0, e), t)) / e, 4.2));\n" +
            "  vec3 light = normalize(vec3(sin(t * 0.3) * 0.5 - 0.3, 0.7, 0.75));\n" +
            "  float lit = b43Saturate(dot(normal, light)), sheen = pow(b43Saturate(dot(normal, normalize(light + vec3(0.0, 0.0, 1.0)))), 26.0);\n" +
            "  vec3 col = (dye * (pow(lit, 1.6) * 1.15 + 0.05) + mix(dye, vec3(1.0), 0.55) * sheen * 0.6) * (b43LedSs(-0.75, 0.3, h) * 0.6 + 0.4);\n" +
            "  col *= b43LedSs(0.1, 0.65, length(p / vec2(mix(0.9, aspect * 0.6, wide), 0.7))) * 0.45 + 0.55;\n" +
            "  float inn = b43Saturate((t - 0.6) / 1.6);\n" +
            "  float name = b43Letters(1, p, vec2(0.0, 0.05), aspect * mix(0.84, 0.62, wide), 0.46, px);\n" +
            "  float line = b43Letters(23, p, vec2(0.0, mix(-0.09, -0.2, wide)), aspect * mix(0.78, 0.44, wide), 0.08, px);\n" +
            "  return mix(col, vec3(1.0, 0.96, 0.9), max(name, line) * inn);\n" +
            "}\n" +

            "vec2 b43PhonePlane(vec2 q, float z, float c, float s) {\n" +
            "  float x = q.x * 2.2 - q.x * (c * z) + s * z * 2.2;\n" +
            "  x /= (c * 2.2 - q.x * s + 0.0001);\n" +
            "  return vec2(x, q.y * (2.2 - x * s - c * z) / 2.2);\n" +
            "}\n" +
            "vec3 b43SpotPhone(vec2 p, float aspect, float t, float seed, float wide, float px) {\n" +
            "  float drift = sin(t * 0.35) * 0.2;\n" +
            "  vec3 pale = b43SPick3(floor(seed * 3.0), 0xbfd9ffu, 0xffd2dcu, 0xd8f0d2u);\n" +
            "  vec3 paler = b43SPick3(floor(seed * 3.0), 0xf2e6ffu, 0xfff1d8u, 0xe4f1ffu);\n" +
            "  vec3 col = mix(pale, paler, b43LedSs(-0.6, 0.6, p.y + p.x * 0.4 + drift));\n" +
            "  float scale = mix(0.68, 0.86, wide);\n" +
            "  vec2 q = (p - vec2(aspect * 0.24 * wide, mix(-0.12, 0.0, wide))) / scale;\n" +
            "  col *= b43LedSs(0.0, 0.34, length((q - vec2(0.02, -0.06)) / vec2(0.8, 1.25))) * 0.3 + 0.7;\n" +
            "  float angle = (b43Enter(t, 0.0, 2.6) - 1.0) * (-B43_TAU) + sin(t * 0.8) * 0.42;\n" +
            "  float c = cos(angle), s = sin(angle), THICK = 0.02;\n" +
            "  vec2 HALF = vec2(0.222, 0.47);\n" +
            "  float front = step(0.0, c), side = front * 2.0 - 1.0;\n" +
            "  vec3 steel = mix(b43LedHex(0x55585fu), b43LedHex(0xf4f5f7u), pow(abs(sin(angle + q.y * 0.8)), 3.0));\n" +
            "  for (int i = 0; i < 5; i++) col = mix(col, steel * (0.7 + 0.06 * float(i)), b43Fill(b43BoxDist(b43PhonePlane(q, side * (THICK * (float(i) / 2.5 - 1.0)), c, s), HALF, 0.07), B43_PIX * 1.5));\n" +
            "  vec2 f = b43PhonePlane(q, side * THICK, c, s);\n" +
            "  float face = b43Fill(b43BoxDist(f, HALF, 0.07), B43_PIX * 1.5);\n" +
            "  vec2 flow = f * 5.0;\n" +
            "  for (int i = 1; i <= 3; i++) { float fi = float(i); flow += sin(flow.yx * 0.9 + t * 0.7 + fi * 2.1) * (0.9 / fi); }\n" +
            "  vec3 picture = vec3(sin(flow.x) * 0.5 + 0.55, sin(flow.y + 2.0) * 0.35 + 0.32, cos(flow.x - flow.y) * 0.4 + 0.6);\n" +
            "  picture = mix(picture, vec3(1.0), b43Letters(10, f, vec2(0.0, 0.27), 0.26, 0.11, px / max(scale, 0.1)));\n" +
            "  picture = mix(b43LedHex(0x040406u), picture, b43Fill(b43BoxDist(f, HALF - 0.014, 0.058), B43_PIX * 1.5));\n" +
            "  picture = mix(picture, vec3(0.004), b43Fill(b43BoxDist(f - vec2(0.0, 0.425), vec2(0.045, 0.012), 0.012), B43_PIX * 1.5));\n" +
            "  picture += b43LedSs(0.03, 0.0, abs(f.x + f.y * 0.45 - angle * 1.2)) * 0.35;\n" +
            "  vec3 back = mix(b43LedHex(0x3a4252u), b43LedHex(0x7f8aa3u), b43LedSs(-0.5, 0.5, f.y + s * 0.8));\n" +
            "  back = mix(back, back * 1.25, b43Fill(b43BoxDist(f - vec2(0.09, 0.33), vec2(0.1, 0.105), 0.045), B43_PIX));\n" +
            "  for (int i = 0; i < 3; i++) {\n" +
            "    vec2 lp = i == 0 ? vec2(0.045, 0.375) : (i == 1 ? vec2(0.045, 0.285) : vec2(0.135, 0.33));\n" +
            "    float lens = length(f - lp);\n" +
            "    back = mix(back, mix(b43LedHex(0x05060au), b43LedHex(0x9aa3b8u), b43LedSs(0.03, 0.034, lens)), b43Fill(lens - 0.038, B43_PIX));\n" +
            "    back += b43LedSs(0.012, 0.0, length(f - (lp + vec2(-0.01, 0.012)))) * 0.6;\n" +
            "  }\n" +
            "  col = mix(col, mix(back, picture, front), face);\n" +
            "  float inn = b43Enter(t, 1.4, 0.9);\n" +
            "  float x = aspect * (-0.23) * wide - (1.0 - inn) * 0.08;\n" +
            "  float name = b43Letters(6, p, vec2(x, mix(0.4, 0.06, wide)), aspect * mix(0.7, 0.42, wide), 0.26, px);\n" +
            "  float line = b43Letters(17, p, vec2(x, mix(0.305, -0.1, wide)), aspect * mix(0.6, 0.34, wide), 0.1, px);\n" +
            "  return mix(col, b43LedHex(0x15161cu), max(name, line) * inn);\n" +
            "}\n" +

            "vec3 b43SpotMusical(vec2 p, float aspect, float t, float wide, float px) {\n" +
            "  vec2 from = p - vec2(0.0, -0.12);\n" +
            "  float rays = b43LedSs(-0.15, 0.15, sin(atan(from.x, from.y) * 14.0 + t * 0.22));\n" +
            "  vec3 stage = mix(b43LedHex(0x0a0f38u), b43LedHex(0x2b1866u), rays) * (b43LedSs(0.95, 0.1, length(from)) * 1.4 + 0.25);\n" +
            "  for (int i = 0; i < 3; i++) {\n" +
            "    float sx = i == 0 ? -0.36 : (i == 1 ? 0.36 : 0.0), speed = i == 0 ? 0.9 : (i == 1 ? 0.75 : 0.6), phase = i == 0 ? 0.0 : (i == 1 ? 2.1 : 4.0);\n" +
            "    vec2 q = p - vec2(aspect * sx, -0.56);\n" +
            "    float lean = sin(t * speed + phase) * 0.42 - sx * 0.7;\n" +
            "    float beam = abs(q.x - q.y * lean) / (q.y * 0.11 + 0.012);\n" +
            "    stage += vec3(1.0, 0.84, 0.55) * b43LedSs(1.0, 0.15, beam) * b43LedSs(1.15, 0.0, q.y) * 0.36;\n" +
            "  }\n" +
            "  for (int k = 0; k < 2; k++) {\n" +
            "    float size = k == 0 ? 11.0 : 18.0, speed = k == 0 ? 0.11 : 0.07;\n" +
            "    vec2 q = (p + vec2(sin(p.y * 5.0 + t) * 0.015, t * speed)) * size; vec2 cell = floor(q);\n" +
            "    vec2 flake = fract(q) - 0.5 - (vec2(b43Hash2(cell), b43Hash2(cell + 5.0)) - 0.5) * 0.6;\n" +
            "    float spin = sin(t * (b43Hash2(cell + 9.0) * 5.0 + 2.0) + b43Hash2(cell) * B43_TAU);\n" +
            "    stage += b43LedHex(0xffc24au) * b43Fill(b43BoxDist0(b43Turn(flake, b43Hash2(cell) * B43_TAU), vec2(0.07, abs(spin) * 0.045 + 0.005)), 0.02) * (abs(spin) * 1.1 + 0.15);\n" +
            "  }\n" +
            "  float up = b43Enter(t, 1.1, 1.0), width = aspect * mix(0.7, 0.6, wide);\n" +
            "  float grow = up * 0.15 + 0.85 + t * 0.004;\n" +
            "  float title = max(b43Letters(8, p / grow, vec2(0.0, mix(0.13, 0.17, wide)), width, 0.24, px / grow),\n" +
            "                    b43Letters(2, p / grow, vec2(0.0, mix(0.0, -0.05, wide)), width, 0.36, px / grow));\n" +
            "  float gleam = b43LedSs(0.09, 0.0, abs(p.x + p.y * 0.4 - (mod(t, 4.0) - 1.6) * aspect));\n" +
            "  vec3 gold = mix(b43LedHex(0x9c5b10u), b43LedHex(0xffdf8au), b43LedSs(-0.35, 0.3, p.y + sin(p.y * 40.0) * 0.05)) + gleam * 0.9;\n" +
            "  stage *= 1.0 - title * up;\n" +
            "  stage += gold * title * up;\n" +
            "  stage = mix(stage, vec3(1.0, 0.93, 0.8), b43Letters(21, p, vec2(0.0, mix(-0.16, -0.3, wide)), aspect * mix(0.72, 0.62, wide), 0.07, px) * b43Enter(t, 1.8, 0.8));\n" +
            "  float open = b43Enter(t, 0.2, 1.8) * mix(0.9, 0.78, wide);\n" +
            "  float across = abs(p.x) / (aspect * 0.5), hem = open + sin(p.y * 4.0 + t) * 0.012 + p.y * 0.05;\n" +
            "  float fold = (across - hem) / max(1.0 - hem, 0.1);\n" +
            "  float pleat = sin(fold * 34.0 + sin(p.y * 3.0 + t * 0.8) * 0.5);\n" +
            "  vec3 velvet = mix(b43LedHex(0x2a0006u), b43LedHex(0xc00d22u), pow(pleat * 0.5 + 0.5, 1.6)) * (b43LedSs(-0.6, 0.5, p.y) * 0.6 + 0.5);\n" +
            "  vec3 col = mix(stage, velvet, b43LedSs(0.0, 0.006, fold));\n" +
            "  vec2 edge = vec2(aspect * 0.5, 0.5) - abs(p);\n" +
            "  float nearSide = step(edge.x, edge.y), along = mix(p.x, p.y, nearSide) * 26.0;\n" +
            "  vec2 bulb = vec2(fract(along) - 0.5, (min(edge.x, edge.y) - 0.024) * 26.0);\n" +
            "  float lit = step(mod(floor(along) + floor(t * 7.0), 3.0), 0.5) * 0.85 + 0.15;\n" +
            "  col = mix(col, b43LedHex(0x2b0c06u), step(min(edge.x, edge.y), 0.045));\n" +
            "  return col + vec3(1.0, 0.78, 0.4) * lit * (b43LedSs(0.34, 0.2, length(bulb)) * 1.1 + b43LedSs(0.75, 0.1, length(bulb)) * 0.3);\n" +
            "}\n" +

            "float b43Price(float i, float t, float seed) {\n" +
            "  return b43SpotNoise(vec2(i * 0.17 + seed * 90.0, 3.3)) * 0.36 + b43SpotNoise(vec2(i * 0.8, seed * 70.0)) * 0.13 - 0.42 + (i - t * 1.4) * 0.006;\n" +
            "}\n" +
            "vec3 b43SpotMarket(vec2 p, float aspect, float t, float seed, float wide, float px) {\n" +
            "  vec3 col = mix(b43LedHex(0x020814u), b43LedHex(0x07305au), b43LedSs(-0.6, 0.7, p.y + p.x * 0.2));\n" +
            "  vec2 grid = p * 10.0 + vec2(t * 0.5, 0.0);\n" +
            "  float lines = max(b43LedSs(0.03, 0.01, abs(fract(grid.x) - 0.5)), b43LedSs(0.03, 0.01, abs(fract(grid.y) - 0.5)));\n" +
            "  col += vec3(0.05, 0.16, 0.26) * lines * 0.5;\n" +
            "  float x = p.x * 22.0 + t * 1.4, i = floor(x), openV = b43Price(i, t, seed), closeV = b43Price(i + 1.0, t, seed);\n" +
            "  float up = step(openV, closeV), across = abs(fract(x) - 0.5);\n" +
            "  float body = b43Fill(abs(p.y - (openV + closeV) * 0.5) - (abs(openV - closeV) * 0.5 + 0.006), B43_PIX) * b43LedSs(0.36, 0.32, across);\n" +
            "  float reach = b43Hash(i * 1.7 + 2.0) * 0.05 + 0.02;\n" +
            "  float wick = step(across, 0.045) * step(p.y, max(openV, closeV) + reach) * step(min(openV, closeV) - reach, p.y);\n" +
            "  float line = mix(openV, closeV, fract(x));\n" +
            "  col += vec3(0.0, 0.32, 0.36) * b43LedSs(-0.55, 0.1, p.y - line) * step(p.y, line) * 0.35;\n" +
            "  col = mix(col, mix(b43LedHex(0xff3350u), b43LedHex(0x12e39au), up), max(body, wick));\n" +
            "  float top = mix(0.36, 0.33, wide);\n" +
            "  col *= 1.0 - b43LedSs(0.12, 0.2, p.y) * 0.75;\n" +
            "  float left = aspect * (-0.2) * wide, width = aspect * mix(0.84, 0.5, wide);\n" +
            "  col = mix(col, vec3(1.0), b43Letters(15, p, vec2(left, top + 0.06), width, 0.13, px));\n" +
            "  float trade = floor(b43Hash(floor(t * 1.6) + seed) * 3.0);\n" +
            "  float quote = b43Letters(11, p, vec2(left, top - 0.06), width, 0.13, px) * step(abs(trade - 0.0), 0.5)\n" +
            "              + b43Letters(12, p, vec2(left, top - 0.06), width, 0.13, px) * step(abs(trade - 1.0), 0.5)\n" +
            "              + b43Letters(13, p, vec2(left, top - 0.06), width, 0.13, px) * step(abs(trade - 2.0), 0.5);\n" +
            "  return mix(col, b43LedHex(0x2dffb0u), quote);\n" +
            "}\n" +

            "vec3 b43SpotCandy(vec2 p, float aspect, float t, float seed, float wide, float px) {\n" +
            "  vec3 ground = b43SPick3(floor(seed * 3.0), 0xffd21au, 0xff5fa8u, 0x3fc7ffu);\n" +
            "  vec3 col = mix(ground, ground * 1.25 + 0.1, b43LedSs(0.8, 0.0, length(p)));\n" +
            "  for (int k = 0; k < 3; k++) {\n" +
            "    float size = k == 0 ? 7.0 : (k == 1 ? 4.6 : 2.9), speed = k == 0 ? 0.16 : (k == 1 ? 0.27 : 0.42), seedling = k == 0 ? 1.0 : (k == 1 ? 4.0 : 8.0);\n" +
            "    float nearL = 1.0 - size / 12.0, column = floor(p.x * size + 0.5);\n" +
            "    vec2 g = vec2(p.x * size + 0.5, p.y * size + t * (speed * size) * (b43Hash(column + seedling) * 0.4 + 0.8) + b43Hash(column * 3.1 + seedling) * 9.0);\n" +
            "    vec2 cell = floor(g); float kind = b43Hash2(cell + seedling), r = 0.36;\n" +
            "    vec2 d = fract(g) - 0.5 - vec2(kind * 0.2 - 0.1, 0.0);\n" +
            "    float there = step(0.45, b43Hash2(cell + seedling * 3.0));\n" +
            "    col *= 1.0 - b43LedSs(0.5, 0.2, length(d - vec2(0.05, -0.08))) * (0.3 * nearL) * there;\n" +
            "    vec3 n = vec3(d / r, sqrt(max(1.0 - dot(d, d) / (r * r), 0.0)));\n" +
            "    vec3 shell = b43SPick6(floor(b43Hash2(cell + seedling + 2.0) * 6.0), 0xe0101cu, 0x1450e6u, 0x12a83cu, 0xff7a00u, 0x8a22d8u, 0xf6f2eau);\n" +
            "    vec3 ball = shell * (b43Saturate(dot(n, normalize(vec3(-0.4, 0.7, 0.6)))) * 0.85 + 0.25);\n" +
            "    vec2 roll = b43Turn(d / r, kind * B43_TAU + t * ((kind - 0.5) * 2.5));\n" +
            "    float mark = max(b43Fill(abs(length(roll - vec2(0.04, 0.1)) - 0.2) - 0.065, 0.03), b43Fill(b43BoxDist0(roll - vec2(-0.17, -0.1), vec2(0.06, 0.42)), 0.03));\n" +
            "    ball = mix(ball, vec3(1.0), mark * 0.85);\n" +
            "    ball += b43Fill(b43BoxDist(n.xy - vec2(-0.32, 0.5), vec2(0.2, 0.13), 0.1), 0.08) * 0.8;\n" +
            "    ball += pow(1.0 - n.z, 3.0) * 0.25;\n" +
            "    col = mix(col, ball, b43Fill(length(d) - r, size * B43_PIX) * there);\n" +
            "  }\n" +
            "  float pop = max(b43Enter(t, 0.5, 0.35) * 1.12 - b43Enter(t, 0.85, 0.3) * 0.12, 0.01);\n" +
            "  vec2 q = b43Turn(p - vec2(0.0, 0.04), sin(t * 1.6) * 0.025 + 0.05) / pop;\n" +
            "  float width = aspect * mix(0.86, 0.5, wide);\n" +
            "  col = mix(col, b43LedHex(0x5a0014u), b43Letters(0, q + vec2(-0.012, 0.014), vec2(0.0, 0.0), width, 0.5, px / pop));\n" +
            "  col = mix(col, vec3(1.0), b43Letters(0, q, vec2(0.0, 0.0), width, 0.5, px / pop));\n" +
            "  float low = mix(-0.34, -0.36, wide);\n" +
            "  float strip = b43Fill(abs(p.y - low) - mix(0.032, 0.062, wide), B43_PIX) * b43Enter(t, 1.2, 0.3);\n" +
            "  col = mix(col, b43LedHex(0xe0101cu), strip);\n" +
            "  return mix(col, vec3(1.0), b43Letters(19, p, vec2(0.0, low), aspect * mix(0.92, 0.7, wide), 0.09, px) * strip);\n" +
            "}\n" +

            "vec3 b43SpotSeries(vec2 p, float aspect, float t, float wide, float px) {\n" +
            "  vec2 q = p * (t * (-0.008) + 1.05);\n" +
            "  vec3 col = mix(b43LedHex(0x02060fu), b43LedHex(0x0a2233u), b43LedSs(-0.5, 0.5, q.y));\n" +
            "  for (int b = 0; b < 3; b++) {\n" +
            "    float size = b == 0 ? 4.2 : (b == 1 ? 7.0 : 11.0), drift = b == 0 ? 0.05 : (b == 1 ? 0.03 : 0.018), light = b == 0 ? 0.34 : (b == 1 ? 0.42 : 0.5), seedling = b == 0 ? 1.0 : (b == 1 ? 5.0 : 9.0);\n" +
            "    vec2 g = vec2(q.x + t * drift, q.y) * size; vec2 cell = floor(g);\n" +
            "    float kind = b43Hash2(cell + seedling), r = 0.3;\n" +
            "    float d = length(fract(g) - 0.5 - (vec2(b43Hash2(cell + seedling + 2.0), b43Hash2(cell + seedling + 4.0)) - 0.5) * 0.36);\n" +
            "    float disc = b43LedSs(r, r - 0.05, d) * (b43LedSs(0.1, 0.3, d) * 0.45 + 0.55);\n" +
            "    vec3 hue = b43SPick5(floor(kind * 5.0), 0xff2a18u, 0xffb35au, 0x18c8ffu, 0xff7a2au, 0xe8f2ffu);\n" +
            "    float twinkle = sin(t * (kind * 3.0 + 0.6) + kind * 40.0) * 0.25 + 0.75;\n" +
            "    col += hue * disc * light * twinkle * step(0.66, b43Hash2(cell + seedling + 7.0)) * b43LedSs(0.62, 0.0, abs(q.y + 0.12));\n" +
            "  }\n" +
            "  for (int b = 0; b < 2; b++) {\n" +
            "    float size = b == 0 ? 46.0 : 80.0, speed = b == 0 ? 2.6 : 2.0, light = b == 0 ? 0.13 : 0.08;\n" +
            "    vec2 g = vec2((p.x + p.y * 0.09) * size, p.y * 1.6 + t * speed);\n" +
            "    float lane = floor(g.x), fall = fract(g.y + b43Hash(lane) * 7.0);\n" +
            "    col += vec3(0.6, 0.75, 0.9) * (b43LedSs(0.8, 1.0, fall) * b43LedSs(0.22, 0.05, abs(fract(g.x) - 0.5)) * light);\n" +
            "  }\n" +
            "  vec2 f = (p - vec2(aspect * mix(0.0, 0.3, wide), mix(-0.27, -0.23, wide))) / mix(0.85, 0.95, wide);\n" +
            "  vec2 g2 = f - vec2(0.0, abs(sin(t * 2.4)) * 0.004);\n" +
            "  float dome = max(length((g2 - vec2(0.0, 0.17)) / vec2(1.25, 1.0)) - 0.13, -g2.y + 0.19);\n" +
            "  float head = length(g2 - vec2(0.0, 0.155)) - 0.026;\n" +
            "  float coat = max(abs(g2.x) - mix(0.074, 0.042, b43LedSs(-0.12, 0.13, g2.y)), max(g2.y - 0.13, -g2.y - 0.13));\n" +
            "  float stride = sin(t * 2.4) * 0.022;\n" +
            "  float legs = min(b43Segment(g2, vec2(-0.02, -0.12), vec2(-0.022 - stride, -0.27)), b43Segment(g2, vec2(0.02, -0.12), vec2(0.022 + stride, -0.27))) - 0.014;\n" +
            "  float shaft = b43Segment(g2, vec2(0.0, 0.3), vec2(0.035, 0.03)) - 0.003;\n" +
            "  float shape = min(min(min(dome, shaft), head), min(coat, legs));\n" +
            "  col = mix(col, vec3(0.004, 0.006, 0.01), b43Fill(shape, B43_PIX));\n" +
            "  col += vec3(0.5, 0.75, 1.0) * b43LedSs(0.008, 0.0, abs(shape)) * b43LedSs(0.1, 0.32, g2.y) * 0.3;\n" +
            "  float flicker = step(0.1, b43Hash(floor(t * 14.0))) * 0.4 + 0.6;\n" +
            "  float on = max(step(1.5, t), step(0.6, t) * step(0.5, b43Hash(floor(t * 17.0) + 3.0)));\n" +
            "  vec2 at = vec2(aspect * (-0.12) * wide, mix(0.32, 0.1, wide));\n" +
            "  float name = b43Letters(7, p, at, aspect * mix(0.86, 0.62, wide), 0.3, px);\n" +
            "  col += vec3(1.0, 0.05, 0.04) * exp(length((p - at) / vec2(aspect * 0.5, 0.22)) * (-2.6)) * 0.3 * on * flicker;\n" +
            "  col = mix(col, vec3(1.0, 0.1, 0.07), name * on * flicker);\n" +
            "  float line = b43Letters(20, p, at - vec2(0.0, mix(0.075, 0.14, wide)), aspect * mix(0.6, 0.36, wide), 0.08, px);\n" +
            "  return mix(col, vec3(0.92), line * b43Enter(t, 1.8, 0.8));\n" +
            "}\n" +

            "vec3 b43SpotAirline(vec2 p, float aspect, float t, float wide, float px) {\n" +
            "  float horizon = 0.06; vec2 sun = vec2(aspect * (-0.16), horizon + 0.05);\n" +
            "  float glow = length(p - sun), high = b43Saturate((p.y - horizon) / 0.45);\n" +
            "  vec3 sky = mix(mix(b43LedHex(0xffa04au), b43LedHex(0xe0557au), b43LedSs(0.0, 0.4, high)), b43LedHex(0x24307eu), b43LedSs(0.3, 1.05, high));\n" +
            "  sky += vec3(1.0, 0.62, 0.26) * (exp(glow * (-5.5)) * 0.9 + b43LedSs(0.047, 0.04, glow));\n" +
            "  float depth = max(horizon - p.y, 0.002); vec2 at = (vec2(p.x / depth, 1.0 / depth)) * 0.34;\n" +
            "  float cloud = b43Fbm(vec2(at.x - t * 0.1, at.y + t * 0.28), 5), toSun = b43Fbm(vec2(at.x - t * 0.1, at.y + t * 0.28 + 0.22), 4);\n" +
            "  float lit = b43LedSs(-0.12, 0.2, cloud - toSun);\n" +
            "  vec3 field = mix(b43LedHex(0x4a3a80u), b43LedHex(0xffb090u), lit) * (b43LedSs(0.15, 0.7, cloud) * 0.8 + 0.35);\n" +
            "  float far = exp(depth * (-9.0));\n" +
            "  vec3 col = mix(sky, mix(field, b43LedHex(0xff9a66u), far), b43LedSs(0.0, 0.008, horizon - p.y + (cloud - 0.5) * 0.03));\n" +
            "  vec2 w = p - vec2(aspect * 0.5, sin(t * 0.8) * 0.006 - mix(0.36, 0.44, wide));\n" +
            "  float reach = min(aspect * 0.62, 0.8), outW = -w.x / reach;\n" +
            "  float top = outW * 0.2, thick = mix(0.13, 0.016, b43Saturate(outW));\n" +
            "  float wing = b43Fill(max(abs(w.y - top + thick * 0.5) - thick * 0.5, outW - 1.0), B43_PIX);\n" +
            "  col = mix(col, mix(b43LedHex(0x2a2440u), b43LedHex(0xffc9a8u), b43LedSs(0.02, 0.0, top - w.y)) * 0.9, wing);\n" +
            "  vec2 tip = vec2(w.x + reach, w.y - 0.2);\n" +
            "  float fin = b43Fill(max(max(tip.y - 0.13, -tip.y - 0.006), abs(tip.x + tip.y * 0.35 - 0.022) - (tip.y * (-0.12) + 0.028)), B43_PIX);\n" +
            "  col = mix(col, mix(b43LedHex(0xd3122cu), b43LedHex(0xff6a4au), b43Saturate(tip.y * 7.0)), fin);\n" +
            "  float inn = b43Enter(t, 0.6, 1.1), x = aspect * 0.16 * wide;\n" +
            "  float name = b43Letters(5, p, vec2(x, mix(0.36, 0.31, wide)), aspect * mix(0.8, 0.52, wide), 0.24, px);\n" +
            "  float line = b43Letters(16, p, vec2(x, mix(0.26, 0.17, wide)), aspect * mix(0.76, 0.42, wide), 0.1, px);\n" +
            "  return mix(col, vec3(1.0), max(name, line) * inn);\n" +
            "}\n" +

            "vec3 b43EvalSpot(int idx, vec2 p, float aspect, float t, float seed, float wide, float px) {\n" +
            "  if (idx == 0) return b43SpotCola(p, aspect, t, wide, px);\n" +
            "  if (idx == 1) return b43SpotWatch(p, aspect, t, seed, wide, px);\n" +
            "  if (idx == 2) return b43SpotStreetwear(p, aspect, t, seed, wide, px);\n" +
            "  if (idx == 3) return b43SpotPerfume(p, aspect, t, seed, wide, px);\n" +
            "  if (idx == 4) return b43SpotPhone(p, aspect, t, seed, wide, px);\n" +
            "  if (idx == 5) return b43SpotMusical(p, aspect, t, wide, px);\n" +
            "  if (idx == 6) return b43SpotMarket(p, aspect, t, seed, wide, px);\n" +
            "  if (idx == 7) return b43SpotCandy(p, aspect, t, seed, wide, px);\n" +
            "  if (idx == 8) return b43SpotSeries(p, aspect, t, wide, px);\n" +
            "  return b43SpotAirline(p, aspect, t, wide, px);\n" +
            "}\n" +
            "vec3 b43LedFace(vec3 col, vec2 at, float cabinet, float fp, float facing) {\n" +
            "  vec2 q = fract(at) - 0.5;\n" +
            "  float dots = b43LedSs(0.42, 0.24, length(q)) * 3.0, nearL = b43LedSs(0.55, 0.2, fp);\n" +
            "  vec2 panel = floor(at / cabinet);\n" +
            "  float uneven = fract(sin(dot(panel, vec2(12.9898, 78.233))) * 43758.5453) * 0.05 + 0.95;\n" +
            "  vec2 seam = 1.0 - abs(fract(at / cabinet) - 0.5) * 2.0;\n" +
            "  seam *= cabinet * 0.5;\n" +
            "  float line = b43LedSs(0.9, 0.2, min(seam.x, seam.y)) * b43LedSs(1.2, 0.5, fp) * 0.3;\n" +
            "  return col * mix(1.0, dots, nearL) * uneven * (1.0 - line) * facing;\n" +
            "}\n" +
            "void main() {\n" +
            "  float ch = floor(vChannel + 0.5);\n" +
            "  int ci = int(clamp(ch, 0.0, 11.0));\n" +
            "  float chAspect = ci < 4 ? 2.0 : (ci < 8 ? 1.36 : 0.62);\n" +
            "  float tw = ci < 8 ? 2.0 : 1.0, th = ci < 8 ? 1.0 : 2.0;\n" +
            "  float u = vUV.x, vUp = vUV.y;\n" +
            "  vec2 at = vec2(u * tw * 512.0, (1.0 - vUp) * th * 512.0);\n" +
            "  float fpX = fwidth(at.x), fpY = fwidth(at.y);\n" +
            "  float fp = max(fpX, fpY);\n" +
            "  vec2 p = (vUV - 0.5) * vec2(chAspect, 1.0);\n" +
            "  float pxX = fwidth(p.x), pxY = fwidth(p.y), px = max(pxX, pxY);\n" +
            "  int first = ci < 8 ? 0 : 8, count = ci < 8 ? 8 : 4;\n" +
            "  float now = max(uNycTime, 0.0);\n" +
            "  float atCue = now / 9.0 + 1.0 - float(ci - first) / float(count);\n" +
            "  float roundN = floor(atCue), place = roundN * float(count) + float(ci - first);\n" +
            "  int spotIdx = int(mod(place + floor(place / (float(count) * 5.0)) + float(first), 10.0));\n" +
            "  float t = (atCue - roundN) * 9.0;\n" +
            "  float seed = mod(abs(sin(roundN * 12.9898 + ch * 78.233) * 43758.5453), 1.0);\n" +
            "  float wide = step(1.05, chAspect);\n" +
            "  vec3 pic = clamp(b43EvalSpot(spotIdx, p, chAspect, t, seed, wide, px), 0.0, 1.0);\n" +
            "  float facing = pow(clamp(abs(dot(normalize(vLedNV), normalize(-vLedVP))), 0.02, 1.0), 0.3);\n" +
            "  vec3 col = b43LedFace(pic, at, 64.0, fp, facing);\n" +
            "  float luminousness = mix(2.4, 1.18, smoothstep(0.24, 0.55, uInteriorGlow));\n" +
            "  fragColor = vec4(col * luminousness + vec3(0.004), 1.0);\n" +
            "}\n";

    }
}
