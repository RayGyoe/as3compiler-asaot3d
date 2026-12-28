// CityNative -- the city's lit material, expressed as GLSL ES 3.00 for the E6
// native shader channel.
//
// WHY THIS EXISTS. The AGAL standard program is a hand-assembled port of three.js's
// physical shader squeezed into 512 instructions and eight fragment samplers. It
// got the city to parity with slop-newyork, but the ceiling is the register file:
// no shadow map big enough to matter, no per-pixel fog variant that also carries
// emissive windows, and every new term has to be paid for by deleting another. The
// native channel removes the ceiling -- the same GLSL three.js writes is what the
// driver compiles -- so this file is the city's lit surface, written the way it
// would be written for the web build.
//
// WHAT IT REPLACES, EXACTLY. Not the whole renderer: `NativeShaderRenderer` extends
// `AGALRenderer` and only redirects meshes whose material is a `ShaderMaterial`
// (three-api-design.md §7.6). Sky dome, HUD, crowd/traffic and every unlit prop stay
// on the AGAL path, so a regression here can never be "the demo stopped drawing".
//
// HOW A MeshStandardMaterial BECOMES NATIVE. It is mirrored, not rewritten:
// `install()` walks the finished scene graph and swaps each `MeshStandardMaterial`
// for a `ShaderMaterial` that reads through to the original (`CityNativeSet` syncs
// the mirror from the source on every scene change). That keeps `City.setNight()`
// -- which mutates `emissiveIntensity` and `color` on the ORIGINAL materials,
// because it was written before this channel existed -- working untouched.
//
// COLOUR SPACE. Everything here is LINEAR until the last two steps: the engine's
// `Color.setHex` already converts sRGB->linear, so material and light colours
// arrive linear; the maps arrive sRGB-encoded (BGRA8 UNORM) and are decoded with
// the same EOTF the AGAL path uses (`(c + 0.055)/1.055)^2.4`). The output is
// tone mapped then encoded, which is what AGAL's tail does and what makes the two
// backends comparable frame for frame.
//
// TONE MAPPING comes from the KIT, not from a local copy: `ToneMappingChunks.PARS`
// is the r187 `tonemapping_pars_fragment.glsl.js` translation that the AGAL path
// (M41) also implements, so the two channels now run the SAME operators. The
// operator is selected at run time through `uToneMode` (a uniform branch over the
// functions PARS already defines) instead of rebuilding 51 programs on every
// panel change; `toneMappingExposure` is PARS's own uniform name. The old local
// ACES copy + `uExposure` are gone -- the effective transform is unchanged,
// because the old code pre-divided the exposure by 0.6 exactly as r187's ACES does.
//
// WHAT IS HERE NOW (it was not when this comment was first written): the sun
// shadow term reads CityShadow's native R32F map (uShadowMap / uShadowMatrix /
// uShadowIntensity, a 3x3 PCF that r187's DirectionalLightShadow.intensity can
// mix toward 1), the env probe is the sky dome equirect (uEnvMap), the road has
// CityReflection's planar mirror pass (uReflectionMap) and glass has CityProbe's
// four-face probe (uProbePx/Nx/Pz/Nz).
//
// WHAT IS DELIBERATELY NOT HERE: the normal map / AO / roughness map slots (the
// city has no such textures) and a prefiltered IBL -- the indirect specular term
// is one unfiltered probe sample, so metalness stays 0 by design (see README).
package city
{
    import asaot.three.core.Object3D;
    import asaot.three.materials.Material;
    import asaot.three.materials.MeshBasicMaterial;
    import asaot.three.materials.MeshStandardMaterial;
    import asaot.three.materials.ShaderMaterial;
    import asaot.three.materials.ToneMappingChunks;
    import asaot.three.objects.Mesh;
    import asaot.three.textures.Texture;

    public class CityNative
    {
        // Vertex stage. `modelMatrix`, `modelViewMatrix`, `projectionMatrix` are the
        // AUTO uniforms NativeShaderRenderer supplies to every ShaderMaterial, so
        // they cost nothing here. World position drives fog and the light vector;
        // the world normal is the model matrix's upper-left 3x3 (the city uses no
        // non-uniform scale, so `mat3(modelMatrix)` is exact and an inverse-
        // transpose is unnecessary work).
        // TEMP probe: the smallest possible native pair, to separate "the channel
        // plumbed the city wrong" from "the full lit shader is wrong".
        public static const VSMIN:String =
            "#version 300 es\n" +
            "uniform mat4 projectionMatrix;\n" +
            "uniform mat4 modelViewMatrix;\n" +
            "in vec3 aPos;\n" +
            "void main() { gl_Position = projectionMatrix * modelViewMatrix * vec4(aPos, 1.0); }\n";
        public static const FSMIN:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "out vec4 fragColor;\n" +
            "void main() { fragColor = vec4(1.0, 0.0, 1.0, 1.0); }\n";
        public static const VS:String =
            "#version 300 es\n" +
            "layout(location = 0) in vec3 aPos;\n" +
            "layout(location = 1) in vec3 aNormal;\n" +
            "layout(location = 2) in vec2 aUV;\n" +
            "uniform mat4 modelMatrix;\n" +
            "uniform mat4 modelViewMatrix;\n" +
            "uniform mat4 projectionMatrix;\n" +
            "out vec3 vWorld;\n" +
            "out vec3 vNormal;\n" +
            "out vec2 vUV;\n" +
            "out float vDepth;\n" +
            "out vec4 vColor;\n" +
            "void main() {\n" +
            "  vColor = vec4(1.0);\n" +
            "  vec4 world = modelMatrix * vec4(aPos, 1.0);\n" +
            "  vWorld = world.xyz;\n" +
            "  vNormal = mat3(modelMatrix) * aNormal;\n" +
            "  vUV = aUV;\n" +
            "  vec4 mv = modelViewMatrix * vec4(aPos, 1.0);\n" +
            "  vDepth = -mv.z;\n" +
            "  gl_Position = projectionMatrix * mv;\n" +
            "}\n";

        // INSTANCED vertex stage (E6 instancing, 阶段 497): the same lit vertex stage
        // for a batch that repeats ONE unit box per instance -- Traffic and Crowd.
        // Streams 3 and 4 are the per-instance rows (BufferAttribute.divisor = 1):
        //   iXform = (cx, cy, cz, yaw)   iSize = (sx, sy, sz, 0)
        // Scale by iSize, rotate by yaw around Y, translate -- exactly the arithmetic
        // the old DynMesh did per vertex on the CPU, now once per instance on the GPU.
        // Rotation matches the CPU version's frame (+x east, +z south, yaw about +y):
        //   x' = cx + lx*cos + lz*sin      z' = cz - lx*sin + lz*cos
        // The fragment stage is IDENTICAL to FS: vWorld/vNormal/vUV/vDepth are the
        // same varyings, so shading, fog and the shadow lookup need no variant.
        public static const VS_INSTANCED:String =
            "#version 300 es\n" +
            "layout(location = 0) in vec3 aPos;\n" +
            "layout(location = 1) in vec3 aNormal;\n" +
            "layout(location = 2) in vec2 aUV;\n" +
            "layout(location = 3) in vec4 iXform;\n" +
            "layout(location = 4) in vec4 iSize;\n" +
            "uniform mat4 modelMatrix;\n" +
            "uniform mat4 modelViewMatrix;\n" +
            "uniform mat4 projectionMatrix;\n" +
            "out vec3 vWorld;\n" +
            "out vec3 vNormal;\n" +
            "out vec2 vUV;\n" +
            "out float vDepth;\n" +
            "out vec4 vColor;\n" +
            "void main() {\n" +
            "  vColor = vec4(1.0);\n" +
            "  float c = cos(iXform.w);\n" +
            "  float s = sin(iXform.w);\n" +
            "  vec3 lp = aPos * iSize.xyz;\n" +
            "  vec3 wp = vec3(iXform.x + lp.x * c + lp.z * s, iXform.y + lp.y, iXform.z - lp.x * s + lp.z * c);\n" +
            "  vec4 world = modelMatrix * vec4(wp, 1.0);\n" +
            "  vWorld = world.xyz;\n" +
            "  vec3 ln = vec3(aNormal.x * c + aNormal.z * s, aNormal.y, -aNormal.x * s + aNormal.z * c);\n" +
            "  vNormal = mat3(modelMatrix) * ln;\n" +
            "  vUV = aUV;\n" +
            "  vec4 mv = modelViewMatrix * vec4(wp, 1.0);\n" +
            "  vDepth = -mv.z;\n" +
            "  gl_Position = projectionMatrix * mv;\n" +
            "}\n";

        // INSTANCED + per-instance colour (batch 23): VS_INSTANCED with a fifth
        // stream, iColor (location 5, divisor 1) -- (r, g, b, a). Traffic paints
        // each car's body / glass / lamp boxes through it (DynMesh.colorAt), so a
        // whole six-type fleet is one draw per part with no per-colour materials
        // (the D3D12 program pool is already at 64 + 80 of its 96 slots).
        public static const VS_INSTANCED_COLOR:String =
            "#version 300 es\n" +
            "layout(location = 0) in vec3 aPos;\n" +
            "layout(location = 1) in vec3 aNormal;\n" +
            "layout(location = 2) in vec2 aUV;\n" +
            "layout(location = 3) in vec4 iXform;\n" +
            "layout(location = 4) in vec4 iSize;\n" +
            "layout(location = 5) in vec4 iColor;\n" +
            "uniform mat4 modelMatrix;\n" +
            "uniform mat4 modelViewMatrix;\n" +
            "uniform mat4 projectionMatrix;\n" +
            "out vec3 vWorld;\n" +
            "out vec3 vNormal;\n" +
            "out vec2 vUV;\n" +
            "out float vDepth;\n" +
            "out vec4 vColor;\n" +
            "void main() {\n" +
            "  vColor = iColor;\n" +
            "  float c = cos(iXform.w);\n" +
            "  float s = sin(iXform.w);\n" +
            "  vec3 lp = aPos * iSize.xyz;\n" +
            "  vec3 wp = vec3(iXform.x + lp.x * c + lp.z * s, iXform.y + lp.y, iXform.z - lp.x * s + lp.z * c);\n" +
            "  vec4 world = modelMatrix * vec4(wp, 1.0);\n" +
            "  vWorld = world.xyz;\n" +
            "  vec3 ln = vec3(aNormal.x * c + aNormal.z * s, aNormal.y, -aNormal.x * s + aNormal.z * c);\n" +
            "  vNormal = mat3(modelMatrix) * ln;\n" +
            "  vUV = aUV;\n" +
            "  vec4 mv = modelViewMatrix * vec4(wp, 1.0);\n" +
            "  vDepth = -mv.z;\n" +
            "  gl_Position = projectionMatrix * mv;\n" +
            "}\n";

        // Fragment stage. The term order is three.js's, not an optimiser's:
        // base colour -> direct (sun + fill) -> indirect (ambient) -> emissive ->
        // fog -> tone map -> encode. Fog is mixed in LINEAR space before the tone
        // operator, exactly like the AGAL path, because the fog colour IS the sky
        // horizon and encoding twice would grey the whole skyline.
        // Batch 24: instanced + colour + per-instance QUATERNION (iRot @6, xyzw).
        // The ped renderer writes each body part as a rigidly transformed box
        // (skinned in JS by reference PersonRig, written here as a DynMesh slot),
        // so a part needs a full rotation, not just the yaw of iXform.w. The yaw
        // field of iXform is ignored by this stage.
        public static const VS_INSTANCED_COLOR_ROT:String =
            "#version 300 es\n" +
            "layout(location = 0) in vec3 aPos;\n" +
            "layout(location = 1) in vec3 aNormal;\n" +
            "layout(location = 2) in vec2 aUV;\n" +
            "layout(location = 3) in vec4 iXform;\n" +
            "layout(location = 4) in vec4 iSize;\n" +
            "layout(location = 5) in vec4 iColor;\n" +
            "layout(location = 6) in vec4 iRot;\n" +
            "uniform mat4 modelMatrix;\n" +
            "uniform mat4 modelViewMatrix;\n" +
            "uniform mat4 projectionMatrix;\n" +
            "out vec3 vWorld;\n" +
            "out vec3 vNormal;\n" +
            "out vec2 vUV;\n" +
            "out float vDepth;\n" +
            "out vec4 vColor;\n" +
            "void main() {\n" +
            "  vColor = iColor;\n" +
            "  vec3 q = iRot.xyz;\n" +
            "  float qw = iRot.w;\n" +
            "  vec3 lp = aPos * iSize.xyz;\n" +
            "  vec3 t = 2.0 * cross(q, lp);\n" +
            "  vec3 rp = lp + qw * t + cross(q, t);\n" +
            "  vec3 wp = iXform.xyz + rp;\n" +
            "  vec4 world = modelMatrix * vec4(wp, 1.0);\n" +
            "  vWorld = world.xyz;\n" +
            "  vec3 tn = 2.0 * cross(q, aNormal);\n" +
            "  vec3 rn = aNormal + qw * tn + cross(q, tn);\n" +
            "  vNormal = mat3(modelMatrix) * rn;\n" +
            "  vUV = aUV;\n" +
            "  vec4 mv = modelViewMatrix * vec4(wp, 1.0);\n" +
            "  vDepth = -mv.z;\n" +
            "  gl_Position = projectionMatrix * mv;\n" +
            "}\n";

        public static const FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "in vec3 vWorld;\n" +
            "in vec3 vNormal;\n" +
            "in vec2 vUV;\n" +
            "in float vDepth;\n" +
            // Batch 23: per-instance tint (VS_INSTANCED_COLOR); the other stages
            // write (1,1,1,1), so the multiply is a no-op for them.
            "in vec4 vColor;\n" +
            "uniform vec3 uColor;\n" +
            "uniform float uOpacity;\n" +
            "uniform vec3 uEmissive;\n" +
            "uniform float uEmissiveIntensity;\n" +
            "uniform float uRoughness;\n" +
            "uniform float uMetalness;\n" +
            "uniform float uAlphaTest;\n" +
            "uniform int uHasMap;\n" +
            "uniform int uHasEmissiveMap;\n" +
            "uniform sampler2D uMap;\n" +
            "uniform sampler2D uEmissiveMap;\n" +
            "uniform vec3 uSunDir;\n" +
            "uniform vec3 uSunColor;\n" +
            "uniform vec3 uFillDir;\n" +
            "uniform vec3 uFillColor;\n" +
            "uniform vec3 uAmbient;\n" +
            "uniform vec3 cameraPosition;\n" +
            "uniform sampler2D uEnvMap;\n" +
            "uniform int uHasEnv;\n" +
            "uniform float uEnvIntensity;\n" +
            // The sun's shadow map (CityShadow renders it into an R32F target).
            // uShadowMatrix is bias * lightVP, so the lookup is one mat4 multiply
            // of the world position; the ortho w is 1 and needs no divide.
            "uniform sampler2D uShadowMap;\n" +
            "uniform mat4 uShadowMatrix;\n" +
            "uniform int uShadowOn;\n" +
            "uniform float uShadowBias;\n" +
            "uniform float uShadowNormalBias;\n" +
            "uniform float uShadowTexel;\n" +
            "uniform float uShadowIntensity;\n" +
            "uniform int uFogOn;\n" +
            "uniform vec3 uFogColor;\n" +
            "uniform float uFogNear;\n" +
            "uniform float uFogFar;\n" +
            "uniform int uToneMode;\n" +
            // Planar reflection of the scene across the road plane (CityReflection
            // renders a mirror camera into uReflectionMap). Sampled in screen space
            // and blended in DISPLAY space so the reflection -- already tone-mapped
            // and sRGB-encoded in its own pass -- is not tone-mapped a second time.
            "uniform sampler2D uReflectionMap;\n" +
            "uniform int uHasReflection;\n" +
            "uniform vec2 uResolution;\n" +
            "uniform float uReflectStrength;\n" +
            // Screen-space half-length of the vertical smear applied to the mirror
            // target. Wet asphalt is NOT a mirror: the micro-roughness stretches a
            // reflection along the view direction, which on screen is vertical.
            "uniform float uReflectBlur;\n" +
            // Curtain-wall reflection probe (CityProbe): four 90-degree horizontal
            // faces rendered from an anchor near the camera. A glass wall reflects the
            // buildings across the street, not just the sky the env probe can give.
            "uniform sampler2D uProbePx;\n" +
            "uniform sampler2D uProbeNx;\n" +
            "uniform sampler2D uProbePz;\n" +
            "uniform sampler2D uProbeNz;\n" +
            "uniform int uHasProbe;\n" +
            "uniform float uProbeStrength;\n" +
            "out vec4 fragColor;\n" +
            "const float PI = 3.141592653589793;\n" +
            "vec3 srgbToLinear(vec3 c) {\n" +
            "  return pow((c + 0.055) / 1.055, vec3(2.4));\n" +
            "}\n" +
            "vec3 linearToSrgb(vec3 c) {\n" +
            "  c = clamp(c, 0.0, 1.0);\n" +
            "  return clamp(pow(c, vec3(1.0 / 2.4)) * 1.055 - 0.055, 0.0, 1.0);\n" +
            "}\n" +
            // The shared r187 operator family (kit). PARS declares toneMappingExposure
            // and defines Linear / Reinhard / Cineon / ACESFilmic / AgX / Neutral.
            ToneMappingChunks.PARS +
            // Uniform-branch dispatcher: one compiled program serves every operator,
            // so switching the panel select costs nothing (no 51-program recompile).
            // The numbers are AGALRenderer's / ToneMappingChunks' r187 constants.
            "vec3 toneMapColor(vec3 c) {\n" +
            "  if (uToneMode == 1) return LinearToneMapping(c);\n" +
            "  if (uToneMode == 2) return ReinhardToneMapping(c);\n" +
            "  if (uToneMode == 3) return CineonToneMapping(c);\n" +
            "  if (uToneMode == 4) return ACESFilmicToneMapping(c);\n" +
            "  if (uToneMode == 6) return AgXToneMapping(c);\n" +
            "  if (uToneMode == 7) return NeutralToneMapping(c);\n" +
            "  return c;\n" +
            "}\n" +
            "float D_GGX(float NoH, float a) {\n" +
            "  float c = (NoH * a * a - NoH) * NoH + 1.0;\n" +
            "  return a * a / (PI * c * c);\n" +
            "}\n" +
            "float V_GGX(float NoL, float NoV, float a) {\n" +
            "  float a2 = a * a;\n" +
            "  float gv = NoL * sqrt(NoV * NoV * (1.0 - a2) + a2);\n" +
            "  float gl = NoV * sqrt(NoL * NoL * (1.0 - a2) + a2);\n" +
            "  return 0.5 / max(gv + gl, 1e-6);\n" +
            "}\n" +
            "vec3 F_Schlick(vec3 f0, float VoH) {\n" +
            "  float f = pow(1.0 - VoH, 5.0);\n" +
            "  return f0 + (vec3(1.0) - f0) * f;\n" +
            "}\n" +
            "vec3 directLight(vec3 N, vec3 V, vec3 L, vec3 rColor, vec3 f0,\n" +
            "                 vec3 diffuse, float roughness) {\n" +
            "  float NoL = dot(N, L);\n" +
            "  if (NoL <= 0.0) return vec3(0.0);\n" +
            "  vec3 H = normalize(L + V);\n" +
            "  float NoV = max(dot(N, V), 1e-4);\n" +
            "  float NoH = max(dot(N, H), 0.0);\n" +
            "  float VoH = max(dot(V, H), 0.0);\n" +
            "  float alpha = max(roughness * roughness, 1e-4);\n" +
            "  vec3 F = F_Schlick(f0, VoH);\n" +
            "  float D = D_GGX(NoH, alpha);\n" +
            "  float Vis = V_GGX(NoL, NoV, alpha);\n" +
            "  vec3 specular = D * Vis * F;\n" +
            "  vec3 kd = vec3(1.0) - F;\n" +
            "  return (kd * diffuse / PI + specular) * rColor * NoL;\n" +
            "}\n" +
            // Shadow lookup. The receiver is offset along its normal (normalBias,
            // world units) before projecting, which keeps a grazing facade from
            // shadowing itself; the constant bias then nudges the compared depth.
            // 3x3 PCF over point-sampled float depth: the map is NOT bilinear
            // filtered (interpolating two depths across a silhouette is wrong),
            // the softening comes from averaging nine binary comparisons instead.
            // Outside the light frustum the term is 1 (lit) -- the cascade only
            // covers the shot's extent, and the fog hides the boundary.
            "float shadowTerm(vec3 wp, vec3 N) {\n" +
            "  if (uShadowOn == 0) return 1.0;\n" +
            "  vec4 sc = uShadowMatrix * vec4(wp + N * uShadowNormalBias, 1.0);\n" +
            "  if (sc.x < 0.0 || sc.x > 1.0 || sc.y < 0.0 || sc.y > 1.0 || sc.z > 1.0) return 1.0;\n" +
            "  float ref = sc.z + uShadowBias;\n" +
            "  float sum = 0.0;\n" +
            "  for (int y = -1; y <= 1; y++) {\n" +
            "    for (int x = -1; x <= 1; x++) {\n" +
            "      float d = texture(uShadowMap, sc.xy + vec2(float(x), float(y)) * uShadowTexel).r;\n" +
            "      sum += ref > d ? 0.0 : 1.0;\n" +
            "    }\n" +
            "  }\n" +
            "  // DirectionalLightShadow.intensity (M42): r187 mixes the shadow factor\n" +
            "  // toward 1 by it (mix(1.0, shadow, shadowIntensity)), so 0 = lit and 1 =\n" +
            "  // full shadow; values outside 0..1 extrapolate exactly like three.js.\n" +
            "  return mix(1.0, sum / 9.0, uShadowIntensity);\n" +
            "}\n" +
            // ---- wet-road helpers
            //
            // WHY A BLUR AT ALL. A sharp mirror sample reads as glass, not water. Real
            // wet asphalt is micro-rough, so the reflected scene is smeared along the
            // view direction; on a road seen from standing height that smear is
            // (almost exactly) vertical in screen space, so four extra taps offset in
            // uv.y -- widening with distance, where the grazing angle compresses the
            // reflected detail the most -- buy the look for five fetches.
            //
            // WHY A WETNESS MASK. The reference's road is not uniformly wet: the
            // reflection appears in patches and disappears where the asphalt is dry.
            // Two octaves of a value hash over WORLD x-z give a stationary patch
            // pattern (it does not swim when the camera moves, unlike a screen-space
            // mask), and dry patches simply keep their lit asphalt colour.
            "float wetHash(vec2 p) {\n" +
            "  return fract(sin(dot(p, vec2(41.31, 289.17))) * 43758.5453);\n" +
            "}\n" +
            "float wetNoise(vec2 p) {\n" +
            "  vec2 i = floor(p); vec2 f = fract(p);\n" +
            "  f = f * f * (3.0 - 2.0 * f);\n" +
            "  float a = wetHash(i);\n" +
            "  float b = wetHash(i + vec2(1.0, 0.0));\n" +
            "  float c = wetHash(i + vec2(0.0, 1.0));\n" +
            "  float d = wetHash(i + vec2(1.0, 1.0));\n" +
            "  return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);\n" +
            "}\n" +
            "vec3 wetReflection(vec2 suv, float spread) {\n" +
            "  vec3 c = texture(uReflectionMap, suv).rgb * 0.4;\n" +
            "  c += texture(uReflectionMap, suv + vec2(0.0, spread)).rgb * 0.2;\n" +
            "  c += texture(uReflectionMap, suv - vec2(0.0, spread)).rgb * 0.2;\n" +
            "  c += texture(uReflectionMap, suv + vec2(0.0, spread * 2.0)).rgb * 0.1;\n" +
            "  c += texture(uReflectionMap, suv - vec2(0.0, spread * 2.0)).rgb * 0.1;\n" +
            "  return c;\n" +
            "}\n" +
            // Curtain-wall reflection probe (CityProbe). Four 90-degree horizontal
            // faces rendered from an anchor near the camera. Each face is an ordinary
            // perspective image, so direction -> uv is a perspective divide, not an
            // angle: for the +-X pair uv.x = 0.5 + 0.5*R.z/R.x, for the +-Z pair
            // uv.x = 0.5 - 0.5*R.x/R.z, and uv.y = 0.5 + 0.5*R.y/|axis| (the right
            // vectors are +Z, -Z, -X, +X -- what lookAt with up +Y produces).
            // The faces cover +-45 deg of elevation; above that the lookup fades to
            // the sky dome (high reflection vectors should see sky only anyway).
            // The colours are DISPLAY-encoded: the probe pass ran the same tone map
            // and sRGB tail, so main() blends them next to the road reflection.
            "vec3 probeColor(vec3 R) {\n" +
            "  float ax = abs(R.x);\n" +
            "  float az = abs(R.z);\n" +
            "  vec3 c;\n" +
            "  if (ax >= az) {\n" +
            "    vec2 uv = vec2(0.5 + 0.5 * R.z / R.x, 0.5 + 0.5 * R.y / ax);\n" +
            "    if (R.x > 0.0) c = texture(uProbePx, uv).rgb;\n" +
            "    else c = texture(uProbeNx, uv).rgb;\n" +
            "  } else {\n" +
            "    vec2 uv2 = vec2(0.5 - 0.5 * R.x / R.z, 0.5 + 0.5 * R.y / az);\n" +
            "    if (R.z > 0.0) c = texture(uProbePz, uv2).rgb;\n" +
            "    else c = texture(uProbeNz, uv2).rgb;\n" +
            "  }\n" +
            "  float el = R.y / max(length(R), 1e-5);\n" +
            "  float wSky = smoothstep(0.42, 0.66, el);\n" +
            "  if (uHasEnv != 0) {\n" +
            "    if (wSky > 0.0) {\n" +
            "      vec2 euv = vec2(atan(R.z, R.x) / (2.0 * PI) + 0.5, acos(clamp(R.y, -1.0, 1.0)) / PI);\n" +
            "      c = mix(c, texture(uEnvMap, euv).rgb, wSky);\n" +
            "    }\n" +
            "  }\n" +
            "  return c;\n" +
            "}\n" +
            "void main() {\n" +
            "  vec3 texel = vec3(1.0);\n" +
            "  float alpha = uOpacity;\n" +
            "  if (uHasMap != 0) {\n" +
            "    vec4 t = texture(uMap, vUV);\n" +
            "    texel = srgbToLinear(t.rgb);\n" +
            "    alpha *= t.a;\n" +
            "  }\n" +
            "  if (alpha < uAlphaTest) discard;\n" +
            "  vec3 albedo = uColor * vColor.rgb * texel;\n" +
            "  vec3 N = normalize(vNormal);\n" +
            "  vec3 V = normalize(cameraPosition - vWorld);\n" +
            "  if (dot(N, V) < 0.0) N = -N;\n" +
            "  vec3 f0 = mix(vec3(0.04), albedo, uMetalness);\n" +
            "  vec3 diffuse = albedo * (1.0 - uMetalness);\n" +
            "  float sh = shadowTerm(vWorld, N);\n" +
            "  vec3 color = vec3(0.0);\n" +
            // Only the sun is shadowed; the fill is the shadowless sky stand-in.
            "  color += directLight(N, V, uSunDir, uSunColor, f0, diffuse, uRoughness) * sh;\n" +
            "  color += directLight(N, V, uFillDir, uFillColor, f0, diffuse, uRoughness);\n" +
            "  color += uAmbient * diffuse / PI;\n" +
            "  if (uHasEnv != 0) {\n" +
            "    // Equirectangular lookup of the sky dome texture. R.y = +1 is the zenith and\n" +
            "    // SphereGeometry's v = 0 is the zenith too, so the acos term needs no flip.\n" +
            "    // Mirror term only: an irradiance term would double-count the ambient the\n" +
            "    // lighting rig already supplies (three.js keeps IBL and AmbientLight apart;\n" +
            "    // here both come from the same sky), so the probe is the specular half of the\n" +
            "    // split sum. One mip, no chain -- roughness instead scales uEnvIntensity.\n" +
            "    // \n" +
            "    vec3 R = reflect(-V, N);\n" +
            "    vec2 euv = vec2(atan(R.z, R.x) / (2.0 * PI) + 0.5,\n" +
            "                    acos(clamp(R.y, -1.0, 1.0)) / PI);\n" +
            "    vec3 env = srgbToLinear(texture(uEnvMap, euv).rgb);\n" +
            "    float envVoH = max(dot(N, V), 0.0);\n" +
            // On the road the planar reflection already carries the reflected sky
            // (that is what its target was rendered from), so adding the probe on
            // top would count the same radiance twice -- the same mistake the
            // diffuse*0.35 term made, one term over. The probe keeps serving every
            // surface that has no mirror pass, which is all the rest.
            "    float envW = uHasReflection != 0 ? 0.0 : 1.0;\n" +
            "    color += env * F_Schlick(f0, envVoH) * uEnvIntensity * envW;\n" +
            "  }\n" +
            "  if (uHasEmissiveMap != 0) {\n" +
            "    vec3 e = srgbToLinear(texture(uEmissiveMap, vUV).rgb);\n" +
            "    color += uEmissive * e * uEmissiveIntensity;\n" +
            "  } else {\n" +
            "    color += uEmissive * uEmissiveIntensity;\n" +
            "  }\n" +
            "  if (uFogOn != 0) {\n" +
            "    float f = smoothstep(uFogNear, uFogFar, vDepth);\n" +
            "    color = mix(color, uFogColor, f);\n" +
            "  }\n" +
            "  color = toneMapColor(color);\n" +
            "  vec3 outSrgb = linearToSrgb(color);\n" +
            "  if (uHasReflection != 0) {\n" +
            "    vec2 suv = gl_FragCoord.xy / uResolution;\n" +
            // Grazing angle both widens the smear and lengthens it: the same surface
            // detail is compressed into fewer screen pixels the further away it is.
            "    float smear = uReflectBlur * clamp(1.0 + vDepth * 0.006, 1.0, 3.0);\n" +
            "    vec3 reflSrgb = wetReflection(suv, smear);\n" +
            "    float fres = F_Schlick(vec3(0.04), max(dot(N, V), 0.0)).r;\n" +
            "    float wet = wetNoise(vWorld.xz * 0.16) * 0.62 + wetNoise(vWorld.xz * 0.85) * 0.38;\n" +
            "    wet = mix(0.30, 1.0, smoothstep(0.34, 0.72, wet));\n" +
            "    outSrgb = mix(outSrgb, reflSrgb, clamp(fres * uReflectStrength * wet, 0.0, 0.85));\n" +
            "  }\n" +
            // Curtain-wall reflection: same display-space blend as the road, with
            // glass's own Fresnel (f0 0.06 -- coated glazing reflects more than bare
            // glass's 0.04, so the reflection reads at normal incidence too).
            "  if (uHasProbe != 0) {\n" +
            "    vec3 PR = reflect(-V, N);\n" +
            "    vec3 pc = probeColor(PR);\n" +
            "    float pNoV = max(dot(N, V), 0.0);\n" +
            "    float pfres = F_Schlick(vec3(0.06), pNoV).r;\n" +
            "    outSrgb = mix(outSrgb, pc, clamp(pfres * uProbeStrength, 0.0, 0.9));\n" +
            "  }\n" +
            "  fragColor = vec4(outSrgb, alpha);\n" +
            "}\n";


        // ---- the unlit pass: sky dome, billboards, lamp heads, subway mouths, crown
        //
        // WHY THESE ALSO RUN THROUGH THE NATIVE CHANNEL. They are MeshBasicMaterial, so
        // they need no lighting -- but leaving them on AGAL keeps a SECOND renderer live
        // in the same frame, and that is not free: every channel switch re-enters
        // Context3D_submit, which rebinds the AGAL program's t0..t7, re-validates its
        // sampler flags and can fire the AGAL lazy compile. With these nine draws on the
        // native path the frame has exactly one renderer, and `calls=` (the AGAL counter)
        // goes to 0 -- which is also the cleanest possible proof that nothing fell back.
        //
        // The tail is three.js's: fog -> ACES(exposure) -> sRGB, the same order the lit
        // shader uses, so an unlit surface and a lit one agree on how a colour leaves
        // the pipeline.
        public static const UNLIT_VS:String =
            "#version 300 es\n" +
            "in vec3 aPos;\n" +
            "in vec2 aUV;\n" +
            "uniform mat4 projectionMatrix;\n" +
            "uniform mat4 modelViewMatrix;\n" +
            "out vec2 vUV;\n" +
            "out float vDepth;\n" +
            "out vec4 vColor;\n" +
            "void main() {\n" +
            "  vColor = vec4(1.0);\n" +
            "  vec4 mv = modelViewMatrix * vec4(aPos, 1.0);\n" +
            "  vDepth = -mv.z;\n" +
            "  vUV = aUV;\n" +
            "  gl_Position = projectionMatrix * mv;\n" +
            "}\n";

        // Unlit + instancing (batch 20): UNLIT_VS with the per-instance streams the
        // lit instanced stage and CityShadow.SOLID_INST_VS already use. aPos is
        // scaled by iSize, rotated by iXform.w (yaw) and placed at iXform.xyz, the
        // same arithmetic as VS_INSTANCED. Carries the cobra-head LED lens and the
        // pedestrian post-top globe: ~5,200 instances each of one unit mesh, which
        // is why they are instanced instead of welded into the static buckets.
        public static const UNLIT_INST_VS:String =
            "#version 300 es\n" +
            "layout(location = 0) in vec3 aPos;\n" +
            "layout(location = 2) in vec2 aUV;\n" +
            "layout(location = 3) in vec4 iXform;\n" +
            "layout(location = 4) in vec4 iSize;\n" +
            "uniform mat4 projectionMatrix;\n" +
            "uniform mat4 modelViewMatrix;\n" +
            "out vec2 vUV;\n" +
            "out float vDepth;\n" +
            "out vec4 vColor;\n" +
            "void main() {\n" +
            "  vColor = vec4(1.0);\n" +
            "  vec3 lp = aPos * iSize.xyz;\n" +
            "  float c = cos(iXform.w);\n" +
            "  float s = sin(iXform.w);\n" +
            "  vec3 wp = vec3(iXform.x + lp.x * c + lp.z * s, iXform.y + lp.y, iXform.z - lp.x * s + lp.z * c);\n" +
            "  vec4 mv = modelViewMatrix * vec4(wp, 1.0);\n" +
            "  vDepth = -mv.z;\n" +
            "  vUV = aUV;\n" +
            "  gl_Position = projectionMatrix * mv;\n" +
            "}\n";

        // Unlit + instancing + per-instance colour (batch 23): the lamp boxes
        // (tail / brake / turn / reverse / police bar) carry their own brightness
        // in iColor: the batch material is one white MeshBasicMaterial and each
        // instance writes the colour / intensity the reference's shader would.
        public static const UNLIT_INST_COLOR_VS:String =
            "#version 300 es\n" +
            "layout(location = 0) in vec3 aPos;\n" +
            "layout(location = 2) in vec2 aUV;\n" +
            "layout(location = 3) in vec4 iXform;\n" +
            "layout(location = 4) in vec4 iSize;\n" +
            "layout(location = 5) in vec4 iColor;\n" +
            "uniform mat4 projectionMatrix;\n" +
            "uniform mat4 modelViewMatrix;\n" +
            "out vec2 vUV;\n" +
            "out float vDepth;\n" +
            "out vec4 vColor;\n" +
            "void main() {\n" +
            "  vColor = iColor;\n" +
            "  vec3 lp = aPos * iSize.xyz;\n" +
            "  float c = cos(iXform.w);\n" +
            "  float s = sin(iXform.w);\n" +
            "  vec3 wp = vec3(iXform.x + lp.x * c + lp.z * s, iXform.y + lp.y, iXform.z - lp.x * s + lp.z * c);\n" +
            "  vec4 mv = modelViewMatrix * vec4(wp, 1.0);\n" +
            "  vDepth = -mv.z;\n" +
            "  vUV = aUV;\n" +
            "  gl_Position = projectionMatrix * mv;\n" +
            "}\n";

        public static const UNLIT_FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "in vec2 vUV;\n" +
            "in float vDepth;\n" +
            "in vec4 vColor;\n" +
            "uniform vec3 uColor;\n" +
            "uniform float uOpacity;\n" +
            "uniform float uAlphaTest;\n" +
            "uniform int uHasMap;\n" +
            "uniform sampler2D uMap;\n" +
            "uniform int uFogOn;\n" +
            "uniform vec3 uFogColor;\n" +
            "uniform float uFogNear;\n" +
            "uniform float uFogFar;\n" +
            // WHY NO TONE MAPPING ON THE UNLIT PASS. These surfaces carry colours
            // authored as final pixels: the sky gradient is painted straight into a
            // BitmapData, the LED walls and shop fascia are sRGB bitmaps, and the
            // lamp heads are one flat value. Running them through ACES(exposure) --
            // which the lit pass needs -- lifted the sky about 30 code values
            // towards white and greyed the blue out of it (measured at one pixel:
            // 166,195,217 -> 199,219,233). So this pass is a straight multiply plus
            // a fog mix, and its output is already display-referred; that also means
            // it declares no uExposure at all (a uniform the compiler drops cannot
            // be set -- as_shader_set_uniform_vec would throw ArgumentError 2008).
            "out vec4 fragColor;\n" +
            "void main() {\n" +
            "  vec3 color = uColor * vColor.rgb;\n" +
            "  float alpha = uOpacity;\n" +
            "  if (uHasMap != 0) {\n" +
            "    vec4 t = texture(uMap, vUV);\n" +
            "    color *= t.rgb;\n" +
            "    alpha *= t.a;\n" +
            "  }\n" +
            "  if (alpha < uAlphaTest) discard;\n" +
            "  if (uFogOn != 0) {\n" +
            "    float f = smoothstep(uFogNear, uFogFar, vDepth);\n" +
            "    color = mix(color, uFogColor, f);\n" +
            "  }\n" +
            "  fragColor = vec4(color, alpha);\n" +
            "}\n";


        // Walk a finished scene graph and mirror every lit material. Returns the set
        // to sync (empty when the build has no native channel -- then nothing is
        // swapped and the AGAL path draws the city exactly as before).
        public static function install(root:Object3D):CityNativeSet
        {
            var set:CityNativeSet = new CityNativeSet();
            addTree(set, root);
            return set;
        }

        // Mirror every lit mesh under `root` into `set`. Separate from install() because
        // the city is NOT the whole scene: Traffic and Crowd build their meshes in the
        // same frame but after `_city.root` exists, and leaving them out meant their
        // MeshStandardMaterials kept drawing through the AGAL standard program -- a
        // measured 19 AGAL draws per frame next to the 31 native ones, which looked
        // exactly like "the native channel is not used".
        public static function addTree(set:CityNativeSet, root:Object3D):void
        {
            if (set == null || root == null) return;
            root.traverse(function(o:Object3D):void
            {
                var mesh:Mesh = o as Mesh;
                if (mesh == null) return;
                var std:MeshStandardMaterial = mesh.material as MeshStandardMaterial;
                if (std != null)
                {
                    // E6 instancing: a geometry carrying the per-instance streams
                    // (DynMesh's unit-box batch) needs the instanced vertex stage.
                    var instanced:Boolean = (mesh.geometry != null && mesh.geometry.getAttribute("iXform") != null);
                    var vcol:Boolean = (mesh.geometry != null && mesh.geometry.getAttribute("iColor") != null);
                    // Batch 24: a quaternion stream (PedRender) selects VS_INSTANCED_COLOR_ROT.
                    var vrot:Boolean = (mesh.geometry != null && mesh.geometry.getAttribute("iRot") != null);
                    var mirror:ShaderMaterial = set.mirror(std, instanced, vcol, vrot);
                    if (mirror != null) mesh.material = mirror;
                    return;
                }
                // Unlit surfaces (sky dome, billboards, lamp heads, subway mouths,
                // crowns) have their own mirror: same channel, no lighting terms.
                var basic:MeshBasicMaterial = mesh.material as MeshBasicMaterial;
                if (basic == null) return;
                var uInst:Boolean = (mesh.geometry != null && mesh.geometry.getAttribute("iXform") != null);
                var uCol:Boolean = (mesh.geometry != null && mesh.geometry.getAttribute("iColor") != null);
                var um:ShaderMaterial = set.mirrorBasic(basic, uInst, uCol);
                if (um != null) mesh.material = um;
            });
        }

        // The sampler state for a map, taken from the TEXTURE's own fields rather than
        // guessed. Returns the channel's general `wrap/filter/mip` token.
        //
        // WHY IT IS NOT JUST "repeat". Every one of these three axes has a wrong answer
        // that is invisible in a screenshot until it is very visible:
        //   * wrap -- a facade tiled 40 times across an 80 m wall needs RepeatWrapping,
        //     the storefront strip is clamped in T;
        //   * mip  -- a tiled road without a chain moires at distance, while a mip
        //     filter on a texture that has NO chain makes the backend drop the whole
        //     draw (AIR's rule, and the native channel inherits it -- the 4x64 signal
        //     strip is `generateMipmaps = false`, and asking for mips on it deleted the
        //     entire street light);
        //   * filter -- nearest minification is nearest, not linear.
        // So the token is derived, and the renderer executes it verbatim.
        public static function samplerModeFor(map:Texture):String
        {
            if (map == null) return "";
            var repeat:Boolean = (map.wrapS == Texture.RepeatWrapping || map.wrapT == Texture.RepeatWrapping);
            var nearest:Boolean = (map.minFilter == Texture.NearestFilter
                                   || map.minFilter == Texture.NearestMipmapNearestFilter
                                   || map.minFilter == Texture.NearestMipmapLinearFilter);
            // A 1x1 has no chain to build, so a mip filter on it would drop the draw
            // (this is the same trap AGALRenderer's upload path documents).
            var sized:Boolean = (map.image == null
                                 || map.image.width > 1 || map.image.height > 1);
            var mip:String = "none";
            if (map.generateMipmaps && sized)
            {
                if (map.minFilter == Texture.LinearMipmapLinearFilter
                    || map.minFilter == Texture.NearestMipmapLinearFilter) mip = "linear";
                else if (map.minFilter == Texture.LinearMipmapNearestFilter
                         || map.minFilter == Texture.NearestMipmapNearestFilter) mip = "nearest";
            }
            return (repeat ? "repeat" : "clamp") + "/" + (nearest ? "nearest" : "linear") + "/" + mip;
        }
    }
}