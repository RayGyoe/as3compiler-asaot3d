package shcity
{
    import asaot.three.core.InstancedBufferGeometry;
    import flash.display3D.Context3D;
    import flash.display3D.textures.Texture;
    import flash.display3D.textures.TextureBase;
    import flash.filesystem.File;    import flash.filesystem.FileMode;    import flash.filesystem.FileStream;    import flash.utils.ByteArray;
    import flash.utils.Dictionary;
    import flash.utils.Endian;
    import flash.utils.getTimer;

    import asaot.three.NativeShaderRenderer;
    import asaot.three.cameras.Camera;
    import asaot.three.cameras.OrthographicCamera;
    import asaot.three.cameras.PerspectiveCamera;
    import asaot.three.core.BufferAttribute;
    import asaot.three.core.BufferGeometry;
    import asaot.three.core.Object3D;
    import asaot.three.math.Matrix4;
    import asaot.three.math.Vector3;
    import asaot.three.materials.Material;
    import asaot.three.materials.ShaderMaterial;
    import asaot.three.objects.Mesh;
    import asaot.three.scenes.Scene;
    import flash.display3D.VertexBuffer;
    import flash.display3D.IndexBuffer;

    // Batch 38: two-cascade PCSS sun shadow + city height-map distant shade +
    // shadowStandIn position-only proxies. Reference slop-newyork@3c90d3d / three 0.188.0:
    //   SunLightShadow.updateMatrices (2 cascades, (u+log)/2 split, fade 0.1, sphere fit
    //   + half-texel snap, globalMaxZ += cameraFar, shadowNear 0.5), lighting.js extra
    //   upstream translateZ (SHADOW_MIN_SUN_Y = sin(5 deg)), lighting.js:436 reach
    //   max(220, min(600, 200 + alt*1.5)), city-light.js sweepShade/distantSunlight
    //   (CELL=4, SHADE_BIAS=1.5, FADE_START=0.85, SWEEP_MS=2), soft-shadows.js PCSS
    //   (SOFTNESS=0.009, MAX_RADIUS=1.2, SEARCH=8, FILTER=14, IGN + Vogel, 5/14 samples).
    //
    // Depth & UV convention (identical on D3D12 and WebGL2):
    //   cascade depth FS writes vNdcZ = (uLightMVP * aPos).z (orthographic w=1; kit
    //   makeOrthographic maps near->0, far->1 in clip space on every backend), so the
    //   r32f texel value equals coord.z from uCsmMat. Sampling render targets from NSR
    //   uses (u, 1 - v) for bottom-up uv (NycDeferred uUVFlip=1 / CityShadow e[5]=-0.5).
    //   Separate 2048^2 maps per cascade are isomorphic to the 2x2048 side-by-side atlas:
    //   uvScale.x doubles and sample u uses full [0,1], so offset*uvScale and texel size
    //   1/(uvScale.x*2048) are identical to reference cascade-UV offsets in metres.
    public class ShSunShadow
    {
        public static const SIZE:int = 2048;
        public static const CASCADES:int = 2;
        public static const PROXY_CELL:Number = 500.0;
        public static const SHADOW_MIN_SUN_Y:Number = 0.08715574274765817;
        public static const SHADE_BIAS:Number = 1.5;
        public static const FADE_START:Number = 0.85;
        public static const SWEEP_MS:int = 2;

        public static const SOLID_VS:String =
            "#version 300 es\n" +
            "layout(location = 0) in vec3 aPos;\n" +
            "uniform mat4 uLightMVP;\n" +
            "out float vNdcZ;\n" +
            "void main() { vec4 p = uLightMVP * vec4(aPos, 1.0); vNdcZ = p.z; gl_Position = p; }\n";
        public static const SOLID_INST_VS:String =
            "#version 300 es\n" +
            "layout(location = 0) in vec3 aPos;\n" +
            "layout(location = 3) in vec4 iXform;\n" +
            "layout(location = 4) in vec4 iSize;\n" +
            "uniform mat4 uLightMVP;\n" +
            "out float vNdcZ;\n" +
            "void main() {\n" +
            "  float c = cos(iXform.w);\n" +
            "  float s = sin(iXform.w);\n" +
            "  vec3 lp = aPos * iSize.xyz;\n" +
            "  vec3 wp = vec3(iXform.x + lp.x * c + lp.z * s, iXform.y + lp.y, iXform.z - lp.x * s + lp.z * c);\n" +
            "  vec4 p = uLightMVP * vec4(wp, 1.0);\n" +
            "  vNdcZ = p.z;\n" +
            "  gl_Position = p;\n" +
            "}\n";
        // DynMesh instanced caster (quaternion rotation, scale from iSize, position from iXform).
        public static const SOLID_INST_ROT_VS:String =
            "#version 300 es\n" +
            "layout(location = 0) in vec3 aPos;\n" +
            "layout(location = 3) in vec4 iXform;\n" +
            "layout(location = 4) in vec4 iSize;\n" +
            "layout(location = 6) in vec4 iRot;\n" +
            "uniform mat4 uLightMVP;\n" +
            "out float vNdcZ;\n" +
            "void main() {\n" +
            "  vec3 q = iRot.xyz;\n" +
            "  vec3 lp = aPos * iSize.xyz;\n" +
            "  vec3 t = 2.0 * cross(q, lp);\n" +
            "  vec3 wp = iXform.xyz + lp + iRot.w * t + cross(q, t);\n" +
            "  vec4 p = uLightMVP * vec4(wp, 1.0);\n" +
            "  gl_Position = p;\n" +
            "  vNdcZ = p.z;\n" +
            "}\n";

        public static const CUTOUT_VS:String =
            "#version 300 es\n" +
            "layout(location = 0) in vec3 aPos;\n" +
            "layout(location = 2) in vec2 aUV;\n" +
            "uniform mat4 uLightMVP;\n" +
            "out vec2 vUV;\n" +
            "out float vNdcZ;\n" +
            "void main() { vUV = aUV; vec4 p = uLightMVP * vec4(aPos, 1.0); vNdcZ = p.z; gl_Position = p; }\n";
        public static const DEPTH_FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "in float vNdcZ;\n" +
            "out vec4 fragColor;\n" +
            "void main() { fragColor = vec4(vNdcZ, 0.0, 0.0, 1.0); }\n";
        public static const CUTOUT_FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "in vec2 vUV;\n" +
            "in float vNdcZ;\n" +
            "uniform sampler2D uMap;\n" +
            "uniform float uAlphaTest;\n" +
            "out vec4 fragColor;\n" +
            "void main() {\n" +
            "  if (texture(uMap, vUV).a < uAlphaTest) discard;\n" +
            "  fragColor = vec4(vNdcZ, 0.0, 0.0, 1.0);\n" +
            "}\n";
        public static const PCSS_GLSL:String =
            "uniform sampler2D uCsmMap0; uniform sampler2D uCsmMap1; uniform sampler2D uShadeTex;\n" +
            "uniform mat4 uCsmMat0; uniform mat4 uCsmMat1;\n" +
            "uniform vec4 uCsmData0; uniform vec4 uCsmData1;\n" +
            "uniform vec4 uCsmMisc; uniform vec4 uShadeMapRect;\n" +
            "\n" +
            "float nycCsmDistantSunlight(vec3 wp, vec3 N, float viewDepth) {\n" +
            "  if (uCsmData0.w < 0.5) return 1.0;\n" +
            "  vec2 at = wp.xz + N.xz * (4.0 * 1.25);\n" +
            "  vec2 uv = (at - uShadeMapRect.xy) / uShadeMapRect.zw;\n" +
            "  float height = textureLod(uShadeTex, uv, 0.0).r;\n" +
            "  float lit = smoothstep(height - 1.5, height + 1.5, wp.y + 3.0);\n" +
            "  return mix(1.0, lit, smoothstep(uCsmData1.w * 0.85, uCsmData1.w, viewDepth));\n" +
            "}\n" +
            "\n" +
            "vec2 nycCsmVogel(int i, int n, float phi) {\n" +
            "  float fi = float(i);\n" +
            "  float r = sqrt((fi + 0.5) / float(n));\n" +
            "  float theta = fi * 2.399963229728653 + phi;\n" +
            "  return vec2(cos(theta), sin(theta)) * r;\n" +
            "}\n" +
            "float nycCsmIgn(vec2 p) {\n" +
            "  return fract(52.9829189 * fract(dot(p, vec2(0.06711056, 0.00583715))));\n" +
            "}\n" +
            "float nycCsmDepthAt(int idx, vec2 uv) {\n" +
            "  vec2 suv = vec2(uv.x, 1.0 - uv.y);\n" +
            "  return (idx == 0) ? textureLod(uCsmMap0, suv, 0.0).r : textureLod(uCsmMap1, suv, 0.0).r;\n" +
            "}\n" +
            "float nycCsmFilterCascade(int idx, mat4 m, vec3 coord, vec3 N, vec2 screenPx) {\n" +
            "  vec3 r0 = vec3(m[0][0], m[1][0], m[2][0]);\n" +
            "  vec3 r1 = vec3(m[0][1], m[1][1], m[2][1]);\n" +
            "  vec3 r2 = vec3(m[0][2], m[1][2], m[2][2]);\n" +
            "  vec3 uvScale = vec3(length(r0), length(r1), length(r2));\n" +
            "  vec3 rgt = r0 / max(uvScale.x, 1e-20);\n" +
            "  vec3 upv = r1 / max(uvScale.y, 1e-20);\n" +
            "  vec3 fwd = r2 / max(uvScale.z, 1e-20);\n" +
            "  vec2 low = vec2(2.0 / 2048.0, 2.0 / 2048.0);\n" +
            "  vec2 high = vec2(1.0 - 2.0 / 2048.0, 1.0 - 2.0 / 2048.0);\n" +
            "  float turn = nycCsmIgn(screenPx) * 6.283185307179586;\n" +
            "  float facing = dot(N, fwd);\n" +
            "  float sgn = (facing < 0.0) ? -1.0 : 1.0;\n" +
            "  vec2 slope = -vec2(dot(N, rgt), dot(N, upv)) / (max(abs(facing), 0.08) * sgn);\n" +
            "  float slopeLen = length(slope);\n" +
            "  float blockersX = 0.0;\n" +
            "  float blockersY = 0.0;\n" +
            "  for (int i = 0; i < 8; i++) {\n" +
            "    vec2 offset = nycCsmVogel(i, 8, turn) * 1.2;\n" +
            "    vec2 at = clamp(coord.xy + offset * uvScale.xy, low, high);\n" +
            "    float depth = nycCsmDepthAt(idx, at);\n" +
            "    float surfaceAt = coord.z + dot(offset, slope) * uvScale.z;\n" +
            "    float bDist = (surfaceAt - depth) / uvScale.z;\n" +
            "    if (bDist > (length(offset) * (slopeLen * 0.4 + 0.3) + 0.1)) {\n" +
            "      blockersX += bDist;\n" +
            "      blockersY += 1.0;\n" +
            "    }\n" +
            "  }\n" +
            "  float avgDist = blockersX / max(blockersY, 1.0);\n" +
            "  float texel = 1.0 / (uvScale.x * 2048.0);\n" +
            "  float radius = max(min(avgDist * 0.009, 1.2), texel);\n" +
            "  float bias = min(avgDist * 0.15, (radius - texel) * (slopeLen * 0.5 + 0.5));\n" +
            "  float result = 0.0;\n" +
            "  if (blockersY < 8.0 || radius < (1.2 * 0.4)) {\n" +
            "    if (radius < texel * 2.5) {\n" +
            "      for (int i = 0; i < 5; i++) {\n" +
            "        vec2 offset = nycCsmVogel(i, 5, turn) * radius;\n" +
            "        float surfaceAt = coord.z + dot(offset, slope) * uvScale.z;\n" +
            "        float ref = surfaceAt - bias * uvScale.z;\n" +
            "        float d = nycCsmDepthAt(idx, clamp(coord.xy + offset * uvScale.xy, low, high));\n" +
            "        result += (ref <= d) ? 0.2 : 0.0;\n" +
            "      }\n" +
            "    } else {\n" +
            "      for (int i = 0; i < 14; i++) {\n" +
            "        vec2 offset = nycCsmVogel(i, 14, turn) * radius;\n" +
            "        float surfaceAt = coord.z + dot(offset, slope) * uvScale.z;\n" +
            "        float ref = surfaceAt - bias * uvScale.z;\n" +
            "        float d = nycCsmDepthAt(idx, clamp(coord.xy + offset * uvScale.xy, low, high));\n" +
            "        result += (ref <= d) ? (1.0 / 14.0) : 0.0;\n" +
            "      }\n" +
            "    }\n" +
            "  }\n" +
            "  bool inside = (coord.x >= 0.0 && coord.x <= 1.0 && coord.y >= 0.0 && coord.y <= 1.0 && coord.z <= 1.0);\n" +
            "  return inside ? result : 1.0;\n" +
            "}\n" +
            "float nycSunCsmFactor(vec3 wp, vec3 N, float viewDepth) {\n" +
            "  float sh = 1.0;\n" +
            "  if (uCsmMisc.x > 0.5) {\n" +
            "    vec3 sp = wp + N * uCsmMisc.z;\n" +
            "    sh = 1.0;\n" +
            "    if (viewDepth >= uCsmData1.x && viewDepth < uCsmData1.y) {\n" +
            "      vec4 sc4 = uCsmMat1 * vec4(sp, 1.0);\n" +
            "      float cs = nycCsmFilterCascade(1, uCsmMat1, sc4.xyz, N, gl_FragCoord.xy);\n" +
            "      sh = mix(cs, sh, smoothstep(uCsmData1.z, uCsmData1.y, viewDepth));\n" +
            "    }\n" +
            "    if (viewDepth >= uCsmData0.x && viewDepth < uCsmData0.y) {\n" +
            "      vec4 sc4 = uCsmMat0 * vec4(sp, 1.0);\n" +
            "      float cs = nycCsmFilterCascade(0, uCsmMat0, sc4.xyz, N, gl_FragCoord.xy);\n" +
            "      sh = mix(cs, sh, smoothstep(uCsmData0.z, uCsmData0.y, viewDepth));\n" +
            "    }\n" +
            "    sh = mix(1.0, sh, uCsmMisc.y);\n" +
            "  }\n" +
            "  return sh * nycCsmDistantSunlight(wp, N, viewDepth);\n" +
            "}\n";

        private var _renderer:NativeShaderRenderer;
        private var _ctx:Context3D;
        private var _native:Object;
        private var _maps:Array = [null, null];
        private var _mapsReady:Boolean = false;
        private var _cams:Array = [new OrthographicCamera(-1, 1, 1, -1, 0.5, 220),
                                   new OrthographicCamera(-1, 1, 1, -1, 0.5, 220)];
        private var _vpM:Array = [new Matrix4(), new Matrix4()];
        private var _smM:Array = [new Matrix4(), new Matrix4()];
        private var _cascadeData0:Array = [-1e10, 1, 1, 0];
        private var _cascadeData1:Array = [1, 2, 1, 0];
        private var _csmData0U:Array = [0, 0, 0, 0];
        private var _csmData1U:Array = [0, 0, 0, 220];
        private var _csmMiscU:Array = [0, 1, 0.05, 0];
        private var _fwdArr:Array = [[0, 0, 1], [0, 0, 1]];
        private var _splits:Array = [0, 0, 0];

        public var shadowIntensity:Number = 1.0;
        public var csmActive:Boolean = true;
        public var drawProxies:Boolean = true;
        public var drawDirect:Boolean = true;
        // Batch 45: optional per-mesh shadow material resolver (wind + alphaTest foliage).
        public var customShadowMaterial:Function = null;
        public var shadeActive:Boolean = true;
        public var normalBias:Number = 0.05;
        public var proxiesBuilt:Boolean = false;
        private var _firstRenderLogged:Boolean = false;
        public var cascadeDrawCalls:int = 0;
        public var lastFitCamFar:Number = 220;
        public var lastExtra:Number = 0;
        public var lastCascadeRadius0:Number = 0;
        public var lastCascadeRadius1:Number = 0;

        private var _solid:ShaderMaterial;
        private var _solidInst:ShaderMaterial;
        private var _solidInstRot:ShaderMaterial;
        private var _directMode:Vector.<int> = new Vector.<int>();
        private var _cutout:ShaderMaterial;
        private var _whiteTex:Texture;
        private var _mvp:Matrix4 = new Matrix4();
        private var _orientM:Matrix4 = new Matrix4();
        private var _viewToLight:Matrix4 = new Matrix4();
        private var _tmpM:Matrix4 = new Matrix4();
        private var _projInv:Matrix4 = new Matrix4();
        private var _biasBottom:Matrix4 = new Matrix4();
        private var _zeroV:Vector3 = new Vector3(0, 0, 0);
        private var _ldV:Vector3 = new Vector3(0, -1, 0);
        private var _upV:Vector3 = new Vector3(0, 1, 0);
        private var _centerV:Vector3 = new Vector3();
        private var _tmpV:Vector3 = new Vector3();
        private var _nearC:Array = [new Vector3(), new Vector3(), new Vector3(), new Vector3()];
        private var _farC:Array = [new Vector3(), new Vector3(), new Vector3(), new Vector3()];
        private var _cc:Array = [new Vector3(), new Vector3(), new Vector3(), new Vector3(),
                                 new Vector3(), new Vector3(), new Vector3(), new Vector3()];

        private var _proxies:Vector.<Mesh> = new Vector.<Mesh>();
        private var _proxySphere:Vector.<Number> = new Vector.<Number>();
        private var _proxySide:Vector.<int> = new Vector.<int>();
        private var _directCasters:Vector.<Mesh> = new Vector.<Mesh>();
        private var _directSphere:Vector.<Number> = new Vector.<Number>();
        private var _directInst:Vector.<Boolean> = new Vector.<Boolean>();
        private var _standInSourceCount:int = 0;
        private var _wpos:Vector.<Number> = new Vector.<Number>();

        private var _cityData:ShData = null;
        private var _rawH:Vector.<Number> = null;
        private var _shadeTex:Texture = null;
        private var _shadeBytes:ByteArray = null;
        private var _shadeW:int = 0;
        private var _shadeH:int = 0;
        private var _shadeMinX:Number = -2242;
        private var _shadeMinZ:Number = -7316;
        private var _shadeCell:Number = 4;
        private var _shadeRect:Array = [-2242, -7316, 4992, 14004];
        private var _shadeReach:Number = 220;
        public var shadeReady:Boolean = false;
        public var shadeSweepCount:int = 0;
        public var lastShadeMs:Number = 0;
        private var _shadeSunX:Number = 0, _shadeSunY:Number = 0, _shadeSunZ:Number = 0;
        private var _sweepActive:Boolean = false;
        private var _sweepN:int = 0;
        private var _sweepRows:int = 0;
        private var _sweepColumns:int = 0;
        private var _sweepRowStep:int = 1;
        private var _sweepColumnStep:int = 1;
        private var _sweepDrop:Number = 0;
        private var _sweepShift:Number = 0;
        private var _sweepTowards:int = 1;
        private var _above:Vector.<Number> = null;
        private var _current:Vector.<Number> = null;

        private static var _baseTable:Vector.<int> = null;
        private static var _shiftTable:Vector.<int> = null;
        private static var _convBa:ByteArray = null;

        public function ShSunShadow(renderer:NativeShaderRenderer, context:Context3D)
        {
            _renderer = renderer;
            _ctx = context;
            _native = renderer.context3DNative;
            var be:Vector.<Number> = _biasBottom.elements;
            be[0] = 0.5; be[5] = 0.5; be[10] = 1.0; be[15] = 1.0;
            be[12] = 0.5; be[13] = 0.5; be[14] = 0.0;

            _solid = new ShaderMaterial();
            _solid.name = "nyc-csm-solid";
            _solid.vertexShader = SOLID_VS;
            _solid.fragmentShader = DEPTH_FS;
            _solid.uniforms = { uLightMVP: { value: new Vector.<Number>(16, false) } };
            _solid.depthWrite = true;
            _solid.depthTest = true;

            _solidInst = new ShaderMaterial();
            _solidInst.name = "nyc-csm-solid-inst";
            _solidInst.vertexShader = SOLID_INST_VS;
            _solidInst.fragmentShader = DEPTH_FS;
            _solidInst.uniforms = { uLightMVP: { value: new Vector.<Number>(16, false) } };
            _solidInst.depthWrite = true;
            _solidInst.depthTest = true;

            _solidInstRot = new ShaderMaterial();
            _solidInstRot.name = "ShSunShadow_instRot";
            _solidInstRot.vertexShader = SOLID_INST_ROT_VS;
            _solidInstRot.fragmentShader = DEPTH_FS;
            _solidInstRot.uniforms = { uLightMVP: { value: new Vector.<Number>(16, false) } };
            _solidInstRot.depthWrite = true;
            _solidInstRot.depthTest = true;

            _cutout = new ShaderMaterial();
            _cutout.name = "nyc-csm-cutout";
            _cutout.vertexShader = CUTOUT_VS;
            _cutout.fragmentShader = CUTOUT_FS;
            _cutout.uniforms = {
                uLightMVP: { value: new Vector.<Number>(16, false) },
                uMap: { value: null },
                uAlphaTest: { value: 0.5 }
            };
            _cutout.samplers = { uMap: "clamp/linear/none" };
            _cutout.depthWrite = true;
            _cutout.depthTest = true;
            ensureResources();
        }

        private function ensureResources():Boolean
        {
            if (_mapsReady) return true;
            var m0:TextureBase = _native["createTexture"](SIZE, SIZE, "r32f", true, false) as TextureBase;
            var m1:TextureBase = _native["createTexture"](SIZE, SIZE, "r32f", true, false) as TextureBase;
            if (m0 == null || m1 == null)
            {
                trace("[ShSunShadow] createTexture r32f failed");
                return false;
            }
            _maps[0] = m0;
            _maps[1] = m1;
            _whiteTex = _native["createTexture"](4, 4, "bgra", false, false) as Texture;
            var wb:ByteArray = new ByteArray();
            wb.endian = Endian.LITTLE_ENDIAN;
            for (var wi:int = 0; wi < 16; wi++) wb.writeInt(-1);
            wb.position = 0;
            _native["uploadTextureRegion"](_whiteTex, 0, 0, 4, 4, wb, 0);
            _mapsReady = true;
            return true;
        }

        // Binds the offline-baked SHH1 height grid (tools/gen-shade-height.cjs): 8m cells,
        // zlib-compressed Uint8 height/4, covering all of inner Shanghai.
        public function bindHeightBytes(packed:ByteArray, w:int, h:int, minX:Number, minZ:Number,
                                        cell:Number, scaleM:Number):void
        {
            if (packed == null || w <= 0 || h <= 0) return;
            if (_shadeTex != null) _shadeTex.dispose();
            _shadeW = w; _shadeH = h;
            _shadeMinX = minX; _shadeMinZ = minZ; _shadeCell = cell;
            _shadeRect = [minX, minZ, w * cell, h * cell];
            _rawH = new Vector.<Number>(w * h, true);
            var ba:ByteArray = new ByteArray();
            ba.writeBytes(packed);
            ba.position = 0;
            ba.uncompress();
            ba.position = 0;
            var total:int = w * h;
            for (var i:int = 0; i < total; i++) _rawH[i] = Number(ba.readUnsignedByte()) * scaleM;
            _shadeTex = _native["createTexture"](w, h, "r16f", false, false) as Texture;
            _shadeBytes = new ByteArray();
            for (var z:int = 0; z < total; z++) _shadeBytes.writeShort(0);
            _shadeBytes.position = 0;
            _shadeTex.uploadFromByteArray(_shadeBytes, 0, 0);
            _shadeSunX = 0; _shadeSunY = 0; _shadeSunZ = 0;
            _sweepActive = false;
            shadeReady = true;
            trace("[ShSunShadow] heightGrid bound " + w + "x" + h + " cell=" + cell + "m");
        }

        public function setCityData(d:ShData):void { _cityData = d; }
        public function get map0():TextureBase { return _maps[0] as TextureBase; }
        public function get map1():TextureBase { return _maps[1] as TextureBase; }
        public function get ready():Boolean { return _mapsReady; }
        public function get shadeTexture():TextureBase { return _shadeTex as TextureBase; }
        public function get proxyCount():int { return _proxies.length; }
        public function get proxySourceCount():int { return _standInSourceCount; }
        public function get directCasterCount():int { return _directCasters.length; }
        public function get texel():Number { return 1.0 / SIZE; }
        public function cascadeMatrix(i:int):Vector.<Number> { return (_smM[i] as Matrix4).elements; }
        public function cascadeData(i:int):Array { return i === 0 ? _cascadeData0 : _cascadeData1; }
        public function cascadeDataVec(i:int):Vector.<Number>
        {
            var d:Array = cascadeData(i);
            return arr4ToV(Number(d[0]), Number(d[1]), Number(d[2]), 0);
        }

        private static function arr4ToV(a:Number, b:Number, c:Number, d:Number):Vector.<Number>
        {
            var v:Vector.<Number> = new Vector.<Number>(4, false);
            v[0] = a; v[1] = b; v[2] = c; v[3] = d;
            return v;
        }

        private static function identityM4():Vector.<Number>
        {
            var m:Vector.<Number> = new Vector.<Number>(16, false);
            m[0] = 1; m[5] = 1; m[10] = 1; m[15] = 1;
            return m;
        }

        public static function addUniformSlots(u:Object):void
        {
            u["uCsmMap0"] = { value: null };
            u["uCsmMap1"] = { value: null };
            u["uShadeTex"] = { value: null };
            u["uCsmMisc"] = { value: [0, 1, 0.05, 0] };
            u["uShadeMapRect"] = { value: [-2242, -7316, 4992, 14004] };
            u["uCsmMat0"] = { value: identityM4() };
            u["uCsmMat1"] = { value: identityM4() };
            u["uCsmData0"] = { value: [0, 1, 1, 0] };
            u["uCsmData1"] = { value: [2, 3, 2.9, 220] };
        }

        public static function addSamplerSlots(s:Object):void
        {
            s["uCsmMap0"] = "clamp/nearest/none";
            s["uCsmMap1"] = "clamp/nearest/none";
            s["uShadeTex"] = "clamp/linear/none";
        }

        public static function clearUniforms(u:Object, fallback:TextureBase):void
        {
            if (u["uCsmMisc"] == null) return;
            u["uCsmMisc"]["value"] = [0, 1, 0.05, 0];
            if (fallback != null)
            {
                u["uCsmMap0"]["value"] = fallback;
                u["uCsmMap1"]["value"] = fallback;
                u["uShadeTex"]["value"] = fallback;
            }
        }

        public function fillUniforms(u:Object, enabled:Boolean):void
        {
            if (u["uCsmMisc"] == null) return;
            var mapA:TextureBase = ((_maps[0] as TextureBase) != null ? (_maps[0] as TextureBase) : _whiteTex);
            var mapB:TextureBase = ((_maps[1] as TextureBase) != null ? (_maps[1] as TextureBase) : mapA);
            var shTex:TextureBase = (_shadeTex != null) ? (_shadeTex as TextureBase) : mapA;
            u["uCsmMap0"]["value"] = mapA;
            u["uCsmMap1"]["value"] = mapB;
            u["uShadeTex"]["value"] = shTex;
            _csmMiscU[0] = (enabled && csmActive && _mapsReady) ? 1 : 0;
            _csmMiscU[1] = shadowIntensity;
            _csmMiscU[2] = normalBias;
            u["uCsmMisc"]["value"] = _csmMiscU;
            u["uShadeMapRect"]["value"] = _shadeRect;
            u["uCsmMat0"]["value"] = (_smM[0] as Matrix4).elements;
            u["uCsmMat1"]["value"] = (_smM[1] as Matrix4).elements;
            _csmData0U[0] = _cascadeData0[0]; _csmData0U[1] = _cascadeData0[1]; _csmData0U[2] = _cascadeData0[2];
            _csmData0U[3] = (enabled && shadeActive && shadeReady) ? 1 : 0;
            _csmData1U[0] = _cascadeData1[0]; _csmData1U[1] = _cascadeData1[1]; _csmData1U[2] = _cascadeData1[2];
            _csmData1U[3] = _shadeReach;
            u["uCsmData0"]["value"] = _csmData0U;
            u["uCsmData1"]["value"] = _csmData1U;
        }

        // Drop cached casters and stand-in proxies so next render rebuilds from the live scene.
        // Used when asynchronous batch-44 exact geometry replaces retired batch-28/41 mesh layers.
        public function invalidateShadowCasters():void
        {
            for (var i:int = 0; i < _proxies.length; i++) {
                var pm:Mesh = _proxies[i];
                if (pm != null && pm.geometry != null) {
                    var pa:BufferAttribute = pm.geometry.getAttribute("position") as BufferAttribute;
                    if (pa != null) pa.array = new Vector.<Number>(0, true);
                    var ia:BufferAttribute = pm.geometry.getIndex();
                    if (ia != null) ia.array = new Vector.<Number>(0, true);
                }
            }
            _proxies = new Vector.<Mesh>();
            _proxySphere = new Vector.<Number>();
            _proxySide = new Vector.<int>();
            _directCasters = new Vector.<Mesh>();
            _directSphere = new Vector.<Number>();
            _directInst = new Vector.<Boolean>();
            _directMode = new Vector.<int>();
            _standInSourceCount = 0;
            proxiesBuilt = false;
        }

        public function render(scene:Scene, camera:Camera, ls:Object, enabled:Boolean):void
        {
            ensureResources();
            var sx:Number = 0, sy:Number = 1, sz:Number = 0;
            if (ls != null && ls["lightDir"] != null)
            {
                var ldir:Array = ls["lightDir"] as Array;
                if (ldir != null && ldir.length >= 3)
                {
                    sx = Number(ldir[0]); sy = Number(ldir[1]); sz = Number(ldir[2]);
                }
            }
            var sl:Number = Math.sqrt(sx * sx + sy * sy + sz * sz);
            if (sl > 1e-8) { sx /= sl; sy /= sl; sz /= sl; }
            else { sx = 0; sy = 1; sz = 0; }
            var camY:Number = camera != null ? camera.matrixWorld.elements[13] : 10;
            var camFar:Number = Math.max(220, Math.min(600, 200 + Math.max(0, camY) * 1.5));
            lastFitCamFar = camFar;
            if (_shadeTex != null) updateShade(sx, sy, sz, camFar);
            if (!enabled || scene == null || camera == null || !_mapsReady) return;

            if (!proxiesBuilt) buildShadowProxies(scene);
            scene.updateMatrixWorld(true);
            camera.updateMatrixWorld(true);
            fitCascades(sx, sy, sz, camera, camFar);

            cascadeDrawCalls = 0;
            for (var ci:int = 0; ci < 2; ci++)
            {
                var vp:Matrix4 = _vpM[ci] as Matrix4;
                _ctx.setRenderToTexture(_maps[ci] as TextureBase, true);
                _ctx.clear(1, 1, 1, 1, 1.0, 0, 3);
                _ctx.setDepthTest(true, "lessEqual");
                _ctx.setBlendFactors("one", "zero");
                var plen:int = drawProxies ? _proxies.length : 0;
                for (var pj:int = 0; pj < plen; pj++)
                {
                    var si:int = pj * 4;
                    if (!cullSphere(_proxySphere[si], _proxySphere[si + 1], _proxySphere[si + 2], _proxySphere[si + 3], vp)) continue;
                    var pside:int = _proxySide[pj];
                    _ctx.setCulling(pside == Material.DoubleSide ? "frontAndBack" : (pside == Material.BackSide ? "back" : "front"));
                    _solid.uniforms["uLightMVP"]["value"] = vp.elements;
                    _renderer.drawNative(_proxies[pj], _solid);
                    cascadeDrawCalls++;
                }
                var dlen:int = drawDirect ? _directCasters.length : 0;
                for (var di:int = 0; di < dlen; di++)
                {
                    var dm:Mesh = _directCasters[di];
                    if (!chainVisible(dm)) continue;
                    var dmode:int = _directMode[di];
                    if (dmode != 2)
                    {
                        var dsi:int = di * 4;
                        if (!cullSphere(_directSphere[dsi], _directSphere[dsi + 1], _directSphere[dsi + 2], _directSphere[dsi + 3], vp)) continue;
                    }
                    _mvp.multiplyMatrices(vp, dm.matrixWorld);
                    var dmat:ShaderMaterial = dm.material as ShaderMaterial;
                    var customSm:ShaderMaterial = customShadowMaterial != null ? customShadowMaterial(dm) as ShaderMaterial : null;
                    var cut:Boolean = customSm == null && dmat != null && dmat.alphaTest > 0 && dm.geometry.getAttribute("uv") != null;
                    var sm:ShaderMaterial = customSm != null ? customSm : (dmode == 2 ? _solidInstRot : (cut ? _cutout : _solid));
                    sm.uniforms["uLightMVP"]["value"] = _mvp.elements;
                    if (cut)
                    {
                        var mu:Object = dmat.uniforms;
                        var mapVal:Object = (mu != null && mu["uMap"] != null) ? mu["uMap"]["value"] : null;
                        sm.uniforms["uMap"]["value"] = mapVal != null ? mapVal : _whiteTex;
                        sm.uniforms["uAlphaTest"]["value"] = dmat.alphaTest;
                    }
                    var side:int = (dmode == 2) ? Material.FrontSide : (dmat != null ? dmat.side : Material.FrontSide);
                    _ctx.setCulling(side == Material.DoubleSide ? "frontAndBack" : (side == Material.BackSide ? "back" : "front"));
                    _renderer.drawNative(dm, sm);
                    cascadeDrawCalls++;
                }            }
            _ctx.setRenderToBackBuffer();
            _ctx.setDepthTest(true, "lessEqual");
            _ctx.setCulling("back");
            _ctx.setBlendFactors("one", "zero");
            if (!_firstRenderLogged) {
                _firstRenderLogged = true;
                trace("[ShSunShadow] first CSM render cascadeDrawCalls=" + cascadeDrawCalls + " shadeReady=" + shadeReady + " lastShadeMs=" + lastShadeMs.toFixed(1) + " r0=" + lastCascadeRadius0.toFixed(1) + " r1=" + lastCascadeRadius1.toFixed(1));
            }
        }

        private static function chainVisible(o:Object3D):Boolean
        {
            var cur:Object3D = o;
            var depth:int = 0;
            while (cur != null && depth < 32)
            {
                if (!cur.visible) return false;
                cur = cur.parent;
                depth++;
            }
            return true;
        }

        private static function xformPoint(p:Vector3, m:Matrix4):void
        {
            var px:Number = p.x, py:Number = p.y, pz:Number = p.z;
            var e:Vector.<Number> = m.elements;
            var w:Number = e[3] * px + e[7] * py + e[11] * pz + e[15];
            var invW:Number = w != 0 ? (1.0 / w) : 1.0;
            p.x = (e[0] * px + e[4] * py + e[8] * pz + e[12]) * invW;
            p.y = (e[1] * px + e[5] * py + e[9] * pz + e[13]) * invW;
            p.z = (e[2] * px + e[6] * py + e[10] * pz + e[14]) * invW;
        }

        private static function distSq(a:Vector3, b:Vector3):Number
        {
            var dx:Number = a.x - b.x, dy:Number = a.y - b.y, dz:Number = a.z - b.z;
            return dx * dx + dy * dy + dz * dz;
        }

        private function fitCascades(sx:Number, sy:Number, sz:Number, viewCam:Camera, camFarLimit:Number):void
        {
            var insetX:Number = Math.min(0.25, (Math.ceil(1.0) + 1.0) / SIZE);
            var insetY:Number = insetX;
            var resX:Number = SIZE * (1 - 2 * insetX);
            var resY:Number = SIZE * (1 - 2 * insetY);
            var res:Number = Math.min(resX, resY);
            var pc:PerspectiveCamera = viewCam as PerspectiveCamera;
            var cameraNear:Number = pc != null ? pc.near : 0.5;
            if (cameraNear <= 0) cameraNear = 0.5;
            var viewFar:Number = pc != null ? pc.far : 16000;
            var cameraFar:Number = Math.max(cameraNear + 1e-6, Math.min(camFarLimit, viewFar));
            _splits[0] = cameraNear;
            var uniSp:Number = cameraNear + (cameraFar - cameraNear) * 0.5;
            var logSp:Number = cameraNear > 0 ? cameraNear * Math.pow(cameraFar / cameraNear, 0.5) : uniSp;
            _splits[1] = (uniSp + logSp) * 0.5;
            _splits[2] = cameraFar;

            _ldV.set(-sx, -sy, -sz);
            _ldV.normalize();
            _upV.set(0, 1, 0);
            if (Math.abs(_upV.dot(_ldV)) > 0.99) _upV.set(0, 0, 1);
            _orientM.lookAt(_zeroV, _ldV, _upV);
            _orientM.elements[12] = 0; _orientM.elements[13] = 0; _orientM.elements[14] = 0;
            _tmpM.copy(_orientM);
            _tmpM.transpose();
            _viewToLight.multiplyMatrices(_tmpM, viewCam.matrixWorld);

            _tmpV.set(0, 0, -cameraNear);
            xformPoint(_tmpV, viewCam.projectionMatrix);
            var zNear:Number = _tmpV.z;
            _projInv.copy(viewCam.projectionMatrix).invert();

            var globalMaxZ:Number = -1e30;
            for (var i:int = 0; i < 4; i++)
            {
                var nx:Number = (i === 0 || i === 1) ? 1 : -1;
                var ny:Number = (i === 0 || i === 3) ? 1 : -1;
                var nc:Vector3 = _nearC[i] as Vector3;
                var fc:Vector3 = _farC[i] as Vector3;
                nc.set(nx, ny, zNear);
                xformPoint(nc, _projInv);
                var ratio:Number = cameraFar / cameraNear;
                fc.set(nc.x * ratio, nc.y * ratio, nc.z * ratio);
                xformPoint(nc, _viewToLight);
                xformPoint(fc, _viewToLight);
                globalMaxZ = Math.max(globalMaxZ, Math.max(nc.z, fc.z));
            }
            globalMaxZ += cameraFar;
            var shadowNear:Number = 0.5;

            for (var k:int = 0; k < 2; k++)
            {
                var prevD:Array = _cascadeData0;
                var curD:Array = k === 0 ? _cascadeData0 : _cascadeData1;
                var cascadeNear:Number = k === 0 ? Number(_splits[0]) : Number(prevD[2]);
                var cascadeFar:Number = Number(_splits[k + 1]);
                var fadeStart:Number = cascadeFar - 0.1 * (cascadeFar - Number(_splits[k]));
                curD[0] = k === 0 ? -1e10 : cascadeNear;
                curD[1] = cascadeFar;
                curD[2] = fadeStart;
                curD[3] = 0;

                var nearAlpha:Number = (cascadeNear - cameraNear) / (cameraFar - cameraNear);
                var farAlpha:Number = (cascadeFar - cameraNear) / (cameraFar - cameraNear);
                _centerV.set(0, 0, 0);
                for (var j:int = 0; j < 4; j++)
                {
                    var ncv:Vector3 = _nearC[j] as Vector3;
                    var fcv:Vector3 = _farC[j] as Vector3;
                    var cA:Vector3 = _cc[j * 2] as Vector3;
                    var cB:Vector3 = _cc[j * 2 + 1] as Vector3;
                    cA.set(ncv.x + (fcv.x - ncv.x) * nearAlpha, ncv.y + (fcv.y - ncv.y) * nearAlpha, ncv.z + (fcv.z - ncv.z) * nearAlpha);
                    cB.set(ncv.x + (fcv.x - ncv.x) * farAlpha, ncv.y + (fcv.y - ncv.y) * farAlpha, ncv.z + (fcv.z - ncv.z) * farAlpha);
                    _centerV.x += cA.x + cB.x; _centerV.y += cA.y + cB.y; _centerV.z += cA.z + cB.z;
                }
                _centerV.x *= 0.125; _centerV.y *= 0.125; _centerV.z *= 0.125;

                var radiusSq:Number = 0;
                var minZ:Number = 1e30;
                for (var jj:int = 0; jj < 8; jj++)
                {
                    var ccj:Vector3 = _cc[jj] as Vector3;
                    radiusSq = Math.max(radiusSq, distSq(ccj, _centerV));
                    minZ = Math.min(minZ, ccj.z);
                }
                var radius:Number = Math.sqrt(radiusSq);
                if (res > 1)
                {
                    radius /= (1 - 1 / res);
                    var texelSizeX:Number = 2 * radius / resX;
                    var texelSizeY:Number = 2 * radius / resY;
                    _centerV.x = Math.floor(_centerV.x / texelSizeX + 0.5) * texelSizeX;
                    _centerV.y = Math.floor(_centerV.y / texelSizeY + 0.5) * texelSizeY;
                }
                _centerV.z = globalMaxZ + shadowNear;
                xformPoint(_centerV, _orientM);
                if (k === 0) lastCascadeRadius0 = radius; else lastCascadeRadius1 = radius;

                var cam:OrthographicCamera = _cams[k] as OrthographicCamera;
                cam.matrixAutoUpdate = false;
                cam.matrix.copy(_orientM);
                cam.matrix.elements[12] = _centerV.x;
                cam.matrix.elements[13] = _centerV.y;
                cam.matrix.elements[14] = _centerV.z;
                cam.left = -radius; cam.right = radius;
                cam.top = radius; cam.bottom = -radius;
                cam.near = shadowNear;
                cam.far = globalMaxZ - minZ + 2 * shadowNear;
                cam.updateProjectionMatrix();
                cam.matrixWorldNeedsUpdate = true;
                cam.updateMatrixWorld(true);
                cam.updateMatrixWorldInverse();
            }

            var cam0:OrthographicCamera = _cams[0] as OrthographicCamera;
            var extra:Number = Math.ceil(550 / Math.max(SHADOW_MIN_SUN_Y, cam0.matrixWorld.elements[9]));
            lastExtra = extra;
            for (var m:int = 0; m < 2; m++)
            {
                var ccam:OrthographicCamera = _cams[m] as OrthographicCamera;
                var ce:Vector.<Number> = ccam.matrix.elements;
                ce[12] += ce[8] * extra;
                ce[13] += ce[9] * extra;
                ce[14] += ce[10] * extra;
                ccam.far += extra;
                ccam.updateProjectionMatrix();
                ccam.matrixWorldNeedsUpdate = true;
                ccam.updateMatrixWorld(true);
                ccam.updateMatrixWorldInverse();

                var vp:Matrix4 = _vpM[m] as Matrix4;
                vp.multiplyMatrices(ccam.projectionMatrix, ccam.matrixWorldInverse);
                (_smM[m] as Matrix4).multiplyMatrices(_biasBottom, vp);

            }
        }

        private static function cullSphere(cx:Number, cy:Number, cz:Number, r:Number, m:Matrix4):Boolean
        {
            var e:Vector.<Number> = m.elements;
            var x:Number = e[0] * cx + e[4] * cy + e[8] * cz + e[12];
            var y:Number = e[1] * cx + e[5] * cy + e[9] * cz + e[13];
            var z:Number = e[2] * cx + e[6] * cy + e[10] * cz + e[14];
            var rx:Number = r * Math.sqrt(e[0] * e[0] + e[4] * e[4] + e[8] * e[8]);
            var ry:Number = r * Math.sqrt(e[1] * e[1] + e[5] * e[5] + e[9] * e[9]);
            var rz:Number = r * Math.sqrt(e[2] * e[2] + e[6] * e[6] + e[10] * e[10]);
            if (x + rx < -1 || x - rx > 1 || y + ry < -1 || y - ry > 1 || z + rz < 0 || z - rz > 1) return false;
            return true;
        }


        private static function pushBox(bvec:Vector.<Number>, x0:Number, y0:Number, z0:Number,
                                        x1:Number, y1:Number, z1:Number):void
        {
            // 10 triangles (4 sides + top), 30 vertices, unshared positions for simple indexing.
            var v:Array = [[x0,y0,z0],[x1,y0,z0],[x1,y0,z1],[x0,y0,z1],
                           [x0,y1,z0],[x1,y1,z0],[x1,y1,z1],[x0,y1,z1]];
            var faces:Array = [[0,1,5,4],[1,2,6,5],[2,3,7,6],[3,0,4,7],[4,5,6,7]];
            for (var f:int = 0; f < 5; f++) {
                var q:Array = faces[f];
                var i0:int = q[0], i1:int = q[1], i2:int = q[2], i3:int = q[3];
                var p:Array = [i0,i1,i2, i0,i2,i3];
                for (var k:int = 0; k < 6; k++) {
                    var vv:Array = v[p[k]];
                    bvec.push(vv[0], vv[1], vv[2]);
                }
            }
        }

        private static function pushObb(bvec:Vector.<Number>, cx:Number, cz:Number,
                                        ux:Number, uz:Number, hu:Number, hv:Number, h:Number):void
        {
            // Local axes u=(ux,0,uz), v=(-uz,0,ux); 4 bottom + 4 top corners.
            var vx:Number = -uz, vz:Number = ux;
            var a:Array = [];
            for (var j:int = 0; j < 4; j++) {
                var su:Number = (j == 1 || j == 2) ? hu : -hu;
                var sv:Number = (j >= 2) ? hv : -hv;
                a.push([cx + ux * su + vx * sv, cz + uz * su + vz * sv]);
            }
            var faces:Array = [[0,1,5,4],[1,2,6,5],[2,3,7,6],[3,0,4,7],[4,5,6,7]];
            for (var f:int = 0; f < 5; f++) {
                var q:Array = faces[f];
                var order:Array = [q[0],q[1],q[2], q[0],q[2],q[3]];
                for (var k:int = 0; k < 6; k++) {
                    var vi:int = order[k];
                    var pt:Array = a[vi % 4];
                    bvec.push(Number(pt[0]), vi < 4 ? 0.0 : h, Number(pt[1]));
                }
            }
        }

        private function makeProxyChunk(key:String, sliceArr:Array, chunkIndex:int):Mesh
        {
            var bvec:Vector.<Number> = new Vector.<Number>();
            for (var i:int = 0; i < sliceArr.length; i++) bvec.push(sliceArr[i]);
            var nverts:int = int(bvec.length / 3);
            var iv:Vector.<Number> = new Vector.<Number>(nverts, false);
            for (var k:int = 0; k < nverts; k++) iv[k] = k;
            var geo:BufferGeometry = new BufferGeometry();
            geo.setAttribute("position", new BufferAttribute(bvec, 3));
            geo.setIndex(new BufferAttribute(iv, 1));
            var pm:Mesh = new Mesh(geo, _solid);
            pm.name = "ShShadowProxy#" + key + ":" + chunkIndex;
            pm.frustumCulled = false;
            pm.matrixAutoUpdate = false;
            pm.castShadow = true;
            pm.receiveShadow = false;
            pm.userData["shadowProxy"] = true;
            var bminX:Number = 1e30, bmaxX:Number = -1e30;
            var bminZ:Number = 1e30, bmaxZ:Number = -1e30;
            for (var j:int = 0; j < bvec.length; j += 3) {
                var bx:Number = bvec[j], bz:Number = bvec[j + 2];
                if (bx < bminX) bminX = bx; if (bx > bmaxX) bmaxX = bx;
                if (bz < bminZ) bminZ = bz; if (bz > bmaxZ) bmaxZ = bz;
            }
            var pcx:Number = (bminX + bmaxX) * 0.5, pcz:Number = (bminZ + bmaxZ) * 0.5;
            var prx:Number = (bmaxX - bminX) * 0.5, prz:Number = (bmaxZ - bminZ) * 0.5;
            var prad:Number = Math.sqrt(prx * prx + 350.0 * 350.0 + prz * prz);
            _proxies.push(pm);
            _proxySide.push(Material.DoubleSide);
            _proxySphere.push(pcx, 180.0, pcz, prad);
           
            return pm;
        }

        private function buildShadowProxies(scene:Scene):void
        {
            var t0:int = getTimer();
            _proxies.length = 0; _proxySphere.length = 0; _proxySide.length = 0;
            _directCasters.length = 0; _directInst.length = 0; _directMode.length = 0; _directSphere.length = 0;

            // 1. OBB building stand-in boxes binned by 1200m cell (chunked below 16-bit index cap).
            var d:ShData = _cityData;
            if (d != null) {
                var cells:Dictionary = new Dictionary();
                for (var b:int = 0; b < d.nB; b++) {
                    var h:Number = d.bH[b];
                    if (h < 8) continue;
                    var o0:int = d.bStart[b] * 2, nP:int = d.bN[b];
                    if (nP < 3) continue;
                    // Orient with longest footprint edge.
                    var bestLen:Number = -1, ux:Number = 1, uz:Number = 0;
                    for (var i:int = 0; i < nP; i++) {
                        var i2:int = (i + 1) % nP;
                        var dx:Number = d.bXZ[o0 + i2 * 2] - d.bXZ[o0 + i * 2];
                        var dz:Number = d.bXZ[o0 + i2 * 2 + 1] - d.bXZ[o0 + i * 2 + 1];
                        var l2:Number = dx * dx + dz * dz;
                        if (l2 > bestLen) { bestLen = l2; var il:Number = 1 / Math.sqrt(l2); ux = dx * il; uz = dz * il; }
                    }
                    var vx:Number = -uz, vz:Number = ux;
                    var umin:Number = 1e30, umax:Number = -1e30, vmin:Number = 1e30, vmax:Number = -1e30;
                    for (var j:int = 0; j < nP; j++) {
                        var px:Number = d.bXZ[o0 + j * 2], pz:Number = d.bXZ[o0 + j * 2 + 1];
                        var lu:Number = px * ux + pz * uz, lv:Number = px * vx + pz * vz;
                        if (lu < umin) umin = lu; if (lu > umax) umax = lu;
                        if (lv < vmin) vmin = lv; if (lv > vmax) vmax = lv;
                    }
                    var ucm:Number = (umin + umax) * 0.5, vcm:Number = (vmin + vmax) * 0.5;
                    var wcx:Number = ux * ucm + vx * vcm, wcz:Number = uz * ucm + vz * vcm;
                    var hu:Number = Math.max(2, (umax - umin) * 0.5), hv:Number = Math.max(2, (vmax - vmin) * 0.5);
                    var cKey:String = int(Math.floor(wcx / 1200)) + ":" + int(Math.floor(wcz / 1200));
                    var arr:Vector.<Number> = cells[cKey] as Vector.<Number>;
                    if (arr == null) { arr = new Vector.<Number>(); cells[cKey] = arr; }
                    pushObb(arr, wcx, wcz, ux, uz, hu, hv, h);
                }
                // Tree crown stand-in cubes in the core areas give soft PCSS sidewalk tree shadows.
                for (var ti:int = 0; ti < d.treeX.length; ti++) {
                    var tx:Number = d.treeX[ti], tz:Number = d.treeZ[ti];
                    var core:Boolean = (tx > -6200 && tx < 3800 && tz > -7000 && tz < 800);
                    if (!core) continue;
                    var tcKey:String = int(Math.floor(tx / 1200)) + ":" + int(Math.floor(tz / 1200));
                    var tarr:Vector.<Number> = cells[tcKey] as Vector.<Number>;
                    if (tarr == null) { tarr = new Vector.<Number>(); cells[tcKey] = tarr; }
                    pushObb(tarr, tx, tz, 1, 0, 3.2, 3.2, 10.5);
                }
                for (var key:String in cells) {
                    var full:Vector.<Number> = cells[key] as Vector.<Number>;
                    if (full == null) continue;
                    var part:Array = [];
                    var ciIdx:int = 0;
                    for (var fIdx:int = 0; fIdx < full.length; fIdx += 3) {
                        part.push(full[fIdx], full[fIdx + 1], full[fIdx + 2]);
                        if (part.length >= 54000) { makeProxyChunk(key, part, ciIdx++); part = []; }
                    }
                    if (part.length > 0) makeProxyChunk(key, part, ciIdx);
                }
            }
            // 2. Selected live direct casters: landmarks (non-instanced) + opted-in DynMesh batches (mode 2).
            if (scene != null) {
                var meshes:Vector.<Mesh> = new Vector.<Mesh>();
                collectMeshes(scene, meshes);
                for (var mI:int = 0; mI < meshes.length; mI++) {
                    var m:Mesh = meshes[mI];
                    if (!m.castShadow || m.userData["shadowProxy"] === true) continue;
                    if (m.geometry == null || m.geometry.getAttribute("position") == null) continue;
                    if (m.material == null || m.material.transparent) continue;
                    var isInst:Boolean = m.geometry.getAttribute("iXform") != null;
                    if (isInst) {
                        if (m.material.alphaTest > 0 || m.userData["csmInstCaster"] !== true) continue;
                        _directCasters.push(m); _directInst.push(2); _directMode.push(2);
                        _directSphere.push(0, 0, 0, 1);
                       
                    } else {
                        var inLm:Boolean = chainHasParent(m, "shanghai-landmarks");
                        var optIn:Boolean = m.userData["csmDirect"] === true;
                        if (!inLm && !optIn) continue;
                        var pa:Vector.<Number> = (m.geometry.getAttribute("position") as BufferAttribute).array as Vector.<Number>;
                        if (pa.length < 9) continue;
                        m.updateMatrixWorld(true);
                        var me:Vector.<Number> = m.matrixWorld.elements;
                        var x0:Number = 1e30, x1:Number = -1e30, y0:Number = 1e30, y1:Number = -1e30, z0:Number = 1e30, z1:Number = -1e30;
                        var lim:int = Math.min(pa.length, 60000);
                        for (var pi:int = 0; pi + 2 < lim; pi += 3) {
                            var lx:Number = pa[pi], ly:Number = pa[pi + 1], lz:Number = pa[pi + 2];
                            var wx:Number = me[0]*lx + me[4]*ly + me[8]*lz + me[12];
                            var wy:Number = me[1]*lx + me[5]*ly + me[9]*lz + me[13];
                            var wz:Number = me[2]*lx + me[6]*ly + me[10]*lz + me[14];
                            if (wx < x0) x0 = wx; if (wx > x1) x1 = wx;
                            if (wy < y0) y0 = wy; if (wy > y1) y1 = wy;
                            if (wz < z0) z0 = wz; if (wz > z1) z1 = wz;
                        }
                        var cx:Number = (x0 + x1) * 0.5, cy:Number = (y0 + y1) * 0.5, cz:Number = (z0 + z1) * 0.5;
                        var rx:Number = (x1 - x0) * 0.5, ry:Number = (y1 - y0) * 0.5, rz:Number = (z1 - z0) * 0.5;
                        _directCasters.push(m); _directInst.push(0); _directMode.push(0);
                        _directSphere.push(cx, cy, cz, Math.sqrt(rx*rx + ry*ry + rz*rz));
                    }
                }
            }
            proxiesBuilt = true;
            _standInSourceCount = _proxies.length;
            trace("[ShSunShadow] proxies=" + _proxies.length + " direct=" + _directCasters.length +
                  " buildMs=" + (getTimer() - t0));
        }

        private static function chainHasParent(o:Object3D, nm:String):Boolean {
            var c:Object3D = o;
            for (var k:int = 0; k < 16 && c != null; k++) {
                if (c.name == nm) return true;
                c = c.parent;
            }
            return false;
        }


        private static function collectMeshes(o:Object3D, out:Vector.<Mesh>):void
        {
            if (o == null) return;
            var m:Mesh = o as Mesh;
            if (m != null) out.push(m);
            var ch:Vector.<Object3D> = o.children;
            for (var i:int = 0; i < ch.length; i++) collectMeshes(ch[i], out);
        }

        private function binMeshTriangles(m:Mesh, pa:Vector.<Number>, ib:BufferAttribute, cells:Dictionary):void
        {
            var nV:int = pa.length;
            if (_wpos.length != nV) _wpos.length = nV;
            var me:Vector.<Number> = m.matrixWorld.elements;
            for (var v:int = 0; v + 2 < nV; v += 3)
            {
                var lx:Number = pa[v], ly:Number = pa[v + 1], lz:Number = pa[v + 2];
                _wpos[v] = me[0] * lx + me[4] * ly + me[8] * lz + me[12];
                _wpos[v + 1] = me[1] * lx + me[5] * ly + me[9] * lz + me[13];
                _wpos[v + 2] = me[2] * lx + me[6] * ly + me[10] * lz + me[14];
            }
            var ia:Vector.<Number> = ib != null ? ib.array : null;
            var nTri:int = ia != null ? int(ia.length / 3) : int(nV / 9);
            for (var t:int = 0; t < nTri; t++)
            {
                var i0:int = ia != null ? int(ia[t * 3]) : t * 3;
                var i1:int = ia != null ? int(ia[t * 3 + 1]) : (t * 3 + 1);
                var i2:int = ia != null ? int(ia[t * 3 + 2]) : (t * 3 + 2);
                var o0:int = i0 * 3, o1:int = i1 * 3, o2:int = i2 * 3;
                if (o0 + 2 >= nV || o1 + 2 >= nV || o2 + 2 >= nV) continue;
                var cx:Number = (_wpos[o0] + _wpos[o1] + _wpos[o2]) / 3;
                var cz:Number = (_wpos[o0 + 2] + _wpos[o1 + 2] + _wpos[o2 + 2]) / 3;
                var pside0:int = m.material != null ? m.material.side : Material.FrontSide;
                var key:String = ("" + pside0 + ":" + int(Math.floor(cx / PROXY_CELL)) + "," + int(Math.floor(cz / PROXY_CELL)));
                var bvec:Vector.<Number> = cells[key] as Vector.<Number>;
                if (bvec == null) { bvec = new Vector.<Number>(); cells[key] = bvec; }
                bvec.push(_wpos[o0], _wpos[o0 + 1], _wpos[o0 + 2],
                         _wpos[o1], _wpos[o1 + 1], _wpos[o1 + 2],
                         _wpos[o2], _wpos[o2 + 1], _wpos[o2 + 2]);
            }
        }

        // city-light.js updateDistantShadows verbatim port (performance.now -> getTimer).
        public function updateShade(sx:Number, sy:Number, sz:Number, reach:Number):void
        {
            _shadeReach = reach;
            if (_shadeTex == null || _shadeBytes == null || _rawH == null) return;
            var first:Boolean = (_shadeSunX == 0 && _shadeSunY == 0 && _shadeSunZ == 0);
            if (sx != _shadeSunX || sy != _shadeSunY || sz != _shadeSunZ)
            {
                _shadeSunX = sx; _shadeSunY = sy; _shadeSunZ = sz;
                if (sy > 0) startShadeSweep(sx, sy, sz);
                else _sweepActive = false;
            }
            if (!_sweepActive) return;
            var t0:int = getTimer();
            while (_sweepN < _sweepRows)
            {
                sweepOneRow(_sweepN);
                _sweepN++;
                if (!first && (getTimer() - t0) > SWEEP_MS)
                {
                    lastShadeMs = getTimer() - t0;
                    return;
                }
            }
            _sweepActive = false;
            _shadeBytes.position = 0;
            _native["uploadTextureRegion"](_shadeTex, 0, 0, _shadeW, _shadeH, _shadeBytes, 0);
            shadeSweepCount++;
            lastShadeMs = getTimer() - t0;
        }

        public function readShadeHalfAt(col:int, row:int):Number
        {
            if (_shadeBytes == null || col < 0 || row < 0 || col >= _shadeW || row >= _shadeH) return -1;
            _shadeBytes.position = (row * _shadeW + col) * 2;
            var h:int = _shadeBytes.readUnsignedShort();
            return halfToFloat(h);
        }

        private function startShadeSweep(sx:Number, sy:Number, sz:Number):void
        {
            var alongX:Boolean = Math.abs(sx) > Math.abs(sz);
            var major:Number = alongX ? sx : sz;
            var minor:Number = alongX ? sz : sx;
            _sweepRows = alongX ? _shadeW : _shadeH;
            _sweepColumns = alongX ? _shadeH : _shadeW;
            _sweepRowStep = alongX ? 1 : _shadeW;
            _sweepColumnStep = alongX ? _shadeW : 1;
            _sweepTowards = major > 0 ? 1 : -1;
            _sweepShift = minor / Math.abs(major);
            _sweepDrop = sy * _shadeCell / Math.abs(major);
            if (_above == null || _above.length != _sweepColumns)
            {
                _above = new Vector.<Number>(_sweepColumns, false);
                _current = new Vector.<Number>(_sweepColumns, false);
            }
            for (var i:int = 0; i < _sweepColumns; i++) { _above[i] = 0; _current[i] = 0; }
            _sweepN = 0;
            _sweepActive = true;
        }

        private function sweepOneRow(n:int):void
        {
            var row:int = _sweepTowards > 0 ? (_sweepRows - 1 - n) : n;
            var baseRow:int = row * _sweepRowStep;
            for (var c:int = 0; c < _sweepColumns; c++)
            {
                var at:Number = c + _sweepShift;
                var ii:int = int(Math.floor(at));
                var f:Number = at - ii;
                var a:Number = (ii >= 0 && ii < _sweepColumns) ? Number(_above[ii]) : 0;
                var b:Number = (ii + 1 >= 0 && ii + 1 < _sweepColumns) ? Number(_above[ii + 1]) : 0;
                var sh:Number = a + (b - a) * f - _sweepDrop;
                if (sh < 0) sh = 0;
                var index:int = baseRow + c * _sweepColumnStep;
                _shadeBytes.position = index * 2;
                _shadeBytes.writeShort(sh == 0 ? 0 : toHalfBits(sh));
                var hv:Number = _rawH[index];
                _current[c] = sh > hv ? sh : hv;
            }
            var tmp:Vector.<Number> = _above;
            _above = _current;
            _current = tmp;
        }

        public static function toHalfBits(val:Number):int
        {
            ensureHalfTables();
            var v:Number = Math.max(-65504, Math.min(65504, val));
            _convBa.position = 0;
            _convBa.writeFloat(v);
            _convBa.position = 0;
            var f:uint = _convBa.readUnsignedInt();
            var e:uint = (f >>> 23) & 0x1ff;
            return (_baseTable[int(e)] + int((f & 0x007fffff) >>> int(_shiftTable[int(e)]))) & 0xffff;
        }

        public static function halfToFloat(h:int):Number
        {
            var s:Number = (h & 0x8000) != 0 ? -1 : 1;
            var e:int = (h >> 10) & 0x1f;
            var m:int = h & 0x3ff;
            if (e === 0) return s * Math.pow(2, -14) * (m / 1024);
            if (e === 31) return m != 0 ? 0 : s * 1e30;
            return s * Math.pow(2, e - 15) * (1 + m / 1024);
        }

        private static function ensureHalfTables():void
        {
            if (_baseTable != null) return;
            _baseTable = new Vector.<int>(512, false);
            _shiftTable = new Vector.<int>(512, false);
            _convBa = new ByteArray();
            _convBa.endian = Endian.LITTLE_ENDIAN;
            for (var i:int = 0; i < 256; i++)
            {
                var e:int = i - 127;
                var b0:int = 0, s0:int = 24;
                if (e < -27) { b0 = 0; s0 = 24; }
                else if (e < -14) { b0 = 0x0400 >> (-e - 14); s0 = -e - 1; }
                else if (e <= 15) { b0 = (e + 15) << 10; s0 = 13; }
                else { b0 = 0x7c00; s0 = 24; }
                _baseTable[i] = b0;
                _baseTable[i | 0x100] = (b0 | 0x8000) & 0xffff;
                _shiftTable[i] = s0;
                _shiftTable[i | 0x100] = s0;
            }
        }
    }
}