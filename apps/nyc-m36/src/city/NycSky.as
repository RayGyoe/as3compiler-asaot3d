// NycSky -- physical SkyMesh (three r188 SkyNode: Preetham + Beer-Powder volumetric
// clouds) plus lighting.js colorNode wrapper (uSkyExposure, uNightFactor and the
// multiple-scattered / light-pollution glow layer).
//
// Reference: slop-newyork@3c90d3d js/lighting.js lines 220-255, 394-406 and
// three@0.188.0 examples/jsm/objects/SkyMesh.js (MIT, archived in
// temp/refnew/three-0.188-src/SkyMesh.js). Drawn as a fullscreen pass on sceneColor
// pixels whose shared depth is background (equivalent to SkyMesh's far-plane box
// with depthTest=true and depthWrite=false: applied after the DeferredBackground
// copy and before Forward meshes). Outputs linear HDR (pre-tonemap, pre-exposure).
package city
{
    import flash.display3D.Context3D;
    import flash.display3D.Context3DMipFilter;
    import flash.display3D.Context3DNative;
    import flash.display3D.Context3DTextureFilter;
    import flash.display3D.Context3DVertexBufferFormat;
    import flash.display3D.Context3DWrapMode;
    import flash.display3D.IndexBuffer3D;
    import flash.display3D.NativeProgram3D;
    import flash.display3D.VertexBuffer3D;
    import flash.display3D.textures.Texture;
    import flash.utils.ByteArray;

    import asaot.three.materials.Material;
    import asaot.three.materials.ShaderMaterial;

    public class NycSky
    {
        public var material:ShaderMaterial = null;
        public var noiseTex:Texture = null;

        public static const NOISE_SIZE:int = 512;
        public static const NOISE_CELLS:Number = 32.0;
        public static const SKY_SUN_MIN_Y:Number = -0.026176948307873153; // sin(-1.5 deg)
        private static const OCTAVE_LEVEL:Number = 1.0566;

        private var _c:Context3D;
        private var _n:Context3DNative;
        private var _built:Boolean = false;

        public function NycSky(c:Context3D, n:Context3DNative)
        {
            _c = c;
            _n = n;
            noiseTex = bakeCloudNoise(c, n);
            material = new ShaderMaterial();
            material.name = "NycSkyMesh";
            material.vertexShader = FULLSCREEN_VS;
            material.fragmentShader = SKY_FS;
            material.lights = false;
            material.transparent = false;
            material.depthTest = false;
            material.depthWrite = false;
            material.side = Material.DoubleSide;
            material.uniforms = {
                uCamWorld: { value: new Vector.<Number>() },
                uProjInv: { value: new Vector.<Number>() },
                uCamPos: { value: [0, 10, 0] },
                uCamDir: { value: [0, 0, -1] },
                uPixelAngle: { value: 0.001 },
                uTime: { value: 0.0 },
                uCloudNoise: { value: noiseTex },
                uDepth: { value: null },
                uRayleigh: { value: 3.0 },
                uTurbidity: { value: 2.0 },
                uMieCoefficient: { value: 0.03 },
                uMieDirectionalG: { value: 0.7 },
                uMieDirectionalGSpread: { value: [0, 0, 0] },
                uMieColor: { value: [0.451084, 0.681483, 1.0] },
                uMieAlbedo: { value: [1, 1, 1] },
                uAbsorptionScale: { value: 1.0 },
                uAbsorptionColor: { value: [0.3125, 1.0, 0.04375] },
                uSunPosition: { value: [0, 0.1, -1] },
                uSunSize: { value: 1.0 },
                uCloudScale: { value: 0.00018 },
                uCloudSpeed: { value: 0.000015 },
                uCloudCoverage: { value: 0.36 },
                uCloudDensity: { value: 0.38 },
                uCloudElevation: { value: 0.52 },
                uShowSunDisc: { value: 1.0 },
                uSkyExposure: { value: 0.25 },
                uNightFactor: { value: 0.0 },
                uGlowZenith: { value: [0, 0, 0] },
                uGlowHorizon: { value: [0, 0, 0] }
            };
            material.samplers = {
                uCloudNoise: "repeat/linear/miplinear",
                uDepth: "clamp/nearest/none"
            };
            // Fill identity matrices into the Vector slots so NSR never sees length 0.
            var idv:Vector.<Number> = makeMat16(1);
            material.uniforms["uCamWorld"]["value"] = copyMat16(idv);
            material.uniforms["uProjInv"]["value"] = copyMat16(idv);
            _built = true;
        }

        public function get built():Boolean { return _built && noiseTex != null && material != null; }

        // Fill sky uniforms for one frame. depthTex is the shared depth32f attachment;
        // camWorld = camera.matrixWorld.elements (16, col-major), projInv = inverse
        // projection (16), proj5 = projectionMatrix.elements[5], renderH = pass height,
        // timeSec = elapsed seconds (reference TSL time), ls = LightPresets state.
        public function fillUniforms(depthTex:Texture, camWorld:Vector.<Number>, projInv:Vector.<Number>,
                                     proj5:Number, renderH:int, timeSec:Number, ls:Object):void
        {
            var u:Object = material.uniforms;
            u["uCamWorld"]["value"] = copyMat16(camWorld);
            u["uProjInv"]["value"] = copyMat16(projInv);
            u["uDepth"]["value"] = depthTex;
            put3(u, "uCamPos", camWorld[12], camWorld[13], camWorld[14]);
            // cameraDirection = -column 2 of matrixWorld (SkyMesh viewDirection)
            var cx:Number = -camWorld[8], cy:Number = -camWorld[9], cz:Number = -camWorld[10];
            var cl:Number = Math.sqrt(cx * cx + cy * cy + cz * cz);
            if (cl < 1e-8) cl = 1.0;
            put3(u, "uCamDir", cx / cl, cy / cl, cz / cl);
            var p5:Number = proj5 > 0 ? proj5 : -proj5;
            if (p5 < 1e-6) p5 = 1.0;
            u["uPixelAngle"]["value"] = 2.0 / (p5 * Number(Math.max(1, renderH)));
            u["uTime"]["value"] = timeSec;

            if (ls != null)
            {
                u["uMieCoefficient"]["value"] = Number(ls["mie"]);
                u["uCloudCoverage"]["value"] = Number(ls["cloudCoverage"]);
                u["uCloudDensity"]["value"] = Number(ls["cloudDensity"]);
                u["uSkyExposure"]["value"] = Number(ls["skyExposure"]);
                u["uNightFactor"]["value"] = Number(ls["nightFactor"]);
                var gz:Array = ls["glowZenith"] as Array;
                var gh:Array = ls["glowHorizon"] as Array;
                if (gz != null && gz.length >= 3) put3(u, "uGlowZenith", Number(gz[0]), Number(gz[1]), Number(gz[2]));
                if (gh != null && gh.length >= 3) put3(u, "uGlowHorizon", Number(gh[0]), Number(gh[1]), Number(gh[2]));

                // lighting.js applyState lines 398-402: sunDir clamped to SKY_SUN_MIN_Y.
                var sd:Array = ls["sunDir"] as Array;
                if (sd != null && sd.length >= 3)
                {
                    var sx:Number = Number(sd[0]), sy:Number = Number(sd[1]), sz:Number = Number(sd[2]);
                    var sLen:Number = Math.sqrt(sx * sx + sy * sy + sz * sz);
                    if (sLen > 1e-8) { sx /= sLen; sy /= sLen; sz /= sLen; }
                    if (sy < SKY_SUN_MIN_Y)
                    {
                        var k:Number = Math.sqrt(1.0 - SKY_SUN_MIN_Y * SKY_SUN_MIN_Y) / Math.sqrt(sx * sx + sz * sz);
                        sx *= k; sz *= k; sy = SKY_SUN_MIN_Y;
                    }
                    put3(u, "uSunPosition", sx, sy, sz);
                }
            }
        }

        private static function put3(u:Object, key:String, a:Number, b:Number, c:Number):void
        {
            u[key]["value"] = [a, b, c];
        }

        private static function makeMat16(v:Number):Vector.<Number>
        {
            var out:Vector.<Number> = new Vector.<Number>(16, false);
            for (var i:int = 0; i < 16; i++) out[i] = (i % 5 == 0) ? v : 0;
            return out;
        }

        private static function copyMat16(src:Vector.<Number>):Vector.<Number>
        {
            var out:Vector.<Number> = new Vector.<Number>(16, false);
            if (src == null || src.length < 16) return makeMat16(1);
            for (var i:int = 0; i < 16; i++) out[i] = src[i];
            return out;
        }

        // ---------------------------------------------------- CPU cloud noise (512^2 R8, 10 mips)
        // SkyNode bakes rtt(noise(uv()*32)) into a RedFormat UnsignedByte texture with
        // mipmaps and RepeatWrapping. Computing level 0 at texel centers on CPU and
        // box-filtering mips with round-to-nearest reproduces the exact R8 values
        // deterministically on both backends (no GPU mipmap generator divergence).
        public static function bakeCloudNoise(c:Context3D, n:Context3DNative):Texture
        {
            var target:Texture = n.createTexture(NOISE_SIZE, NOISE_SIZE, "r8", true, true);
            var staging:Texture = n.createTexture(NOISE_SIZE, NOISE_SIZE, "r8", false, false);
            var lvls:Array = [];
            var w:int = NOISE_SIZE;
            var prev:ByteArray = null;

            for (var lv:int = 0; lv < 10; lv++)
            {
                var ba:ByteArray = new ByteArray();
                if (lv == 0)
                {
                    for (var y:int = 0; y < w; y++) {
                        for (var x:int = 0; x < w; x++) {
                            var nv:Number = cloudNoiseVal((x + 0.5) / 16.0, (y + 0.5) / 16.0);
                            var b:int = int(Math.round(Math.max(0.0, Math.min(1.0, nv)) * 255.0));
                            ba.writeByte(b);
                        }
                    }
                } else {
                    var pw:int = w * 2;
                    for (var y2:int = 0; y2 < w; y2++) {
                        for (var x2:int = 0; x2 < w; x2++) {
                            var o00:int = (y2 * 2) * pw + (x2 * 2);
                            var sum:int = int(prev[o00]) + int(prev[o00 + 1])
                                        + int(prev[o00 + pw]) + int(prev[o00 + pw + 1]);
                            ba.writeByte((sum + 2) >> 2);
                        }
                    }
                }
                ba.position = 0;
                lvls.push({ w: w, h: w, bytes: ba });
                prev = ba;
                if (w > 1) w = w >> 1; else break;
            }


            // Upload level 0 directly, levels 1..9 via r8 staging + exact texelFetch copy
            // (same verified mechanism as NycTables.uploadMipChain, with r8 staging).
            var pCopy:NativeProgram3D = n.uploadProgram(NYC_NOISE_COPY_VS, NYC_NOISE_COPY_FS);
            if (!pCopy.ok) throw new Error("cloud noise copy program failed: " + pCopy.infoLog);
            var vb:VertexBuffer3D = c.createVertexBuffer(3, 2);
            var vv:Vector.<Number> = new Vector.<Number>(6, false);
            vv[0] = -1; vv[1] = -1; vv[2] = 3; vv[3] = -1; vv[4] = -1; vv[5] = 3;
            vb.uploadFromVector(vv, 0, 3);
            var ib:IndexBuffer3D = c.createIndexBuffer(3);
            var iv:Vector.<uint> = new Vector.<uint>(3, false);
            iv[0] = 0; iv[1] = 1; iv[2] = 2;
            ib.uploadFromVector(iv, 0, 3);

            for (var i:int = 0; i < lvls.length; i++)
            {
                var m:Object = lvls[i];
                var lw:int = int(m.w), lh:int = int(m.h);
                var src:ByteArray = m.bytes as ByteArray;
                src.position = 0;
                if (i == 0)
                {
                    n.uploadTextureRegion(target, 0, 0, lw, lh, src, 0);
                } else {
                    n.uploadTextureRegion(staging, 0, 0, lw, lh, src, 0);
                    n.setRenderTargets([target], null, i);
                    c.clear(0, 0, 0, 1);
                    c.setDepthTest(false, "always");
                    c.setCulling("none");
                    c.setVertexBufferAt(0, vb, 0, Context3DVertexBufferFormat.FLOAT_2);
                    n.useProgram(pCopy);
                    n.bindTexture(pCopy, "uSrc", staging);
                    for (var u:int = 0; u < 8; u++)
                    {
                        n.setSamplerStateAtStage(1, u, Context3DWrapMode.CLAMP, Context3DTextureFilter.NEAREST, Context3DMipFilter.MIPNEAREST);
                    }
                    n.drawTriangles(pCopy, ib, 0, 1);
                }
            }
            n.setBackBuffer();
            c.setVertexBufferAt(0, null);
            staging.dispose();
            return target;
        }

        private static function fract1(v:Number):Number { return v - Math.floor(v); }

        private static function cloudGrad(ix:int, iy:int, out2:Array):void
        {
            // SkyNode gradient(): p = fract(mod(i,32).xyx * vec3(0.1031,0.1030,0.0973))
            var mx:Number = Number(((ix % 32) + 32) % 32);
            var my:Number = Number(((iy % 32) + 32) % 32);
            var px:Number = fract1(mx * 0.1031);
            var py:Number = fract1(my * 0.1030);
            var pz:Number = fract1(mx * 0.0973);
            var d:Number = px * (py + 33.33) + py * (pz + 33.33) + pz * (px + 33.33);
            px += d; py += d; pz += d;
            var a:Number = fract1((px + py) * pz) * 2.0 - 1.0;
            var b:Number = fract1((px + pz) * py) * 2.0 - 1.0;
            out2[0] = a; out2[1] = b;
        }

        public static function cloudNoiseVal(px:Number, py:Number):Number
        {
            var ix:int = Math.floor(px), iy:int = Math.floor(py);
            var fx:Number = px - ix, fy:Number = py - iy;
            var ux:Number = fx * fx * fx * (fx * (fx * 6.0 - 15.0) + 10.0);
            var uy:Number = fy * fy * fy * (fy * (fy * 6.0 - 15.0) + 10.0);
            var g:Array = [0, 0];
            cloudGrad(ix, iy, g);
            var a:Number = g[0] * fx + g[1] * fy;
            cloudGrad(ix + 1, iy, g);
            var b:Number = g[0] * (fx - 1.0) + g[1] * fy;
            cloudGrad(ix, iy + 1, g);
            var c:Number = g[0] * fx + g[1] * (fy - 1.0);
            cloudGrad(ix + 1, iy + 1, g);
            var d:Number = g[0] * (fx - 1.0) + g[1] * (fy - 1.0);
            var ab:Number = a + (b - a) * ux;
            var cd:Number = c + (d - c) * ux;
            return (ab + (cd - ab) * uy) * 1.6;
        }

        public static const FULLSCREEN_VS:String =
            "#version 300 es\n" +
            "layout(location = 0) in vec3 aPos;\n" +
            "out vec2 vUV;\n" +
            "void main() { vUV = aPos.xy * 0.5 + 0.5; gl_Position = vec4(aPos.xy, 0.0, 1.0); }\n";

        private static const NYC_NOISE_COPY_VS:String =
            "#version 300 es\n" +
            "layout(location=0) in vec2 aPos;\n" +
            "void main() { gl_Position = vec4(aPos, 0.0, 1.0); }\n";

        private static const NYC_NOISE_COPY_FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "uniform sampler2D uSrc;\n" +
            "layout(location=0) out vec4 o0;\n" +
            "void main() { o0 = vec4(texelFetch(uSrc, ivec2(gl_FragCoord.xy), 0).r, 0.0, 0.0, 1.0); }\n";

        public static const SKY_FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "in vec2 vUV;\n" +
            "out vec4 fragColor;\n" +
            "uniform mat4 uCamWorld;\n" +
            "uniform mat4 uProjInv;\n" +
            "uniform vec3 uCamPos;\n" +
            "uniform vec3 uCamDir;\n" +
            "uniform float uPixelAngle;\n" +
            "uniform float uTime;\n" +
            "uniform sampler2D uCloudNoise;\n" +
            "uniform sampler2D uDepth;\n" +
            "uniform float uRayleigh;\n" +
            "uniform float uTurbidity;\n" +
            "uniform float uMieCoefficient;\n" +
            "uniform float uMieDirectionalG;\n" +
            "uniform vec3 uMieDirectionalGSpread;\n" +
            "uniform vec3 uMieColor;\n" +
            "uniform vec3 uMieAlbedo;\n" +
            "uniform float uAbsorptionScale;\n" +
            "uniform vec3 uAbsorptionColor;\n" +
            "uniform vec3 uSunPosition;\n" +
            "uniform float uSunSize;\n" +
            "uniform float uCloudScale;\n" +
            "uniform float uCloudSpeed;\n" +
            "uniform float uCloudCoverage;\n" +
            "uniform float uCloudDensity;\n" +
            "uniform float uCloudElevation;\n" +
            "uniform float uShowSunDisc;\n" +
            "uniform float uSkyExposure;\n" +
            "uniform float uNightFactor;\n" +
            "uniform vec3 uGlowZenith;\n" +
            "uniform vec3 uGlowHorizon;\n" +
            NycShaderLib.COMMON +
            "const float S_NOISE_CELLS = 32.0;\n" +
            "const float S_OCTAVE_LEVEL = 1.0566;\n" +
            "float sSampleNoise(vec2 p, float level) { return textureLod(uCloudNoise, p / S_NOISE_CELLS, level).r; }\n" +
            "float sHash(vec2 i) {\n" +
            "  vec3 p = fract(vec3(i.x, i.y, i.x) * 0.1031);\n" +
            "  p += dot(p, p.yzx + 33.33);\n" +
            "  return fract((p.x + p.y) * p.z);\n" +
            "}\n" +
            "float sVnoise(vec2 p) {\n" +
            "  vec2 i = floor(p); vec2 f = fract(p);\n" +
            "  vec2 u = f * f * (3.0 - 2.0 * f);\n" +
            "  float a = sHash(i); float b = sHash(i + vec2(1.0, 0.0));\n" +
            "  float c = sHash(i + vec2(0.0, 1.0)); float d = sHash(i + vec2(1.0, 1.0));\n" +
            "  return mix(mix(a, b, u.x), mix(c, d, u.x), u.y) * 2.0 - 1.0;\n" +
            "}\n" +
            "vec2 sNextOctave(vec2 p, vec2 drift) {\n" +
            "  return vec2(p.x * 0.8 + p.y * 0.6, p.y * 0.8 - p.x * 0.6) * 2.08 + drift;\n" +
            "}\n" +
            "float sCloudShadow(vec2 uv, vec2 drift, float level) {\n" +
            "  vec2 p = uv * 600.0;\n" +
            "  float base = sSampleNoise(p, level) * 0.58;\n" +
            "  p = sNextOctave(p, drift);\n" +
            "  base += sSampleNoise(p, level + S_OCTAVE_LEVEL) * 0.32;\n" +
            "  return base * 0.72 + 0.5;\n" +
            "}\n" +
            "void main() {\n" +
            "  vec2 tuv = vec2(vUV.x, 1.0 - vUV.y);\n" +
            "  float depth = textureLod(uDepth, tuv, 0.0).r;\n" +
            "  if (!isBgDepth(depth)) discard;\n" +
            // view ray from unprojecting far plane (z_ndc = 1 in both D3D and GL NDC)
            "  vec2 ndc = vec2(vUV.x * 2.0 - 1.0, vUV.y * 2.0 - 1.0);\n" +
            "  vec4 vp = uProjInv * vec4(ndc, 1.0, 1.0);\n" +
            "  vec3 direction = normalize(mat3(uCamWorld) * (vp.xyz / vp.w));\n" +
            "  const vec3 totalRayleigh = vec3(5.804542996261093e-6, 1.3562911419845635e-5, 3.0265902468824876e-5);\n" +
            "  const float MieConst = 4.0790479543861094e14;\n" +
            "  const float cutoffAngle = 1.6110731556870734;\n" +
            "  const float steepness = 1.5;\n" +
            "  const float EE = 1000.0;\n" +
            "  vec3 sunDirection = normalize(uSunPosition);\n" +
            "  vec3 vSunDirection = sunDirection;\n" +
            "  float angle = sunDirection.y;\n" +
            "  float zenithAngleCos = clamp(angle, -1.0, 1.0);\n" +
            "  float sunIntensity = EE * max(0.0, 1.0 - exp(-(cutoffAngle - acos(zenithAngleCos)) / steepness));\n" +
            "  float sunCos = max(0.0, angle);\n" +
            "  float sunOzoneAirMass = 1.0 / sqrt(sunCos * sunCos + 0.004);\n" +
            "  vec3 ozoneExtinction = uAbsorptionColor * (uAbsorptionScale * 0.016);\n" +
            "  vec3 vSunE = exp(-ozoneExtinction * sunOzoneAirMass) * sunIntensity;\n" +
            "  float sunfade = 1.0 - clamp(1.0 - exp(sunDirection.y), 0.0, 1.0);\n" +
            "  float rayleighCoefficient = max(0.0, uRayleigh - (1.0 - sunfade));\n" +
            "  vec3 betaR = totalRayleigh * rayleighCoefficient;\n" +
            "  vec3 vBetaR = betaR;\n" +
            "  float concentration = 0.2 * uTurbidity * 1e-17;\n" +
            "  float totalMie = 0.434 * concentration * MieConst;\n" +
            "  vec3 betaMExt = totalMie * uMieCoefficient * uMieColor;\n" +
            "  vec3 betaM = betaMExt * uMieAlbedo;\n" +
            "  vec3 vBetaM = betaM;\n" +
            "  vec3 vBetaMExt = betaMExt;\n" +
            "  float sunCloudCos = max(0.0, angle + 0.03);\n" +
            "  float sunCloudAirMass = 2.0 / (sunCloudCos + sqrt(sunCloudCos * sunCloudCos + 0.012));\n" +
            "  vec3 vSunFex = exp(-(betaR * 4600.0 + betaMExt * 190.0) * sunCloudAirMass);\n" +
            "  const float rayleighZenithLength = 8.4e3;\n" +
            "  const float mieZenithLength = 1.25e3;\n" +
            "  const float sunAngularRadius = 0.009308389071322325;\n" +
            "  const float THREE_OVER_SIXTEENPI = 0.05968310365946075;\n" +
            "  const float ONE_OVER_FOURPI = 0.07957747154594767;\n" +
            "  float cosZenith = max(0.0, direction.y);\n" +
            "  float inverseAirmass = 1.0 / (cosZenith + 0.02739 / (cosZenith * (cosZenith * 26.0 + 18.6) + 1.0));\n" +
            "  float sR = rayleighZenithLength * inverseAirmass;\n" +
            "  float sM = mieZenithLength * inverseAirmass;\n" +
            "  vec3 Fex = exp(-(vBetaR * sR + vBetaMExt * sM));\n" +
            "  float cosTheta = dot(direction, vSunDirection);\n" +
            "  float horizonMask = smoothstep(-0.15, 0.0, direction.y);\n" +
            "  float c = cosTheta * horizonMask * 0.5 + 0.5;\n" +
            "  float rPhase = THREE_OVER_SIXTEENPI * (1.0 + c * c);\n" +
            "  vec3 betaRTheta = vBetaR * rPhase;\n" +
            "  vec3 g = clamp(vec3(uMieDirectionalG) + uMieDirectionalGSpread * vec3(-1.0, 0.0, 1.0), vec3(-0.99), vec3(0.99));\n" +
            "  vec3 g2 = g * g;\n" +
            "  vec3 invSqrt = inversesqrt(max(vec3(1e-4), vec3(1.0) - 2.0 * g * cosTheta + g2));\n" +
            "  vec3 mPhase = ONE_OVER_FOURPI * (1.0 - g2) * (invSqrt * invSqrt * invSqrt) * smoothstep(-0.06, 0.0, direction.y);\n" +
            "  vec3 betaMTheta = vBetaM * mPhase;\n" +
            "  vec3 betaScatOverExt = (betaRTheta + betaMTheta) / (vBetaR + vBetaMExt);\n" +
            "  vec3 LinBase = max(vec3(0.0), vSunE * betaScatOverExt * (1.0 - Fex));\n" +
            "  vec3 Lin = LinBase * sqrt(LinBase);\n" +
            "  float sunHorizon = clamp(1.0 - vSunDirection.y, 0.0, 1.0);\n" +
            "  float sunHorizon2 = sunHorizon * sunHorizon;\n" +
            "  Lin *= mix(vec3(1.0), sqrt(max(vec3(0.0), vSunE * betaScatOverExt * Fex)), (sunHorizon2 * sunHorizon2) * sunHorizon);\n" +
            "  vec3 L0 = vec3(0.1) * Fex;\n" +
            "  float sunRadius = sunAngularRadius * uSunSize;\n" +
            "  float mu2 = clamp(1.0 - ((1.0 - cosTheta) * 2.0) / (sunRadius * sunRadius), 0.0, 1.0);\n" +
            "  float mu = sqrt(mu2);\n" +
            "  vec3 sundisc = smoothstep(0.0, 0.1, mu2) * (vec3(0.561, 0.479, 0.3568) + vec3(0.6585, 0.7815, 0.9648) * mu) * uShowSunDisc * smoothstep(-0.002, 0.002, direction.y);\n" +
            "  vec3 sundiscColor = min(vSunE * Fex, vec3(80.0)) * 760.0 * sundisc;\n" +
            "  vec3 skyInscatter = Lin * 0.04 + vec3(0.0, 0.0003, 0.00075);\n" +
            "  vec3 texColor = skyInscatter + L0 * 0.04 + sundiscColor;\n" +
            "  if (direction.y > 0.0 && uCloudCoverage > 0.0) {\n" +
            "    float elevation = mix(1.0, 0.1, uCloudElevation);\n" +
            "    float slabThickness = mix(0.45, 1.0, smoothstep(0.02, 0.20, direction.y)) * 0.26;\n" +
            "    float shellBase = 2.0 / (sqrt(direction.y * direction.y + 0.015) + direction.y);\n" +
            "    float topScale = 1.0 + slabThickness;\n" +
            "    float shellTop = topScale * 2.0 / (sqrt(direction.y * direction.y + 0.015 * topScale) + direction.y);\n" +
            "    vec2 driftUV = vec2(uTime * uCloudSpeed);\n" +
            "    vec2 uvBase = direction.xz * (shellBase / elevation) * uCloudScale + driftUV;\n" +
            "    vec2 uvTop = direction.xz * (shellTop / elevation) * uCloudScale + driftUV + vec2(0.75, 0.3) * uCloudScale;\n" +
            "    float shell = sqrt(direction.y * direction.y + 0.015);\n" +
            "    float tangentialRate = shellBase * 0.5;\n" +
            "    float radialRate = direction.y * tangentialRate + (1.0 - direction.y * direction.y) * tangentialRate * tangentialRate * (direction.y / shell + 1.0);\n" +
            "    float footprint = uPixelAngle * max(dot(direction, uCamDir), 0.05) * max(tangentialRate, radialRate);\n" +
            "    float noiseLevel = log2(footprint * uCloudScale * (1200.0 * 512.0 / S_NOISE_CELLS) / elevation + 1e-8);\n" +
            "    vec2 evolve = vec2(uTime * uCloudSpeed * 200.0);\n" +
            "    float covEnv = uCloudCoverage * (1.0 - uCloudCoverage);\n" +
            "    float minThreshold = 1.0 - min(1.0, uCloudCoverage + covEnv * 0.75);\n" +
            "    vec2 pBase = uvBase * 600.0;\n" +
            "    float macroBase = sSampleNoise(pBase, noiseLevel) * 0.55;\n" +
            "    pBase = sNextOctave(pBase, evolve);\n" +
            "    macroBase = (macroBase + sSampleNoise(pBase, noiseLevel + S_OCTAVE_LEVEL) * 0.275) * 0.72 + 0.5;\n" +
            "    if (macroBase + 0.34 > minThreshold) {\n" +
            "      float localCov = uCloudCoverage;\n" +
            "      if (covEnv > 0.005) {\n" +
            "        float weather = sVnoise((uvBase + uvTop) * 75.0 + vec2(2.1, 1.3));\n" +
            "        localCov = clamp(uCloudCoverage + weather * covEnv * 0.65, 0.0, 1.0);\n" +
            "      }\n" +
            "      float threshold = 1.0 - localCov;\n" +
            "      if (localCov > 0.005 && macroBase + 0.34 > threshold) {\n" +
            "        vec2 pTop = uvTop * 600.0;\n" +
            "        float macroTop = sSampleNoise(pTop, noiseLevel) * 0.55;\n" +
            "        pTop = sNextOctave(pTop, evolve);\n" +
            "        macroTop = (macroTop + sSampleNoise(pTop, noiseLevel + S_OCTAVE_LEVEL) * 0.275) * 0.72 + 0.5;\n" +
            "        if (max(macroBase, macroTop) + 0.24 > threshold) {\n" +
            "          float baseHit = smoothstep(threshold - 0.12, threshold + 0.18, macroBase);\n" +
            "          float slopeDiff = macroTop - macroBase;\n" +
            "          float hPeak = clamp(0.5 + slopeDiff * 0.45 / (abs(slopeDiff) + 0.12), 0.15, 0.82);\n" +
            "          float hProbe = mix(hPeak, 0.18, baseHit * 0.80);\n" +
            "          vec2 pHit = sNextOctave(mix(pBase, pTop, hProbe), evolve);\n" +
            "          float n3 = sSampleNoise(pHit, noiseLevel + 2.0 * S_OCTAVE_LEVEL);\n" +
            "          pHit = sNextOctave(pHit, evolve);\n" +
            "          float n4 = sSampleNoise(pHit, noiseLevel + 3.0 * S_OCTAVE_LEVEL);\n" +
            "          float detailFade = smoothstep(0.025, 0.24, direction.y);\n" +
            "          float micro = 0.0;\n" +
            "          float midMax = max(macroBase, macroTop) + n3 * 0.12 + n4 * 0.06 * detailFade;\n" +
            "          if (detailFade > 0.01 && midMax + 0.10 > threshold) {\n" +
            "            pHit = sNextOctave(pHit, evolve);\n" +
            "            float n5 = sSampleNoise(pHit, noiseLevel + 4.0 * S_OCTAVE_LEVEL);\n" +
            "            vec2 ep = vec2(pHit.x * 0.8 + pHit.y * 0.6, pHit.y * 0.8 - pHit.x * 0.6) * 2.15 - evolve * 0.7;\n" +
            "            float n6 = sSampleNoise(ep, noiseLevel + 4.0 * S_OCTAVE_LEVEL + 1.1043);\n" +
            "            float wispy = n5 * 0.65 + n6 * 0.35;\n" +
            "            float billow = (abs(n5) * 0.66 + abs(n6) * 0.34 - 0.46) * 1.45;\n" +
            "            float bodyMask = smoothstep(threshold - 0.01, threshold + 0.15, midMax);\n" +
            "            micro = mix(wispy * 0.09, billow * 0.16, bodyMask);\n" +
            "          }\n" +
            "          float sculpt = n3 * 0.12 + (n4 * 0.06 + micro) * detailFade;\n" +
            "          float fieldBase = clamp(macroBase + sculpt * mix(0.90, 0.60, clamp(macroBase, 0.0, 1.0)), 0.0, 1.0);\n" +
            "          float fieldTop = clamp(macroTop + sculpt * mix(1.20, 0.80, clamp(macroTop, 0.0, 1.0)), 0.0, 1.0);\n" +
            "          if (max(fieldBase, fieldTop) > threshold) {\n" +
            "            float depthNorm = max(0.18, 0.88 - threshold * 0.88);\n" +
            "            float pathStretch = 1.0 / max(direction.y, 0.28);\n" +
            "            float stepSigma = uCloudDensity * (22.0 / 4.0) * mix(1.0, pathStretch, 0.55);\n" +
            "            float vis = 1.0;\n" +
            "            float densitySum = 0.0;\n" +
            "            float accumH = 0.0;\n" +
            "            float accumTower = 0.0;\n" +
            "            float accumField = 0.0;\n" +
            "            for (int i = 0; i < 4; i++) {\n" +
            "              float h = (float(i) + 0.5) * 0.25;\n" +
            "              float colNoise = mix(fieldBase, fieldTop, h);\n" +
            "              float colClamped = clamp((colNoise - threshold) / depthNorm, 0.0, 1.0);\n" +
            "              float towerHeight = (colClamped * 2.25) / (1.0 + colClamped * 1.25);\n" +
            "              float baseShape = smoothstep(0.0, 0.13, h);\n" +
            "              float crownCap = smoothstep(0.0, 0.32, towerHeight - h + 0.07);\n" +
            "              float localDensity = colClamped * (0.45 + baseShape * 0.75) * crownCap;\n" +
            "              float x = localDensity * stepSigma;\n" +
            "              float stepTrans = 1.0 / (1.0 + x + x * x * 0.5);\n" +
            "              float w = vis * (1.0 - stepTrans);\n" +
            "              accumH += w * h;\n" +
            "              accumTower += w * towerHeight;\n" +
            "              accumField += w * colNoise;\n" +
            "              vis *= stepTrans;\n" +
            "              densitySum += localDensity;\n" +
            "            }\n" +
            "            float horizonFade = smoothstep(0.0, 0.015 + 0.03 * uCloudElevation, direction.y);\n" +
            "            float alpha = (1.0 - exp(-densitySum * stepSigma)) * horizonFade;\n" +
            "            if (alpha > 0.001) {\n" +
            "              float invW = 1.0 / max(1.0 - vis, 1e-4);\n" +
            "              float hEff = accumH * invW;\n" +
            "              float towerEff = accumTower * invW;\n" +
            "              float fieldEff = accumField * invW;\n" +
            "              vec2 uvHit = mix(uvBase, uvTop, hEff);\n" +
            "              float sunDist = mix(0.95, 0.50, max(0.0, vSunDirection.y)) * (1.15 - hEff * 0.50);\n" +
            "              vec2 sunStep = vSunDirection.xz * (sunDist / elevation * uCloudScale);\n" +
            "              float sunRaw = sCloudShadow(uvHit + sunStep, evolve, noiseLevel);\n" +
            "              float sunColDepth = clamp((sunRaw - threshold) / depthNorm, 0.0, 1.0);\n" +
            "              float sunTower = (sunColDepth * 2.25) / (1.0 + sunColDepth * 1.25);\n" +
            "              float sunRise = max(0.0, vSunDirection.y) * 0.26;\n" +
            "              float shadow3D = max(0.0, sunTower - (hEff + sunRise));\n" +
            "              float slopeShadow = max(0.0, sunRaw - fieldEff);\n" +
            "              float overheadDepth = max(0.0, towerEff - hEff);\n" +
            "              float densityExt = uCloudDensity * (0.70 + uCloudDensity * 1.30);\n" +
            "              float tauC = densityExt * (shadow3D * 3.8 + slopeShadow * 6.0 + overheadDepth * mix(0.8, 3.0, max(0.0, vSunDirection.y)) + sunColDepth * 0.8);\n" +
            "              float fwdInv = inversesqrt(1.5184 - cosTheta * 1.44);\n" +
            "              float hgFwd = min(fwdInv * fwdInv * fwdInv * 0.4816, 4.5);\n" +
            "              float backInv = inversesqrt(1.0625 + cosTheta * 0.5);\n" +
            "              float hgBack = backInv * backInv * backInv * 0.9375;\n" +
            "              float phase = mix(hgBack, hgFwd, 0.6);\n" +
            "              float optDepth = densitySum * stepSigma;\n" +
            "              float powder = mix(1.0 - exp(-optDepth * 1.3) * 0.36, 1.0, max(0.0, cosTheta));\n" +
            "              float scatter = exp(-tauC) * phase * powder + (0.48 / (tauC * 0.32 + 1.0)) * mix(1.0, min(phase, 1.3), 0.28);\n" +
            "              float dayFactor = max(smoothstep(-0.1, 0.02, vSunDirection.y), 0.03);\n" +
            "              vec3 sunColor = vSunE * vSunFex * mix(0.011, 0.028, smoothstep(0.0, 0.5, vSunDirection.y));\n" +
            "              vec3 ambientScat = (vBetaR * (THREE_OVER_SIXTEENPI * 1.5) + vBetaM * ONE_OVER_FOURPI) / (vBetaR + vBetaMExt);\n" +
            "              vec3 ambientBase = max(vec3(0.0), vSunE * ambientScat * (1.0 - Fex));\n" +
            "              vec3 skyAmbientTop = ambientBase * sqrt(ambientBase) * 0.04 + vec3(0.0, 0.0003, 0.00075);\n" +
            "              float baseAlbedo = mix(0.42, 0.20, uCloudDensity);\n" +
            "              float skyAccess = exp(-overheadDepth * (0.65 + uCloudDensity * 1.65));\n" +
            "              float heightBounce = baseAlbedo + (1.08 - baseAlbedo) * skyAccess * mix(0.72, 1.0, hEff);\n" +
            "              vec3 cloudColor = (skyAmbientTop * heightBounce + sunColor * scatter) * dayFactor;\n" +
            "              float airFraction = mix(0.35, 0.08, uCloudElevation);\n" +
            "              float cloudOpticalDepth = dot(vBetaR * sR * airFraction + vBetaMExt * sM * min(1.0, airFraction * 2.5), vec3(0.2126, 0.7152, 0.0722));\n" +
            "              float cloudTransmittance = exp(-cloudOpticalDepth);\n" +
            "              vec3 aerialCloud = mix(skyInscatter, cloudColor, cloudTransmittance);\n" +
            "              texColor = mix(texColor, aerialCloud, alpha);\n" +
            "            }\n" +
            "          }\n" +
            "        }\n" +
            "      }\n" +
            "    }\n" +
            "  }\n" +
            // lighting.js colorNode wrapper (lines 247-254)
            "  vec3 dayCol = texColor * uSkyExposure;\n" +
            "  float down = 1.0 - max(direction.y, 0.0);\n" +
            "  float d2 = down * down;\n" +
            "  vec3 glow = mix(uGlowZenith, uGlowHorizon, d2 * d2);\n" +
            "  vec3 finalSky = dayCol * (1.0 - uNightFactor) + glow;\n" +
            "  fragColor = vec4(finalSky, 1.0);\n" +
            "}\n";
    }
}
