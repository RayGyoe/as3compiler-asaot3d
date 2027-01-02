// NycGroundTex -- batch 43 runtime loader & GPU uploader for the offline-baked
// ground / storefront / signage texture pack b43-ground-storefront.binz.
//
// Format (zlib deflate, then all headers followed by all pixel bytes):
//   "B43TEX1\0" (8 bytes), u32 itemCount (little-endian), then per item:
//   u32 nameLen, utf8 name, u32 w, u32 h, u32 mipCount, and per mip (w, h, byteLen).
// Pixel bytes are RGBA8 rows starting at v = 0.
//
// Cross-backend byte order for Context3DNative.uploadTextureRegion (format id 0):
//   * D3D12 texture is DXGI_FORMAT_B8G8R8A8_UNORM  -> CPU bytes must be B,G,R,A.
//   * WebGL2 texture is GL_RGBA8 via GL_RGBA upload -> CPU bytes must be R,G,B,A.
// So native swaps R<->B once over the pixel payload (word-wise uint swap, aligned
// or not ByteArray handles unaligned position), web uploads the raw RGBA bytes.
// Level 0 goes straight into the target; levels >= 1 use NycTables' exact
// texelFetch staging copy (target created with renderable: true for mip RTVs).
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
    import flash.filesystem.File;
    import flash.net.URLLoader;
    import flash.net.URLLoaderDataFormat;
    import flash.net.URLRequest;
    import flash.utils.ByteArray;
    import flash.utils.Endian;
    import flash.system.System;

    import asaot.three.materials.ShaderMaterial;

    public class NycGroundTex
    {
        public static var ready:Boolean = false;

        private static var _started:Boolean = false;
        private static var _tex:Object = {};
        private static var _slots:Array = [];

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

        public static function getTex(name:String):Texture
        {
            return _tex[name] as Texture;
        }

        private static function slot(m:ShaderMaterial, uniformName:String, texName:String):void
        {
            if (m == null) return;
            _slots.push({ m: m, u: uniformName, t: texName });
        }

        private static function bindSlots(fallbackTex:Texture):void
        {
            var used:Object = {};
            for (var i:int = 0; i < _slots.length; i++) {
                var s:Object = _slots[i];
                var m:ShaderMaterial = s.m as ShaderMaterial;
                var u:String = String(s.u);
                var t:Texture = _tex[String(s.t)] as Texture;
                if (t == null) t = fallbackTex;
                m.setUniformValue(u, t);
                used[String(s.t)] = true;
            }
        }

        public static function load(c:Context3D, onReady:Function = null, onError:Function = null):void
        {
            if (_started) return;
            _started = true;
            _slots = [];

            // Ensure every consumer material template exists so its sampler
            // uniform boxes are registered before first draw.
            slot(NycFacadeMaterials.groundRoadMaterial(), "uAsphalt", "asphalt");
            slot(NycFacadeMaterials.groundSidewalkMaterial(), "uConcrete", "concrete");
            slot(NycFacadeMaterials.groundSidewalkMaterial(), "uCrack", "crack");
            slot(NycFacadeMaterials.groundParkMaterial(), "uParkA", "parkA");
            slot(NycFacadeMaterials.groundParkMaterial(), "uParkB", "parkB");
            slot(NycFacadeMaterials.storefrontMaterial(), "uShopLabel", "shopLabel");
            slot(NycFacadeMaterials.storefrontMaterial(), "uShopAtlas", "shopAtlas");
            slot(NycFacadeMaterials.awningMaterial(), "uShopLabel", "shopLabel");
            slot(NycFacadeMaterials.bladeMaterial(), "uBladeAtlas", "bladeAtlas");
            slot(NycFacadeMaterials.billboardLedMaterial(), "uAdSheet", "adSheet");

            var c3n:Context3DNative = Context3DNative.fromContext(c);
            var fb:Texture = c3n.createTexture(4, 4, "bgra", false, false);
            var fbData:ByteArray = new ByteArray();
            for (var k:int = 0; k < 64; k++) {
                fbData.writeByte(128); fbData.writeByte(128); fbData.writeByte(128); fbData.writeByte(255);
            }
            fbData.position = 0;
            c3n.uploadTextureRegion(fb, 0, 0, 4, 4, fbData, 0);
            c3n.setBackBuffer();
            bindSlots(fb);

            var isWeb:Boolean = c.driverInfo != null && c.driverInfo.toLowerCase().indexOf("webgl") >= 0;
            var url:String = isWeb ? "./assets/nyc/v2/tex/b43-ground-storefront.binz"
                : ("file:///" + File.applicationDirectory.resolvePath("assets/nyc/v2/tex/b43-ground-storefront.binz").nativePath.replace(/\\/g, "/"));
            var loader:URLLoader = new URLLoader();
            loader.dataFormat = URLLoaderDataFormat.BINARY;
            loader.addEventListener(Event.COMPLETE, function(e:Event):void {
                try {
                    var ba:ByteArray = e.target.data as ByteArray;
                    ba.position = 0;
                    ba.uncompress();
                    ba.endian = Endian.LITTLE_ENDIAN;
                    ba.position = 0;
                    uploadAll(c, c3n, ba, isWeb);
                    ba.clear();
                    System.gc();
                    ready = true;
                    trace("[NycGroundTex] uploaded 9 b43 textures (mips 1..N via staging copy)");
                    if (onReady != null) onReady();
                } catch (err:Error) {
                    trace("[NycGroundTex] decode/upload FAILED: " + err.message);
                    if (onError != null) onError(err);
                }
            });
            loader.addEventListener(IOErrorEvent.IO_ERROR, function(ev:IOErrorEvent):void {
                trace("[NycGroundTex] IO error loading " + url);
                if (onError != null) onError(new Error("NycGroundTex IO error: " + url));
            });
            loader.load(new URLRequest(url));
        }

        private static function uploadAll(c:Context3D, c3n:Context3DNative, ba:ByteArray, isWeb:Boolean):void
        {
            var magic:String = ba.readUTFBytes(8);
            if (magic.charAt(0) != "B" || magic.charAt(6) != "1") {
                throw new Error("b43 texture pack magic mismatch: " + magic);
            }
            var count:int = ba.readUnsignedInt();
            var items:Array = [];
            var totalDataBytes:uint = 0;
            var globalRel:uint = 0;
            for (var i:int = 0; i < count; i++) {
                var nl:int = ba.readUnsignedInt();
                var nm:String = ba.readUTFBytes(nl);
                var w:int = ba.readUnsignedInt();
                var h:int = ba.readUnsignedInt();
                var mc:int = ba.readUnsignedInt();
                var levels:Array = [];
                var sumLen:uint = 0;
                for (var m:int = 0; m < mc; m++) {
                    var mw:int = ba.readUnsignedInt();
                    var mh:int = ba.readUnsignedInt();
                    var bl:uint = ba.readUnsignedInt();
                    levels.push({ w: mw, h: mh, len: bl, rel: globalRel });
                    sumLen += bl;
                    globalRel += bl;
                }
                totalDataBytes += sumLen;
                items.push({ name: nm, w: w, h: h, levels: levels });
            }
            var dataStart:int = ba.position;
            if (uint(ba.length - dataStart) < totalDataBytes) {
                throw new Error("b43 texture pack pixel payload truncated: avail=" + (ba.length - dataStart) + " need=" + totalDataBytes);
            }

            // Build upload source buffer with offsets relative to pixel start.
            var srcBa:ByteArray = ba;
            var basePos:int = dataStart;
            if (!isWeb) {
                // Swap R<->B in place inside the decompressed pack ByteArray so
                // we never allocate a second ~96 MB GCT_BYTES heap buffer.
                var words:int = int(totalDataBytes / 4);
                for (var wi:int = 0; wi < words; wi++) {
                    var pos:int = dataStart + wi * 4;
                    ba.position = pos;
                    var px:uint = ba.readUnsignedInt();
                    var sw:uint = (px & 0xff000000) | ((px & 0x000000ff) << 16) | (px & 0x00ff00) | ((px >>> 16) & 0x000000ff);
                    ba.position = pos;
                    ba.writeUnsignedInt(sw);
                }
            }

            var pCopy:NativeProgram3D = c3n.uploadProgram(MIP_COPY_VS, MIP_COPY_FS);
            if (!pCopy.ok) throw new Error("b43 mip copy program failed: " + pCopy.infoLog);
            var vb:VertexBuffer3D = c.createVertexBuffer(3, 2);
            vb.uploadFromVector(Vector.<Number>([-1, -1, 3, -1, -1, 3]), 0, 3);
            var ib:IndexBuffer3D = c.createIndexBuffer(3);
            ib.uploadFromVector(Vector.<uint>([0, 1, 2]), 0, 3);

            for (var it:int = 0; it < items.length; it++) {
                var item:Object = items[it];
                var iw:int = int(item.w), ih:int = int(item.h);
                var mlist:Array = item.levels as Array;
                var mc2:int = mlist.length;
                var target:Texture = c3n.createTexture(iw, ih, "bgra", mc2 > 1, mc2 > 1);
                var m0off:uint = uint(mlist[0].rel);
                c3n.uploadTextureRegion(target, 0, 0, iw, ih, srcBa, uint(basePos) + m0off);
                if (mc2 > 1) {
                    var staging:Texture = c3n.createTexture(iw, ih, "bgra", false, false);
                    for (var lv:int = 1; lv < mc2; lv++) {
                        var ml:Object = mlist[lv];
                        var lw:int = int(ml.w), lh:int = int(ml.h);
                        c3n.uploadTextureRegion(staging, 0, 0, lw, lh, srcBa, uint(basePos) + uint(ml.rel));
                        c3n.setRenderTargets([target], null, lv);
                        c.clear(0, 0, 0, 1);
                        c.setVertexBufferAt(0, vb, 0, Context3DVertexBufferFormat.FLOAT_2);
                        c3n.useProgram(pCopy);
                        c3n.bindTexture(pCopy, "uSrc", staging);
                        for (var u:int = 0; u < 8; u++) {
                            c3n.setSamplerStateAtStage(1, u, Context3DWrapMode.CLAMP, Context3DTextureFilter.NEAREST, Context3DMipFilter.MIPNEAREST);
                        }
                        c3n.drawTriangles(pCopy, ib, 0, 1);
                    }
                    c3n.setBackBuffer();
                    staging.dispose();
                }
                _tex[String(item.name)] = target;
            }
            c3n.setBackBuffer();
            c.setVertexBufferAt(0, null, 0, Context3DVertexBufferFormat.FLOAT_2);
            bindSlots(null);
        }
    }
}
