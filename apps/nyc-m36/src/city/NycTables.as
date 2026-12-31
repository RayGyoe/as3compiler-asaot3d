// NycTables -- runtime loader & GPU uploader for batch-35 shared tables
// (city height map R32F, 256^2 9-mip RGBA16F noise lattice, 256^2 9-mip LEAN water
// IFFT RGBA16F, 16x16 RG16F three DFG LUT, 16-slice IBL atlases).
//
// Uses Context3DNative.uploadTextureRegion (level-0 in-place upload, never
// destroys/recreates textures) and Context3DNative.setRenderTargets mipLevel for
// levels 1..8 via a small exact texelFetch copy pass. No engine rebuilds or mip
// auto-generation needed: reference custom mip chains are preserved exactly.
package city
{
    import flash.display3D.Context3D;
    import flash.display3D.Context3DMipFilter;
    import flash.display3D.Context3DTextureFilter;
    import flash.display3D.Context3DVertexBufferFormat;
    import flash.display3D.Context3DWrapMode;
    import flash.display3D.Context3DNative;
    import flash.display3D.IndexBuffer3D;
    import flash.display3D.NativeProgram3D;
    import flash.display3D.VertexBuffer3D;
    import flash.display3D.textures.Texture;
    import flash.events.Event;
    import flash.events.IOErrorEvent;
    import flash.net.URLLoader;
    import flash.net.URLLoaderDataFormat;
    import flash.net.URLRequest;
    import flash.utils.ByteArray;
    import flash.utils.Endian;

    public class NycTables
    {
        public var noiseTable:Texture;
        public var waterWave:Texture;
        public var heightMap:Texture;
        public var dfgLut:Texture;
        public var pmremSynth:Texture;
        public var pmremGolden:Texture;

        public var hmW:int = 0;
        public var hmH:int = 0;
        public var hmMinX:Number = 0;
        public var hmMinZ:Number = 0;
        public var hmCell:Number = 4;
        public var manifest:Object = null;

        // Raw uncompressed buffers kept only when keepRaw is true (probe CPU cross-checks).
        public var rawNoise:ByteArray;
        public var rawWater:ByteArray;
        public var rawHeight:ByteArray;
        public var rawDfg:ByteArray;
        public var rawSynth:ByteArray;

        private static const MIP_COPY_VS:String =
            "#version 300 es\n" +
            "layout(location=0) in vec2 aPos;\n" +
            "void main() { gl_Position = vec4(aPos, 0.0, 1.0); }\n";

        private static const MIP_COPY_FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "uniform sampler2D uSrc;\n" +
            "layout(location=0) out vec4 o0;\n" +
            "void main() { o0 = texelFetch(uSrc, ivec2(gl_FragCoord.xy), 0); }\n";

        public static function loadFromBase(c:Context3D, baseUrl:String, onReady:Function, onError:Function, keepRaw:Boolean = false):NycTables
        {
            var inst:NycTables = new NycTables();
            if (baseUrl.length == 0 || baseUrl.charAt(baseUrl.length - 1) != "/") baseUrl += "/";
            var rels:Array = [
                "tables/tables-manifest.json",
                "tables/heightmap.f32.z",
                "tables/noise-table.rgba16f.mips.z",
                "tables/water-wave.rgba16f.mips.z",
                "tables/dfg-lut.rg16f.z",
                "tables/pmrem-synth.rgba16f.z",
                "env/ibl-golden.rgba16f.z"
            ];
            var textFlags:Array = [true, false, false, false, false, false, false];
            var payloads:Array = new Array(rels.length);
            var state:Array = [0, false]; // [doneCount, failed]

            function fail(msg:String):void
            {
                if (state[1]) return;
                state[1] = true;
                if (onError != null) onError(new Error(msg));
            }

            function onOne(idx:int, label:String, payload:Object):void
            {
                if (state[1]) return;
                payloads[idx] = payload;
                state[0] = int(state[0]) + 1;
                if (int(state[0]) == rels.length && !state[1])
                {
                    try
                    {
                        inst._adoptAndUpload(c, payloads, keepRaw);
                        if (onReady != null) onReady(inst);
                    }
                    catch (err2:Error)
                    {
                        fail("NycTables upload failed: " + err2.message);
                    }
                }
            }

            for (var i:int = 0; i < rels.length; i++)
            {
                fetchOne(i, baseUrl + rels[i], Boolean(textFlags[i]), rels[i], onOne, fail);
            }
            return inst;
        }

        // Each request owns its own helper method scope, so listeners never share loop vars.
        private static function fetchOne(idx:int, url:String, isText:Boolean, label:String, onOne:Function, onFail:Function):void
        {
            var loader:URLLoader = new URLLoader();
            loader.dataFormat = isText ? URLLoaderDataFormat.TEXT : URLLoaderDataFormat.BINARY;
            loader.addEventListener(Event.COMPLETE, function(e:Event):void
            {
                try
                {
                    if (isText)
                    {
                        onOne(idx, label, JSON.parse(String(e.target.data)));
                    }
                    else
                    {
                        var ba:ByteArray = e.target.data as ByteArray;
                        ba.position = 0;
                        ba.uncompress();
                        ba.endian = Endian.LITTLE_ENDIAN;
                        ba.position = 0;
                        onOne(idx, label, ba);
                    }
                }
                catch (err:Error)
                {
                    onFail("NycTables decode failed for " + label + ": " + err.message);
                }
            });
            loader.addEventListener(IOErrorEvent.IO_ERROR, function(ev:IOErrorEvent):void
            {
                onFail("NycTables IO error loading " + label + " from " + url);
            });
            loader.load(new URLRequest(url));
        }

        private function _adoptAndUpload(c:Context3D, payloads:Array, keepRaw:Boolean):void
        {
            manifest = payloads[0];
            var c3n:Context3DNative = Context3DNative.fromContext(c);
            var files:Array = manifest.files as Array;
            var byName:Object = {};
            for (var i:int = 0; i < files.length; i++) byName[files[i].name] = files[i];

            var hmMeta:Object = byName["heightmapF32"];
            hmW = int(hmMeta.w); hmH = int(hmMeta.h);
            hmMinX = Number(hmMeta.minX); hmMinZ = Number(hmMeta.minZ); hmCell = Number(hmMeta.cell);

            heightMap = c3n.createTexture(hmW, hmH, "r32f", false, false);
            var hmBytes:ByteArray = payloads[1] as ByteArray;
            if (hmBytes.length != hmW * hmH * 4) throw new Error("heightmap byte length " + hmBytes.length + " != " + (hmW * hmH * 4));
            c3n.uploadTextureRegion(heightMap, 0, 0, hmW, hmH, hmBytes, 0);

            var noiseMeta:Object = byName["noiseTableRGBA16FMips"];
            noiseTable = c3n.createTexture(256, 256, "rgbaHalfFloat", true, true);
            uploadMipChain(c, c3n, noiseTable, payloads[2] as ByteArray, noiseMeta.mipLevels as Array);

            waterWave = c3n.createTexture(256, 256, "rgbaHalfFloat", true, true);
            uploadMipChain(c, c3n, waterWave, payloads[3] as ByteArray, byName["waterWaveRGBA16FMips"].mipLevels as Array);

            dfgLut = c3n.createTexture(16, 16, "rg16f", false, false);
            var dfgBytes:ByteArray = payloads[4] as ByteArray;
            if (dfgBytes.length != 16 * 16 * 4) throw new Error("dfgLut byte length " + dfgBytes.length + " != 1024");
            c3n.uploadTextureRegion(dfgLut, 0, 0, 16, 16, dfgBytes, 0);

            pmremSynth = c3n.createTexture(1024, 512, "rgbaHalfFloat", false, false);
            var synthBytes:ByteArray = payloads[5] as ByteArray;
            if (synthBytes.length != 1024 * 512 * 8) throw new Error("synth pmrem byte length mismatch");
            c3n.uploadTextureRegion(pmremSynth, 0, 0, 1024, 512, synthBytes, 0);

            pmremGolden = c3n.createTexture(1024, 512, "rgbaHalfFloat", false, false);
            var goldBytes:ByteArray = payloads[6] as ByteArray;
            if (goldBytes.length != 1024 * 512 * 8) throw new Error("golden pmrem byte length mismatch");
            c3n.uploadTextureRegion(pmremGolden, 0, 0, 1024, 512, goldBytes, 0);

            c3n.setBackBuffer();
            if (keepRaw)
            {
                rawHeight = hmBytes;
                rawNoise = payloads[2] as ByteArray;
                rawWater = payloads[3] as ByteArray;
                rawDfg = dfgBytes;
                rawSynth = synthBytes;
            }
        }

        // Upload all custom mip levels into target (mipmapped texture of base size).
        // Level 0 goes straight into target; levels >= 1 go through a level-0 staging
        // texture and an exact texelFetch quad into target's subresource `lv`.
        public static function uploadMipChain(c:Context3D, c3n:Context3DNative, target:Texture, unpacked:ByteArray, mipLevels:Array):void
        {
            var m0:Object = mipLevels[0];
            var w0:int = int(m0.w);
            var staging:Texture = c3n.createTexture(w0, w0, "rgbaHalfFloat", false, false);
            var pCopy:NativeProgram3D = c3n.uploadProgram(MIP_COPY_VS, MIP_COPY_FS);
            if (!pCopy.ok) throw new Error("mip copy program failed to compile: " + pCopy.infoLog);
            var vb:VertexBuffer3D = c.createVertexBuffer(3, 2);
            vb.uploadFromVector(Vector.<Number>([-1, -1, 3, -1, -1, 3]), 0, 3);
            var ib:IndexBuffer3D = c.createIndexBuffer(3);
            ib.uploadFromVector(Vector.<uint>([0, 1, 2]), 0, 3);

            for (var lv:int = 0; lv < mipLevels.length; lv++)
            {
                var m:Object = mipLevels[lv];
                var lw:int = int(m.w), lh:int = int(m.h);
                var boff:uint = uint(m.byteOffset);
                if (lv == 0)
                {
                    c3n.uploadTextureRegion(target, 0, 0, lw, lh, unpacked, boff);
                }
                else
                {
                    c3n.uploadTextureRegion(staging, 0, 0, lw, lh, unpacked, boff);
                    c3n.setRenderTargets([target], null, lv);
                    c.clear(0, 0, 0, 1);
                    c.setVertexBufferAt(0, vb, 0, Context3DVertexBufferFormat.FLOAT_2);
                    c3n.useProgram(pCopy);
                    c3n.bindTexture(pCopy, "uSrc", staging);
                    for (var u:int = 0; u < 8; u++)
                    {
                        c3n.setSamplerStateAtStage(1, u, Context3DWrapMode.CLAMP, Context3DTextureFilter.NEAREST, Context3DMipFilter.MIPNEAREST);
                    }
                    c3n.drawTriangles(pCopy, ib, 0, 1);
                }
            }
            c3n.setBackBuffer();
        }
    }
}
