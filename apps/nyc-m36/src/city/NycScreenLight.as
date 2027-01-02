// NycScreenLight -- batch 39 Times Square screen irradiance volume.
// Port of slop-newyork@3c90d3d city-light.js createScreenLight / ScreenLightNode
// and main.js scheduling:
//   SCREEN_CELL = 4 m, w=64, h=20, d=124, 12 channels, SCREEN_GAIN = 4,
//   SCREEN_LIGHT_PARTS = 4, slices per part = ceil(d/4) = 31.
// Offline assets baked from the reference bake (batch 33 + batch 39):
//   light/screen-cast.rgba16f.z: 768x2480 RGBA16F, texel (x + c*w, y + z*h) =
//     (dirX, dirY, dirZ, mean) moment for channel c (light/screen-cast mapping in
//     v2/baked-manifest.json).
//   light/channel-light.r32f.z: 900 rows x 12 channels x RGB linear float, row k
//     sampled at t=(k+1)*0.5 s of the reference channelLight(i) ad cycle (period
//     450 s), evaluated through the real WebGPU billboard atlas mip 9.
// Runtime sums light_channel * channelRadiance_c per RGB component group c into a
// 192x2480 RGBA16F atlas (group c occupies X in [64c, 64c+64), row = z*20 + y).
// Fragment indices come directly from stored texture UV, so each part's quad
// updates exactly rows [p*620, (p+1)*620) of the 192x2480 volume.
package city
{
    import flash.display3D.Context3D;
    import flash.display3D.Context3DNative;
    import flash.display3D.textures.Texture;
    import flash.events.Event;
    import flash.events.IOErrorEvent;
    import flash.net.URLLoader;
    import flash.net.URLLoaderDataFormat;
    import flash.net.URLRequest;
    import flash.utils.ByteArray;
    import flash.utils.Endian;

    import asaot.three.NativeShaderRenderer;
    import asaot.three.core.BufferAttribute;
    import asaot.three.core.BufferGeometry;
    import asaot.three.materials.Material;
    import asaot.three.materials.ShaderMaterial;
    import asaot.three.objects.Mesh;

    public class NycScreenLight
    {
        public static const SCREEN_GAIN:Number = 4.0;
        public static const PARTS:int = 4;
        public static const PART_ROWS:int = 620; // 31 slices * 20 cells

        public var ready:Boolean = false;
        public var failed:String = null;
        public var castTex:Texture = null;
        public var volTex:Texture = null; // 192x2480 RGBA16F: 3 RGB moment groups across X
        public var part:int = 0;
        public var updateCount:int = 0;

        public var minX:Number = -716.6699829101562;
        public var minY:Number = 0.0;
        public var minZ:Number = -449.9441909790039;
        public var sizeX:Number = 256.0;
        public var sizeY:Number = 80.0;
        public var sizeZ:Number = 496.0;
        public var period:Number = 450.0;
        public var dt:Number = 0.5;
        public var samples:int = 900;
        public var channels:int = 12;

        private var _nr:NativeShaderRenderer = null;
        private var _c:Context3D = null;
        private var _n:Context3DNative = null;
        private var _fsMesh:Mesh = null;
        private var _scrMat:ShaderMaterial = null;
        private var _chFloats:Vector.<Number> = null;
        private var _castBa:ByteArray = null;
        private var _partsLoaded:int = 0;
        private var _initializedFill:Boolean = false;
        private var _radArrays:Array = null; // 12 Arrays of 4 numbers

        public static function addUniformSlots(u:Object):void
        {
            if (u["uScreenParams"] == null) u["uScreenParams"] = { value: [0, SCREEN_GAIN, 0, 0] };
            if (u["uScreenVol"] == null) u["uScreenVol"] = { value: null };
        }

        public static function addSamplerSlots(s:Object):void
        {
            s["uScreenVol"] = "clamp/nearest/none";
        }

        public function NycScreenLight(renderer:NativeShaderRenderer, context:Context3D)
        {
            _nr = renderer;
            _c = context;
            _n = renderer.context3DNative as Context3DNative;
            _radArrays = [];
            for (var i:int = 0; i < 12; i++) _radArrays.push([0, 0, 0, 0]);

            var g:BufferGeometry = new BufferGeometry();
            var pos:Vector.<Number> = new Vector.<Number>();
            pos.push(-1, 3, 0, -1, -1, 0, 3, -1, 0);
            g.setAttribute("position", new BufferAttribute(pos, 3));
            var idx:Vector.<Number> = new Vector.<Number>();
            idx.push(0, 1, 2);
            g.setIndex(new BufferAttribute(idx, 1));
            _fsMesh = new Mesh(g, null);
            _fsMesh.frustumCulled = false;

            volTex = _n.createTexture(192, 2480, "rgbaHalfFloat", true, false);

            _scrMat = new ShaderMaterial();
            _scrMat.name = "NycScreenLightSum";
            _scrMat.vertexShader = SCR_VS;
            _scrMat.fragmentShader = buildScrFs();
            var u:Object = { uSlabRect: { value: [0, 0, 1, 0.25] }, uScreenCast: { value: null } };
            for (var c:int = 0; c < 12; c++) u["uRad" + c] = { value: [0, 0, 0, 0] };
            _scrMat.uniforms = u;
            _scrMat.samplers = { uScreenCast: "clamp/nearest/none" };
            _scrMat.lights = false;
            _scrMat.transparent = false;
            _scrMat.depthTest = false;
            _scrMat.depthWrite = false;
            _scrMat.side = Material.DoubleSide;
        }

        // baseV2Url points to .../assets/nyc/v2/ (with trailing slash).
        private var _cbReady:Function = null;
        private var _cbFail:Function = null;
        private var _ldMan:Object = null;
        private var _ldChJson:Object = null;
        private var _ldChBytes:ByteArray = null;
        private var _ldCastBytes:ByteArray = null;

        // baseV2Url points to .../assets/nyc/v2/ (with trailing slash).
        public function loadFromBase(baseV2Url:String, onReady:Function = null, onFail:Function = null):void
        {
            if (ready) { if (onReady != null) onReady(this); return; }
            if (baseV2Url.length > 0 && baseV2Url.charAt(baseV2Url.length - 1) != "/") baseV2Url += "/";
            _cbReady = onReady; _cbFail = onFail;
            _partsLoaded = 0;
            _ldMan = null; _ldChJson = null; _ldChBytes = null; _ldCastBytes = null;
            fetchUrl(baseV2Url + "baked-manifest.json", true, 0);
            fetchUrl(baseV2Url + "light/channel-light.json", true, 1);
            fetchUrl(baseV2Url + "light/channel-light.r32f.z", false, 2);
            fetchUrl(baseV2Url + "light/screen-cast.rgba16f.z", false, 3);
        }

        private function fetchUrl(url:String, isText:Boolean, kind:int):void
        {
            var self:NycScreenLight = this;
            var loader:URLLoader = new URLLoader();
            loader.dataFormat = isText ? URLLoaderDataFormat.TEXT : URLLoaderDataFormat.BINARY;
            loader.addEventListener(Event.COMPLETE, function(e:Event):void
            {
                try
                {
                    if (isText)
                    {
                        var obj:Object = JSON.parse(String(e.target.data));
                        if (kind == 0) self._ldMan = obj; else self._ldChJson = obj;
                    }
                    else
                    {
                        var ba:ByteArray = e.target.data as ByteArray;
                        if (kind == 2) self._ldChBytes = ba; else self._ldCastBytes = ba;
                    }
                    self.onFetchPartDone();
                }
                catch (err:Error)
                {
                    self.failLoad("NycScreenLight parse error for " + url + ": " + err.message);
                }
            });
            loader.addEventListener(IOErrorEvent.IO_ERROR, function(ev:IOErrorEvent):void
            {
                self.failLoad("NycScreenLight IO error loading " + url);
            });
            loader.load(new URLRequest(url));
        }

        private function failLoad(msg:String):void
        {
            if (failed != null) return;
            failed = msg;
            if (_cbFail != null) _cbFail(msg);
        }

        private function onFetchPartDone():void
        {
            if (ready || failed != null) return;
            _partsLoaded++;
            if (_partsLoaded < 4) return;
            try
            {
                if (_ldMan != null && _ldMan.screenCast != null)
                {
                    var sc:Object = _ldMan.screenCast;
                    if (sc.min != null && sc.min.length >= 3) { minX = Number(sc.min[0]); minY = Number(sc.min[1]); minZ = Number(sc.min[2]); }
                    if (sc.size != null && sc.size.length >= 3) { sizeX = Number(sc.size[0]); sizeY = Number(sc.size[1]); sizeZ = Number(sc.size[2]); }
                }
                if (_ldChJson != null)
                {
                    if (_ldChJson.period != null) period = Number(_ldChJson.period);
                    if (_ldChJson.dt != null) dt = Number(_ldChJson.dt);
                    if (_ldChJson.samples != null) samples = int(_ldChJson.samples);
                    if (_ldChJson.channels != null) channels = int(_ldChJson.channels);
                }
                _ldChBytes.position = 0;
                _ldChBytes.uncompress();
                _ldChBytes.endian = Endian.LITTLE_ENDIAN;
                _ldChBytes.position = 0;
                _chFloats = new Vector.<Number>();
                var total:int = samples * channels * 3;
                for (var f:int = 0; f < total; f++) _chFloats.push(_ldChBytes.readFloat());

                _ldCastBytes.position = 0;
                _ldCastBytes.uncompress();
                _ldCastBytes.endian = Endian.LITTLE_ENDIAN;
                _ldCastBytes.position = 0;
                _castBa = _ldCastBytes;
                if (_n != null && castTex == null)
                    castTex = _n.createTexture(768, 2480, "rgbaHalfFloat", false, false);
                if (_n == null || castTex == null) throw new Error("screen-cast castTex allocation failed");
                _n.uploadTextureRegion(castTex, 0, 0, 768, 2480, _castBa, 0);
                _castBa = null;
                _ldChBytes = null; _ldCastBytes = null;
                ready = true;
                if (_cbReady != null) _cbReady(this);
            }
            catch (err:Error)
            {
                failLoad("NycScreenLight decode failed: " + err.message);
            }
        }

        // Advances channel colors at timeSec and refreshes screen volume parts:
        // first call traces all 4 parts (main.js:188 update(renderer, SCREEN_LIGHT_PARTS)),
        // then 1 part per call cycling (part+1)%PARTS (city-light.js screenLight.update).
        public function update(timeSec:Number, enabledFlag:Boolean):void
        {
            if (!ready || volTex == null || castTex == null) return;
            var u:Object = _scrMat.uniforms;
            if (enabledFlag)
            {
                var tMod:Number = timeSec - Math.floor(timeSec / period) * period;
                if (tMod < 0) tMod += period;
                var uRow:Number = (tMod - dt) / dt;
                var kBase:int = int(Math.floor(uRow));
                var frac:Number = uRow - Number(kBase);
                var k0:int = ((kBase % samples) + samples) % samples;
                var k1:int = (k0 + 1) % samples;
                var stride:int = channels * 3;
                for (var c:int = 0; c < channels && c < 12; c++)
                {
                    var r0:Number = _chFloats[k0 * stride + c * 3];
                    var g0:Number = _chFloats[k0 * stride + c * 3 + 1];
                    var b0:Number = _chFloats[k0 * stride + c * 3 + 2];
                    var r1:Number = _chFloats[k1 * stride + c * 3];
                    var g1:Number = _chFloats[k1 * stride + c * 3 + 1];
                    var b1:Number = _chFloats[k1 * stride + c * 3 + 2];
                    var arr:Array = _radArrays[c] as Array;
                    arr[0] = r0 * (1.0 - frac) + r1 * frac;
                    arr[1] = g0 * (1.0 - frac) + g1 * frac;
                    arr[2] = b0 * (1.0 - frac) + b1 * frac;
                    arr[3] = 0;
                    u["uRad" + c]["value"] = arr;
                }

                _c.setDepthTest(false, "always");
                _c.setBlendFactors("one", "zero");
                _c.setCulling("none");
                u["uScreenCast"]["value"] = castTex;
                _n.setRenderTargets([volTex], null, 0);

                if (!_initializedFill)
                {
                    for (var p:int = 0; p < PARTS; p++)
                    {
                        part = (part + 1) % PARTS;
                        tracePart(u, part);
                    }
                    _initializedFill = true;
                }
                else
                {
                    part = (part + 1) % PARTS;
                    tracePart(u, part);
                }
            }

            _volEnabled = (enabledFlag && ready) ? 1 : 0;
        }

        private var _volEnabled:Number = 0;

        private function tracePart(u:Object, partIdx:int):void
        {
            var arr:Array = u["uSlabRect"]["value"] as Array;
            arr[0] = 0; arr[1] = Number(partIdx * PART_ROWS) / 2480.0;
            arr[2] = 1; arr[3] = Number(PART_ROWS) / 2480.0;
            _nr.drawNative(_fsMesh, _scrMat);
            updateCount++;
        }

        public function fillLightUniforms(u:Object):void
        {
            if (u["uScreenParams"] == null) return;
            var arr:Array = u["uScreenParams"]["value"] as Array;
            if (arr == null || arr.length != 4) { arr = [0, SCREEN_GAIN, 0, 0]; u["uScreenParams"]["value"] = arr; }
            arr[0] = _volEnabled;
            arr[1] = SCREEN_GAIN;
            arr[2] = 0; arr[3] = 0;
        }

        // Light-side snippet: `uScreenMin` and `uScreenSize` bound by fillScreenVolumeUniforms.
        public static const LIGHT_SCREEN_GLSL:String =
            "uniform sampler2D uScreenVol;\n" +
            "uniform vec4 uScreenParams;\n" +
            "uniform vec4 uScreenMin;\n" +     // xyz = min corner (m), w = d (124 slices)
            "uniform vec4 uScreenSize;\n" +    // xyz = volume size (m), w = channels (12)
            "vec4 scVolFetch(int ix, int iy, int iz, int g) {\n" +
            "  ix = clamp(ix, 0, 63); iy = clamp(iy, 0, 19); iz = clamp(iz, 0, 123);\n" +
            "  return texelFetch(uScreenVol, ivec2(g * 64 + ix, iz * 20 + iy), 0);\n" +
            "}\n" +
            "vec4 scGroupTrilinear(int g, float fx, float fy, float fz) {\n" +
            "  fx = clamp(fx, 0.0, 63.0); fy = clamp(fy, 0.0, 19.0); fz = clamp(fz, 0.0, 123.0);\n" +
            "  float x0 = floor(fx); float y0 = floor(fy); float z0 = floor(fz);\n" +
            "  float tx = fx - x0; float ty = fy - y0; float tz = fz - z0;\n" +
            "  int ix = int(x0); int iy = int(y0); int iz = int(z0);\n" +
            "  vec4 c00 = mix(scVolFetch(ix, iy, iz, g), scVolFetch(ix + 1, iy, iz, g), tx);\n" +
            "  vec4 c01 = mix(scVolFetch(ix, iy, iz + 1, g), scVolFetch(ix + 1, iy, iz + 1, g), tx);\n" +
            "  vec4 c10 = mix(scVolFetch(ix, iy + 1, iz, g), scVolFetch(ix + 1, iy + 1, iz, g), tx);\n" +
            "  vec4 c11 = mix(scVolFetch(ix, iy + 1, iz + 1, g), scVolFetch(ix + 1, iy + 1, iz + 1, g), tx);\n" +
            "  return mix(mix(c00, c10, ty), mix(c01, c11, ty), tz);\n" +
            "}\n" +
            "vec3 nycScreenIrradiance(vec3 wp, vec3 nrm) {\n" +
            "  vec3 uvw = (wp + nrm * (4.0 * 0.6) - uScreenMin.xyz) / uScreenSize.xyz;\n" +
            "  float d = uScreenMin.w;\n" +
            "  float edge = nycSmoothDown(0.5, 0.42, max(abs(uvw.x - 0.5), abs(uvw.z - 0.5))) * nycSmoothDown(1.0, 0.85, uvw.y);\n" +
            "  float slice = clamp(uvw.z * d, 0.5, d - 0.5);\n" +
            "  float fx = uvw.x * 64.0 - 0.5;\n" +
            "  float fy = uvw.y * 20.0 - 0.5;\n" +
            "  float fz = slice - 0.5;\n" +
            "  vec4 n4 = vec4(nrm, 1.0);\n" +
            "  float r = max(dot(scGroupTrilinear(0, fx, fy, fz), n4), 0.0);\n" +
            "  float gg = max(dot(scGroupTrilinear(1, fx, fy, fz), n4), 0.0);\n" +
            "  float b = max(dot(scGroupTrilinear(2, fx, fy, fz), n4), 0.0);\n" +
            "  return vec3(r, gg, b) * edge;\n" +
            "}\n";

        // Additional uniforms (uScreenMin/uScreenSize) must be added to lightMat uniform slots
        // by the caller via addVolumeMinSizeSlots.
        public static function addVolumeMinSizeSlots(u:Object):void
        {
            if (u["uScreenMin"] == null) u["uScreenMin"] = { value: [0, 0, 0, 124] };
            if (u["uScreenSize"] == null) u["uScreenSize"] = { value: [256, 80, 496, 12] };
        }

        public function fillVolumeMinSizeUniforms(u:Object):void
        {
            if (u["uScreenMin"] != null) setArr4(u, "uScreenMin", minX, minY, minZ, 124.0);
            if (u["uScreenSize"] != null) setArr4(u, "uScreenSize", sizeX, sizeY, sizeZ, 12.0);
        }

        private static function setArr4(u:Object, key:String, a:Number, b:Number, c:Number, d:Number):void
        {
            var arr:Array = u[key]["value"] as Array;
            if (arr == null || arr.length != 4) { u[key]["value"] = [a, b, c, d]; return; }
            arr[0] = a; arr[1] = b; arr[2] = c; arr[3] = d;
        }

        private static const SCR_VS:String =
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
            "  gl_Position = vec4(2.0 * uTex - 1.0, 1.0 - 2.0 * vTex, 0.0, 1.0);\n" +
            "}\n";

        private static function buildScrFs():String
        {
            var chans:String = "";
            for (var c:int = 0; c < 12; c++) chans += "uniform vec4 uRad" + c + ";\n";
            return "#version 300 es\nprecision highp float;\nprecision highp int;\n" +
                "in vec2 vTexUv;\n" +
                "layout(location = 0) out vec4 fragColor;\n" +
                "uniform sampler2D uScreenCast;\n" +
                chans +
                "vec4 radOf(int ch) {\n" +
                "  if (ch == 0) return uRad0; if (ch == 1) return uRad1; if (ch == 2) return uRad2;\n" +
                "  if (ch == 3) return uRad3; if (ch == 4) return uRad4; if (ch == 5) return uRad5;\n" +
                "  if (ch == 6) return uRad6; if (ch == 7) return uRad7; if (ch == 8) return uRad8;\n" +
                "  if (ch == 9) return uRad9; if (ch == 10) return uRad10; return uRad11;\n" +
                "}\n" +
                "void main() {\n" +
                "  ivec2 mx = ivec2(191, 2479);\n" +
                "  ivec2 coord = clamp(ivec2(floor(vTexUv * vec2(192.0, 2480.0))), ivec2(0), mx);\n" +
                "  int x = coord.x % 64;\n" +
                "  int g = coord.x / 64;\n" +
                "  int yc = coord.y % 20;\n" +
                "  int z = coord.y / 20;\n" +
                "  vec4 sum = vec4(0.0);\n" +
                "  for (int ch = 0; ch < 12; ch++) {\n" +
                "    vec4 lt = texelFetch(uScreenCast, ivec2(x + ch * 64, yc + z * 20), 0);\n" +
                "    vec4 rad = radOf(ch);\n" +
                "    float rc = (g == 0) ? rad.x : ((g == 1) ? rad.y : rad.z);\n" +
                "    sum += lt * rc;\n" +
                "  }\n" +
                "  fragColor = sum;\n" +
                "}\n";
        }
    }
}
