// NycStreetLight -- batch 39 street sky visibility & reflected sunlight volume.
// Port of slop-newyork@3c90d3d street-light.js (slabs traced per frame through the
// 4 m city height map and the height-of-shade sweep texture):
//   CELL = 8 m, SIZE = 128, LEVELS = 16, TOP = 400 m, SLABS = 32, RAYS = 48,
//   STEPS = 14, FIRST_STEP = 5 m, STEP_GROWTH = 1.35, ALBEDO = [0.36,0.32,0.28],
//   REFLECTED_SKY = 0.16; height lookup is city-light.js createLookUp (4 m cell
//   integer fetch, out-of-map 0).
// three.js stores into a 3D texture (128 x 32 x 128, wrapS/wrapR Repeat, wrapT
// Clamp) via compute/textureStore. Without compute/3D textureStore we trace the
// same moments into one 2048x256 RGBA16F render target laid out as 16x8 tiles of
// 128x32 texels: volume cell (i, jFull in 0..31, k) sits at
//   X = (k mod 16)*128 + i,  Y = floor(k/16)*32 + jFull,
// with jFull = j in [0,16) for sky moments and jFull = j+16 in [16,32) for bounce
// moments. Each slab s covers k in [4s, 4s+4), which is ONE contiguous 512x32
// rectangle [((4s)%16)*128, +512) x [floor(4s/16)*32, +32) in the atlas. A fragment
// derives its exact stored (i, k, localY) from its interpolated texture UV, so
// untouched texels outside the drawn quad are preserved without scissor.
package city
{
    import flash.display3D.Context3D;
    import flash.display3D.Context3DNative;
    import flash.display3D.textures.Texture;
    import flash.utils.ByteArray;

    import asaot.three.NativeShaderRenderer;
    import asaot.three.core.BufferAttribute;
    import asaot.three.core.BufferGeometry;
    import asaot.three.materials.Material;
    import asaot.three.materials.ShaderMaterial;
    import asaot.three.objects.Mesh;

    public class NycStreetLight
    {
        public static const CELL:Number = 8.0;
        public static const SIZE:Number = 128.0;
        public static const LEVELS:Number = 16.0;
        public static const TOP:Number = 400.0;

        public static const ATLAS_W:int = 2048;
        public static const ATLAS_H:int = 256;

        public var volTex:Texture = null;
        public var slabIndex:int = 0;
        public var updateCount:int = 0;
        public var lastTracedSlabs:int = 0;

        private var _nr:NativeShaderRenderer = null;
        private var _c:Context3D = null;
        private var _n:Context3DNative = null;
        private var _fsMesh:Mesh = null;
        private var _traceMat:ShaderMaterial = null;

        private var _centerCellX:Number = 0;
        private var _centerCellZ:Number = 0;
        private var _hasCenter:Boolean = false;
        private var _sunX:Number = 0;
        private var _sunY:Number = 1;
        private var _sunZ:Number = 0;
        private var _version:Number = -1;
        private var _pending:int = 0;

        // Light-side snippet: expects `NycShaderLib.COMMON` (nycSmoothDown) already included.
        public static const LIGHT_STREET_GLSL:String =
            "uniform sampler2D uStreetVol;\n" +
            "uniform vec4 uStreetMid;\n" +   // x,y = camera middle (m), z = master feature enable, w = volume ready
            "vec4 slVolFetch(int i, int jFull, int k) {\n" +
            "  i = i - int(floor(float(i) * (1.0 / 128.0))) * 128;\n" +
            "  k = k - int(floor(float(k) * (1.0 / 128.0))) * 128;\n" +
            "  jFull = clamp(jFull, 0, 31);\n" +
            "  int X = (k % 16) * 128 + i;\n" +
            "  int Y = (k / 16) * 32 + jFull;\n" +
            "  return texelFetch(uStreetVol, ivec2(X, Y), 0);\n" +
            "}\n" +
            "vec4 slSampleVolMom(float halfKind, vec3 wp, vec3 nrm) {\n" +
            "  vec3 at = wp + nrm * (8.0 * 0.6);\n" +
            "  float yT = clamp(max(at.y, 0.0) / 400.0, 0.0, 1.0);\n" +
            "  float level = clamp(sqrt(yT) * 16.0, 0.5, 15.5) + halfKind * 16.0;\n" +
            "  float fx = (at.x / (8.0 * 128.0)) * 128.0 - 0.5;\n" +
            "  float fz = (at.z / (8.0 * 128.0)) * 128.0 - 0.5;\n" +
            "  float fxf = floor(fx); float fzf = floor(fz);\n" +
            "  float tx = fx - fxf; float tz = fz - fzf;\n" +
            "  int ix0 = int(fxf); int iz0 = int(fzf);\n" +
            "  int ix1 = ix0 + 1; int iz1 = iz0 + 1;\n" +
            "  float fy = level - 0.5;\n" +
            "  int lo = int(halfKind * 16.0 + 0.5);\n" +
            "  int iy0 = clamp(int(floor(fy)), lo, lo + 15);\n" +
            "  int iy1 = min(iy0 + 1, lo + 15);\n" +
            "  float ty = clamp(fy - float(iy0), 0.0, 1.0);\n" +
            "  vec4 c00 = mix(slVolFetch(ix0, iy0, iz0), slVolFetch(ix1, iy0, iz0), tx);\n" +
            "  vec4 c01 = mix(slVolFetch(ix0, iy0, iz1), slVolFetch(ix1, iy0, iz1), tx);\n" +
            "  vec4 c10 = mix(slVolFetch(ix0, iy1, iz0), slVolFetch(ix1, iy1, iz0), tx);\n" +
            "  vec4 c11 = mix(slVolFetch(ix0, iy1, iz1), slVolFetch(ix1, iy1, iz1), tx);\n" +
            "  return mix(mix(c00, c10, ty), mix(c01, c11, ty), tz);\n" +
            "}\n" +
            "float slVolSample(float halfKind, vec3 wp, vec3 nrm) {\n" +
            "  return max(dot(slSampleVolMom(halfKind, wp, nrm), vec4(nrm, 1.0)), 0.0);\n" +
            "}\n" +
            "float nycCanyonSkyAO(vec3 wp) {\n" +
            "  const float cpMinX = -845.1, cpMaxX = -13.6, cpMinZ = -5491.2, cpMaxZ = -1397.5;\n" +
            "  float inParkX = smoothstep(cpMinX - 10.0, cpMinX + 20.0, wp.x) * (1.0 - smoothstep(cpMaxX - 20.0, cpMaxX + 10.0, wp.x));\n" +
            "  float inParkZ = smoothstep(cpMinZ - 10.0, cpMinZ + 30.0, wp.z) * (1.0 - smoothstep(cpMaxZ - 30.0, cpMaxZ + 10.0, wp.z));\n" +
            "  float inPark = inParkX * inParkZ;\n" +
            "  float heightOpenness = smoothstep(0.0, 68.0, wp.y);\n" +
            "  float streetCrevice = smoothstep(0.0, 7.5, wp.y) * 0.22 + 0.78;\n" +
            "  float canyonAO = mix(0.44, 1.0, heightOpenness) * streetCrevice;\n" +
            "  return mix(canyonAO, 1.0, inPark);\n" +
            "}\n" +
            "float nycStreetInReach(vec3 wp) {\n" +
            "  vec2 away = abs(wp.xz - uStreetMid.xy);\n" +
            "  return nycSmoothDown(8.0 * 128.0 * 0.47, 8.0 * 128.0 * 0.4, max(away.x, away.y));\n" +
            "}\n" +
            "float nycStreetVisibility(vec3 wp, vec3 nrm) {\n" +
            "  if (uStreetMid.z < 0.5) return 1.0;\n" +
            "  float canyon = nycCanyonSkyAO(wp);\n" +
            "  if (uStreetMid.w < 0.5) return canyon;\n" +
            "  float open = nrm.y * 0.5 + 0.5;\n" +
            "  float seen = clamp((slVolSample(0.0, wp, nrm) + 0.06) / (open + 0.06), 0.0, 1.0);\n" +
            "  return mix(canyon, mix(0.16, 1.0, seen), nycStreetInReach(wp));\n" +
            "}\n" +
            "vec3 nycStreetBounce(vec3 wp, vec3 nrm, vec3 sunlight) {\n" +
            "  if (uStreetMid.z < 0.5 || uStreetMid.w < 0.5) return vec3(0.0);\n" +
            "  return sunlight * vec3(0.36, 0.32, 0.28) * slVolSample(1.0, wp, nrm) * nycStreetInReach(wp);\n" +
            "}\n";

        public function NycStreetLight(renderer:NativeShaderRenderer, context:Context3D)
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

            volTex = _n.createTexture(ATLAS_W, ATLAS_H, "rgbaHalfFloat", true, false);

            _traceMat = new ShaderMaterial();
            _traceMat.name = "NycStreetLightTrace";
            _traceMat.vertexShader = SLAB_VS;
            _traceMat.fragmentShader = buildTraceFs();
            _traceMat.uniforms = {
                uSlabRect: { value: [0, 0, 1, 1] },
                uSlCenter: { value: [0, 0, 0, 0] },
                uSlHmInfo: { value: [0, 0, 4, 0] },
                uSlSun: { value: [0, 1, 0, 0] },
                uHeights: { value: null }, uShade: { value: null }
            };
            _traceMat.samplers = {
                uHeights: "clamp/nearest/none",
                uShade: "clamp/nearest/none"
            };
            _traceMat.lights = false;
            _traceMat.transparent = false;
            _traceMat.depthTest = false;
            _traceMat.depthWrite = false;
            _traceMat.side = Material.DoubleSide;
        }

        public static function addUniformSlots(u:Object):void
        {
            if (u["uStreetMid"] == null) u["uStreetMid"] = { value: [0, 0, 0, 0] };
            if (u["uStreetVol"] == null) u["uStreetVol"] = { value: null };
        }

        public static function addSamplerSlots(s:Object):void
        {
            s["uStreetVol"] = "clamp/nearest/none";
        }

        public function resetTrace():void
        {
            _hasCenter = false;
            _version = -1;
            _pending = 0;
            slabIndex = 0;
        }

        // Mirrors street-light.js update(renderer, camera, light):
        //  * center = camera cell floor(xz/8), middle = continuous camera xz
        //  * sun = normalized sun direction; version = shade sweep generation
        //  * pending=32 on shade version change / sun move / cell change; jump traces all 32
        //    slabs immediately, otherwise traces 1 slab per call while pending drains.
        public function update(camX:Number, camZ:Number, sunX:Number, sunY:Number, sunZ:Number,
                               tables:NycTables, shadeTex:Texture, shadeVersion:Number, enabledFlag:Boolean):void
        {
            _masterEnabled = enabledFlag ? 1 : 0;
            if (volTex == null) return;
            if (enabledFlag && tables != null && tables.heightMap != null && shadeTex != null)
            {
                var cellX:Number = Math.floor(camX / CELL);
                var cellZ:Number = Math.floor(camZ / CELL);
                var sunLen:Number = Math.sqrt(sunX * sunX + sunY * sunY + sunZ * sunZ);
                if (sunLen < 1e-8) { sunX = 0; sunY = 1; sunZ = 0; }
                else { sunX /= sunLen; sunY /= sunLen; sunZ /= sunLen; }

                var jump:Boolean = !_hasCenter || Math.sqrt((cellX - _centerCellX) * (cellX - _centerCellX) +
                    (cellZ - _centerCellZ) * (cellZ - _centerCellZ)) > SIZE / 8.0;
                var moved:Boolean = (sunX - _sunX) * (sunX - _sunX) + (sunY - _sunY) * (sunY - _sunY) +
                    (sunZ - _sunZ) * (sunZ - _sunZ) > 1e-6;
                if (!_hasCenter || shadeVersion != _version || moved ||
                    cellX != _centerCellX || cellZ != _centerCellZ)
                {
                    _version = shadeVersion;
                    _centerCellX = cellX; _centerCellZ = cellZ;
                    _sunX = sunX; _sunY = sunY; _sunZ = sunZ;
                    _pending = 32;
                    _hasCenter = true;
                }

                var count:int = jump ? 32 : Math.min(_pending, 1);
                lastTracedSlabs = count;
                var u:Object = _traceMat.uniforms;
                setArr4(u, "uSlCenter", _centerCellX, _centerCellZ, 0, 0);
                setArr4(u, "uSlHmInfo", tables.hmMinX, tables.hmMinZ, tables.hmCell, 0);
                setArr4(u, "uSlSun", _sunX, _sunY, _sunZ, 0);
                u["uHeights"]["value"] = tables.heightMap;
                u["uShade"]["value"] = shadeTex;

                _c.setDepthTest(false, "always");
                _c.setBlendFactors("one", "zero");
                _c.setCulling("none");

                for (var n:int = 0; n < count && _pending > 0; n++, _pending--)
                {
                    var s:int = slabIndex % 32;
                    var kStart:int = s * 4; // k in [4s, 4s+4)
                    var tileCol0:int = kStart % 16;
                    var tileRow0:int = Math.floor(kStart / 16);
                    setArr4(u, "uSlabRect",
                        Number(tileCol0 * 128) / Number(ATLAS_W),
                        Number(tileRow0 * 32) / Number(ATLAS_H),
                        512.0 / Number(ATLAS_W),
                        32.0 / Number(ATLAS_H));
                    _n.setRenderTargets([volTex], null, 0);
                    _nr.drawNative(_fsMesh, _traceMat);
                    slabIndex = (slabIndex + 1) % 32;
                    updateCount++;
                }
            }

            // Bind uniform for lightMat (uStreetMid.z carries on/off).
            _lightCamX = camX; _lightCamZ = camZ;
            _lightEnabled = (enabledFlag && tables != null && tables.heightMap != null && shadeTex != null && _hasCenter) ? 1 : 0;
        }

        private var _lightCamX:Number = 0;
        private var _lightCamZ:Number = 0;
        private var _lightEnabled:Number = 0;
        private var _masterEnabled:Number = 0;

        public function fillLightUniforms(u:Object):void
        {
            if (u["uStreetMid"] == null) return;
            var arr:Array = u["uStreetMid"]["value"] as Array;
            if (arr == null || arr.length != 4) { arr = [0, 0, 0, 0]; u["uStreetMid"]["value"] = arr; }
            arr[0] = _lightCamX; arr[1] = _lightCamZ; arr[2] = _masterEnabled; arr[3] = _lightEnabled;
        }

        private static function setArr4(u:Object, key:String, a:Number, b:Number, c:Number, d:Number):void
        {
            var arr:Array = u[key]["value"] as Array;
            if (arr == null || arr.length != 4) { u[key]["value"] = [a, b, c, d]; return; }
            arr[0] = a; arr[1] = b; arr[2] = c; arr[3] = d;
        }

        private static const SLAB_VS:String =
            "#version 300 es\nprecision highp float;\n" +
            "layout(location = 0) in vec3 aPos;\n" +
            "uniform vec4 uSlabRect;\n" +
            "out vec2 vTexUv;\n" +
            "void main() {\n" +
            "  float t = aPos.x * 0.5 + 0.5;\n" +
            "  float u = aPos.y * 0.5 + 0.5;\n" +
            "  float uTex = uSlabRect.x + t * uSlabRect.z;\n" +
            "  float vTex = uSlabRect.y + u * uSlabRect.w;\n" +
            "  vTexUv = vec2(uTex, vTex);\n" +
            // Stored texture UV (uTex, vTex): u_tex=(clipX+1)/2=uTex, v_tex=(1-clipY)/2=vTex
            "  float clipX = 2.0 * uTex - 1.0;\n" +
            "  float clipY = 1.0 - 2.0 * vTex;\n" +
            "  gl_Position = vec4(clipX, clipY, 0.0, 1.0);\n" +
            "}\n";

        private static function buildTraceFs():String
        {
            return "#version 300 es\nprecision highp float;\nprecision highp int;\n" +
                "in vec2 vTexUv;\n" +
                "layout(location = 0) out vec4 fragColor;\n" +
                NycShaderLib.COMMON +
                "uniform sampler2D uHeights;\n" +
                "uniform sampler2D uShade;\n" +
                "uniform vec4 uSlCenter;\n" +  // xy = camera cell (floor(xz/8))
                "uniform vec4 uSlHmInfo;\n" +  // x = minX, y = minZ, z = map cell (4 m)
                "uniform vec4 uSlSun;\n" +     // xyz = normalized sun dir
                // city-light.js createLookUp: integer cell floor((xz - minXZ)/CELL4), 0 outside map.
                "float slCellHeight(sampler2D tex, vec2 xz) {\n" +
                "  ivec2 sz = textureSize(tex, 0);\n" +
                "  vec2 d = (xz - uSlHmInfo.xy) / uSlHmInfo.z;\n" +
                "  ivec2 at = ivec2(floor(d));\n" +
                "  if (at.x < 0 || at.y < 0 || at.x >= sz.x || at.y >= sz.y) return 0.0;\n" +
                "  return texelFetch(tex, clamp(at, ivec2(0), sz - ivec2(1)), 0).r;\n" +
                "}\n" +
                "void main() {\n" +
                "  ivec2 mx = ivec2(2047, 255);\n" +
                "  ivec2 coord = clamp(ivec2(floor(vTexUv * vec2(2048.0, 256.0))), ivec2(0), mx);\n" +
                "  int tileCol = coord.x / 128;\n" +
                "  int i = coord.x - tileCol * 128;\n" +
                "  int tileRow = coord.y / 32;\n" +
                "  int localY = coord.y - tileRow * 32;\n" +
                "  int k = tileRow * 16 + tileCol;\n" +
                "  int j = localY < 16 ? localY : (localY - 16);\n" +
                "  vec2 place = vec2(float(i), float(k));\n" +
                "  vec2 center = uSlCenter.xy;\n" +
                "  vec2 offset = place - center + vec2(64.0);\n" +
                "  vec2 cell = center + (offset - floor(offset / 128.0) * 128.0) - vec2(64.0);\n" +
                "  float yT = (float(j) + 0.5) / 16.0;\n" +
                "  float y = yT * yT * 400.0;\n" +
                "  vec2 from = (cell + 0.5) * 8.0;\n" +
                "  if (slCellHeight(uHeights, from) > y) {\n" +
                "    vec2 open = from; float found = 0.0;\n" +
                // Order matches reference: outer [CELL*0.6, CELL*1.2], inner [[1,0],[-1,0],[0,1],[0,-1]].
                "    for (int di = 0; di < 2; di++) {\n" +
                "      float dist = (di == 0) ? (8.0 * 0.6) : (8.0 * 1.2);\n" +
                "      for (int dir = 0; dir < 4; dir++) {\n" +
                "        vec2 dv = (dir == 0) ? vec2(1.0, 0.0) : ((dir == 1) ? vec2(-1.0, 0.0) : ((dir == 2) ? vec2(0.0, 1.0) : vec2(0.0, -1.0)));\n" +
                "        vec2 beside = from + dv * dist;\n" +
                "        if (found == 0.0 && slCellHeight(uHeights, beside) <= y) { open = beside; found = 1.0; }\n" +
                "      }\n" +
                "    }\n" +
                "    from = open;\n" +
                "  }\n" +
                "  vec3 origin = vec3(from.x, y, from.y);\n" +
                "  vec3 sun = uSlSun.xyz;\n" +
                "  vec4 sky = vec4(0.0); vec4 bounce = vec4(0.0);\n" +
                "  const float wMul = 0.08333333333333333;\n" + // 4*PI/RAYS/PI with RAYS=48
                "  for (int ray = 0; ray < 48; ray++) {\n" +
                "    float up = 1.0 - (float(ray) + 0.5) * (2.0 / 48.0);\n" +
                "    float angle = float(ray) * 2.399963;\n" +
                "    float across = sqrt(max(1.0 - up * up, 0.0));\n" +
                "    vec3 direction = vec3(cos(angle) * across, up, sin(angle) * across);\n" +
                "    vec4 weight = vec4(direction * 0.5, 0.25) * wMul;\n" +
                "    float dist = 5.0; float last = 0.0; float light = -1.0;\n" +
                "    for (int st = 0; st < 14; st++) {\n" +
                "      vec3 p = origin + direction * dist;\n" +
                "      if (p.y < 0.0) {\n" +
                "        vec3 ground = origin + direction * (origin.y / (-direction.y));\n" +
                "        light = nycSmoothDown(3.0, 0.0, slCellHeight(uShade, ground.xz)) * sun.y;\n" +
                "        break;\n" +
                "      }\n" +
                "      float height = slCellHeight(uHeights, p.xz);\n" +
                "      if (height > p.y) {\n" +
                "        vec3 before = origin + direction * last;\n" +
                "        bool isRoof = before.y > height;\n" +
                "        vec2 dxz = direction.xz; float dxzLen = length(dxz);\n" +
                "        float wallDot = (dxzLen > 1e-8) ? max(dot(sun.xz, -(dxz / dxzLen)), 0.0) : 0.0;\n" +
                "        float facing = isRoof ? sun.y : wallDot;\n" +
                "        float at = isRoof ? height : p.y;\n" +
                "        float dark = slCellHeight(uShade, before.xz);\n" +
                "        light = smoothstep(dark - 2.0, dark + 2.0, at + 2.0) * facing;\n" +
                "        break;\n" +
                "      }\n" +
                "      if (p.y > 400.0 * 1.4) break;\n" +
                "      last = dist; dist *= 1.35;\n" +
                "    }\n" +
                "    if (light >= 0.0) bounce += weight * light;\n" +
                "    else if (up > 0.0) sky += weight;\n" +
                "    else bounce += weight * sun.y;\n" +
                "  }\n" +
                "  fragColor = (localY < 16) ? sky : bounce;\n" +
                "}\n";
        }
    }
}
