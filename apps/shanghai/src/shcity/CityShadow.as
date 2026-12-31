// CityShadow -- the sun's shadow map, rendered through the NATIVE channel.
//
// WHY THIS IS NOT AGALRenderer's SHADOW PASS. The base renderer owns an M7 shadow
// pass that packs [0,1] depth into a BGRA8 colour target and binds it to AGAL fs4.
// On this D3D12 build that binding never lands: the lookup returns one constant
// value everywhere (measured -- bias -0.0012 -> -0.006 and normalBias 0.45 -> 3.0
// left the frame BYTE-IDENTICAL), so the sun term multiplies by ~0.4 with no
// spatial structure. nyc-m36 no longer has an AGAL fallback, so the fix is to own
// the whole shadow path here: render the casters into a render target with a
// position-only native shader, and let CityNative.FS sample it by name. The native
// channel binds samplers by reflection, not by a fixed fs4 slot, which is exactly
// the part that was broken.
//
// WHY A FLOAT TARGET. Context3DNative.createTexture(w, h, "r32f", true, false)
// makes a renderable R32_FLOAT surface, and s3d_select_pso keys the pipeline on the
// target's FULL DXGI format -- so the depth program gets its own R32F PSO for free.
// One float per texel is the light-space depth itself: no RG packing, no 8-bit
// banding over a 3 km ortho range (256 levels would be ~12 m steps, i.e. acne on
// every wall). The AGAL pass had to pack because BGRA8 was its only renderable
// format; the native channel does not.
//
// CONVENTIONS (verified against stage3d_d3d.cc, not guessed). The engine's
// Matrix4.makeOrthographic is Stage3D [0,1] depth, Y-up NDC; the D3D12 viewport has
// positive height (no shader Y flip), and a render target's texel (0,0) is its
// TOP-left. So a caster at NDC (nx, ny) lands at uv ((nx+1)/2, (1-ny)/2): the bias
// matrix negates the Y column (-0.5), exactly the Metal convention AGALRenderer's
// _setShadowBiasMatrix documents. The Z column stays identity -- the depth is
// already [0,1] and must not be remapped.
//
// THE PASS DOES NOT TOUCH sun.castShadow. That flag stays false so AGALRenderer's
// own (broken-on-D3D12) shadow prepass never runs; the panel's `shadows` knob drives
// THIS pass instead. Keeping the two apart is what lets `calls=` stay 0.
package shcity
{
    import flash.display3D.Context3D;
    import flash.display3D.textures.TextureBase;

    import asaot.three.NativeShaderRenderer;
    import asaot.three.cameras.OrthographicCamera;
    import asaot.three.core.Object3D;
    import asaot.three.lights.DirectionalLight;
    import asaot.three.materials.Material;
    import asaot.three.materials.ShaderMaterial;
    import asaot.three.math.Matrix4;
    import asaot.three.objects.Mesh;
    import asaot.three.scenes.Scene;

    public class CityShadow
    {
        // 2048 over a street extent of ~140 m is ~7 texels/m; the helicopter preset
        // widens the extent to ~1300 m and accepts ~0.8 texels/m (a roof silhouette
        // does not need more). One map, resized never -- the extent changes the
        // camera, not the texture.
        public static const SIZE:int = 2048;

        // Position-only depth. uLightMVP = shadowVP * modelWorld is supplied per
        // caster (the same product AGALRenderer uploads to vc0..vc3), so the shader
        // declares NO auto uniform and the pass does not depend on the renderer
        // having a current camera -- it runs in updateFrame, before render().
        public static const SOLID_VS:String =
            "#version 300 es\n" +
            "layout(location = 0) in vec3 aPos;\n" +
            "uniform mat4 uLightMVP;\n" +
            "void main() { gl_Position = uLightMVP * vec4(aPos, 1.0); }\n";
        // INSTANCED solid variant (batch 18 rider). A DynMesh batch (the car
        // bodies, the pedestrians) is one 24-vertex unit shape plus two
        // per-instance streams (divisor 1): iXform = (cx, cy, cz, yaw),
        // iSize = (sx, sy, sz, 0). The plain SOLID_VS declares only aPos, so
        // NativeShaderRenderer._bindAttributes binds no per-instance stream,
        // buffers["inst"] stays 0 and drawNative() issues a NON-instanced
        // draw: every batch stamped one 1 m box at the mesh origin (5th Ave &
        // 42nd) and no car or pedestrian cast a shadow at all. Declaring the
        // two streams here is what makes the same depth pass repeat them.
        // The transform is CityNative.VS_INSTANCED's, verbatim, so the
        // shadow lands exactly under the geometry the lit pass draws.
        public static const SOLID_INST_VS:String =
            "#version 300 es\n" +
            "layout(location = 0) in vec3 aPos;\n" +
            "layout(location = 3) in vec4 iXform;\n" +
            "layout(location = 4) in vec4 iSize;\n" +
            "uniform mat4 uLightMVP;\n" +
            "void main() {\n" +
            "  float c = cos(iXform.w);\n" +
            "  float s = sin(iXform.w);\n" +
            "  vec3 lp = aPos * iSize.xyz;\n" +
            "  vec3 wp = vec3(iXform.x + lp.x * c + lp.z * s, iXform.y + lp.y, iXform.z - lp.x * s + lp.z * c);\n" +
            "  gl_Position = uLightMVP * vec4(wp, 1.0);\n" +
            "}\n";
        public static const SOLID_FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "out vec4 fragColor;\n" +
            "void main() { fragColor = vec4(gl_FragCoord.z, 0.0, 0.0, 1.0); }\n";

        // The cutout variant: a leaf billboard is an alpha-tested quad, and without
        // sampling its alpha every tree would cast a SOLID rectangle. This is the
        // native analogue of AGALRenderer's _shadowAlphaProgram (D89).
        public static const CUTOUT_VS:String =
            "#version 300 es\n" +
            "layout(location = 0) in vec3 aPos;\n" +
            "layout(location = 2) in vec2 aUV;\n" +
            "uniform mat4 uLightMVP;\n" +
            "out vec2 vUV;\n" +
            "void main() { vUV = aUV; gl_Position = uLightMVP * vec4(aPos, 1.0); }\n";
        public static const CUTOUT_FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "in vec2 vUV;\n" +
            "uniform sampler2D uMap;\n" +
            "uniform float uAlphaTest;\n" +
            "out vec4 fragColor;\n" +
            "void main() {\n" +
            "  if (texture(uMap, vUV).a < uAlphaTest) discard;\n" +
            "  fragColor = vec4(gl_FragCoord.z, 0.0, 0.0, 1.0);\n" +
            "}\n";

        private var _renderer:NativeShaderRenderer;
        private var _context:Context3D;
        private var _native:Object;
        private var _map:TextureBase = null;
        private var _solid:ShaderMaterial;
        private var _solidInst:ShaderMaterial;
        private var _cutout:ShaderMaterial;

        private var _vp:Matrix4 = new Matrix4();
        private var _bias:Matrix4 = new Matrix4();
        private var _sm:Matrix4 = new Matrix4();      // bias * VP, the FS lookup matrix
        private var _mvp:Matrix4 = new Matrix4();     // per-caster scratch
        private var _casters:int = 0;
        private var _instCasters:int = 0;
        private var _logged:Boolean = false;

        public function CityShadow(renderer:NativeShaderRenderer, context:Context3D)
        {
            _renderer = renderer;
            _context = context;
            _native = renderer.context3DNative;

            // NDC [-1,1] -> uv [0,1], Y negated for the top-left texture origin,
            // Z identity (the ortho depth is already [0,1]). See the header.
            var e:Vector.<Number> = _bias.elements;
            e[0] = 0.5; e[1] = 0;    e[2] = 0;  e[3] = 0;
            e[4] = 0;   e[5] = -0.5; e[6] = 0;  e[7] = 0;
            e[8] = 0;   e[9] = 0;    e[10] = 1; e[11] = 0;
            e[12] = 0.5; e[13] = 0.5; e[14] = 0; e[15] = 1;

            _solid = new ShaderMaterial();
            _solid.name = "city-shadow-solid";
            _solid.vertexShader = SOLID_VS;
            _solid.fragmentShader = SOLID_FS;
            _solid.uniforms = { uLightMVP: { value: new Vector.<Number>(16, false) } };

            _solidInst = new ShaderMaterial();
            _solidInst.name = "city-shadow-solid-inst";
            _solidInst.vertexShader = SOLID_INST_VS;
            _solidInst.fragmentShader = SOLID_FS;
            _solidInst.uniforms = { uLightMVP: { value: new Vector.<Number>(16, false) } };

            _cutout = new ShaderMaterial();
            _cutout.name = "city-shadow-cutout";
            _cutout.vertexShader = CUTOUT_VS;
            _cutout.fragmentShader = CUTOUT_FS;
            _cutout.uniforms = {
                uLightMVP:  { value: new Vector.<Number>(16, false) },
                uMap:       { value: null },
                uAlphaTest: { value: 0.5 }
            };
            // uMap is the leaf ALPHA mask, not the depth map: linear filtering
            // of the mask before alphaTest is fine. The depth map itself must
            // NOT be bilinear-filtered across a silhouette edge (that would
            // interpolate two unrelated depths); it is point-sampled where it
            // is bound (CityNativeSet: uShadowMap = "clamp/nearest/none") and
            // the softening is done by the 3x3 PCF in CityNative.FS instead.
            _cutout.samplers = { uMap: "clamp/linear/none" };
        }

        public function get map():TextureBase { return _map; }
        public function get matrix():Vector.<Number> { return _sm.elements; }
        public function get texel():Number { return 1.0 / SIZE; }
        public function get casterCount():int { return _casters; }

        // Render the casters into the map. `enabled` is the panel's shadows knob;
        // when false the pass does nothing and CityNative.FS skips the term.
        public function render(scene:Scene, sun:DirectionalLight, enabled:Boolean):void
        {
            if (!enabled || sun == null || scene == null) return;
            if (_map == null)
            {
                _map = _native["createTexture"](SIZE, SIZE, "r32f", true, false) as TextureBase;
                if (_map == null)
                {
                    trace("[CityShadow] createTexture(r32f) failed; shadows stay off");
                    return;
                }
            }

            // The pass runs before render(), so refresh world matrices here (the
            // base render will do it again; it is idempotent). Traffic and Crowd
            // bake motion into their vertex buffers, but a static caster's matrix
            // must still be current for the light-space product below.
            scene.updateMatrixWorld(true);

            // Light camera: sit at the sun, aim at its target, reuse the ortho
            // frustum SkyRig.setFocus already sized for this shot (LightShadow
            // .updateMatrices r187:213-222, the same math AGALRenderer uses).
            var cam:OrthographicCamera = sun.shadow.camera;
            cam.position.copy(sun.position);
            cam.lookAt(sun.target.position.x, sun.target.position.y, sun.target.position.z);
            cam.updateMatrixWorld(true);
            cam.updateMatrixWorldInverse();
            _vp.multiplyMatrices(cam.projectionMatrix, cam.matrixWorldInverse);
            _sm.multiplyMatrices(_bias, _vp);

            _context.setRenderToTexture(_map, true);
            // Clear to FAR (1.0) so an unoccluded texel never casts a false shadow.
            // Mask 3 = COLOR|DEPTH, the same contract AGAL's shadow clear uses.
            _context.clear(1, 1, 1, 1, 1.0, 0, 3);
            _context.setDepthTest(true, "lessEqual");
            // Packed depth rides the COLOR output: any blend would corrupt it.
            _context.setBlendFactors("one", "zero");
            _casters = 0;
            _instCasters = 0;
            _drawCasters(scene);
            _context.setRenderToBackBuffer();
            // Leave sane defaults for the base pass (it re-applies per material,
            // but its initial clear should not inherit the shadow cull/blend).
            _context.setDepthTest(true, "lessEqual");
            _context.setCulling("back");
            _context.setBlendFactors("one", "zero");

            if (!_logged)
            {
                _logged = true;
                trace("[CityShadow] native R32F shadow map " + SIZE + "x" + SIZE
                      + ", " + _casters + " casters (" + _instCasters + " instanced) on the first frame");
            }
        }

        // Depth-only walk. Only `castShadow` meshes enter the map (the flag is
        // authoritative, exactly as in AGALRenderer._renderShadowObject); a hidden
        // subtree casts nothing.
        private function _drawCasters(object:Object3D):void
        {
            if (!object.visible) return;
            var mesh:Mesh = object as Mesh;
            if (mesh != null && mesh.castShadow && mesh.geometry != null
                && mesh.geometry.getAttribute("position") != null)
            {
                _mvp.multiplyMatrices(_vp, mesh.matrixWorld);
                var mat:ShaderMaterial = mesh.material as ShaderMaterial;
                var cut:Boolean = mat != null && mat.alphaTest > 0
                                  && mesh.geometry.getAttribute("uv") != null;
                // Instanced batches need the variant that reads their two
                // per-instance streams (see SOLID_INST_VS).
                var inst:Boolean = mesh.geometry.getAttribute("iXform") != null;
                var sm:ShaderMaterial = cut ? _cutout : (inst ? _solidInst : _solid);
                sm.uniforms["uLightMVP"].value = _mvp.elements;
                if (cut)
                {
                    // The mirror carries the source's map and alphaTest; read them
                    // through so the cutout matches what the main pass draws.
                    var mu:Object = mat.uniforms;
                    sm.uniforms["uMap"].value = (mu != null && mu["uMap"] != null)
                                                ? mu["uMap"].value : null;
                    sm.uniforms["uAlphaTest"].value = mat.alphaTest;
                }
                // Back-face depth for solid casters (the AGAL shadow convention):
                // storing the FAR side of a closed box keeps its lit face from
                // self-shadowing. A double-sided leaf quad renders both faces.
                var side:int = mat != null ? mat.side : Material.FrontSide;
                _context.setCulling(side == Material.DoubleSide ? "frontAndBack"
                                    : (side == Material.BackSide ? "back" : "front"));
                _renderer.drawNative(mesh, sm);
                _casters++;
                if (inst) _instCasters++;
            }
            var children:Vector.<Object3D> = object.children;
            var n:int = children.length;
            for (var i:int = 0; i < n; i++) _drawCasters(children[i]);
        }
    }
}