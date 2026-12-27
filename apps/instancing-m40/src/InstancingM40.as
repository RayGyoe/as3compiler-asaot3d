// InstancingM40.as -- M40: the kit's instancing public API
// (InstancedBufferAttribute / InstancedBufferGeometry / InstancedMesh) drawn
// through the native shader channel, checked by PIXELS.
//
// The engine has had the per-stream step rate since as3compiler stage 497
// (s3d_set_vertex_divisor + drawTrianglesInstanced, three-api-design.md §44),
// and NativeShaderRenderer already reads BufferAttribute.divisor. What was
// missing was the public kit shape; nyc-m36 had been building seam buffers by
// hand. This demo is the acceptance for the kit classes (three-api-design.md §46):
//
//   A. InstancedMesh(geometry, ShaderMaterial, 4) with four translation matrices
//      and four colours draws FOUR quads at the four expected places with the
//      expected colours. A per-vertex step (divisor 0) would hand instance 0's
//      row to every vertex of the base geometry and collapse all four quads onto
//      one place; a wrong count draws two or six of them.
//   B. InstancedBufferGeometry.instanceCount caps the draw (cap 2 -> the third
//      and fourth quads are gone, the first two remain); 0 restores all four.
//   C. getMatrixAt / setMatrixAt round-trip, setColorAt / getColorAt round-trip.
//   D. InstancedBufferAttribute refuses meshPerAttribute != 1 (D3D12 FL 11_0
//      steps a stream by 0 or 1 row); InstancedMesh refuses count <= 0.
//   E. the instance count is the SMALLEST per-instance attribute (instanceColor
//      with 3 rows on a 4-instance mesh -> the 4th quad is not drawn).
//   F. the AGAL path (no native channel) does not draw an InstancedMesh with a
//      standard material: the target stays clear and one diagnostic is printed
//      (an AGAL draw would have painted the base quad once, lit white).
//
// Run (from asaot3d/):
//   ./apps/instancing-m40/build.sh aot --run
//   ./apps/instancing-m40/build.sh air --run     # expects NO-CHANNEL, exit 0
package
{
    import flash.desktop.NativeApplication;
    import flash.display.BitmapData;
    import flash.display3D.Context3DTextureFormat;

    import asaot.three.AGALRenderer;
    import asaot.three.NativeShaderRenderer;
    import asaot.three.RendererFactory;
    import asaot.three.app.Stage3DApp;
    import asaot.three.cameras.Camera;
    import asaot.three.cameras.OrthographicCamera;
    import asaot.three.core.InstancedBufferAttribute;
    import asaot.three.core.InstancedBufferGeometry;
    import asaot.three.geometries.PlaneGeometry;
    import asaot.three.lights.AmbientLight;
    import asaot.three.materials.MeshStandardMaterial;
    import asaot.three.materials.ShaderMaterial;
    import asaot.three.math.Color;
    import asaot.three.math.Matrix4;
    import asaot.three.objects.InstancedMesh;
    import asaot.three.objects.Mesh;
    import asaot.three.scenes.Scene;

    public class InstancingM40 extends Stage3DApp
    {
        // ---- the instanced quad program -------------------------------------
        // Attributes 0..4 are the base position + the four matrix columns
        // (InstancedMesh.instanceMatrix0..3, D253); attribute 5 is the optional
        // per-instance colour. Every one of 1..5 is an InstancedBufferAttribute
        // (divisor 1), so NativeShaderRenderer binds it with a step rate of 1.
        private static const VS_INST:String =
            "#version 300 es\n" +
            "layout(location = 0) in vec3 position;\n" +
            "layout(location = 1) in vec4 instanceMatrix0;\n" +
            "layout(location = 2) in vec4 instanceMatrix1;\n" +
            "layout(location = 3) in vec4 instanceMatrix2;\n" +
            "layout(location = 4) in vec4 instanceMatrix3;\n" +
            "layout(location = 5) in vec3 instanceColor;\n" +
            "uniform mat4 projectionMatrix;\n" +
            "uniform mat4 modelViewMatrix;\n" +
            "out vec3 vColor;\n" +
            "void main() {\n" +
            "  mat4 instanceMatrix = mat4(instanceMatrix0, instanceMatrix1, instanceMatrix2, instanceMatrix3);\n" +
            "  vColor = instanceColor;\n" +
            "  gl_Position = projectionMatrix * modelViewMatrix * instanceMatrix * vec4(position, 1.0);\n" +
            "}\n";

        private static const FS_INST:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "in vec3 vColor;\n" +
            "out vec4 fragColor;\n" +
            "void main() { fragColor = vec4(vColor, 1.0); }\n";

        // ---- full-screen quad + texelFetch readback (same pair as shader-m33) ----
        private static const VS_QUAD:String =
            "#version 300 es\n" +
            "layout(location = 0) in vec3 position;\n" +
            "out vec2 vUV;\n" +
            "void main() { vUV = position.xy * 0.5 + 0.5; gl_Position = vec4(position.xy, 0.0, 1.0); }\n";

        private static const FS_READ:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "precision highp int;\n" +
            "uniform sampler2D uSrc;\n" +
            "uniform ivec2 uTexel;\n" +
            "out vec4 fragColor;\n" +
            "void main() { fragColor = vec4(texelFetch(uSrc, uTexel, 0).rgb, 1.0); }\n";

        private static const FS_BLANK:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "out vec4 fragColor;\n" +
            "void main() { fragColor = vec4(0.0, 0.0, 0.0, 1.0); }\n";

        private static const W:int = 128;
        private static const H:int = 64;

        private var _quad:Mesh;
        private var _mBlank:ShaderMaterial;
        private var _mRead:ShaderMaterial;
        private var _mInst:ShaderMaterial;
        private var _failed:int = 0;
        private var _frames:int = 0;
        private var _ran:Boolean = false;

        override protected function createScene():void
        {
            _scene = new Scene();
            // Orthographic -4..4 x -2..2 on a 128x64 target = 16 device pixels per
            // world unit on BOTH axes, so a quad's pixel centre is (x + 4) * 16.
            _camera = new OrthographicCamera(-4, 4, 2, -2, 0.1, 10);
            _camera.position.set(0, 0, 4);

            _mBlank = new ShaderMaterial();
            _mBlank.vertexShader = VS_QUAD;
            _mBlank.fragmentShader = FS_BLANK;
            _mBlank.toneMapped = false;
            // Readback material. It must NOT be the quad's material during the
            // per-frame scene render: its uniform KEYS must all be present before its
            // draw plan is first built (the plan caches the key set), or uSrc is
            // silently dropped and every read comes back black -- measured while
            // building this demo. `_quad` therefore carries `_mBlank` in the scene.
            _mRead = new ShaderMaterial();
            _mRead.vertexShader = VS_QUAD;
            _mRead.fragmentShader = FS_READ;
            _mRead.toneMapped = false;
            _mInst = new ShaderMaterial();
            _mInst.vertexShader = VS_INST;
            _mInst.fragmentShader = FS_INST;
            _mInst.toneMapped = false;

            _quad = new Mesh(new PlaneGeometry(2, 2), _mBlank);
            _quad.frustumCulled = false;
            if (RendererFactory.hasNativeChannel()) _scene.add(_quad);
        }

        override protected function afterFrame(elapsedMs:Number):void
        {
            _frames++;
            if (_ran) return;
            if (_frames < 2) return;
            _ran = true;

            if (!RendererFactory.hasNativeChannel() || !(_renderer is NativeShaderRenderer))
            {
                logLine("instancing-m40 NO-CHANNEL: " + RendererFactory.describe());
                logLine("instancing-m40 OK (channel absent, reported loudly)");
                this.finish();
                return;
            }

            var native:Object = NativeShaderRenderer(_renderer).context3DNative;
            var cam:OrthographicCamera = new OrthographicCamera(-4, 4, 2, -2, 0.1, 10);
            cam.position.set(0, 0, 4);
            cam.lookAt(0, 0, 0);

            // ---- the instanced mesh: 4 quads at x = -3, -1, 1, 3 ---------------
            var scene:Scene = new Scene();
            var mesh:InstancedMesh = new InstancedMesh(new PlaneGeometry(0.5, 0.5), _mInst, 4);
            var xs:Array = [-3.0, -1.0, 1.0, 3.0];
            var hexes:Array = [0xff0000, 0x00ff00, 0x0000ff, 0xffff00];
            var i:int;
            var tmp:Matrix4 = new Matrix4();
            for (i = 0; i < 4; i++)
            {
                tmp.identity();
                tmp.setPosition(Number(xs[i]), 0, 0);
                mesh.setMatrixAt(i, tmp);
                mesh.setColorAt(i, new Color(hexes[i]));
            }
            scene.add(mesh);
            this.check("InstancedMesh defaults to frustumCulled = false (three.js ctor)",
                mesh.frustumCulled == false);
            this.check("per-instance attributes carry divisor = 1 (" + mesh.instanceMatrix0.divisor + ")",
                mesh.instanceMatrix0.divisor == 1 && mesh.instanceColor.divisor == 1);

            var tex:Object = native["createTexture"](W, H, Context3DTextureFormat.RGBA_HALF_FLOAT, true);
            renderTo(native, tex, scene, cam);

            // A. four quads, four colours, four places (pixel centres: 16, 48, 80, 112)
            var p0:uint = readTargetAt(native, tex, 16, 32);
            var p1:uint = readTargetAt(native, tex, 48, 32);
            var p2:uint = readTargetAt(native, tex, 80, 32);
            var p3:uint = readTargetAt(native, tex, 112, 32);
            this.check("A1 instance 0 is red at x=-3 (" + hex(p0) + ")",
                red(p0) > 250 && green(p0) < 4 && blue(p0) < 4);
            this.check("A2 instance 1 is green at x=-1 (" + hex(p1) + ")",
                red(p1) < 4 && green(p1) > 250 && blue(p1) < 4);
            this.check("A3 instance 2 is blue at x=1 (" + hex(p2) + ")",
                red(p2) < 4 && green(p2) < 4 && blue(p2) > 250);
            this.check("A4 instance 3 is yellow at x=3 (" + hex(p3) + ")",
                red(p3) > 250 && green(p3) > 250 && blue(p3) < 4);
            var gap:uint = readTargetAt(native, tex, 32, 32);
            this.check("A5 the gap between quads stays clear (" + hex(gap) + ")",
                red(gap) < 4 && green(gap) < 4 && blue(gap) < 4);

            // B. InstancedBufferGeometry.instanceCount caps the draw
            var ig:InstancedBufferGeometry = InstancedBufferGeometry(mesh.geometry);
            ig.instanceCount = 2;
            var tex2:Object = native["createTexture"](W, H, Context3DTextureFormat.RGBA_HALF_FLOAT, true);
            renderTo(native, tex2, scene, cam);
            var c0:uint = readTargetAt(native, tex2, 16, 32);
            var c1:uint = readTargetAt(native, tex2, 48, 32);
            var c2:uint = readTargetAt(native, tex2, 80, 32);
            var c3:uint = readTargetAt(native, tex2, 112, 32);
            this.check("B1 instanceCount = 2 keeps instances 0 and 1 (" + hex(c0) + " " + hex(c1) + ")",
                red(c0) > 250 && green(c1) > 250);
            this.check("B2 instanceCount = 2 drops instances 2 and 3 (" + hex(c2) + " " + hex(c3) + ")",
                red(c2) < 4 && green(c2) < 4 && blue(c2) < 4 && red(c3) < 4 && green(c3) < 4);
            ig.instanceCount = 0;
            renderTo(native, tex, scene, cam);
            var r3:uint = readTargetAt(native, tex, 112, 32);
            this.check("B3 instanceCount = 0 restores all four (" + hex(r3) + ")",
                red(r3) > 250 && green(r3) > 250 && blue(r3) < 4);

            // C. getMatrixAt / getColorAt round-trip
            var got:Matrix4 = new Matrix4();
            mesh.getMatrixAt(2, got);
            var e:Vector.<Number> = got.elements;
            var same:Boolean = true;
            var ident:Array = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 1, 0, 0, 1];
            for (i = 0; i < 16; i++)
            {
                if (Number(e[i]) != Number(ident[i])) same = false;
            }
            this.check("C1 getMatrixAt(2) returns the translation (1, 0, 0)", same);
            tmp.identity();
            tmp.setPosition(1.0, 0, 0);
            mesh.setMatrixAt(2, tmp);
            mesh.getMatrixAt(2, got);
            var same2:Boolean = true;
            for (i = 0; i < 16; i++)
            {
                if (Number(got.elements[i]) != Number(tmp.elements[i])) same2 = false;
            }
            this.check("C2 setMatrixAt then getMatrixAt is an identity round-trip", same2);
            var cc:Color = new Color();
            mesh.getColorAt(1, cc);
            this.check("C3 getColorAt(1) is green (" + cc.r + "," + cc.g + "," + cc.b + ")",
                Math.abs(cc.g - 1.0) < 1e-9 && Math.abs(cc.r) < 1e-9 && Math.abs(cc.b) < 1e-9);

            // D. refusals
            var threwMeshPer:Boolean = false;
            try
            {
                new InstancedBufferAttribute(new Vector.<Number>(16, true), 4, false, 2);
            }
            catch (err1:ArgumentError)
            {
                threwMeshPer = true;
            }
            this.check("D1 meshPerAttribute = 2 is refused with ArgumentError", threwMeshPer);
            var threwCount:Boolean = false;
            try
            {
                new InstancedMesh(new PlaneGeometry(1, 1), _mInst, 0);
            }
            catch (err2:ArgumentError)
            {
                threwCount = true;
            }
            this.check("D2 InstancedMesh count = 0 is refused with ArgumentError", threwCount);
            var threwSet:Boolean = false;
            try
            {
                mesh.count = 1;
            }
            catch (err4:ArgumentError)
            {
                threwSet = true;
            }
            this.check("D3 InstancedMesh.count is read-only after construction (ArgumentError)", threwSet && mesh.count == 4);

            // E. the instance count is the SMALLEST per-instance attribute: cut
            //    instanceColor to 3 rows and the 4th quad must disappear.
            mesh.instanceColor.array = new Vector.<Number>(9, true);
            // refill the three remaining rows (a zeroed array would draw three BLACK
            // quads, which is indistinguishable from nothing being drawn)
            mesh.instanceColor.setXYZ(0, 1, 0, 0);
            mesh.instanceColor.setXYZ(1, 0, 1, 0);
            mesh.instanceColor.setXYZ(2, 0, 0, 1);
            mesh.instanceColor.needsUpdate = true;
            var tex3:Object = native["createTexture"](W, H, Context3DTextureFormat.RGBA_HALF_FLOAT, true);
            renderTo(native, tex3, scene, cam);
            var s0:uint = readTargetAt(native, tex3, 16, 32);
            var s3:uint = readTargetAt(native, tex3, 112, 32);
            this.check("E1 a 3-row per-instance attribute shrinks the draw to 3 (" + hex(s0) + " " + hex(s3) + ")",
                red(s0) > 250 && red(s3) < 4 && green(s3) < 4 && blue(s3) < 4);

            // F. the AGAL path: InstancedMesh + MeshStandardMaterial is skipped with a
            //    diagnostic, never drawn as one quad. A big white-lit 2x2 quad at the
            //    origin would cover the centre if it were drawn.
            var agalScene:Scene = new Scene();
            agalScene.add(new AmbientLight(0xffffff, 1.0));
            var std:InstancedMesh = new InstancedMesh(new PlaneGeometry(2, 2), new MeshStandardMaterial(), 3);
            agalScene.add(std);
            var agalTex:Object = native["createTexture"](W, H, Context3DTextureFormat.RGBA_HALF_FLOAT, true);
            native["setRenderTargets"]([agalTex], null);
            _context.clear(0, 0, 0, 1);
            var agal:AGALRenderer = new AGALRenderer(_context);
            var threwRender:Boolean = false;
            try
            {
                agal.render(agalScene, cam);
            }
            catch (err3:Error)
            {
                threwRender = true;
            }
            native["setBackBuffer"]();
            var pa:uint = readTargetAt(native, agalTex, 64, 32);
            this.check("F1 the AGAL path skips an InstancedMesh and draws nothing (" + hex(pa) + ")",
                !threwRender && red(pa) < 4 && green(pa) < 4 && blue(pa) < 4);

            if (_failed == 0) logLine("instancing-m40 OK: 4 instances, instanceCount cap, matrix/colour round-trip, refusals, count=min, AGAL skip");
            this.finish();
        }

        private function renderTo(native:Object, tex:Object, scene:Scene, cam:Camera):void
        {
            native["setRenderTargets"]([tex], null);
            _context.clear(0, 0, 0, 1);
            _renderer.render(scene, cam);
            native["setBackBuffer"]();
        }

        // Blit one texel of `tex` through `_mRead` onto the back buffer and read it
        // back. uSrc / uTexel are set BEFORE the first draw of _mRead, so its plan
        // carries both keys; `_quad` is put back on `_mBlank` afterwards.
        private function readTargetAt(native:Object, tex:Object, x:int, y:int):uint
        {
            native["setBackBuffer"]();
            _context.clear(0, 0, 0, 1);
            _mRead.setUniformValue("uSrc", tex);
            _mRead.setUniformValue("uTexel", [x, y]);
            _quad.material = _mRead;
            NativeShaderRenderer(_renderer).drawNative(_quad, _mRead);
            _quad.material = _mBlank;

            var shot:BitmapData = new BitmapData(stage.stageWidth, stage.stageHeight, false, 0);
            _context.drawToBitmapData(shot);
            var px:uint = shot.getPixel(shot.width >> 1, shot.height >> 1);
            shot.dispose();
            return px;
        }

        private static function red(px:uint):int { return (px >> 16) & 0xFF; }
        private static function green(px:uint):int { return (px >> 8) & 0xFF; }
        private static function blue(px:uint):int { return px & 0xFF; }

        private function hex(v:uint):String
        {
            var s:String = v.toString(16);
            while (s.length < 8) s = "0" + s;
            return "#" + s;
        }

        private function check(name:String, cond:Boolean):void
        {
            if (cond) { logLine("PASS " + name); return; }
            logLine("FAIL " + name);
            _failed++;
        }

        private function finish():void
        {
            if (_failed > 0) logLine("instancing-m40 FAILED (" + _failed + " check(s))");
            try { NativeApplication.nativeApplication.exit(); } catch (e:Error) { }
        }
    }
}
