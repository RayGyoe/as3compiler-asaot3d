// NycTreeTex -- batch 45 texture pack loader for b45-tex.binz ("B45TEXZ1").
// Per-entry zlib blocks keep peak decompressed scratch memory to one atlas (<9 MB),
// never duplicating the whole 67 MB uncompressed pixel set in 32-bit native memory.
// Mip levels >= 1 go through the proven staging-RTT texel copy from NycB44Tex.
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

    public class NycTreeTex
    {
        public static var ready:Boolean = false;
        private static var _started:Boolean = false;
        private static var _tex:Object = {};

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

        public static function fallback():Texture
        {
            return _tex["__fb"] as Texture;
        }

        public static function bindInto(m:ShaderMaterial, uniformName:String, texName:String, samplerMode:String = "clamp/linear/miplinear"):void
        {
            if (m == null) return;
            if (m.uniforms == null) m.uniforms = {};
            if (m.samplers == null) m.samplers = {};
            var t:Texture = getTex(texName);
            if (t == null) t = fallback();
            m.uniforms[uniformName] = { value: t };
            m.samplers[uniformName] = samplerMode;
        }

        public static function load(c:Context3D, onReady:Function = null, onError:Function = null, baseUrl:String = ""):void
        {
            if (_started) {
                if (ready && onReady != null) onReady();
                return;
            }
            _started = true;
            _tex = {};
            var c3n:Context3DNative = Context3DNative.fromContext(c);
            var fb:Texture = c3n.createTexture(4, 4, "bgra", false, false);
            var fbData:ByteArray = new ByteArray();
            for (var k:int = 0; k < 64; k++) {
                fbData.writeByte(128); fbData.writeByte(128); fbData.writeByte(128); fbData.writeByte(255);
            }
            fbData.position = 0;
            c3n.uploadTextureRegion(fb, 0, 0, 4, 4, fbData, 0);
            _tex["__fb"] = fb;
            c3n.setBackBuffer();

            var isWeb:Boolean = c.driverInfo != null && c.driverInfo.toLowerCase().indexOf("webgl") >= 0;
            var base:String = baseUrl;
            if (base == "") {
                base = isWeb ? "./assets/nyc/v2/"
                    : ("file:///" + File.applicationDirectory.resolvePath("assets/nyc/v2").nativePath.replace(/\\/g, "/") + "/");
            }
            if (base.charAt(base.length - 1) != "/") base += "/";
            var url:String = base + "b45-tex.binz";
            var loader:URLLoader = new URLLoader();
            loader.dataFormat = URLLoaderDataFormat.BINARY;
            loader.addEventListener(Event.COMPLETE, function(e:Event):void {
                try {
                    var ba:ByteArray = e.target.data as ByteArray;
                    uploadPack(c, c3n, ba, isWeb);
                    ba.clear();
                    System.gc();
                    ready = true;
                    trace("[NycTreeTex] uploaded " + _countKeys() + " b45 tree textures with mip chains");
                    if (onReady != null) onReady();
                } catch (err:Error) {
                    trace("[NycTreeTex] decode/upload FAILED: " + err.message);
                    if (onError != null) onError(err);
                }
            });
            loader.addEventListener(IOErrorEvent.IO_ERROR, function(ev:IOErrorEvent):void {
                trace("[NycTreeTex] IO error loading " + url);
                if (onError != null) onError(new Error("NycTreeTex IO error: " + url));
            });
            loader.load(new URLRequest(url));
        }

        private static function _countKeys():int
        {
            var n:int = 0;
            for (var k:String in _tex) if (k != "__fb") n++;
            return n;
        }

        private static function uploadPack(c:Context3D, c3n:Context3DNative, packBa:ByteArray, isWeb:Boolean):void
        {
            packBa.endian = Endian.BIG_ENDIAN;
            packBa.position = 0;
            var magic:String = packBa.readUTFBytes(8);
            if (magic != "B45TEXZ1") throw new Error("B45TEXZ1 magic mismatch: " + magic);
            var count:int = int(packBa.readUnsignedInt());
            // Read headers of all compressed entries first (small fixed array).
            var items:Array = [];
            for (var i:int = 0; i < count; i++) {
                var nl:int = int(packBa.readUnsignedShort());
                var nm:String = packBa.readUTFBytes(nl);
                var w:int = int(packBa.readUnsignedInt()), h:int = int(packBa.readUnsignedInt());
                var mc:int = int(packBa.readUnsignedInt());
                var uncLen:uint = packBa.readUnsignedInt();
                var compLen:uint = packBa.readUnsignedInt();
                items.push({ name: nm, w: w, h: h, mc: mc, uncLen: uncLen, compLen: compLen, pos: packBa.position });
                packBa.position = packBa.position + int(compLen);
            }

            var pCopy:NativeProgram3D = c3n.uploadProgram(MIP_COPY_VS, MIP_COPY_FS);
            if (!pCopy.ok) throw new Error("b45 mip copy program failed: " + pCopy.infoLog);
            var vb:VertexBuffer3D = c.createVertexBuffer(3, 2);
            vb.uploadFromVector(Vector.<Number>([-1, -1, 3, -1, -1, 3]), 0, 3);
            var ib:IndexBuffer3D = c.createIndexBuffer(3);
            ib.uploadFromVector(Vector.<uint>([0, 1, 2]), 0, 3);

            for (var it:int = 0; it < items.length; it++) {
                var item:Object = items[it];
                var raw:ByteArray = new ByteArray();
                raw.endian = Endian.BIG_ENDIAN;
                packBa.position = int(item.pos);
                packBa.readBytes(raw, 0, int(item.compLen));
                raw.position = 0;
                raw.uncompress();
                raw.position = 0;
                raw.endian = Endian.BIG_ENDIAN;
                if (int(raw.length) != int(item.uncLen)) throw new Error("b45 tex entry length mismatch " + String(item.name));

                var levels:Array = [];
                var mc2:int = int(item.mc);
                for (var m:int = 0; m < mc2; m++) {
                    var lw:int = int(raw.readUnsignedInt()), lh:int = int(raw.readUnsignedInt());
                    var bl:uint = raw.readUnsignedInt();
                    levels.push({ w: lw, h: lh, len: bl, pos: raw.position });
                    raw.position = raw.position + int(bl);
                }
                if (!isWeb) {
                    for (var lm:int = 0; lm < mc2; lm++) {
                        var swL:Object = levels[lm];
                        swapRB(raw, int(swL.pos), int(swL.len));
                    }
                }
                var iw:int = int(item.w), ih:int = int(item.h);
                var target:Texture = c3n.createTexture(iw, ih, "bgra", mc2 > 1, mc2 > 1);
                var m0:Object = levels[0];
                c3n.uploadTextureRegion(target, 0, 0, iw, ih, raw, int(m0.pos));
                if (mc2 > 1) {
                    var staging:Texture = c3n.createTexture(iw, ih, "bgra", false, false);
                    for (var lv:int = 1; lv < mc2; lv++) {
                        var ml:Object = levels[lv];
                        c3n.uploadTextureRegion(staging, 0, 0, int(ml.w), int(ml.h), raw, int(ml.pos));
                        c3n.setRenderTargets([target], null, lv);
                        c.setScissorRectangle(null);
                        c.setColorMask(true, true, true, true);
                        c.setBlendFactors(flash.display3D.Context3DBlendFactor.ONE, flash.display3D.Context3DBlendFactor.ZERO);
                        c.setDepthTest(false, flash.display3D.Context3DCompareMode.ALWAYS);
                        c.clear(0, 0, 0, 0);
                        c.setVertexBufferAt(0, vb, 0, Context3DVertexBufferFormat.FLOAT_2);
                        c3n.useProgram(pCopy);
                        c3n.bindTexture(pCopy, "uSrc", staging);
                        for (var u:int = 0; u < 8; u++) {
                            c3n.setSamplerStateAtStage(1, u, Context3DWrapMode.CLAMP, Context3DTextureFilter.NEAREST, Context3DMipFilter.MIPNONE);
                        }
                        c3n.drawTriangles(pCopy, ib, 0, 1);
                    }
                    c3n.setBackBuffer();
                    staging.dispose();
                }
                _tex[String(item.name)] = target;
                raw.clear();
                raw = null;
            }
            c3n.setBackBuffer();
            c.setVertexBufferAt(0, null, 0, Context3DVertexBufferFormat.FLOAT_2);
            vb.dispose();
            ib.dispose();
        }

        private static function swapRB(ba:ByteArray, pos0:int, byteLen:int):void
        {
            var words:int = byteLen >> 2;
            for (var i:int = 0; i < words; i++) {
                var p:int = pos0 + i * 4;
                ba.position = p;
                var px:uint = ba.readUnsignedInt();
                // BIG_ENDIAN read of [R,G,B,A] gives 0xRRGGBBAA; native BGRA8 memcpy needs [B,G,R,A] = 0xBBGGRRAA.
                var sw:uint = ((px & 0x0000ff00) << 16) | (px & 0x00ff0000) | ((px >>> 16) & 0x0000ff00) | (px & 0x000000ff);
                ba.position = p;
                ba.writeUnsignedInt(sw);
            }
        }
    }
}
