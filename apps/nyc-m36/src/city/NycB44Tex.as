// NycB44Tex -- batch 44 loader for b44-tex.bin ("B44TEX1\0" big-endian interleaved mip
// blocks: per item u16 nameLen, utf8 name, u32 w, u32 h, u32 mipCount, then per level
// u32 w, u32 h, u32 byteLen IMMEDIATELY followed by that level's RGBA8 bytes; uncompressed).
//
// Cross-backend byte order mirrors NycGroundTex: CPU bytes are R,G,B,A, and on native
// D3D12 (DXGI_FORMAT_B8G8R8A8_UNORM) we swap R<->B in place before upload so GPU .r
// is the original red channel on BOTH D3D12 and WebGL2. Level 0 goes through
// uploadTextureRegion; levels >= 1 use NycTables' exact texelFetch staging RTT copy.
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

    public class NycB44Tex
    {
        public static var ready:Boolean = false;

        private static var _tex:Object = {};
        private static var _slots:Array = [];
        private static var _started:Boolean = false;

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

        // Registers a sampler slot on a material template; binds immediately if already uploaded.
        public static function bind(m:ShaderMaterial, uniformName:String, texName:String):void
        {
            if (m == null) return;
            if (m.samplers == null) m.samplers = {};
            var fallbackTex:Texture = _tex["__fb"] as Texture;
            if (m.uniforms == null) m.uniforms = {};
            if (m.uniforms[uniformName] == null) m.uniforms[uniformName] = { value: null };
            var t:Texture = _tex[texName] as Texture;
            if (t != null) m.uniforms[uniformName]["value"] = t;
            else if (fallbackTex != null) m.uniforms[uniformName]["value"] = fallbackTex;
            _slots.push({ m: m, u: uniformName, t: texName });
        }

        private static function bindSlots(fallbackTex:Texture):void
        {
            for (var i:int = 0; i < _slots.length; i++) {
                var s:Object = _slots[i];
                var m:ShaderMaterial = s.m as ShaderMaterial;
                if (m.uniforms == null) m.uniforms = {};
                var t:Texture = _tex[String(s.t)] as Texture;
                if (t == null) t = fallbackTex;
                if (m.uniforms[String(s.u)] == null) m.uniforms[String(s.u)] = { value: t };
                else m.uniforms[String(s.u)]["value"] = t;
            }
        }

        public static function load(c:Context3D, onReady:Function = null, onError:Function = null, baseUrl:String = ""):void
        {
            if (_started) {
                if (ready && onReady != null) onReady();
                return;
            }
            _started = true;
            _slots = [];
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
            var url:String = base + "b44-tex.bin";
            var loader:URLLoader = new URLLoader();
            loader.dataFormat = URLLoaderDataFormat.BINARY;
            loader.addEventListener(Event.COMPLETE, function(e:Event):void {
                try {
                    var ba:ByteArray = e.target.data as ByteArray;
                    ba.position = 0;
                    uploadAll(c, c3n, ba, isWeb);
                    ba.clear();
                    System.gc();
                    ready = true;
                    trace("[NycB44Tex] uploaded b44 textures (landUse/zone/metLife/waterWave mips)");
                    if (onReady != null) onReady();
                } catch (err:Error) {
                    trace("[NycB44Tex] decode/upload FAILED: " + err.message);
                    if (onError != null) onError(err);
                }
            });
            loader.addEventListener(IOErrorEvent.IO_ERROR, function(ev:IOErrorEvent):void {
                trace("[NycB44Tex] IO error loading " + url);
                if (onError != null) onError(new Error("NycB44Tex IO error: " + url));
            });
            loader.load(new URLRequest(url));
        }

        private static function uploadAll(c:Context3D, c3n:Context3DNative, ba:ByteArray, isWeb:Boolean):void
        {
            ba.endian = Endian.BIG_ENDIAN;
            ba.position = 0;
            var magic:String = ba.readUTFBytes(8);
            if (magic.substr(0, 7) != "B44TEX1") {
                throw new Error("B44TEX1 magic mismatch: " + magic);
            }
            var count:int = int(ba.readUnsignedInt());
            var items:Array = [];
            for (var i:int = 0; i < count; i++) {
                var nl:int = int(ba.readUnsignedShort());
                var nm:String = ba.readUTFBytes(nl);
                var w:int = int(ba.readUnsignedInt()), h:int = int(ba.readUnsignedInt());
                var mc:int = int(ba.readUnsignedInt());
                var levels:Array = [];
                for (var m:int = 0; m < mc; m++) {
                    var lw:int = int(ba.readUnsignedInt()), lh:int = int(ba.readUnsignedInt());
                    var bl:uint = ba.readUnsignedInt();
                    levels.push({ w: lw, h: lh, len: bl, pos: ba.position });
                    ba.position = ba.position + int(bl);
                }
                items.push({ name: nm, w: w, h: h, levels: levels });
            }

            var pCopy:NativeProgram3D = c3n.uploadProgram(MIP_COPY_VS, MIP_COPY_FS);
            if (!pCopy.ok) throw new Error("b44 mip copy program failed: " + pCopy.infoLog);
            var vb:VertexBuffer3D = c.createVertexBuffer(3, 2);
            vb.uploadFromVector(Vector.<Number>([-1, -1, 3, -1, -1, 3]), 0, 3);
            var ib:IndexBuffer3D = c.createIndexBuffer(3);
            ib.uploadFromVector(Vector.<uint>([0, 1, 2]), 0, 3);

            for (var it:int = 0; it < items.length; it++) {
                var item:Object = items[it];
                var iw:int = int(item.w), ih:int = int(item.h);
                var mlist:Array = item.levels as Array;
                var mc2:int = mlist.length;
                // Swap R<->B in place per level (native D3D12 BGRA) right before use.
                if (!isWeb) {
                    for (var lm:int = 0; lm < mc2; lm++) {
                        var swL:Object = mlist[lm];
                        swapRB(ba, int(swL.pos), int(swL.len));
                    }
                }
                var target:Texture = c3n.createTexture(iw, ih, "bgra", mc2 > 1, mc2 > 1);
                var m0:Object = mlist[0];
                c3n.uploadTextureRegion(target, 0, 0, iw, ih, ba, int(m0.pos));
                if (mc2 > 1) {
                    var staging:Texture = c3n.createTexture(iw, ih, "bgra", false, false);
                    for (var lv:int = 1; lv < mc2; lv++) {
                        var ml:Object = mlist[lv];
                        var lw2:int = int(ml.w), lh2:int = int(ml.h);
                        c3n.uploadTextureRegion(staging, 0, 0, lw2, lh2, ba, int(ml.pos));
                        c3n.setRenderTargets([target], null, lv);
                        c.clear(0, 0, 0, 1);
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
            }
            c3n.setBackBuffer();
            c.setVertexBufferAt(0, null, 0, Context3DVertexBufferFormat.FLOAT_2);
            bindSlots(_tex["__fb"] as Texture);
        }

        private static function swapRB(ba:ByteArray, pos0:int, byteLen:int):void
        {
            var words:int = byteLen >> 2;
            for (var i:int = 0; i < words; i++) {
                var p:int = pos0 + i * 4;
                ba.position = p;
                var px:uint = ba.readUnsignedInt();
                var sw:uint = (px & 0xff000000) | ((px & 0x000000ff) << 16) | (px & 0x00ff00) | ((px >>> 16) & 0x000000ff);
                ba.position = p;
                ba.writeUnsignedInt(sw);
            }
        }
    }
}
