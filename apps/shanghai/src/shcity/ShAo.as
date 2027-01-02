package shcity
{
    import flash.display3D.Context3D;
    import flash.display3D.Context3DNative;
    import flash.display3D.textures.Texture;

    import asaot.three.NativeShaderRenderer;
    import asaot.three.cameras.Camera;
    import asaot.three.core.BufferAttribute;
    import asaot.three.core.BufferGeometry;
    import asaot.three.materials.Material;
    import asaot.three.materials.ShaderMaterial;
    import asaot.three.math.Matrix4;
    import asaot.three.objects.Mesh;

    public class ShAo
    {
        public static const RES_SCALE:Number = 0.375;

        public var aoRaw:Texture = null;
        public var dnPing:Texture = null;
        public var dnTmp:Texture = null;
        public var aoOut:Texture = null;
        public var gNormal:Texture = null;
        public var aoW:int = 0;
        public var aoH:int = 0;
        public var radius:Number = 2.0;
        public var thickness:Number = 1.0;
        public var aoScale:Number = 1.0;
        public var renderCount:int = 0;

        private var _nr:NativeShaderRenderer = null;
        private var _c:Context3D = null;
        private var _n:Context3DNative = null;
        private static const SH_AO_COMMON:String =
            "const float NYC_PI = 3.141592653589793;\n" +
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
            "bool isBgDepth(float d) { return d >= 0.99999; }\n" +
            "vec3 viewPosFromDepthZ(vec2 uv, float d, mat4 projInv, float zScale, float zBias) {\n" +
            "    vec4 q = projInv * vec4(uv * 2.0 - 1.0, d * zScale + zBias, 1.0);\n" +
            "    return q.xyz / q.w;\n" +
            "}\n";

        private static const FULLSCREEN_VS:String =
            "#version 300 es\n" +
            "layout(location = 0) in vec3 aPos;\n" +
            "out vec2 vUV;\n" +
            "void main() { vUV = aPos.xy * 0.5 + 0.5; gl_Position = vec4(aPos.xy, 0.0, 1.0); }\n";

        private var _fsMesh:Mesh = null;
        private var _aoMat:ShaderMaterial = null;
        private var _prepMat:ShaderMaterial = null;
        private var _filterMat:ShaderMaterial = null;
        private var _projInv:Matrix4 = new Matrix4();
        private var _isWebGL:Boolean = false;
        private var _normalMat:ShaderMaterial = null;
        private var _gnW:int = 0;
        private var _gnH:int = 0;

        public static function addUniformSlots(u:Object):void
        {
            if (u["uAoMisc"] == null) u["uAoMisc"] = { value: [1, 0, 0, 0] };
            if (u["uAoTex"] == null) u["uAoTex"] = { value: null };
        }

        public static function addSamplerSlots(s:Object):void
        {
            s["uAoTex"] = "clamp/linear/none";
        }

        // Light pass GLSL: `suv` is the stored texture UV used for G-buffer fetches.
        public static const LIGHT_AO_GLSL:String =
            "uniform sampler2D uAoTex;\n" +
            "uniform vec4 uAoMisc;\n" +
            "float nycSampleContactAO(vec2 suv) { return (uAoMisc.x > 0.5) ? textureLod(uAoTex, suv, 0.0).r : 1.0; }\n";

        public function ShAo(renderer:NativeShaderRenderer, context:Context3D)
        {
            _nr = renderer;
            _c = context;
            _n = renderer.context3DNative as Context3DNative;

            var g:BufferGeometry = new BufferGeometry();
            var pos:Vector.<Number> = new Vector.<Number>();
            pos.push(-1, 3, 0, -1, -1, 0, 3, -1, 0);
            g.setAttribute("position", new BufferAttribute(pos, 3));
            var idx:Vector.<Number> = new Vector.<Number>();
            idx.push(0, 1, 2);
            g.setIndex(new BufferAttribute(idx, 1));
            _fsMesh = new Mesh(g, null);
            _fsMesh.frustumCulled = false;

            _isWebGL = _c != null && _c.driverInfo != null && _c.driverInfo.toLowerCase().indexOf("webgl") >= 0;

            _normalMat = makeMat("ShNormalFromDepth", buildNormalFs(), {
                uProjInv: { value: null }, uNdcZ: { value: [1, 0, 0, 0] },
                uNSize: { value: [1, 1, 0, 0] }, uDepth: { value: null }
            }, { uDepth: "clamp/nearest/none" });
            _aoMat = makeMat("ShGTAO", buildGtaoFs(), {
                uProj: { value: null },
                uProjInv: { value: null },
                uAoSize: { value: [1, 1, 1, 1] },
                uNdcZ: { value: [1, 0, 0, 0] },
                uAoParams: { value: [2.0, 1.0, 1.0, 0.0] },
                uDepth: { value: null }, uGNormal: { value: null }
            }, {
                uDepth: "clamp/nearest/none", uGNormal: "clamp/nearest/none"
            });

            _prepMat = makeMat("ShAoDenoisePrep", buildDnPrepFs(), {
                uProjInv: { value: null },
                uAoSize: { value: [1, 1, 1, 1] },
                uNdcZ: { value: [1, 0, 0, 0] },
                uAoIn: { value: null }, uDepth: { value: null }, uGNormal: { value: null }
            }, {
                uAoIn: "clamp/nearest/none", uDepth: "clamp/nearest/none", uGNormal: "clamp/nearest/none"
            });

            _filterMat = makeMat("ShAoDenoiseFilter", buildDnFilterFs(), {
                uProjInv: { value: null },
                uAoSize: { value: [1, 1, 1, 1] },
                uNdcZ: { value: [1, 0, 0, 0] },
                uStepFinal: { value: [1, 0, 0, 0] },
                uInput: { value: null }, uDepth: { value: null }, uGNormal: { value: null }
            }, {
                uInput: "clamp/nearest/none", uDepth: "clamp/nearest/none", uGNormal: "clamp/nearest/none"
            });
        }

        public function ensureTargets(fullW:int, fullH:int):Boolean
        {
            var aw:int = Math.max(1, Math.round(Number(fullW) * RES_SCALE));
            var ah:int = Math.max(1, Math.round(Number(fullH) * RES_SCALE));
            if (aoOut != null && aoW == aw && aoH == ah && gNormal != null && _gnW == Math.max(1, fullW) && _gnH == Math.max(1, fullH)) return true;
            disposeTargets();
            aoW = aw; aoH = ah; _gnW = Math.max(1, fullW); _gnH = Math.max(1, fullH);
            if (gNormal != null) { gNormal.dispose(); gNormal = null; }
            gNormal = _n.createTexture(Math.max(1, fullW), Math.max(1, fullH), "rg16f", true, false);
            aoRaw = _n.createTexture(aw, ah, "r8", true, false);
            dnPing = _n.createTexture(aw, ah, "rgbaHalfFloat", true, false);
            dnTmp = _n.createTexture(aw, ah, "rgbaHalfFloat", true, false);
            aoOut = _n.createTexture(aw, ah, "rgbaHalfFloat", true, false);
            return aoRaw != null && dnPing != null && dnTmp != null && aoOut != null;
        }

        public function disposeTargets():void
        {
            if (aoRaw != null) { aoRaw.dispose(); aoRaw = null; }
            if (dnPing != null) { dnPing.dispose(); dnPing = null; }
            if (dnTmp != null) { dnTmp.dispose(); dnTmp = null; }
            if (aoOut != null) { aoOut.dispose(); aoOut = null; }
            if (gNormal != null) { gNormal.dispose(); gNormal = null; }
            aoW = 0; aoH = 0; _gnW = 0; _gnH = 0;
        }

        // Reconstructs view-space oct normals from scene depth32f (1 fullscreen draw, DSV=null),
        // then runs the NycAo GTAO + spatial denoise chain (4 draws). Never samples depth
        // while it is bound as a depth attachment (WebGL2 feedback rule).
        public function renderFromSceneDepth(depthTex:Texture, fullW:int, fullH:int,
                                             camera:Camera, enabledFlag:Boolean):void
        {
            if (!enabledFlag || depthTex == null || camera == null || fullW < 2 || fullH < 2) return;
            ensureTargets(fullW, fullH);
            _projInv.copy(camera.projectionMatrix).invert();
            var u:Object = _normalMat.uniforms;
            u["uProjInv"]["value"] = _projInv.elements;
            u["uDepth"]["value"] = depthTex;
            setArr4(u, "uNdcZ", _isWebGL ? 2.0 : 1.0, _isWebGL ? -1.0 : 0.0, 0, 0);
            setArr4(u, "uNSize", fullW, fullH, 0, 0);
            _c.setDepthTest(false, "always");
            _c.setBlendFactors("one", "zero");
            _c.setCulling("none");
            _n.setRenderTargets([gNormal], null, 0);
            _nr.drawNative(_fsMesh, _normalMat);
            render(depthTex, gNormal, fullW, fullH, fullW, fullH, camera, true);
        }

        public function render(depthTex:Texture, gNormal:Texture, gbufW:int, gbufH:int,
                               fullW:int, fullH:int, camera:Camera, enabledFlag:Boolean):void
        {
            if (!enabledFlag || depthTex == null || gNormal == null || camera == null) return;
            if (!ensureTargets(fullW, fullH)) return;

            _projInv.copy(camera.projectionMatrix).invert();
            var projV:Vector.<Number> = camera.projectionMatrix.elements;
            var invV:Vector.<Number> = _projInv.elements;
            var zScale:Number = _isWebGL ? 2.0 : 1.0;
            var zBias:Number = _isWebGL ? -1.0 : 0.0;

            _c.setDepthTest(false, "always");
            _c.setBlendFactors("one", "zero");
            _c.setCulling("none");

            // 1. GTAO pass into aoRaw (r8).
            var au:Object = _aoMat.uniforms;
            au["uProj"]["value"] = projV;
            au["uProjInv"]["value"] = invV;
            setArr4(au, "uAoSize", Number(aoW), Number(aoH), Number(gbufW), Number(gbufH));
            setArr4(au, "uNdcZ", zScale, zBias, 0, 0);
            setArr4(au, "uAoParams", radius, thickness, aoScale, 0);
            au["uDepth"]["value"] = depthTex;
            au["uGNormal"]["value"] = gNormal;
            _n.setRenderTargets([aoRaw], null, 0);
            _nr.drawNative(_fsMesh, _aoMat);

            // 2. Denoise prepare into dnPing: (ao, luminance deviation).
            var pu:Object = _prepMat.uniforms;
            pu["uProjInv"]["value"] = invV;
            setArr4(pu, "uAoSize", Number(aoW), Number(aoH), Number(gbufW), Number(gbufH));
            setArr4(pu, "uNdcZ", zScale, zBias, 0, 0);
            pu["uAoIn"]["value"] = aoRaw;
            pu["uDepth"]["value"] = depthTex;
            pu["uGNormal"]["value"] = gNormal;
            _n.setRenderTargets([dnPing], null, 0);
            _nr.drawNative(_fsMesh, _prepMat);

            // 3. Filter pass 0 (stride 3^0 = 1): dnPing -> dnTmp.
            var fu:Object = _filterMat.uniforms;
            fu["uProjInv"]["value"] = invV;
            setArr4(fu, "uAoSize", Number(aoW), Number(aoH), Number(gbufW), Number(gbufH));
            setArr4(fu, "uNdcZ", zScale, zBias, 0, 0);
            fu["uInput"]["value"] = dnPing;
            fu["uDepth"]["value"] = depthTex;
            fu["uGNormal"]["value"] = gNormal;
            setArr4(fu, "uStepFinal", 1.0, 0.0, 0.0, 0.0);
            _n.setRenderTargets([dnTmp], null, 0);
            _nr.drawNative(_fsMesh, _filterMat);

            // 4. Filter pass 1 (stride 3^1 = 3, final): dnTmp -> aoOut.
            fu["uInput"]["value"] = dnTmp;
            setArr4(fu, "uStepFinal", 3.0, 1.0, 0.0, 0.0);
            _n.setRenderTargets([aoOut], null, 0);
            _nr.drawNative(_fsMesh, _filterMat);

            renderCount++;
        }

        private static function buildNormalFs():String
        {
            return "#version 300 es\n" +
                "precision highp float;\n" +
                "precision highp int;\n" +
                "in vec2 vUV;\n" +
                "layout(location = 0) out vec4 fragColor;\n" +
                SH_AO_COMMON +
                "uniform sampler2D uDepth;\n" +
                "uniform mat4 uProjInv;\n" +
                "uniform vec4 uNdcZ;\n" +
                "uniform vec4 uNSize;\n" +
                "vec3 vpAt(ivec2 c) {\n" +
                "  ivec2 mx = ivec2(int(uNSize.x) - 1, int(uNSize.y) - 1);\n" +
                "  c = clamp(c, ivec2(0), mx);\n" +
                "  vec2 tuv = (vec2(c) + 0.5) / uNSize.xy;\n" +
                "  float d = texelFetch(uDepth, c, 0).r;\n" +
                "  return viewPosFromDepthZ(vec2(tuv.x, 1.0 - tuv.y), d, uProjInv, uNdcZ.x, uNdcZ.y);\n" +
                "}\n" +
                "void main() {\n" +
                "  vec2 tuv = vec2(vUV.x, 1.0 - vUV.y);\n" +
                "  ivec2 tc = ivec2(floor(tuv * uNSize.xy));\n" +
                "  ivec2 mx = ivec2(int(uNSize.x) - 1, int(uNSize.y) - 1);\n" +
                "  float d0 = texelFetch(uDepth, clamp(tc, ivec2(0), mx), 0).r;\n" +
                "  if (isBgDepth(d0)) { fragColor = vec4(0.0, 0.0, 0.0, 1.0); return; }\n" +
                "  vec3 p0 = viewPosFromDepthZ(vec2(tuv.x, 1.0 - tuv.y), d0, uProjInv, uNdcZ.x, uNdcZ.y);\n" +
                "  vec3 px1 = vpAt(tc + ivec2(1, 0)), pxm = vpAt(tc - ivec2(1, 0));\n" +
                "  vec3 py1 = vpAt(tc + ivec2(0, 1)), pym = vpAt(tc - ivec2(0, 1));\n" +
                "  vec3 dx = abs(px1.z - p0.z) < abs(p0.z - pxm.z) ? (px1 - p0) : (p0 - pxm);\n" +
                "  vec3 dy = abs(py1.z - p0.z) < abs(p0.z - pym.z) ? (py1 - p0) : (p0 - pym);\n" +
                "  vec3 n = normalize(cross(dx, dy));\n" +
                "  if (n.z < 0.0) n = -n;\n" +
                "  fragColor = vec4(packNormalOct(n), 0.0, 1.0);\n" +
                "}\n";
        }
        private static function setArr4(u:Object, key:String, a:Number, b:Number, c:Number, d:Number):void
        {
            var arr:Array = u[key]["value"] as Array;
            if (arr == null || arr.length != 4) { u[key]["value"] = [a, b, c, d]; return; }
            arr[0] = a; arr[1] = b; arr[2] = c; arr[3] = d;
        }

        private static function makeMat(nm:String, fs:String, u:Object, s:Object):ShaderMaterial
        {
            var m:ShaderMaterial = new ShaderMaterial();
            m.name = nm;
            m.vertexShader = FULLSCREEN_VS;
            m.fragmentShader = fs;
            m.uniforms = u;
            m.samplers = s;
            m.lights = false;
            m.transparent = false;
            m.depthTest = false;
            m.depthWrite = false;
            m.side = Material.DoubleSide;
            return m;
        }

        private static function fsHeader():String
        {
            return "#version 300 es\nprecision highp float;\nprecision highp int;\n" +
                "in vec2 vUV;\n" +
                "layout(location = 0) out vec4 fragColor;\n" +
                SH_AO_COMMON;
        }

        private static function buildGtaoFs():String
        {
            return fsHeader() +
                "uniform sampler2D uDepth;\n" +
                "uniform sampler2D uGNormal;\n" +
                "uniform mat4 uProj;\n" +
                "uniform mat4 uProjInv;\n" +
                "uniform vec4 uAoSize;\n" +   // xy = AO target size, zw = G-buffer depth size
                "uniform vec4 uNdcZ;\n" +     // x = zScale, y = zBias
                "uniform vec4 uAoParams;\n" + // x = radius, y = thickness, z = scale
                "vec3 gtaoViewPos(vec2 tuv, float d) {\n" +
                "  vec2 ndcUv = vec2(tuv.x, 1.0 - tuv.y);\n" +
                "  return viewPosFromDepthZ(ndcUv, d, uProjInv, uNdcZ.x, uNdcZ.y);\n" +
                "}\n" +
                // three TSL getScreenPositionFromClip: screen = (ndc*0.5+0.5), returns (screen.x, 1-screen.y)
                "vec2 gtaoScreenFromClip(vec4 clip) {\n" +
                "  vec2 s = (clip.xy / (abs(clip.w) > 1e-12 ? clip.w : 1e-12)) * 0.5 + 0.5;\n" +
                "  return vec2(s.x, 1.0 - s.y);\n" +
                "}\n" +
                "bool gtaoValidSample(vec2 uv, vec2 centerTexel, vec2 size) {\n" +
                "  vec2 texel = floor(uv * size);\n" +
                "  return uv.x > 0.0 && uv.x < 1.0 && uv.y > 0.0 && uv.y < 1.0 &&\n" +
                "         (texel.x != centerTexel.x || texel.y != centerTexel.y);\n" +
                "}\n" +
                "float gtaoIgn(vec2 p) { return fract(52.9829189 * fract(dot(p, vec2(0.06711056, 0.00583715)))); }\n" +
                "float gtaoRand(vec2 uv) {\n" +
                "  float dt = dot(uv.xy, vec2(12.9898, 78.233));\n" +
                "  float sn = mod(dt, NYC_PI);\n" +
                "  return fract(sin(sn) * 43758.5453);\n" +
                "}\n" +
                "int gtaoMagicSquare(int idx) {\n" +
                // generateMagicSquare(5) verified 25/25 against three GTAONode.js and t28
                "  if (idx < 5) { if (idx==0) return 9; if (idx==1) return 3; if (idx==2) return 22; if (idx==3) return 16; return 15; }\n" +
                "  if (idx < 10) { if (idx==5) return 2; if (idx==6) return 21; if (idx==7) return 20; if (idx==8) return 14; return 8; }\n" +
                "  if (idx < 15) { if (idx==10) return 25; if (idx==11) return 19; if (idx==12) return 13; if (idx==13) return 7; return 1; }\n" +
                "  if (idx < 20) { if (idx==15) return 18; if (idx==16) return 12; if (idx==17) return 6; if (idx==18) return 5; return 24; }\n" +
                "  if (idx==20) return 11; if (idx==21) return 10; if (idx==22) return 4; if (idx==23) return 23; return 17;\n" +
                "}\n" +
                "void main() {\n" +
                "  vec2 tuvCenter = vec2(vUV.x, 1.0 - vUV.y);\n" +
                "  vec2 ds = uAoSize.zw;\n" +
                "  ivec2 dsMax = ivec2(int(ds.x) - 1, int(ds.y) - 1);\n" +
                "  vec2 centerTexel = floor(tuvCenter * ds);\n" +
                "  ivec2 base = ivec2(floor(tuvCenter * ds - 0.5));\n" +
                "  ivec2 p00 = clamp(base, ivec2(0), dsMax);\n" +
                "  ivec2 p10 = clamp(base + ivec2(1, 0), ivec2(0), dsMax);\n" +
                "  ivec2 p01 = clamp(base + ivec2(0, 1), ivec2(0), dsMax);\n" +
                "  ivec2 p11 = clamp(base + ivec2(1, 1), ivec2(0), dsMax);\n" +
                "  float d00 = texelFetch(uDepth, p00, 0).r;\n" +
                "  float d10 = texelFetch(uDepth, p10, 0).r;\n" +
                "  float d01 = texelFetch(uDepth, p01, 0).r;\n" +
                "  float d11 = texelFetch(uDepth, p11, 0).r;\n" +
                // Non-reversed depth: closest = smallest raw depth (reference d = minD branch).
                "  float depth = d00;\n" +
                "  ivec2 bestT = p00;\n" +
                "  if (d10 < depth) { depth = d10; bestT = p10; }\n" +
                "  if (d01 < depth) { depth = d01; bestT = p01; }\n" +
                "  if (d11 < depth) { depth = d11; bestT = p11; }\n" +
                "  if (isBgDepth(depth)) { fragColor = vec4(1.0, 1.0, 1.0, 1.0); return; }\n" +
                "  vec2 sampleTuv = (vec2(bestT) + 0.5) / ds;\n" +
                "  vec3 viewPosition = gtaoViewPos(tuvCenter, depth);\n" +
                "  vec3 viewNormal = normalize(unpackNormalOct(texelFetch(uGNormal, bestT, 0).rg));\n" +
                "  float radius = uAoParams.x;\n" +
                "  float invRadius = 1.0 / radius;\n" +
                "  vec3 viewDir = normalize(-viewPosition);\n" +
                "  vec3 biasedViewPosition = viewPosition + viewDir * (abs(viewPosition.z) * 0.0005);\n" +
                "  vec4 clipPosition = uProj * vec4(viewPosition, 1.0);\n" +
                // Exact magic-square noise: DataTexture pixel (px,py) -> index py*5+px, angle = 2*PI*iAng/25,
                // byte = floor((c*0.5+0.5)*255); noiseUv = (uv.x, 1-uv.y) * (aoRes/5) -> texel = floor(noiseUv*5) mod 5.
                "  vec2 nPix = floor(vec2(vUV.x, 1.0 - vUV.y) * uAoSize.xy);\n" +
                "  int nx = int(mod(nPix.x, 5.0)); if (nx < 0) nx += 5;\n" +
                "  int ny = int(mod(nPix.y, 5.0)); if (ny < 0) ny += 5;\n" +
                "  int iAng = gtaoMagicSquare(ny * 5 + nx);\n" +
                "  float nAng = (6.283185307179586 * float(iAng)) / 25.0;\n" +
                "  vec2 qByte = floor((vec2(cos(nAng), sin(nAng)) * 0.5 + 0.5) * 255.0) / 255.0;\n" +
                "  vec2 randomXY = qByte * 2.0 - 1.0;\n" +
                "  vec3 tangent = normalize(vec3(randomXY, 0.0));\n" +
                "  vec3 bitangent = vec3(tangent.y * -1.0, tangent.x, 0.0);\n" +
                // screenCoordinate + temporalOffset(1.0), uvNode + noiseJitterIdx(0)
                "  vec2 screenCoord = vec2(vUV.x, 1.0 - vUV.y) * uAoSize.xy;\n" +
                "  float stepJitter = fract(gtaoIgn(screenCoord + vec2(1.0)) + gtaoRand(vec2(vUV.x, 1.0 - vUV.y)));\n" +
                "  const int DIRECTIONS = 3;\n" +
                "  const int STEPS = 6;\n" +
                "  const float invSteps = 1.0 / 6.0;\n" +
                "  float aoSum = 0.0;\n" +
                "  for (int i = 0; i < DIRECTIONS; i++) {\n" +
                "    float angle = float(i) / float(DIRECTIONS) * NYC_PI;\n" +
                "    vec3 sampleDir = tangent * cos(angle) + bitangent * sin(angle);\n" +
                "    vec4 clipDirRadius = uProj * vec4(sampleDir, 0.0) * radius;\n" +
                "    vec3 cr = cross(sampleDir, viewDir);\n" +
                "    vec3 sliceBitangent = length(cr) > 1e-9 ? normalize(cr) : vec3(1.0, 0.0, 0.0);\n" +
                "    vec3 sliceTangent = cross(sliceBitangent, viewDir);\n" +
                "    vec3 projNRaw = viewNormal - sliceBitangent * dot(viewNormal, sliceBitangent);\n" +
                "    float projNLen = length(projNRaw);\n" +
                "    vec3 projN = projNRaw / max(projNLen, 0.0001);\n" +
                "    float nSin = dot(projN, sliceTangent);\n" +
                "    float nCos = clamp(dot(projN, viewDir), 0.0, 1.0);\n" +
                "    float angleN = (nSin >= 0.0 ? 1.0 : -1.0) * acos(nCos);\n" +
                "    vec3 tangentToNormalInSlice = cross(projN, sliceBitangent);\n" +
                "    float cosHorizon = dot(viewDir, tangentToNormalInSlice);\n" +
                "    vec2 cosHorizons = vec2(cosHorizon, -cosHorizon);\n" +
                "    for (int j = 0; j < STEPS; j++) {\n" +
                "      float t = (float(j) + stepJitter) * invSteps;\n" +
                "      float sampleDist = t * t;\n" +
                "      vec4 clipOffset = clipDirRadius * sampleDist;\n" +
                "      vec2 sPosX = gtaoScreenFromClip(clipPosition + clipOffset);\n" +
                "      float sdX = textureLod(uDepth, sPosX, 0.0).r;\n" +
                "      vec3 svpX = gtaoViewPos(sPosX, sdX);\n" +
                "      vec3 vdX = svpX - biasedViewPosition;\n" +
                "      float lenX = length(vdX);\n" +
                "      float sHX = dot(viewDir, vdX) / max(lenX, 0.0001);\n" +
                "      float dfX = min(lenX * invRadius, 1.0);\n" +
                "      float dfSqX = dfX * dfX;\n" +
                "      if (gtaoValidSample(sPosX, centerTexel, ds) && abs(vdX.z) < uAoParams.y) {\n" +
                "        cosHorizons.x = mix(max(cosHorizons.x, sHX), cosHorizons.x, dfSqX);\n" +
                "      }\n" +
                "      vec2 sPosY = gtaoScreenFromClip(clipPosition - clipOffset);\n" +
                "      float sdY = textureLod(uDepth, sPosY, 0.0).r;\n" +
                "      vec3 svpY = gtaoViewPos(sPosY, sdY);\n" +
                "      vec3 vdY = svpY - biasedViewPosition;\n" +
                "      float lenY = length(vdY);\n" +
                "      float sHY = dot(viewDir, vdY) / max(lenY, 0.0001);\n" +
                "      float dfY = min(lenY * invRadius, 1.0);\n" +
                "      float dfSqY = dfY * dfY;\n" +
                "      if (gtaoValidSample(sPosY, centerTexel, ds) && abs(vdY.z) < uAoParams.y) {\n" +
                "        cosHorizons.y = mix(max(cosHorizons.y, sHY), cosHorizons.y, dfSqY);\n" +
                "      }\n" +
                "    }\n" +
                "    float hPos = acos(clamp(cosHorizons.y, -1.0, 1.0));\n" +
                "    float hNeg = -acos(clamp(cosHorizons.x, -1.0, 1.0));\n" +
                "    float termPos = -cos(hPos * 2.0 - angleN) + nCos + (hPos * 2.0) * nSin;\n" +
                "    float termNeg = -cos(hNeg * 2.0 - angleN) + nCos + (hNeg * 2.0) * nSin;\n" +
                "    float a = (termPos + termNeg) * 0.25;\n" +
                "    aoSum += projNLen * a;\n" +
                "  }\n" +
                "  float ao = clamp(aoSum / float(DIRECTIONS), 0.0, 1.0);\n" +
                "  ao = pow(ao, uAoParams.z);\n" +
                "  fragColor = vec4(ao, ao, ao, 1.0);\n" +
                "}\n";
        }

        // Shared DenoiseNode guide helpers (screen-space non-temporal). uAoSize.xy = filter
        // texel size, zw = G-buffer guide size. LinearSRGB luminance R coefficient for AO-only
        // (value.rgb = (ao,0,0) in reference's r8 target -> luminance = L0 * ao).
        private static function dnCommonGlsl():String
        {
            return "uniform sampler2D uDepth;\n" +
                "uniform sampler2D uGNormal;\n" +
                "uniform mat4 uProjInv;\n" +
                "uniform vec4 uAoSize;\n" +
                "uniform vec4 uNdcZ;\n" +
                "const float DN_L0 = 0.2126729;\n" +
                "ivec2 dnGuideCoord(ivec2 c) {\n" +
                "  vec2 gF = (vec2(c) + 0.5) * uAoSize.zw / uAoSize.xy;\n" +
                "  ivec2 mx = ivec2(int(uAoSize.z + 0.5) - 1, int(uAoSize.w + 0.5) - 1);\n" +
                "  return clamp(ivec2(gF), ivec2(0), mx);\n" +
                "}\n" +
                "void dnSurface(ivec2 c, out vec3 pos, out vec3 nrm, out float id) {\n" +
                "  ivec2 gc = dnGuideCoord(c);\n" +
                "  float d = texelFetch(uDepth, gc, 0).r;\n" +
                "  vec2 ds = uAoSize.zw;\n" +
                "  vec2 tuv = (vec2(gc) + 0.5) / ds;\n" +
                "  vec2 ndcUv = vec2(tuv.x, 1.0 - tuv.y);\n" +
                "  pos = viewPosFromDepthZ(ndcUv, d, uProjInv, uNdcZ.x, uNdcZ.y);\n" +
                "  nrm = normalize(unpackNormalOct(texelFetch(uGNormal, gc, 0).rg));\n" +
                "  id = isBgDepth(d) ? 0.0 : 1.0;\n" +
                "}\n";
        }

        private static function buildDnPrepFs():String
        {
            return fsHeader() + dnCommonGlsl() +
                "uniform sampler2D uAoIn;\n" +
                "void dnTap(ivec2 c, vec3 centerPos, float centerId, out float sig, out bool same) {\n" +
                "  ivec2 q = clamp(c, ivec2(0), ivec2(int(uAoSize.x + 0.5) - 1, int(uAoSize.y + 0.5) - 1));\n" +
                "  vec3 pos; vec3 nrm; float id;\n" +
                "  dnSurface(q, pos, nrm, id);\n" +
                "  sig = DN_L0 * texelFetch(uAoIn, q, 0).r;\n" +
                "  same = (id == centerId) && (abs(pos.z - centerPos.z) < (abs(centerPos.z) * 0.05 + 1e-6));\n" +
                "}\n" +
                "void main() {\n" +
                "  vec2 tuv = vec2(vUV.x, 1.0 - vUV.y);\n" +
                "  ivec2 mx = ivec2(int(uAoSize.x + 0.5) - 1, int(uAoSize.y + 0.5) - 1);\n" +
                "  ivec2 coord = clamp(ivec2(floor(tuv * uAoSize.xy)), ivec2(0), mx);\n" +
                "  float aoCenter = texelFetch(uAoIn, coord, 0).r;\n" +
                "  vec3 centerPos; vec3 centerNrm; float centerId;\n" +
                "  dnSurface(coord, centerPos, centerNrm, centerId);\n" +
                "  float sumVar = 0.0; float cnt = 0.0;\n" +
                "  for (int y = -1; y <= 1; y++) {\n" +
                "    for (int x = -1; x <= 1; x++) {\n" +
                "      float cs; bool csame;\n" +
                "      dnTap(coord + ivec2(x, y), centerPos, centerId, cs, csame);\n" +
                "      if (!csame) continue;\n" +
                "      float as0, as1, bs0, bs1; bool sa0, sa1, sb0, sb1;\n" +
                "      dnTap(coord + ivec2(x - 1, y), centerPos, centerId, as0, sa0);\n" +
                "      dnTap(coord + ivec2(x + 1, y), centerPos, centerId, bs0, sb0);\n" +
                "      dnTap(coord + ivec2(x, y - 1), centerPos, centerId, as1, sa1);\n" +
                "      dnTap(coord + ivec2(x, y + 1), centerPos, centerId, bs1, sb1);\n" +
                "      if (sa0 && sb0) { float d0 = as0 + bs0 - 2.0 * cs; sumVar += d0 * d0; cnt += 1.0; }\n" +
                "      if (sa1 && sb1) { float d1 = as1 + bs1 - 2.0 * cs; sumVar += d1 * d1; cnt += 1.0; }\n" +
                "    }\n" +
                "  }\n" +
                "  float variance = sumVar / max(cnt * 6.0, 1e-6);\n" +
                "  if (cnt < 0.5) { variance = (DN_L0 * aoCenter) * (DN_L0 * aoCenter); }\n" +
                "  float dev = sqrt(max(variance, 0.0));\n" +
                "  fragColor = vec4(aoCenter, centerId > 0.5 ? dev : -1.0, 0.0, 0.0);\n" +
                "}\n";
        }

        private static function buildDnFilterFs():String
        {
            return fsHeader() + dnCommonGlsl() +
                "uniform sampler2D uInput;\n" +
                "uniform vec4 uStepFinal;\n" + // x = step (1 or 3), y = final flag
                "void main() {\n" +
                "  vec2 tuv = vec2(vUV.x, 1.0 - vUV.y);\n" +
                "  ivec2 mx = ivec2(int(uAoSize.x + 0.5) - 1, int(uAoSize.y + 0.5) - 1);\n" +
                "  ivec2 coord = clamp(ivec2(floor(tuv * uAoSize.xy)), ivec2(0), mx);\n" +
                "  vec4 center = texelFetch(uInput, coord, 0);\n" + // .x = AO value, .y = luminance deviation
                "  vec3 surfacePos; vec3 centerNrm; float surfaceId;\n" +
                "  dnSurface(coord, surfacePos, centerNrm, surfaceId);\n" +
                "  vec4 result = center;\n" +
                "  if (surfaceId > 0.5 && center.y >= 0.0) {\n" +
                "    vec3 normal = centerNrm;\n" +
                "    float centerDeviation = center.y;\n" +
                "    float luminanceScale = 1.0 / (3.0 * centerDeviation + 1e-6);\n" + // luminancePhi = 3
                "    float centerLuminance = DN_L0 * center.x;\n" +
                "    int stepI = int(uStepFinal.x + 0.5);\n" +
                "    float sumW = 0.0;\n" +
                "    float sumV = 0.0;\n" +
                "    float sumNoise = 0.0;\n" +
                "    for (int y = -1; y <= 1; y++) {\n" +
                "      for (int x = -1; x <= 1; x++) {\n" +
                "        ivec2 q = coord + ivec2(x, y) * stepI;\n" +
                "        if (q.x < 0 || q.y < 0 || q.x > mx.x || q.y > mx.y) continue;\n" +
                "        vec3 otherPos; vec3 otherNrm; float otherId;\n" +
                "        dnSurface(q, otherPos, otherNrm, otherId);\n" +
                "        vec4 tap = texelFetch(uInput, q, 0);\n" +
                "        if (otherId != surfaceId || tap.y < 0.0) continue;\n" +
                "        float fx = float(x); float fy = float(y);\n" +
                "        vec3 offset = otherPos - surfacePos;\n" +
                "        float plane = abs(dot(normal, offset)) / (length(offset) + 1e-9);\n" +
                "        float similarity = pow(max(dot(normal, otherNrm), 0.0), 64.0);\n" +
                "        float difference = abs(DN_L0 * tap.x - centerLuminance) * luminanceScale;\n" +
                "        float exponent = plane / 0.2 + difference;\n" + // planePhi = 0.2, flat kernel = 1
                "        float weight = similarity * exp(-exponent);\n" +
                "        float deviation2 = (weight * weight) * (tap.y * tap.y);\n" +
                "        sumW += weight;\n" +
                "        sumV += weight * tap.x;\n" +
                "        sumNoise += deviation2;\n" +
                "      }\n" +
                "    }\n" +
                "    if (sumW > 0.0) {\n" +
                "      result = vec4(sumV / sumW, sqrt(max(sumNoise, 0.0)) / sumW, 0.0, 0.0);\n" +
                "    }\n" +
                "  }\n" +
                "  if (uStepFinal.y > 0.5) fragColor = vec4(result.x, result.x, result.x, 1.0);\n" +
                "  else fragColor = result;\n" +
                "}\n";
        }
    }
}
