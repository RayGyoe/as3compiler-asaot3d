package shcity
{
    import flash.display3D.Context3D;
    import flash.display3D.Context3DNative;
    import flash.display3D.textures.Texture;
    import flash.utils.getTimer;

    import asaot.three.NativeShaderRenderer;
    import asaot.three.materials.Material;
    import asaot.three.materials.ShaderMaterial;
    import asaot.three.objects.Mesh;

    public class ShPost
    {
        public static const RICHNESS:Number = 1.4;
        public static const METER_ROWS:int = 18;
        public static const METER_COLUMNS:int = 32;
        public static const ADAPTATION:Number = 0.45;
        public static const MIN_ADAPTED:Number = 0.6;
        public static const MAX_ADAPTED:Number = 1.8;
        public static const ADAPTATION_TIME:Number = 0.6;
        public static const BLOOM_SCALE:Number = 0.35;
        public static const BLOOM_RADIUS:Number = 0.40;
        public static const BLOOM_SMOOTH_WIDTH:Number = 0.30;
        public static const FSR_SHARPNESS:Number = 0.2;

        // Exact LOOKS table from post-processing.js lines 38-43 (NOT LightPresets' older
        // look fields -- those belong to batch 22's forward preview, whereas the
        // reference's live colorGrade reads these).
        // Five Shanghai signature presets, index-matched to applyWeatherPreset(0..4).
        public static const LOOKS:Array = [
            { id: "golden",    exposure: 1.06, key: 0.10,  contrast: 1.30, saturation: 1.10, balance: [1.045, 1.00, 0.95],  bloom: 0.24, threshold: 1.10 },
            { id: "nightShow", exposure: 1.14, key: 0.052, contrast: 1.32, saturation: 1.12, balance: [0.99, 1.00, 1.035], bloom: 0.30, threshold: 0.85 },
            { id: "fogMorn",   exposure: 0.96, key: 0.11,  contrast: 1.24, saturation: 1.06, balance: [1.01, 1.01, 1.00],  bloom: 0.16, threshold: 1.35 },
            { id: "rainNight", exposure: 1.12, key: 0.048, contrast: 1.34, saturation: 1.15, balance: [0.98, 1.00, 1.04],  bloom: 0.34, threshold: 0.78 },
            { id: "midday",    exposure: 0.65, key: 0.10,  contrast: 1.30, saturation: 1.08, balance: [1.015, 1.00, 0.99], bloom: 0.16, threshold: 1.45 }
        ];



        public var meterMat:ShaderMaterial = null;
        public var highPassMat:ShaderMaterial = null;
        public var compMat:ShaderMaterial = null;
        public var gradeMat:ShaderMaterial = null;
        public var easuMat:ShaderMaterial = null;
        public var aoTexture:Texture = null;
        public var aoStrength:Number = 0.0;
        public var postMode:int = 0;   // 0 cinematic AgX, 1 crisp contrast, 2 soft film

        public var rcasMat:ShaderMaterial = null;

        public var bloomTex:Texture = null;
        public var brightTex:Texture = null;
        public var gradedTex:Texture = null;
        public var easuTex:Texture = null;

        private var _nr:NativeShaderRenderer;
        private var _c:Context3D;
        private var _n:Context3DNative;
        private var _blurMats:Array = [];
        private var _horiz:Array = [];
        private var _vert:Array = [];
        private var _bW:Array = [];
        private var _bH:Array = [];
        private var _bloomColors:Array = [];
        private var _gradColors:Array = [];
        private var _meterTex:Array = [];
        private var _meterCur:int = 0;
        private var _sceneW:int = 0;
        private var _sceneH:int = 0;
        private var _backW:int = 0;
        private var _backH:int = 0;

        private var _shown:Object = null;
        private var _fromLook:Object = null;
        private var _toLook:Object = null;
        private var _toIdx:int = -1;
        private var _startMs:Number = 0;
        private var _durationMs:Number = 0;
        private var _settle:int = 3;
        private var _adaptation:Number = 0;

        public function ShPost(renderer:NativeShaderRenderer, context:Context3D)
        {
            _nr = renderer;
            _c = context;
            _n = renderer.context3DNative as Context3DNative;
            if (_n == null) throw new Error("ShPost requires Context3DNative");

            meterMat = makeMat("ShPostMeter", FULLSCREEN_VS, METER_FS,
                { uSceneColor: { value: null }, uPrevMeter: { value: null },
                  uExposure: { value: 1 }, uKey: { value: 0.1 }, uAdaptation: { value: 0 } },
                { uSceneColor: "clamp/nearest/none", uPrevMeter: "clamp/nearest/none" });
            highPassMat = makeMat("ShBloomHighPass", FULLSCREEN_VS, HIGHPASS_FS,
                { uSceneColor: { value: null }, uMeterTex: { value: null },
                  uExposure: { value: 1 }, uBalance: { value: [1, 1, 1] },
                  uThreshold: { value: 1.2 }, uSmoothWidth: { value: BLOOM_SMOOTH_WIDTH } },
                { uSceneColor: "clamp/linear/none", uMeterTex: "clamp/nearest/none" });
            var radii:Array = [6, 10, 14, 18, 22];
            for (var i:int = 0; i < 5; i++) {
                _blurMats.push(makeMat("ShBloomBlur" + i, FULLSCREEN_VS, makeBlurFs(int(radii[i])),
                    { uColor: { value: null }, uDirection: { value: [1, 0] }, uInvSize: { value: [1, 1] } },
                    { uColor: "clamp/linear/none" }));
            }
            compMat = makeMat("ShBloomComposite", FULLSCREEN_VS, COMP_FS,
                { uB0: { value: null }, uB1: { value: null }, uB2: { value: null }, uB3: { value: null }, uB4: { value: null },
                  uRadius: { value: BLOOM_RADIUS }, uStrength: { value: 0.24 } },
                { uB0: "clamp/linear/none", uB1: "clamp/linear/none", uB2: "clamp/linear/none",
                  uB3: "clamp/linear/none", uB4: "clamp/linear/none" });
            gradeMat = makeMat("ShColorGrade", FULLSCREEN_VS, GRADE_FS,
                { uSceneColor: { value: null }, uBloomTex: { value: null }, uMeterTex: { value: null },
                  uExposure: { value: 1.04 }, uContrast: { value: 1.34 }, uSaturation: { value: 1.10 },
                  uBalance: { value: [1.045, 1.0, 0.955] }, uRes: { value: [1, 1] },
                  uAoTex: { value: null }, uAoStrength: { value: 0 }, uPostMode: { value: 0 } },
                { uSceneColor: "clamp/linear/none", uBloomTex: "clamp/linear/none", uMeterTex: "clamp/nearest/none",
                  uAoTex: "clamp/linear/none" });
            easuMat = makeMat("ShFsr1EASU", FULLSCREEN_VS, EASU_FS,
                { uGraded: { value: null } }, { uGraded: "clamp/nearest/none" });
            rcasMat = makeMat("ShFsr1RCAS", FULLSCREEN_VS, RCAS_FS,
                { uEasu: { value: null }, uSharpness: { value: FSR_SHARPNESS } }, { uEasu: "clamp/nearest/none" });

            // Two 1x1 meter targets cleared to adapted=1.0 (reference StorageBufferAttribute([1])).
            for (var m:int = 0; m < 2; m++) {
                var mt:Texture = _n.createTexture(1, 1, "rgbaHalfFloat", true, false);
                _n.setRenderTargets([mt], null, 0);
                _c.clear(1.0, 0.0, 0.0, 1.0, 1.0, 0, 3);
                _meterTex.push(mt);
            }
            _n.setBackBuffer();

            applyPreset(0);
        }

        public function get meterTexture():Texture { return _meterTex[_meterCur] as Texture; }
        public function get adaptation():Number { return _adaptation; }
        public function get lookExposure():Number { return Number(_shown["exposure"]); }
        public function get lookKey():Number { return Number(_shown["key"]); }
        public function get lookContrast():Number { return Number(_shown["contrast"]); }
        public function get lookSaturation():Number { return Number(_shown["saturation"]); }
        public function get lookBloom():Number { return Number(_shown["bloom"]); }
        public function get lookThreshold():Number { return Number(_shown["threshold"]); }
        public function get lookBalance():Array { return (_shown["balance"] as Array).concat(); }

        private static function copyLook(l:Object):Object
        {
            var b:Array = l["balance"] as Array;
            return { id: l["id"], exposure: Number(l["exposure"]), key: Number(l["key"]),
                     contrast: Number(l["contrast"]), saturation: Number(l["saturation"]),
                     balance: [Number(b[0]), Number(b[1]), Number(b[2])],
                     bloom: Number(l["bloom"]), threshold: Number(l["threshold"]) };
        }

        public function applyPreset(id:int):void
        {
            if (id < 0 || id >= LOOKS.length) id = 0;
            _shown = copyLook(LOOKS[id]);
            _toIdx = -1;
            _toLook = null;
            _settle = 3;
        }

        public function transitionTo(id:int, seconds:Number = 2.0):void
        {
            if (id < 0 || id >= LOOKS.length) id = 0;
            if (_shown == null) applyPreset(id);
            _fromLook = copyLook(_shown);
            _toLook = copyLook(LOOKS[id]);
            _toIdx = id;
            _startMs = getTimer();
            _durationMs = Math.max(1.0, seconds * 1000.0);
        }

        // nowMs override exists for deterministic probe checks (default uses getTimer()).
        public function update(dt:Number, nowMs:Number = -1):void
        {
            _adaptation = _settle == 3 ? 0.0 : (_settle > 0 ? 1.0 : (1.0 - Math.exp(-dt / ADAPTATION_TIME)));
            if (_settle > 0) _settle--;
            if (_toLook == null) return;
            var now:Number = nowMs >= 0 ? nowMs : getTimer();
            var t:Number = (now - _startMs) / _durationMs;
            if (t < 0) t = 0; else if (t > 1) t = 1;
            var e:Number = t * t * (3.0 - 2.0 * t);
            var keys:Array = ["exposure", "contrast", "saturation", "bloom", "threshold", "key"];
            for (var i:int = 0; i < keys.length; i++) {
                var k:String = keys[i];
                _shown[k] = Number(_fromLook[k]) + (Number(_toLook[k]) - Number(_fromLook[k])) * e;
            }
            var fb:Array = _fromLook["balance"] as Array;
            var tb:Array = _toLook["balance"] as Array;
            var sb:Array = _shown["balance"] as Array;
            for (var j:int = 0; j < 3; j++) sb[j] = Number(fb[j]) + (Number(tb[j]) - Number(fb[j])) * e;
            if (t >= 1.0) { _toLook = null; _toIdx = -1; }
        }

        public function ensureTargets(sceneW:int, sceneH:int, backW:int, backH:int):void
        {
            if (_meterTex.length < 2) return;
            var changed:Boolean = false;
            if (sceneW != _sceneW || sceneH != _sceneH || gradedTex == null) {
                _sceneW = sceneW; _sceneH = sceneH;
                if (gradedTex != null) gradedTex.dispose();
                gradedTex = _n.createTexture(sceneW, sceneH, "rgbaHalfFloat", true, false);
                _gradColors = [gradedTex];
                changed = true;
            }
            if (backW != _backW || backH != _backH || easuTex == null) {
                _backW = backW; _backH = backH;
                if (easuTex != null) easuTex.dispose();
                easuTex = _n.createTexture(backW, backH, "rgbaHalfFloat", true, false);
                if (_horiz.length == 0) {
                    for (var z:int = 0; z < 5; z++) { _horiz.push(null); _vert.push(null); _bW.push(1); _bH.push(1); }
                }
                changed = true;
            }
            // Bloom resolutionScale 0.35 of drawing buffer (reference BloomNode.setSize)
            var resx:int = int(Math.floor(Number(backW) * BLOOM_SCALE));
            var resy:int = int(Math.floor(Number(backH) * BLOOM_SCALE));
            if (resx < 1) resx = 1; if (resy < 1) resy = 1;
            var needBloom:Boolean = changed || bloomTex == null;
            if (brightTex != null && int(_bW[0]) == resx && int(_bH[0]) == resy) needBloom = false;
            if (needBloom) {
                if (brightTex != null) brightTex.dispose();
                brightTex = _n.createTexture(resx, resy, "rgbaHalfFloat", true, false);
                for (var i:int = 0; i < 5; i++) {
                    if (_horiz[i] != null) (_horiz[i] as Texture).dispose();
                    if (_vert[i] != null) (_vert[i] as Texture).dispose();
                    _bW[i] = resx; _bH[i] = resy;
                    _horiz[i] = _n.createTexture(resx, resy, "rgbaHalfFloat", true, false);
                    _vert[i] = _n.createTexture(resx, resy, "rgbaHalfFloat", true, false);
                    resx = int(Math.floor(resx / 2)); if (resx < 1) resx = 1;
                    resy = int(Math.floor(resy / 2)); if (resy < 1) resy = 1;
                }
                bloomTex = _horiz[0] as Texture;
                _bloomColors = [bloomTex];
            }
        }

        // One meter-only adaptation step (1 draw call). Kept public so probes can run many
        // adaptation steps in a single Stage3D frame without exhausting the D3D12 per-frame
        // constant-upload region budget (full renderPost runs ~25 draws per call).
        public function stepMeter(fsMesh:Mesh, sceneColor:Texture, dt:Number):void
        {
            update(dt);

            // 1. Meter the previous frame's sceneColor into the opposite 1x1 target (no feedback loop).
            var writeIdx:int = 1 - _meterCur;
            var mu:Object = meterMat.uniforms;
            mu["uSceneColor"]["value"] = sceneColor;
            mu["uPrevMeter"]["value"] = _meterTex[_meterCur];
            mu["uExposure"]["value"] = lookExposure;
            mu["uKey"]["value"] = lookKey;
            mu["uAdaptation"]["value"] = _adaptation;
            _n.setRenderTargets([_meterTex[writeIdx]], null, 0);
            _nr.drawNative(fsMesh, meterMat);
            _meterCur = writeIdx;
        }

        public function renderPost(fsMesh:Mesh, sceneColor:Texture, dt:Number, sceneW:int, sceneH:int, backW:int, backH:int):void
        {
            ensureTargets(sceneW, sceneH, backW, backH);
            _c.setDepthTest(false, "always");
            _c.setCulling("none");
            _c.setBlendFactors("one", "zero");
            
            stepMeter(fsMesh, sceneColor, dt);

            // 2. Bloom: high-pass (exposed includes adapted!), 5 progressive separable blurs, weighted composite.
            var hu:Object = highPassMat.uniforms;
            hu["uSceneColor"]["value"] = sceneColor;
            hu["uMeterTex"]["value"] = meterTexture;
            hu["uExposure"]["value"] = lookExposure;
            hu["uBalance"]["value"] = lookBalance;
            hu["uThreshold"]["value"] = lookThreshold;
            _n.setRenderTargets([brightTex], null, 0);
            _nr.drawNative(fsMesh, highPassMat);

            for (var i:int = 0; i < 5; i++) {
                var bm:ShaderMaterial = _blurMats[i] as ShaderMaterial;
                var bu:Object = bm.uniforms;
                bu["uInvSize"]["value"] = [1.0 / Number(_bW[i]), 1.0 / Number(_bH[i])];
                bu["uColor"]["value"] = i == 0 ? brightTex : _vert[i - 1];
                bu["uDirection"]["value"] = [1.0, 0.0];
                _n.setRenderTargets([_horiz[i]], null, 0);
                _nr.drawNative(fsMesh, bm);

                bu["uColor"]["value"] = _horiz[i];
                bu["uDirection"]["value"] = [0.0, 1.0];
                _n.setRenderTargets([_vert[i]], null, 0);
                _nr.drawNative(fsMesh, bm);
            }
            var cu:Object = compMat.uniforms;
            cu["uB0"]["value"] = _vert[0]; cu["uB1"]["value"] = _vert[1];
            cu["uB2"]["value"] = _vert[2]; cu["uB3"]["value"] = _vert[3];
            cu["uB4"]["value"] = _vert[4];
            cu["uStrength"]["value"] = lookBloom;
            _n.setRenderTargets(_bloomColors, null, 0);
            _nr.drawNative(fsMesh, compMat);

            // 3. Color grade + AgX + sRGB into internal-res graded RT.
            var gu:Object = gradeMat.uniforms;
            gu["uSceneColor"]["value"] = sceneColor;
            gu["uBloomTex"]["value"] = bloomTex;
            gu["uMeterTex"]["value"] = meterTexture;
            gu["uExposure"]["value"] = lookExposure;
            gu["uContrast"]["value"] = lookContrast;
            gu["uSaturation"]["value"] = lookSaturation;
            gu["uBalance"]["value"] = lookBalance;
            gu["uRes"]["value"] = [Number(sceneW), Number(sceneH)];
            gu["uAoTex"]["value"] = aoTexture;
            gu["uAoStrength"]["value"] = aoTexture != null ? aoStrength : 0.0;
            gu["uPostMode"]["value"] = postMode;
            _n.setRenderTargets(_gradColors, null, 0);
            _nr.drawNative(fsMesh, gradeMat);

            // 4. FSR1 EASU into full-resolution RT, then RCAS directly to backbuffer.
            easuMat.uniforms["uGraded"]["value"] = gradedTex;
            _n.setRenderTargets([easuTex], null, 0);
            _c.setDepthTest(false, "always");
            _c.setCulling("none");
            _c.setBlendFactors("one", "zero");
                        _nr.drawNative(fsMesh, easuMat);

            _n.setBackBuffer();
            _c.clear(0, 0, 0, 1, 1.0, 0, 3);
            _c.setDepthTest(false, "always");
            _c.setCulling("none");
            _c.setBlendFactors("one", "zero");
                        rcasMat.uniforms["uEasu"]["value"] = easuTex;
            _nr.drawNative(fsMesh, rcasMat);
        }

        private static function makeMat(nm:String, vs:String, fs:String, u:Object, samplers:Object):ShaderMaterial
        {
            var m:ShaderMaterial = new ShaderMaterial();
            m.name = nm;
            m.vertexShader = vs;
            m.fragmentShader = fs;
            m.uniforms = u;
            m.samplers = samplers;
            m.lights = false;
            m.transparent = false;
            m.depthTest = false;
            m.depthWrite = false;
            m.side = Material.DoubleSide;
            return m;
        }

        private static const FULLSCREEN_VS:String =
            "#version 300 es\n" +
            "layout(location = 0) in vec3 aPos;\n" +
            "out vec2 vUV;\n" +
            "void main() { vUV = aPos.xy * 0.5 + 0.5; gl_Position = vec4(aPos.xy, 0.0, 1.0); }\n";

        // Shared GLSL helpers: exact three linear-sRGB luminance, exact sRGB OETF/EOTF and r188 agxToneMapping(c, 1).
        private static const POST_COMMON:String =
            "float nycLum(vec3 c) { return dot(c, vec3(0.2126, 0.7152, 0.0722)); }\n" +
            "float nycSrgbEncode1(float v) { v = clamp(v, 0.0, 1.0); return v <= 0.0031308 ? (12.92 * v) : (1.055 * pow(v, 1.0 / 2.4) - 0.055); }\n" +
            "vec3 nycSrgbEncode(vec3 c) { return vec3(nycSrgbEncode1(c.r), nycSrgbEncode1(c.g), nycSrgbEncode1(c.b)); }\n" +
            "vec3 nycAgX(vec3 color) {\n" +
            "  const mat3 AgXInsetMatrix = mat3(\n" +
            "    vec3(0.856627153315983, 0.137318972929847, 0.11189821299995),\n" +
            "    vec3(0.0951212405381588, 0.761241990602591, 0.0767994186031903),\n" +
            "    vec3(0.0482516061458583, 0.101439036467562, 0.811302368396859));\n" +
            "  const mat3 AgXOutsetMatrix = mat3(\n" +
            "    vec3(1.1271005818144368, -0.1413297634984383, -0.14132976349843826),\n" +
            "    vec3(-0.11060664309660323, 1.157823702216272, -0.11060664309660294),\n" +
            "    vec3(-0.016493938717834573, -0.016493938717834257, 1.2519364065950405));\n" +
            "  const mat3 LINEAR_SRGB_TO_LINEAR_REC2020 = mat3(\n" +
            "    vec3(0.6274, 0.0691, 0.0164), vec3(0.3293, 0.9195, 0.0880), vec3(0.0433, 0.0113, 0.8956));\n" +
            "  const mat3 LINEAR_REC2020_TO_LINEAR_SRGB = mat3(\n" +
            "    vec3(1.6605, -0.1246, -0.0182), vec3(-0.5876, 1.1329, -0.1006), vec3(-0.0728, -0.0083, 1.1187));\n" +
            "  const float AgxMinEv = -12.47393;\n" +
            "  const float AgxMaxEv = 4.026069;\n" +
            "  vec3 c = color;\n" +
            "  c = LINEAR_SRGB_TO_LINEAR_REC2020 * c;\n" +
            "  c = AgXInsetMatrix * c;\n" +
            "  c = max(c, vec3(1e-10));\n" +
            "  c = log2(c);\n" +
            "  c = (c - AgxMinEv) / (AgxMaxEv - AgxMinEv);\n" +
            "  c = clamp(c, 0.0, 1.0);\n" +
            "  vec3 x2 = c * c; vec3 x4 = x2 * x2;\n" +
            "  c = 15.5 * x4 * x2 - 40.14 * x4 * c + 31.96 * x4 - 6.868 * x2 * c + 0.4298 * x2 + 0.1191 * c - 0.00232;\n" +
            "  c = AgXOutsetMatrix * c;\n" +
            "  c = pow(max(vec3(0.0), c), vec3(2.2));\n" +
            "  c = LINEAR_REC2020_TO_LINEAR_SRGB * c;\n" +
            "  return clamp(c, 0.0, 1.0);\n" +
            "}\n";

        private static const METER_FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "in vec2 vUV;\n" +
            "out vec4 fragColor;\n" +
            "uniform sampler2D uSceneColor;\n" +
            "uniform sampler2D uPrevMeter;\n" +
            "uniform float uExposure;\n" +
            "uniform float uKey;\n" +
            "uniform float uAdaptation;\n" +
            POST_COMMON +
            "void main() {\n" +
            "  ivec2 size = textureSize(uSceneColor, 0);\n" +
            "  vec2 sum = vec2(0.0);\n" +
            "  for (int r = 0; r < 18; r++) {\n" +
            "    for (int c = 0; c < 32; c++) {\n" +
            "      vec2 at = (vec2(float(c), float(r)) + 0.5) / vec2(32.0, 18.0);\n" +
            "      ivec2 tc = clamp(ivec2(at * vec2(size)), ivec2(0), size - ivec2(1));\n" +
            "      vec3 rgb = max(texelFetch(uSceneColor, tc, 0).rgb, vec3(0.0));\n" +
            "      float brightness = nycLum(rgb) * uExposure;\n" +
            "      float weight = 1.0 - length(at - vec2(0.5)) * 0.9;\n" +
            "      sum += vec2(log(clamp(brightness, 0.002, 1.0)), 1.0) * weight;\n" +
            "    }\n" +
            "  }\n" +
            "  float target = clamp(pow(uKey / exp(sum.x / sum.y), 0.45), 0.6, 1.8);\n" +
            "  float value = texelFetch(uPrevMeter, ivec2(0, 0), 0).r;\n" +
            "  float nextV = mix(value, target, uAdaptation);\n" +
            "  float outV = (nextV > 0.3 && nextV < 3.6) ? nextV : 1.0;\n" +
            "  fragColor = vec4(outV, outV, outV, 1.0);\n" +
            "}\n";

        // bloomInput = exposed * (8/max(peak,8)), luminosityHighPass threshold & smoothWidth 0.30
        private static const HIGHPASS_FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "in vec2 vUV;\n" +
            "out vec4 fragColor;\n" +
            "uniform sampler2D uSceneColor;\n" +
            "uniform sampler2D uMeterTex;\n" +
            "uniform float uExposure;\n" +
            "uniform vec3 uBalance;\n" +
            "uniform float uThreshold;\n" +
            "uniform float uSmoothWidth;\n" +
            POST_COMMON +
            "void main() {\n" +
            "  vec2 tuv = vec2(vUV.x, 1.0 - vUV.y);\n" +
            "  float adapted = texelFetch(uMeterTex, ivec2(0, 0), 0).r;\n" +
            "  vec3 exposed = max(textureLod(uSceneColor, tuv, 0.0).rgb, vec3(0.0)) * uExposure * adapted * uBalance;\n" +
            "  float peak = max(max(exposed.r, exposed.g), exposed.b);\n" +
            "  vec3 color = exposed * (8.0 / max(peak, 8.0));\n" +
            "  color = min(color, vec3(65504.0));\n" +
            "  float v = nycLum(color);\n" +
            "  float alpha = smoothstep(uThreshold, uThreshold + uSmoothWidth, v);\n" +
            "  fragColor = mix(vec4(0.0), vec4(color, 1.0), alpha);\n" +
            "}\n";

        private static function makeBlurFs(kernelRadius:int):String
        {
            var coeff:Array = [];
            var sigma:Number = kernelRadius / 3.0;
            for (var i:int = 0; i < kernelRadius; i++) {
                coeff.push(0.39894 * Math.exp(-0.5 * i * i / (sigma * sigma)) / sigma);
            }
            var centerW:Number = Number(coeff[0]);
            var body:String = "";
            var offList:Array = [];
            var wList:Array = [];
            for (var k:int = 1; k < kernelRadius; k += 2) {
                var wa:Number = Number(coeff[k]);
                var wb:Number = (k + 1) < kernelRadius ? Number(coeff[k + 1]) : 0.0;
                var w:Number = wa + wb;
                var off:Number = (k * wa + (k + 1) * wb) / w;
                offList.push(off.toFixed(8));
                wList.push(w.toFixed(10));
            }
            // Unrolled tap sums: zero array indexing dependence and exact TSL loop add order.
            for (var t:int = 0; t < offList.length; t++) {
                body += "  diffuseSum += (textureLod(uColor, uv + uvOff0 * " + offList[t] + ", 0.0).rgb + " +
                        "textureLod(uColor, uv - uvOff0 * " + offList[t] + ", 0.0).rgb) * " + wList[t] + ";\n";
            }
            return "#version 300 es\n" +
                "precision highp float;\n" +
                "in vec2 vUV;\n" +
                "out vec4 fragColor;\n" +
                "uniform sampler2D uColor;\n" +
                "uniform vec2 uDirection;\n" +
                "uniform vec2 uInvSize;\n" +
                "void main() {\n" +
                "  vec2 uv = vec2(vUV.x, 1.0 - vUV.y);\n" +
                "  vec2 uvOff0 = uDirection * uInvSize;\n" +
                "  vec3 diffuseSum = textureLod(uColor, uv, 0.0).rgb * " + centerW.toFixed(10) + ";\n" +
                body +
                "  fragColor = vec4(diffuseSum, 1.0);\n" +
                "}\n";
        }

        private static const COMP_FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "in vec2 vUV;\n" +
            "out vec4 fragColor;\n" +
            "uniform sampler2D uB0;\n" +
            "uniform sampler2D uB1;\n" +
            "uniform sampler2D uB2;\n" +
            "uniform sampler2D uB3;\n" +
            "uniform sampler2D uB4;\n" +
            "uniform float uRadius;\n" +
            "uniform float uStrength;\n" +
            "void main() {\n" +
            "  vec2 tuv = vec2(vUV.x, 1.0 - vUV.y);\n" +
            "  float f0 = mix(1.0, 1.2 - 1.0, uRadius);\n" +
            "  float f1 = mix(0.8, 1.2 - 0.8, uRadius);\n" +
            "  float f2 = mix(0.6, 1.2 - 0.6, uRadius);\n" +
            "  float f3 = mix(0.4, 1.2 - 0.4, uRadius);\n" +
            "  float f4 = mix(0.2, 1.2 - 0.2, uRadius);\n" +
            "  vec4 sum = f0 * textureLod(uB0, tuv, 0.0) + f1 * textureLod(uB1, tuv, 0.0)\n" +
            "           + f2 * textureLod(uB2, tuv, 0.0) + f3 * textureLod(uB3, tuv, 0.0)\n" +
            "           + f4 * textureLod(uB4, tuv, 0.0);\n" +
            "  fragColor = sum * uStrength;\n" +
            "}\n";

        private static const GRADE_FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "in vec2 vUV;\n" +
            "out vec4 fragColor;\n" +
            "uniform sampler2D uSceneColor;\n" +
            "uniform sampler2D uBloomTex;\n" +
            "uniform sampler2D uMeterTex;\n" +
            "uniform float uExposure;\n" +
            "uniform float uContrast;\n" +
            "uniform float uSaturation;\n" +
            "uniform vec3 uBalance;\n" +
            "uniform vec2 uRes;\n" +
            "uniform sampler2D uAoTex;\n" +
            "uniform float uAoStrength;\n" +
            "uniform int uPostMode;\n" +
            POST_COMMON +
            "void main() {\n" +
            "  vec2 tuv = vec2(vUV.x, 1.0 - vUV.y);\n" +
            "  float adapted = texelFetch(uMeterTex, ivec2(0, 0), 0).r;\n" +
            "  vec3 exposed = max(textureLod(uSceneColor, tuv, 0.0).rgb, vec3(0.0)) * uExposure * adapted * uBalance;\n" +
            "  vec3 bloomC = textureLod(uBloomTex, tuv, 0.0).rgb;\n" +
            "  float aoV = (uAoStrength > 0.001) ? textureLod(uAoTex, tuv, 0.0).r : 1.0;\n" +
            "  vec3 color = exposed * mix(1.0, aoV, uAoStrength) + bloomC;\n" +
            "  float luma = nycLum(color);\n" +
            "  vec3 shadows = mix(vec3(0.965, 1.005, 1.045), vec3(1.0), smoothstep(0.02, 0.60, luma));\n" +
            "  vec3 highlights = mix(vec3(1.0), vec3(1.035, 1.005, 0.965), smoothstep(0.60, 3.0, luma));\n" +
            "  color *= shadows * highlights;\n" +
            "  color *= pow(max(luma, 0.0001) / 0.18, uContrast - 1.0);\n" +
            "  float gray = nycLum(color);\n" +
            "  float mx = max(max(color.r, color.g), color.b);\n" +
            "  float mn = min(min(color.r, color.g), color.b);\n" +
            "  float chroma = mx - mn;\n" +
            "  float vibrance = 0.10 * (1.0 - chroma / max(mx, 0.0001));\n" +
            "  color = max(mix(vec3(gray), color, uSaturation + vibrance), vec3(0.0));\n" +
            "  float aspect = uRes.x / max(uRes.y, 1.0);\n" +
            "  float radius = length((tuv - vec2(0.5)) * vec2(aspect, 1.0)) / length(vec2(aspect, 1.0) * 0.5);\n" +
            "  float vignette = 1.0 - smoothstep(0.35, 1.0, radius) * 0.12;\n" +
            "  vec3 toned = nycAgX(color * vignette);\n" +
            "  vec3 vivid = clamp(mix(vec3(nycLum(toned)), toned, 1.4), vec3(0.0), vec3(1.0));\n" +
            "  if (uPostMode == 1) vivid = clamp(mix(vec3(nycLum(vivid)), vivid, 1.12) * 1.06 - 0.02, 0.0, 1.0);\n" +
            "  else if (uPostMode == 2) vivid = clamp(mix(vivid, sqrt(max(vivid, vec3(0.0))) * 0.96, 0.28), 0.0, 1.0);\n" +
            "  fragColor = vec4(nycSrgbEncode(vivid), 1.0);\n" +
            "}\n";

        // FSR1 EASU (verbatim port of FSR1Node.js easu(); WebGPU textureLoad OOB=0 mirrored by loadT).
        private static const EASU_FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "in vec2 vUV;\n" +
            "out vec4 fragColor;\n" +
            "uniform sampler2D uGraded;\n" +
            "vec4 loadT(ivec2 c, ivec2 sz) {\n" +
            "  if (c.x < 0 || c.y < 0 || c.x >= sz.x || c.y >= sz.y) return vec4(0.0);\n" +
            "  return texelFetch(uGraded, c, 0);\n" +
            "}\n" +
            "void accumulateEdge(inout vec2 dir, inout float len, float w, float aL, float bL, float cL, float dL, float eL) {\n" +
            "  float dc = dL - cL;\n" +
            "  float cb = cL - bL;\n" +
            "  float dirX = dL - bL;\n" +
            "  float lenX = max(abs(dc), abs(cb));\n" +
            "  float sLenX = clamp(abs(dirX) / max(lenX, 1.0 / 65536.0), 0.0, 1.0);\n" +
            "  dir.x += dirX * w;\n" +
            "  len += sLenX * sLenX * w;\n" +
            "  float ec = eL - cL;\n" +
            "  float ca = cL - aL;\n" +
            "  float dirY = eL - aL;\n" +
            "  float lenY = max(abs(ec), abs(ca));\n" +
            "  float sLenY = clamp(abs(dirY) / max(lenY, 1.0 / 65536.0), 0.0, 1.0);\n" +
            "  dir.y += dirY * w;\n" +
            "  len += sLenY * sLenY * w;\n" +
            "}\n" +
            "void accumulateTap(inout vec4 aC, inout float aW, vec2 offset, vec2 dir, vec2 len2, float lob, float clp, vec4 color) {\n" +
            "  float vx = offset.x * dir.x + offset.y * dir.y;\n" +
            "  float vy = -offset.x * dir.y + offset.y * dir.x;\n" +
            "  float sx = vx * len2.x;\n" +
            "  float sy = vy * len2.y;\n" +
            "  float d2 = min(sx * sx + sy * sy, clp);\n" +
            "  float wB = d2 * (2.0 / 5.0) - 1.0;\n" +
            "  float wA = d2 * lob - 1.0;\n" +
            "  float w = (wB * wB * (25.0 / 16.0) - (25.0 / 16.0 - 1.0)) * (wA * wA);\n" +
            "  aC += color * w;\n" +
            "  aW += w;\n" +
            "}\n" +
            "void main() {\n" +
            "  vec2 targetUV = vec2(vUV.x, 1.0 - vUV.y);\n" +
            "  vec2 texSize = vec2(textureSize(uGraded, 0));\n" +
            "  ivec2 sz = ivec2(textureSize(uGraded, 0));\n" +
            "  vec2 pp = targetUV * texSize - 0.5;\n" +
            "  vec2 fp = floor(pp);\n" +
            "  vec2 f = fract(pp);\n" +
            "  ivec2 ifp = ivec2(int(fp.x), int(fp.y));\n" +
            "  vec4 sB = loadT(ifp + ivec2(0, -1), sz), sC = loadT(ifp + ivec2(1, -1), sz);\n" +
            "  vec4 sE = loadT(ifp + ivec2(-1, 0), sz), sF = loadT(ifp + ivec2(0, 0), sz), sG = loadT(ifp + ivec2(1, 0), sz), sH = loadT(ifp + ivec2(2, 0), sz);\n" +
            "  vec4 sI = loadT(ifp + ivec2(-1, 1), sz), sJ = loadT(ifp + ivec2(0, 1), sz), sK = loadT(ifp + ivec2(1, 1), sz), sL = loadT(ifp + ivec2(2, 1), sz);\n" +
            "  vec4 sN = loadT(ifp + ivec2(0, 2), sz), sO = loadT(ifp + ivec2(1, 2), sz);\n" +
            "  float bL = sB.r * 0.5 + sB.g + sB.b * 0.5, cL = sC.r * 0.5 + sC.g + sC.b * 0.5;\n" +
            "  float eL = sE.r * 0.5 + sE.g + sE.b * 0.5, fL = sF.r * 0.5 + sF.g + sF.b * 0.5, gL = sG.r * 0.5 + sG.g + sG.b * 0.5, hL = sH.r * 0.5 + sH.g + sH.b * 0.5;\n" +
            "  float iL = sI.r * 0.5 + sI.g + sI.b * 0.5, jL = sJ.r * 0.5 + sJ.g + sJ.b * 0.5, kL = sK.r * 0.5 + sK.g + sK.b * 0.5, lL = sL.r * 0.5 + sL.g + sL.b * 0.5;\n" +
            "  float nL = sN.r * 0.5 + sN.g + sN.b * 0.5, oL = sO.r * 0.5 + sO.g + sO.b * 0.5;\n" +
            "  vec2 dir = vec2(0.0);\n" +
            "  float len = 0.0;\n" +
            "  float w0 = (1.0 - f.x) * (1.0 - f.y);\n" +
            "  float w1 = f.x * (1.0 - f.y);\n" +
            "  float w2 = (1.0 - f.x) * f.y;\n" +
            "  float w3 = f.x * f.y;\n" +
            "  accumulateEdge(dir, len, w0, bL, eL, fL, gL, jL);\n" +
            "  accumulateEdge(dir, len, w1, cL, fL, gL, hL, kL);\n" +
            "  accumulateEdge(dir, len, w2, fL, iL, jL, kL, nL);\n" +
            "  accumulateEdge(dir, len, w3, gL, jL, kL, lL, oL);\n" +
            "  float dirSq = dir.x * dir.x + dir.y * dir.y;\n" +
            "  bool zro = dirSq < (1.0 / 32768.0);\n" +
            "  float rDirLen = 1.0 / sqrt(max(dirSq, 1.0 / 32768.0));\n" +
            "  dir.x = zro ? 1.0 : dir.x;\n" +
            "  dir *= zro ? 1.0 : rDirLen;\n" +
            "  len = len * 0.5;\n" +
            "  len = len * len;\n" +
            "  float stretch = (dir.x * dir.x + dir.y * dir.y) / max(abs(dir.x), abs(dir.y));\n" +
            "  vec2 len2 = vec2(1.0 + (stretch - 1.0) * len, 1.0 - len * 0.5);\n" +
            "  float lob = 0.5 + (0.25 - 0.04 - 0.5) * len;\n" +
            "  float clp = 1.0 / lob;\n" +
            "  vec4 aC = vec4(0.0);\n" +
            "  float aW = 0.0;\n" +
            "  accumulateTap(aC, aW, vec2(0.0, -1.0) - f, dir, len2, lob, clp, sB);\n" +
            "  accumulateTap(aC, aW, vec2(1.0, -1.0) - f, dir, len2, lob, clp, sC);\n" +
            "  accumulateTap(aC, aW, vec2(-1.0, 0.0) - f, dir, len2, lob, clp, sE);\n" +
            "  accumulateTap(aC, aW, vec2(0.0, 0.0) - f, dir, len2, lob, clp, sF);\n" +
            "  accumulateTap(aC, aW, vec2(1.0, 0.0) - f, dir, len2, lob, clp, sG);\n" +
            "  accumulateTap(aC, aW, vec2(2.0, 0.0) - f, dir, len2, lob, clp, sH);\n" +
            "  accumulateTap(aC, aW, vec2(-1.0, 1.0) - f, dir, len2, lob, clp, sI);\n" +
            "  accumulateTap(aC, aW, vec2(0.0, 1.0) - f, dir, len2, lob, clp, sJ);\n" +
            "  accumulateTap(aC, aW, vec2(1.0, 1.0) - f, dir, len2, lob, clp, sK);\n" +
            "  accumulateTap(aC, aW, vec2(2.0, 1.0) - f, dir, len2, lob, clp, sL);\n" +
            "  accumulateTap(aC, aW, vec2(0.0, 2.0) - f, dir, len2, lob, clp, sN);\n" +
            "  accumulateTap(aC, aW, vec2(1.0, 2.0) - f, dir, len2, lob, clp, sO);\n" +
            "  aC /= aW;\n" +
            "  vec4 min4 = min(min(sF, sG), min(sJ, sK));\n" +
            "  vec4 max4 = max(max(sF, sG), max(sJ, sK));\n" +
            "  fragColor = clamp(aC, min4, max4);\n" +
            "}\n";

        // FSR1 RCAS (sharpness=0.2, denoise=false per FSR1Node defaults used by reference fsr1(graded)).
        private static const RCAS_FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "in vec2 vUV;\n" +
            "out vec4 fragColor;\n" +
            "uniform sampler2D uEasu;\n" +
            "uniform float uSharpness;\n" +
            "vec4 loadR(ivec2 c, ivec2 sz) {\n" +
            "  if (c.x < 0 || c.y < 0 || c.x >= sz.x || c.y >= sz.y) return vec4(0.0);\n" +
            "  return texelFetch(uEasu, c, 0);\n" +
            "}\n" +
            "float rLuma(vec4 s) { return s.g + (s.b + s.r) * 0.5; }\n" +
            "void main() {\n" +
            "  vec2 targetUV = vec2(vUV.x, 1.0 - vUV.y);\n" +
            "  ivec2 sz = textureSize(uEasu, 0);\n" +
            "  ivec2 p = ivec2(int(floor(targetUV.x * float(sz.x))), int(floor(targetUV.y * float(sz.y))));\n" +
            "  vec4 e = loadR(p, sz);\n" +
            "  vec4 b = loadR(p + ivec2(0, -1), sz);\n" +
            "  vec4 d = loadR(p + ivec2(-1, 0), sz);\n" +
            "  vec4 f = loadR(p + ivec2(1, 0), sz);\n" +
            "  vec4 h = loadR(p + ivec2(0, 1), sz);\n" +
            "  float bL = rLuma(b), dL = rLuma(d), eL = rLuma(e), fL = rLuma(f), hL = rLuma(h);\n" +
            "  float con = exp2(-uSharpness);\n" +
            "  vec3 mn4 = min(min(b.rgb, d.rgb), min(f.rgb, h.rgb));\n" +
            "  vec3 mx4 = max(max(b.rgb, d.rgb), max(f.rgb, h.rgb));\n" +
            "  const float RCAS_LIMIT = 0.25 - 1.0 / 16.0;\n" +
            "  vec3 hitMin = min(mn4, e.rgb) / (mx4 * 4.0);\n" +
            "  vec3 hitMax = (vec3(1.0) - max(mx4, e.rgb)) / (mn4 * 4.0 - 4.0);\n" +
            "  vec3 lobeRGB = max(-hitMin, hitMax);\n" +
            "  float lobe = max(-RCAS_LIMIT, min(max(lobeRGB.r, max(lobeRGB.g, lobeRGB.b)), 0.0)) * con;\n" +
            "  vec3 result = (b.rgb + d.rgb + f.rgb + h.rgb) * lobe + e.rgb;\n" +
            "  result /= (lobe * 4.0 + 1.0);\n" +
            "  fragColor = vec4(result, e.a);\n" +
            "}\n";
    }
}
