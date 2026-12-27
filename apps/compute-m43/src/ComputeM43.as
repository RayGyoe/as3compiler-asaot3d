// ComputeM43.as -- M43: the GPU compute channel (Context3DNative.uploadComputeProgram
// / bindStorageTexture / bindStorageBuffer / dispatch), checked by PIXELS through
// the 8-bit back buffer:
//
//   A. a write-only storage image kernel (imageStore, uniform vec4 + float):
//      8x8 rgba32f target == uColor.rgb * uGain + (x, y, x*y) * 0.01 at every texel;
//   B. read-write r32f image (imageLoad + imageStore; GLSL ES allows a read-write
//      image only with r32f/r32i/r32ui): a seed kernel then two dispatches of an
//      additive kernel -- the multi-pass chain accumulates exactly;
//   C. a read-only storage buffer (std430 vec4 w[16]) selected by gl_GlobalInvocationID;
//   D. graphics -> compute: a ShaderMaterial renders a constant into an rgba32f target,
//      then a compute kernel reads it (imageLoad) and doubles it into another target;
//      compute -> graphics is what every readback above already exercises (the pack
//      ShaderMaterial samples the compute-written texture);
//   E. refusals: useProgram on a compute program, drawTriangles on a compute program,
//      an unknown storage image name, a sampler in a compute shader, a read-write
//      rgba32f image, and a dispatch whose reflected storage image was never bound.
//
// Run (from asaot3d/):
//   node ../as3compiler/src/index.ts --air-app apps/compute-m43/ComputeM43-app.xml \
//     --main-class ComputeM43 --as-class-path seam --as-class-path kit \
//     --features native-shader --extra-roots asaot.three.NativeShaderRenderer
//   apps/compute-m43/ComputeM43.exe
package
{
    import flash.desktop.NativeApplication;
    import flash.display.BitmapData;
    import flash.display3D.Context3DNative;
    import flash.utils.ByteArray;

    import asaot.three.NativeShaderRenderer;
    import asaot.three.RendererFactory;
    import asaot.three.app.Stage3DApp;
    import asaot.three.cameras.OrthographicCamera;
    import asaot.three.geometries.PlaneGeometry;
    import asaot.three.materials.ShaderMaterial;
    import asaot.three.objects.Mesh;
    import asaot.three.scenes.Scene;

    public class ComputeM43 extends Stage3DApp
    {
        private static const VS_QUAD:String =
            "#version 300 es\n" +
            "layout(location = 0) in vec3 position;\n" +
            "void main() { gl_Position = vec4(position.xy, 0.0, 1.0); }\n";

        private static const FS_BLANK:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "out vec4 fragColor;\n" +
            "void main() { fragColor = vec4(0.0, 0.0, 0.0, 1.0); }\n";

        // A constant fragment colour for the graphics -> compute handoff test.
        private static const FS_CONST:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "out vec4 fragColor;\n" +
            "void main() { fragColor = vec4(0.25, 0.5, 0.75, 1.0); }\n";

        // Packs one channel of `uSrc` into two 8-bit channels (same scheme as
        // TonemapM41: value = (hi + lo/255) * (uScale/255)).
        private static const FS_PACK:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "precision highp int;\n" +
            "uniform sampler2D uSrc;\n" +
            "uniform ivec2 uTexel;\n" +
            "uniform int uPair;\n" +
            "uniform float uScale;\n" +
            "out vec4 fragColor;\n" +
            "void main() {\n" +
            "  vec3 c = clamp(texelFetch(uSrc, uTexel, 0).rgb, 0.0, uScale) * (255.0 / uScale);\n" +
            "  vec3 hi = floor(c);\n" +
            "  vec3 lo = c - hi;\n" +
            "  float h = uPair == 0 ? hi.r : (uPair == 1 ? hi.g : hi.b);\n" +
            "  float l = uPair == 0 ? lo.r : (uPair == 1 ? lo.g : lo.b);\n" +
            "  fragColor = vec4(h / 255.0, l, 0.0, 1.0);\n" +
            "}\n";

        // A write-only storage image: uColor.rgb * uGain + (x, y, x*y) * 0.01.
        private static const CS_WRITE:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "precision highp image2D;\n" +
            "layout(local_size_x = 4, local_size_y = 4) in;\n" +
            "uniform vec4 uColor;\n" +
            "uniform float uGain;\n" +
            "layout(rgba32f, binding = 0) writeonly uniform highp image2D uOut;\n" +
            "void main() {\n" +
            "  ivec2 p = ivec2(gl_GlobalInvocationID.xy);\n" +
            "  vec3 v = uColor.rgb * uGain + vec3(float(p.x), float(p.y), float(p.x * p.y)) * 0.01;\n" +
            "  imageStore(uOut, p, vec4(v, 1.0));\n" +
            "}\n";

        // Read-write in a r32f image: GLSL ES allows an image to be BOTH read and
        // written only with the r32f / r32i / r32ui formats (ESSL 3.00 §4.10; glslang
        // refuses `layout(rgba32f)` without a readonly/writeonly qualifier).
        private static const CS_SEED_R:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "precision highp image2D;\n" +
            "layout(local_size_x = 4, local_size_y = 4) in;\n" +
            "uniform float uBase;\n" +
            "layout(r32f, binding = 0) writeonly uniform highp image2D uOut;\n" +
            "void main() {\n" +
            "  ivec2 p = ivec2(gl_GlobalInvocationID.xy);\n" +
            "  imageStore(uOut, p, vec4(uBase + float(p.x) + float(p.y) * 0.5, 0.0, 0.0, 0.0));\n" +
            "}\n";

        private static const CS_ADD_R:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "precision highp image2D;\n" +
            "layout(local_size_x = 4, local_size_y = 4) in;\n" +
            "uniform float uDelta;\n" +
            "layout(r32f, binding = 0) uniform highp image2D uBuf;\n" +
            "void main() {\n" +
            "  ivec2 p = ivec2(gl_GlobalInvocationID.xy);\n" +
            "  float v = imageLoad(uBuf, p).x;\n" +
            "  imageStore(uBuf, p, vec4(v + uDelta, 0.0, 0.0, 0.0));\n" +
            "}\n";

        // A read-write rgba32f image: GLSL ES forbids it (only r32f/r32i/r32ui), so the
        // upload must be refused (not silently translated).
        private static const CS_RW_RGBA:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "precision highp image2D;\n" +
            "layout(local_size_x = 2, local_size_y = 2) in;\n" +
            "layout(rgba32f, binding = 0) uniform highp image2D uBuf;\n" +
            "void main() { ivec2 p = ivec2(gl_GlobalInvocationID.xy); imageStore(uBuf, p, imageLoad(uBuf, p) * 2.0); }\n";

        // Read-only storage buffer selected by the invocation id.
        private static const CS_BUFFER:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "precision highp image2D;\n" +
            "layout(local_size_x = 4, local_size_y = 4) in;\n" +
            "layout(std430, binding = 0) readonly buffer Weights { vec4 w[16]; };\n" +
            "layout(rgba32f, binding = 0) writeonly uniform highp image2D uOut;\n" +
            "void main() {\n" +
            "  ivec2 p = ivec2(gl_GlobalInvocationID.xy);\n" +
            "  imageStore(uOut, p, w[p.y * 4 + p.x]);\n" +
            "}\n";

        // Two storage images: read uIn, write 2*uIn + (0.125, 0, 0) into uOut.
        private static const CS_MIX:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "precision highp image2D;\n" +
            "layout(local_size_x = 4, local_size_y = 4) in;\n" +
            "layout(rgba32f, binding = 0) readonly uniform highp image2D uIn;\n" +
            "layout(rgba32f, binding = 1) writeonly uniform highp image2D uOut;\n" +
            "void main() {\n" +
            "  ivec2 p = ivec2(gl_GlobalInvocationID.xy);\n" +
            "  vec4 v = imageLoad(uIn, p);\n" +
            "  imageStore(uOut, p, vec4(v.rgb * 2.0 + vec3(0.125, 0.0, 0.0), 1.0));\n" +
            "}\n";

        // A distinct source (so a distinct compiled program) whose storage image is
        // left unbound: dispatch must refuse, not read an arbitrary descriptor.
        private static const CS_UNBOUND:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "precision highp image2D;\n" +
            "layout(local_size_x = 2, local_size_y = 2) in;\n" +
            "layout(rgba32f, binding = 0) writeonly uniform highp image2D uOut;\n" +
            "void main() {\n" +
            "  imageStore(uOut, ivec2(gl_GlobalInvocationID.xy), vec4(1.0));\n" +
            "}\n";

        // A sampler in a compute shader: refused at upload (SPIR-V reflection), never
        // translated into a t-register the compute root signature does not bind.
        private static const CS_SAMPLER:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "precision highp image2D;\n" +
            "layout(local_size_x = 1, local_size_y = 1) in;\n" +
            "uniform sampler2D uTex;\n" +
            "layout(rgba32f, binding = 0) writeonly uniform highp image2D uOut;\n" +
            "void main() {\n" +
            "  ivec2 p = ivec2(gl_GlobalInvocationID.xy);\n" +
            "  imageStore(uOut, p, texture(uTex, vec2(0.5)));\n" +
            "}\n";

        private static const W:int = 8;
        private static const H:int = 8;
        private static const TOL:Number = 1e-3;

        private var _quad:Mesh;
        private var _mBlank:ShaderMaterial;
        private var _mConst:ShaderMaterial;
        private var _mPack:ShaderMaterial;
        private var _shot:BitmapData;
        private var _packScale:Number = 4.0;
        private var _failed:int = 0;
        private var _frames:int = 0;
        private var _ran:Boolean = false;

        override protected function createScene():void
        {
            _scene = new Scene();
            _camera = new OrthographicCamera(-1, 1, 1, -1, 0.1, 10);
            _camera.position.set(0, 0, 2);

            _mBlank = new ShaderMaterial();
            _mBlank.vertexShader = VS_QUAD;
            _mBlank.fragmentShader = FS_BLANK;
            _mBlank.toneMapped = false;

            _mConst = new ShaderMaterial();
            _mConst.vertexShader = VS_QUAD;
            _mConst.fragmentShader = FS_CONST;
            _mConst.toneMapped = false;

            _mPack = new ShaderMaterial();
            _mPack.vertexShader = VS_QUAD;
            _mPack.fragmentShader = FS_PACK;
            _mPack.toneMapped = false;

            _quad = new Mesh(new PlaneGeometry(2, 2), _mBlank);
            _quad.frustumCulled = false;
            _scene.add(_quad);
        }

        override protected function afterFrame(elapsedMs:Number):void
        {
            _frames++;
            if (_ran) return;
            if (_frames < 2) return;
            _ran = true;

            this.check("A0 Context3DNative.isComputeSupported() is true on the D3D12 backend",
                Context3DNative.isComputeSupported());

            if (RendererFactory.hasNativeChannel() && _renderer is NativeShaderRenderer)
            {
                this.runCompute();
            }
            else
            {
                this.check("A0 native channel present (this build has no Context3DNative)", false);
            }

            if (_failed == 0) logLine("compute-m43 OK: write, read-write chain, storage buffer, g<->c handoff, refusals");
            this.finish();
        }

        private function runCompute():void
        {
            var native:Object = NativeShaderRenderer(_renderer).context3DNative;
            var texA:Object = native["createTexture"](W, H, "rgba32f", true);
            var texB:Object = native["createTexture"](W, H, "rgba32f", true);
            var texG:Object = native["createTexture"](W, H, "rgba32f", true);

            // ---- A. write-only storage image ---------------------------------
            var progW:Object = native["uploadComputeProgram"](CS_WRITE);
            this.check("A1 CS_WRITE uploaded ok (isCompute=" + progW["isCompute"] + " localSize=" +
                progW["localSizeX"] + "x" + progW["localSizeY"] + "x" + progW["localSizeZ"] + ")",
                progW["ok"] == true && progW["isCompute"] == true &&
                progW["localSizeX"] == 4 && progW["localSizeY"] == 4 && progW["localSizeZ"] == 1);
            native["bindStorageTexture"](progW, "uOut", texA);
            native["setUniform4f"](progW, "uColor", 0.5, 0.25, 0.125, 1.0);
            native["setUniform1f"](progW, "uGain", 2.0);
            native["dispatch"](progW, 2, 2, 1);

            _packScale = 4.0;
            var a25:Array = this.readFloat3(native, texA, 2, 5);
            var a77:Array = this.readFloat3(native, texA, 7, 7);
            this.check("A2 write: texel (2,5) = (1.02, 0.55, 0.35), got " + a25,
                this.near3(a25, 1.02, 0.55, 0.35));
            this.check("A3 write: texel (7,7) = (1.07, 0.57, 0.74), got " + a77,
                this.near3(a77, 1.07, 0.57, 0.74));

            // ---- B. read-write chain on a r32f image (imageLoad + imageStore) ---
            var texR:Object = native["createTexture"](W, H, "r32f", true);
            var progS:Object = native["uploadComputeProgram"](CS_SEED_R);
            native["bindStorageTexture"](progS, "uOut", texR);
            native["setUniform1f"](progS, "uBase", 2.0);
            native["dispatch"](progS, 2, 2, 1);
            _packScale = 8.0;
            var b0:Array = this.readFloat3(native, texR, 2, 5);
            this.check("B1 seed r32f: texel (2,5) = 6.5 (2 + 2 + 5*0.5), got " + b0,
                this.near3(b0, 6.5, 0.0, 0.0));

            var progA:Object = native["uploadComputeProgram"](CS_ADD_R);
            native["bindStorageTexture"](progA, "uBuf", texR);
            native["setUniform1f"](progA, "uDelta", 0.25);
            native["dispatch"](progA, 2, 2, 1);
            var b1:Array = this.readFloat3(native, texR, 2, 5);
            this.check("B2 read-write #1: texel (2,5) = 6.75, got " + b1,
                this.near3(b1, 6.75, 0.0, 0.0));
            // The same program re-dispatches without re-binding: its bound storage
            // image and staged uniform survive a same-program dispatch.
            native["dispatch"](progA, 2, 2, 1);
            _packScale = 16.0;
            var b2:Array = this.readFloat3(native, texR, 2, 5);
            this.check("B3 read-write #2 (accumulated): texel (2,5) = 7.0, got " + b2,
                this.near3(b2, 7.0, 0.0, 0.0));
            var b3:Array = this.readFloat3(native, texR, 7, 3);
            // 2 + 7 + 3*0.5 + 0.25 + 0.25 = 11.0
            this.check("B4 read-write at the far corner: texel (7,3) = 11.0, got " + b3,
                this.near3(b3, 11.0, 0.0, 0.0));

            // ---- C. read-only storage buffer ---------------------------------
            var ba:ByteArray = new ByteArray();
            ba.endian = "littleEndian";
            var i:int;
            for (i = 0; i < 16; i++)
            {
                ba.writeFloat(i + 0.25);
                ba.writeFloat(i * 0.5);
                ba.writeFloat(16 - i);
                ba.writeFloat(1.0);
            }
            var progB:Object = native["uploadComputeProgram"](CS_BUFFER);
            native["bindStorageTexture"](progB, "uOut", texB);
            native["bindStorageBuffer"](progB, "Weights", ba);
            native["dispatch"](progB, 2, 2, 1);
            _packScale = 16.0;
            var c32:Array = this.readFloat3(native, texB, 3, 2);
            // index = y*4 + x = 2*4 + 3 = 11 -> (11.25, 5.5, 5.0)
            this.check("C1 storage buffer w[3*4+2] = (11.25, 5.5, 5.0), got " + c32,
                this.near3(c32, 11.25, 5.5, 5.0));
            var c00:Array = this.readFloat3(native, texB, 0, 0);
            this.check("C2 storage buffer w[0] = (0.25, 0.0, 16.0), got " + c00,
                this.near3(c00, 0.25, 0.0, 16.0));

            // ---- D. graphics -> compute -> graphics ----------------------------
            native["setRenderTargets"]([texG], null);
            _context.clear(0, 0, 0, 1);
            _quad.material = _mConst;
            NativeShaderRenderer(_renderer).drawNative(_quad, _mConst);
            _quad.material = _mBlank;
            native["setBackBuffer"]();

            var progM:Object = native["uploadComputeProgram"](CS_MIX);
            this.check("D1 CS_MIX uploaded ok with 2 storage images",
                progM["ok"] == true && progM["isCompute"] == true);
            native["bindStorageTexture"](progM, "uIn", texG);
            native["bindStorageTexture"](progM, "uOut", texB);
            native["dispatch"](progM, 2, 2, 1);
            _packScale = 4.0;
            var d1:Array = this.readFloat3(native, texB, 5, 1);
            // 2 * (0.25, 0.5, 0.75) + (0.125, 0, 0) = (0.625, 1.0, 1.5)
            this.check("D2 graphics (0.25,0.5,0.75) -> compute 2x+0.125 = (0.625, 1.0, 1.5), got " + d1,
                this.near3(d1, 0.625, 1.0, 1.5));
            var d2:Array = this.readFloat3(native, texB, 0, 7);
            this.check("D3 the same handoff holds at texel (0,7): got " + d2,
                this.near3(d2, 0.625, 1.0, 1.5));

            // ---- E. refusals -----------------------------------------------------
            var threwUse:Boolean = false;
            try { native["useProgram"](progW); }
            catch (e1:ArgumentError) { threwUse = e1.errorID == 2004; }
            this.check("E1 useProgram on a compute program is ArgumentError 2004", threwUse);

            var threwDraw:Boolean = false;
            try { native["drawTriangles"](progW, null, 0); }
            catch (e2:ArgumentError) { threwDraw = e2.errorID == 2004; }
            this.check("E2 drawTriangles on a compute program is ArgumentError 2004", threwDraw);

            var threwName:Boolean = false;
            try { native["bindStorageTexture"](progW, "noSuchImage", texA); }
            catch (e3:ArgumentError) { threwName = e3.errorID == 2008; }
            this.check("E3 an unknown storage image name is ArgumentError 2008", threwName);

            var progBad:Object = native["uploadComputeProgram"](CS_SAMPLER);
            var badLog:String = String(progBad["infoLog"]);
            this.check("E4 a sampler in a compute shader is refused at upload (" + progBad["ok"] + ")",
                progBad["ok"] == false && badLog.indexOf("texture sampling is not supported in a compute shader") >= 0);

            var progU:Object = native["uploadComputeProgram"](CS_UNBOUND);
            var threwUnbound:Boolean = false;
            try { native["dispatch"](progU, 4, 4, 1); }
            catch (e4:Error) { threwUnbound = String(e4.message).indexOf("is not bound") >= 0; }
            this.check("E5 dispatch with an unbound storage image is refused (Error naming the binding)", threwUnbound);

            var threwGroups:Boolean = false;
            try { native["dispatch"](progA, -1, 1, 1); }
            catch (e5:ArgumentError) { threwGroups = e5.errorID == 2004; }
            this.check("E6 a negative group count is ArgumentError 2004", threwGroups);

            var progRW:Object = native["uploadComputeProgram"](CS_RW_RGBA);
            var rwLog:String = String(progRW["infoLog"]);
            this.check("E7 a read-write rgba32f image is refused at upload (ESSL allows read-write only for r32f/r32i/r32ui)",
                progRW["ok"] == false && rwLog.indexOf("readonly or writeonly") >= 0);

            // A thrown dispatch above must not have broken the channel, and switching
            // back to progA after progM must work once its binding is made again.
            native["setUniform1f"](progA, "uDelta", 1.0);
            native["bindStorageTexture"](progA, "uBuf", texR);
            native["dispatch"](progA, 2, 2, 1);
            _packScale = 16.0;
            var after:Array = this.readFloat3(native, texR, 2, 5);
            this.check("E8 the channel still dispatches after the refused calls (texel (2,5) = 8.0), got " + after,
                this.near3(after, 8.0, 0.0, 0.0));
        }

        // Read one texel of a 32F RGBA target through the 8-bit back buffer.
        private function readFloat3(native:Object, tex:Object, x:int, y:int):Array
        {
            _mPack.setUniformValue("uScale", _packScale);
            _mPack.setUniformValue("uSrc", tex);
            _mPack.setUniformValue("uTexel", [x, y]);
            _mPack.setUniformValue("uPair", 0);
            var p0:uint = this.blitPack(native);
            _mPack.setUniformValue("uPair", 1);
            var p1:uint = this.blitPack(native);
            _mPack.setUniformValue("uPair", 2);
            var p2:uint = this.blitPack(native);

            var hiR:int = int((p0 >> 16) & 0xFF);
            var loR:int = int((p0 >> 8) & 0xFF);
            var hiG:int = int((p1 >> 16) & 0xFF);
            var loG:int = int((p1 >> 8) & 0xFF);
            var hiB:int = int((p2 >> 16) & 0xFF);
            var loB:int = int((p2 >> 8) & 0xFF);
            var k:Number = _packScale / 255;
            return [(hiR + loR / 255) * k, (hiG + loG / 255) * k, (hiB + loB / 255) * k];
        }

        private function blitPack(native:Object):uint
        {
            native["setBackBuffer"]();
            _context.clear(0, 0, 0, 1);
            _quad.material = _mPack;
            NativeShaderRenderer(_renderer).drawNative(_quad, _mPack);
            _quad.material = _mBlank;
            if (_shot == null) _shot = new BitmapData(stage.stageWidth, stage.stageHeight, false, 0);
            _context.drawToBitmapData(_shot);
            return _shot.getPixel(_shot.width >> 1, _shot.height >> 1);
        }

        private function near3(got:Array, r:Number, g:Number, b:Number):Boolean
        {
            return Math.abs(Number(got[0]) - r) <= TOL &&
                   Math.abs(Number(got[1]) - g) <= TOL &&
                   Math.abs(Number(got[2]) - b) <= TOL;
        }

        private function check(name:String, cond:Boolean):void
        {
            if (cond) { logLine("PASS " + name); return; }
            logLine("FAIL " + name);
            _failed++;
        }

        private function finish():void
        {
            if (_failed > 0) logLine("compute-m43 FAILED (" + _failed + " check(s))");
            try { NativeApplication.nativeApplication.exit(); } catch (e:Error) { }
        }
    }
}
