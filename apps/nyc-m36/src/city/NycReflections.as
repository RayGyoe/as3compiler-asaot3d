// NycReflections -- batch 40 screen-space reflections (ReprojectedBeauty + SSRNode
// mirror trace + binaryRefine + boxBlur mip chain) and height-map building reflections
// (slop-newyork@3c90d3d js/rendering.js:33-108, js/building-reflections.js,
// three@0.188.0 addons/tsl/display/ReprojectedBeautyNode.js, SSRNode.js,
// addons/tsl/utils/traceLinear.js, addons/tsl/display/boxBlur.js).
//
// Semantics and constants:
//   - Reference render scale is 0.75 at DPR=1; SSR runs at that internal resolution
//     (reference updateResolution: ssrPass.resolutionScale = 0.75 / dpr).
//   - SSR trace: maxDistance=42, thickness=0.85, quality=0.25, binaryRefine=true,
//     blurQuality=1 (3x3 box, separation = mip index), maxLuminance=10, intensity=1.
//     Screen fade in reflections: smoothstep(360,180,dist) and smoothstep(0.75,0.55,rough).
//   - Blurred mip level selection: lod = clamp(roughness*roughness*5, 0, 5). 6 mips (0..5). Every
//     allocated mip level of _ssrBlurRT is rendered each frame so the texture is complete
//     under mip-linear filtering on WebGL2 and D3D12; blur always samples _ssrRawRT
//     (never the render target itself -> no feedback loop).
//   - Height-map reflections: DISTANCE=1100, ROUGHNESS=0.5, STEPS=24, FIRST_STEP=3,
//     STEP_GROWTH=1.2, REFINE=5, PIXEL=0.0013, FLOOR=3.8, BAY=3; building surface lit by
//     sunLight + height-swept shade + sky PMREM. GLSL smoothstep is undefined when
//     edge0 >= edge1, so reference smoothstep(hi,lo,x) uses nycReflSstep (same formula).
//   - Texture UV convention: Stage3D render-target texture UV v=0 is the top row on both
//     D3D12 and WebGL2 in this engine. Fullscreen `suv` is top-down UV, while
//     viewPosFromDepthZ takes bottom-up UV (same as NycDeferred.lightMat passing vUV).
package city
{
    import flash.display.BitmapData;
    import flash.display3D.Context3D;
    import flash.display3D.Context3DNative;
    import flash.display3D.textures.Texture;
    import flash.display3D.textures.TextureBase;

    import asaot.three.NativeShaderRenderer;
    import asaot.three.cameras.Camera;
    import asaot.three.cameras.PerspectiveCamera;
    import asaot.three.materials.Material;
    import asaot.three.materials.ShaderMaterial;
    import asaot.three.math.Matrix4;
    import asaot.three.objects.Mesh;

    public class NycReflections
    {
        public var enabled:Boolean = true;
        public var ssrEnabled:Boolean = true;
        public var ready:Boolean = false;
        public var reflectionTex:Texture = null;
        public var historyTex:Texture = null;
        public var ssrRawTex:Texture = null;
        public var ssrBlurTex:Texture = null;
        public var renderedFrames:int = 0;

        public static const SSR_DISTANCE:Number = 360.0;
        public static const SSR_ROUGHNESS:Number = 0.75;

        private var _n:Context3DNative;
        private var _c:Context3D;
        private var _renderer:NativeShaderRenderer;
        private var _w:int = 0;
        private var _h:int = 0;
        private var _mipLevels:int = 0;
        private var _depthParity:int = 0;
        private var _histValid:Boolean = false;

        private var _historyRT:Texture = null;
        private var _reflectedRT:Texture = null;
        private var _ssrRawRT:Texture = null;
        private var _ssrBlurRT:Texture = null;
        private var _reflRT:Texture = null;
        private var _depthDist0:Texture = null;
        private var _depthDist1:Texture = null;
        private var _fallbackTex:Texture = null;

        private var _projInv:Matrix4 = new Matrix4();

        private var _depthCopyMat:ShaderMaterial;
        private var _historyMat:ShaderMaterial;
        private var _reflectedMat:ShaderMaterial;
        private var _ssrMat:ShaderMaterial;
        private var _ssrCopyMat:ShaderMaterial;
        private var _ssrBlurMat:ShaderMaterial;
        private var _reflMat:ShaderMaterial;

        public static function addSamplerSlots(s:Object):void
        {
            s["uReflTex"] = "clamp/linear/none";
        }

        public static function addUniformSlots(u:Object):void
        {
            u["uReflOn"] = { value: 0 };
            u["uReflTex"] = { value: null };
        }

        private static function identV():Vector.<Number>
        {
            var m:Vector.<Number> = new Vector.<Number>(16, false);
            m[0] = 1; m[5] = 1; m[10] = 1; m[15] = 1;
            return m;
        }

        private static function addS(u:Object, s:Object, name:String, mode:String):void
        {
            u[name] = { value: null };
            s[name] = mode;
        }

        private static function mk(nm:String, vs:String, fs:String, u:Object, s:Object):ShaderMaterial
        {
            var m:ShaderMaterial = new ShaderMaterial();
            m.name = nm;
            m.vertexShader = vs;
            m.fragmentShader = fs;
            m.uniforms = u;
            m.samplers = s;
            m.lights = false;
            m.transparent = false;
            m.depthTest = false;
            m.depthWrite = false;
            m.side = Material.DoubleSide;
            return m;
        }

        public function NycReflections(renderer:NativeShaderRenderer, context:Context3D)
        {
            _renderer = renderer;
            _c = context;
            _n = renderer.context3DNative as Context3DNative;
            if (_n == null) throw new Error("NycReflections requires Context3DNative");

            var vs:String = NycDeferred.FULLSCREEN_VS;
            _fallbackTex = _n.createTexture(1, 1, "rgbaHalfFloat", true, false);

            var uDc:Object = { uUVFlip: { value: 1 }, uNdcZ: { value: [1, 0] }, uProjInv: { value: identV() } };
            var sDc:Object = {};
            addS(uDc, sDc, "uDepth", "clamp/nearest/none");
            _depthCopyMat = mk("ReflDepthDist", vs, buildDepthDistFs(), uDc, sDc);

            var uHi:Object = {
                uUVFlip: { value: 1 }, uNdcZ: { value: [1, 0] }, uProjInv: { value: identV() },
                uSize: { value: [1, 1] }, uHistoryValid: { value: 0 }
            };
            var sHi:Object = {};
            addS(uHi, sHi, "uGVel", "clamp/nearest/none");
            addS(uHi, sHi, "uDepth", "clamp/nearest/none");
            addS(uHi, sHi, "uPrevDepth", "clamp/nearest/none");
            addS(uHi, sHi, "uPrevBeauty", "clamp/linear/none");
            _historyMat = mk("ReflHistory", vs, buildHistoryFs(), uHi, sHi);

            var uRf:Object = { uUVFlip: { value: 1 }, uSize: { value: [1, 1] } };
            var sRf:Object = {};
            addS(uRf, sRf, "uHistory", "clamp/linear/none");
            _reflectedMat = mk("ReflSceneSample", vs, buildReflectedFs(), uRf, sRf);

            var uSt:Object = {
                uUVFlip: { value: 1 }, uNdcZ: { value: [1, 0] },
                uProjInv: { value: identV() }, uProj: { value: identV() },
                uSize: { value: [1, 1] }, uNear: { value: 0.1 },
                uMaxDist: { value: 42.0 }, uThick: { value: 0.85 },
                uQuality: { value: 0.25 }, uMaxLum: { value: 10.0 }
            };
            var sSt:Object = {};
            addS(uSt, sSt, "uDepth", "clamp/nearest/none");
            addS(uSt, sSt, "uGNormal", "clamp/nearest/none");
            addS(uSt, sSt, "uGGloss", "clamp/nearest/none");
            addS(uSt, sSt, "uHistory", "clamp/linear/none");
            _ssrMat = mk("ReflSSRTrace", vs, buildSsrTraceFs(), uSt, sSt);

            var uCp:Object = { uUVFlip: { value: 1 } };
            var sCp:Object = {};
            addS(uCp, sCp, "uSsrSrc", "clamp/linear/none");
            _ssrCopyMat = mk("ReflSSRBlurCopy", vs, buildSsrCopyFs(), uCp, sCp);

            var uBl:Object = { uUVFlip: { value: 1 }, uTexel: { value: [1, 1] }, uSep: { value: 1 } };
            var sBl:Object = {};
            addS(uBl, sBl, "uSsrSrc", "clamp/linear/none");
            _ssrBlurMat = mk("ReflSSRBlurBox", vs, buildSsrBlurFs(), uBl, sBl);

            var uCm:Object = {
                uUVFlip: { value: 1 }, uNdcZ: { value: [1, 0] }, uProjInv: { value: identV() },
                uCamWorld: { value: identV() }, uCamPos: { value: [0, 0, 0] },
                uGridOrigin: { value: [0, 0, 4] }, uGridDim: { value: [1, 1] },
                uSunDir: { value: [0, 1, 0] }, uLightColor: { value: [1, 1, 1] },
                uSkylight: { value: [1, 1, 1] }, uSkyIntensity: { value: 1 },
                uEnvHas: { value: 0 }, uEnvBlend: { value: 0 }, uInteriorGlow: { value: 0.78 },
                uSsrOn: { value: 1 }, uHasCity: { value: 0 }
            };
            var sCm:Object = {};
            addS(uCm, sCm, "uGloss", "clamp/nearest/none");
            addS(uCm, sCm, "uDepth", "clamp/nearest/none");
            addS(uCm, sCm, "uGNormal", "clamp/nearest/none");
            addS(uCm, sCm, "uSsrBlur", "clamp/linear/miplinear");
            addS(uCm, sCm, "uHeights", "clamp/nearest/none");
            addS(uCm, sCm, "uShadeTex", "clamp/nearest/none");
            addS(uCm, sCm, "uEnvAtlas", "clamp/nearest/none");
            addS(uCm, sCm, "uEnvAtlasB", "clamp/nearest/none");
            _reflMat = mk("ReflBuildingCompose", vs, buildComposeFs(), uCm, sCm);
        }

        public function ensureTargets(w:int, h:int):Boolean
        {
            if (w < 1) w = 1;
            if (h < 1) h = 1;
            if (w == _w && h == _h && _reflRT != null) return true;
            disposeTargets();
            _w = w; _h = h;
            var lv:int = 1;
            var mx:int = w > h ? w : h;
            while (mx > 1) { mx = mx >> 1; lv++; }
            _mipLevels = lv;

            _historyRT = _n.createTexture(w, h, "rgbaHalfFloat", true, false);
            _reflectedRT = _n.createTexture(w, h, "rgbaHalfFloat", true, false);
            _ssrRawRT = _n.createTexture(w, h, "rgbaHalfFloat", true, false);
            _ssrBlurRT = _n.createTexture(w, h, "rgbaHalfFloat", true, true);
            _reflRT = _n.createTexture(w, h, "rgbaHalfFloat", true, false);
            _depthDist0 = _n.createTexture(w, h, "rgbaHalfFloat", true, false);
            _depthDist1 = _n.createTexture(w, h, "rgbaHalfFloat", true, false);

            _depthParity = 0;
            _histValid = false;
            ready = false;
            var ok:Boolean = _historyRT != null && _reflectedRT != null && _ssrRawRT != null
                && _ssrBlurRT != null && _reflRT != null && _depthDist0 != null && _depthDist1 != null;
            historyTex = _historyRT;
            ssrRawTex = _ssrRawRT;
            ssrBlurTex = _ssrBlurRT;
            reflectionTex = _reflRT;
            return ok;
        }

        public function disposeTargets():void
        {
            var hasOld:Boolean = _historyRT != null || _reflRT != null || _ssrBlurRT != null;
            if (hasOld && _n != null && _c != null) {
                // D3D12 recycles RTV descriptor slots immediately in s3d_free_texture, while a
                // just-submitted command list may still execute on GPU referencing those slots.
                // Detach all colour/depth targets and run a tiny backbuffer readback (which
                // retires and waits the queue via s3d_batch_end(c, 1) / s3d_wait_idle) before dispose.
                _n.setRenderTargets(null, null, 0);
                var drain:BitmapData = new BitmapData(4, 4, false, 0);
                _c.drawToBitmapData(drain);
                drain.dispose();
            }
            _depthCopyMat.uniforms["uDepth"]["value"] = null;
            _historyMat.uniforms["uDepth"]["value"] = null;
            _historyMat.uniforms["uPrevDepth"]["value"] = null;
            _reflectedMat.uniforms["uHistory"]["value"] = null;
            _ssrMat.uniforms["uHistory"]["value"] = null;
            _ssrCopyMat.uniforms["uSsrSrc"]["value"] = null;
            _ssrBlurMat.uniforms["uSsrSrc"]["value"] = null;
            _reflMat.uniforms["uSsrBlur"]["value"] = null;
            var list:Array = [_historyRT, _reflectedRT, _ssrRawRT, _ssrBlurRT, _reflRT, _depthDist0, _depthDist1];
            for (var i:int = 0; i < list.length; i++) {
                var t:Texture = list[i] as Texture;
                if (t != null) t.dispose();
            }
            _historyRT = null; _reflectedRT = null; _ssrRawRT = null; _ssrBlurRT = null;
            _reflRT = null; _depthDist0 = null; _depthDist1 = null;
            reflectionTex = null; historyTex = null; ssrRawTex = null; ssrBlurTex = null;
            _w = 0; _h = 0; _mipLevels = 0;
            _histValid = false;
            ready = false;
        }

        public function render(fsMesh:Mesh, camera:Camera, opts:Object, w:int, h:int,
                               depthTex:Texture, gNormal:Texture, gVelocity:Texture, gGloss:Texture,
                               prevBeauty:Texture, tables:NycTables, sunShadeTex:TextureBase):Boolean
        {
            if (!enabled) { ready = false; return false; }
            if (!ensureTargets(w, h)) { ready = false; return false; }

            _projInv.copy(camera.projectionMatrix).invert();
            var projInvV:Vector.<Number> = _projInv.elements;
            var projV:Vector.<Number> = camera.projectionMatrix.elements;
            var camWorldV:Vector.<Number> = camera.matrixWorld.elements;
            var isWebGL:Boolean = _c.driverInfo != null && _c.driverInfo.toLowerCase().indexOf("webgl") >= 0;
            var ndcV:Array = isWebGL ? [2.0, -1.0] : [1.0, 0.0];
            var sizeV:Array = [Number(w), Number(h)];

            // 1. Current view-space Z (signed, negative in front) + background flag for next frame's history check.
            var curDD:Texture = _depthParity == 0 ? _depthDist0 : _depthDist1;
            var prevDD:Texture = _depthParity == 0 ? _depthDist1 : _depthDist0;
            _n.setRenderTargets([curDD], null, 0);
            _c.setDepthTest(false, "always");
            _c.setCulling("none");
            _c.setBlendFactors("one", "zero");
            var udc:Object = _depthCopyMat.uniforms;
            udc["uDepth"]["value"] = depthTex;
            udc["uProjInv"]["value"] = projInvV;
            udc["uNdcZ"]["value"] = ndcV;
            udc["uUVFlip"]["value"] = 1.0;
            _nrDraw(fsMesh, _depthCopyMat);

            // 2. ReprojectedBeauty into its own RTT texture (prevBeauty still holds last frame's sceneColor).
            _n.setRenderTargets([_historyRT], null, 0);
            _c.setDepthTest(false, "always");
            var uhi:Object = _historyMat.uniforms;
            uhi["uGVel"]["value"] = gVelocity;
            uhi["uDepth"]["value"] = depthTex;
            uhi["uPrevDepth"]["value"] = prevDD;
            uhi["uPrevBeauty"]["value"] = prevBeauty != null ? prevBeauty : _fallbackTex;
            uhi["uProjInv"]["value"] = projInvV;
            uhi["uNdcZ"]["value"] = ndcV;
            uhi["uSize"]["value"] = sizeV;
            uhi["uUVFlip"]["value"] = 1.0;
            uhi["uHistoryValid"]["value"] = (_histValid && prevBeauty != null) ? 1.0 : 0.0;
            _nrDraw(fsMesh, _historyMat);

            // 3. ReflectedScene sample wrapper (pixel-center snap, alpha*4 clamp 1, screen edge fade).
            _n.setRenderTargets([_reflectedRT], null, 0);
            _c.setDepthTest(false, "always");
            var urf:Object = _reflectedMat.uniforms;
            urf["uHistory"]["value"] = _historyRT;
            urf["uSize"]["value"] = sizeV;
            urf["uUVFlip"]["value"] = 1.0;
            _nrDraw(fsMesh, _reflectedMat);

            // 4 & 5. SSR trace + blur mip chain (skipped entirely when ssrEnabled is false).
            if (ssrEnabled) {
                _n.setRenderTargets([_ssrRawRT], null, 0);
                _c.setDepthTest(false, "always");
                var ust:Object = _ssrMat.uniforms;
                ust["uDepth"]["value"] = depthTex;
                ust["uGNormal"]["value"] = gNormal;
                ust["uGGloss"]["value"] = gGloss;
                ust["uHistory"]["value"] = _reflectedRT;
                ust["uProjInv"]["value"] = projInvV;
                ust["uProj"]["value"] = projV;
                ust["uNdcZ"]["value"] = ndcV;
                ust["uSize"]["value"] = sizeV;
                ust["uNear"]["value"] = (camera is PerspectiveCamera) ? Number((camera as PerspectiveCamera).near) : 0.1;
                ust["uUVFlip"]["value"] = 1.0;
                _nrDraw(fsMesh, _ssrMat);

                // three SSRNode: base mip 0 + 5 mip entries (mips 0..5; getBlurredTextureNode mips = 5).
                var blurMips:int = _mipLevels < 6 ? _mipLevels : 6;
                for (var mi:int = 0; mi < blurMips; mi++) {
                    _n.setRenderTargets([_ssrBlurRT], null, mi);
                    _c.setDepthTest(false, "always");
                    if (mi == 0) {
                        _ssrCopyMat.uniforms["uSsrSrc"]["value"] = _ssrRawRT;
                        _ssrCopyMat.uniforms["uUVFlip"]["value"] = 1.0;
                        _nrDraw(fsMesh, _ssrCopyMat);
                    } else {
                        var ubl:Object = _ssrBlurMat.uniforms;
                        ubl["uSsrSrc"]["value"] = _ssrRawRT;
                        ubl["uTexel"]["value"] = [1.0 / Number(w), 1.0 / Number(h)];
                        ubl["uSep"]["value"] = mi;
                        ubl["uUVFlip"]["value"] = 1.0;
                        _nrDraw(fsMesh, _ssrBlurMat);
                    }
                }
            }

            // 6. Building reflections compose (SSR + height-map city + sky PMREM fallback).
            _n.setRenderTargets([_reflRT], null, 0);
            _c.setDepthTest(false, "always");
            _c.setCulling("none");
            _c.setBlendFactors("one", "zero");
            var ucm:Object = _reflMat.uniforms;
            ucm["uGloss"]["value"] = gGloss;
            ucm["uDepth"]["value"] = depthTex;
            ucm["uGNormal"]["value"] = gNormal;
            ucm["uSsrBlur"]["value"] = _ssrBlurRT;
            ucm["uHeights"]["value"] = (tables != null && tables.heightMap != null) ? tables.heightMap : _fallbackTex;
            ucm["uShadeTex"]["value"] = sunShadeTex != null ? sunShadeTex : _fallbackTex;
            var ea:Texture = opts != null ? (opts["envAtlasA"] as Texture) : null;
            if (ea == null && opts != null) ea = opts["envAtlas"] as Texture;
            var eb:Texture = opts != null ? (opts["envAtlasB"] as Texture) : null;
            if (eb == null) eb = ea;
            ucm["uEnvAtlas"]["value"] = ea != null ? ea : _fallbackTex;
            ucm["uEnvAtlasB"]["value"] = eb != null ? eb : _fallbackTex;
            ucm["uEnvHas"]["value"] = ea != null ? 1 : 0;
            ucm["uEnvBlend"]["value"] = opts != null && opts["envBlend"] !== undefined ? Number(opts["envBlend"]) : 0.0;
            ucm["uProjInv"]["value"] = projInvV;
            ucm["uNdcZ"]["value"] = ndcV;
            ucm["uCamWorld"]["value"] = camWorldV;
            ucm["uCamPos"]["value"] = [camWorldV[12], camWorldV[13], camWorldV[14]];
            var hmOk:Boolean = tables != null && tables.heightMap != null && tables.hmW > 0 && tables.hmH > 0;
            ucm["uGridOrigin"]["value"] = hmOk ? [tables.hmMinX, tables.hmMinZ, tables.hmCell > 0 ? tables.hmCell : 4.0] : [0, 0, 4];
            ucm["uGridDim"]["value"] = hmOk ? [Number(tables.hmW), Number(tables.hmH)] : [1, 1];
            ucm["uHasCity"]["value"] = (hmOk && sunShadeTex != null) ? 1 : 0;
            ucm["uSsrOn"]["value"] = ssrEnabled ? 1 : 0;

            var ls:Object = (opts != null && opts["lightState"] != null) ? opts["lightState"] : LightPresets.presetState(0, null);
            var ld:Array = ls["lightDir"] as Array;
            var sx:Number = Number(ld[0]), sy:Number = Number(ld[1]), sz:Number = Number(ld[2]);
            var slen:Number = Math.sqrt(sx * sx + sy * sy + sz * sz);
            if (slen > 1e-6) { sx /= slen; sy /= slen; sz /= slen; } else { sy = 1.0; }
            ucm["uSunDir"]["value"] = [sx, sy, sz];
            var lc:Array = ls["lightColor"] as Array;
            var li:Number = Number(ls["lightIntensity"]);
            ucm["uLightColor"]["value"] = [Number(lc[0]) * li, Number(lc[1]) * li, Number(lc[2]) * li];
            var hs:Array = ls["hemiSky"] as Array;
            var hi:Number = Number(ls["hemiIntensity"]);
            ucm["uSkylight"]["value"] = [Number(hs[0]) * hi, Number(hs[1]) * hi, Number(hs[2]) * hi];
            ucm["uSkyIntensity"]["value"] = Number(ls["envIntensity"]);
            ucm["uInteriorGlow"]["value"] = ls["interiorGlow"] !== undefined ? Number(ls["interiorGlow"]) : 0.78;
            ucm["uUVFlip"]["value"] = 1.0;
            _nrDraw(fsMesh, _reflMat);

            _depthParity = 1 - _depthParity;
            _histValid = true;
            ready = true;
            renderedFrames++;
            return true;
        }

        private function _nrDraw(fsMesh:Mesh, m:ShaderMaterial):void
        {
            if (_renderer != null) _renderer.drawNative(fsMesh, m);
        }

        // --- GLSL builders ---

        private static function baseFs(samplersDecl:String, extraUniforms:String, extraLib:String, mainBody:String):String
        {
            return "#version 300 es\n" +
                "precision highp float;\n" +
                "in vec2 vUV;\n" +
                "uniform float uUVFlip;\n" +
                samplersDecl +
                extraUniforms +
                "out vec4 fragColor;\n" +
                NycShaderLib.COMMON +
                "float nycReflSstep(float e0, float e1, float x) { float t = clamp((x - e0) / (e1 - e0), 0.0, 1.0); return t * t * (3.0 - 2.0 * t); }\n" +
                "vec3 reflViewPos(vec2 uvTop, float rawD, mat4 pinv, vec2 nz) { return viewPosFromDepthZ(vec2(uvTop.x, 1.0 - uvTop.y), rawD, pinv, nz.x, nz.y); }\n" +
                extraLib +
                "void main() {\n" + mainBody + "}\n";
        }

        private static function buildDepthDistFs():String
        {
            return baseFs(
                "uniform sampler2D uDepth;\n",
                "uniform vec2 uNdcZ;\nuniform mat4 uProjInv;\n",
                "",
                "  vec2 suv = (uUVFlip > 0.5) ? vec2(vUV.x, 1.0 - vUV.y) : vUV;\n" +
                "  float d = textureLod(uDepth, suv, 0.0).r;\n" +
                "  vec3 vp = reflViewPos(suv, d, uProjInv, uNdcZ);\n" +
                "  fragColor = vec4(vp.z, isBgDepth(d) ? 0.0 : 1.0, 0.0, 1.0);\n"
            );
        }

        private static function buildHistoryFs():String
        {
            return baseFs(
                "uniform sampler2D uGVel; uniform sampler2D uDepth; uniform sampler2D uPrevDepth; uniform sampler2D uPrevBeauty;\n",
                "uniform vec2 uNdcZ; uniform mat4 uProjInv; uniform vec2 uSize; uniform float uHistoryValid;\n",
                "",
                "  vec2 suv = (uUVFlip > 0.5) ? vec2(vUV.x, 1.0 - vUV.y) : vUV;\n" +
                "  vec3 vel = textureLod(uGVel, suv, 0.0).xyz;\n" +
                "  float depth = textureLod(uDepth, suv, 0.0).r;\n" +
                "  float curNegZ = reflViewPos(suv, depth, uProjInv, uNdcZ).z;\n" +
                "  float expectedZ = curNegZ - vel.z;\n" +
                "  ivec2 texel = ivec2(suv * uSize);\n" +
                "  ivec2 maxT = ivec2(uSize) - ivec2(1);\n" +
                "  vec2 uvR = (vec2(clamp(texel + ivec2(1, 0), ivec2(0), maxT)) + 0.5) / uSize;\n" +
                "  vec2 uvL = (vec2(clamp(texel + ivec2(-1, 0), ivec2(0), maxT)) + 0.5) / uSize;\n" +
                "  vec2 uvU = (vec2(clamp(texel + ivec2(0, -1), ivec2(0), maxT)) + 0.5) / uSize;\n" +
                "  vec2 uvD = (vec2(clamp(texel + ivec2(0, 1), ivec2(0), maxT)) + 0.5) / uSize;\n" +
                "  float zR = reflViewPos(uvR, textureLod(uDepth, uvR, 0.0).r, uProjInv, uNdcZ).z - textureLod(uGVel, uvR, 0.0).z;\n" +
                "  float zL = reflViewPos(uvL, textureLod(uDepth, uvL, 0.0).r, uProjInv, uNdcZ).z - textureLod(uGVel, uvL, 0.0).z;\n" +
                "  float zU = reflViewPos(uvU, textureLod(uDepth, uvU, 0.0).r, uProjInv, uNdcZ).z - textureLod(uGVel, uvU, 0.0).z;\n" +
                "  float zD = reflViewPos(uvD, textureLod(uDepth, uvD, 0.0).r, uProjInv, uNdcZ).z - textureLod(uGVel, uvD, 0.0).z;\n" +
                "  float ar = zR - expectedZ; float bl = expectedZ - zL;\n" +
                "  float ad = zD - expectedZ; float bu = expectedZ - zU;\n" +
                "  vec2 slope = vec2(abs(ar) < abs(bl) ? ar : bl, abs(ad) < abs(bu) ? ad : bu);\n" +
                "  vec2 historyUV = suv - vel.xy * vec2(0.5, -0.5);\n" +
                "  vec2 pixel = historyUV * uSize - 0.5;\n" +
                "  vec2 baseP = floor(pixel);\n" +
                "  vec2 fracP = pixel - baseP;\n" +
                "  bool valid = (uHistoryValid > 0.5) && !isBgDepth(depth) && historyUV.x >= 0.0 && historyUV.y >= 0.0 && historyUV.x <= 1.0 && historyUV.y <= 1.0;\n" +
                "  float pixelDepth = abs(uProjInv[1][1]) * abs(expectedZ) * 3.0 / uSize.y;\n" +
                "  float tolerance = max(pixelDepth, 0.001);\n" +
                "  vec3 color = vec3(0.0);\n" +
                "  float support = 0.0;\n" +
                "  for (int yy = 0; yy <= 1; yy++) {\n" +
                "    for (int xx = 0; xx <= 1; xx++) {\n" +
                "      vec2 off = vec2(float(xx), float(yy));\n" +
                "      vec2 tapUV = (baseP + off + 0.5) / uSize;\n" +
                "      vec4 pd = textureLod(uPrevDepth, tapUV, 0.0);\n" +
                "      float tapNegZ = pd.r;\n" +
                "      float tapExpectedZ = expectedZ + dot(slope, off - fracP);\n" +
                "      bool accepted = (pd.g > 0.5) && (abs(tapNegZ - tapExpectedZ) <= tolerance);\n" +
                "      float wx = (xx == 0) ? (1.0 - fracP.x) : fracP.x;\n" +
                "      float wy = (yy == 0) ? (1.0 - fracP.y) : fracP.y;\n" +
                "      float w = wx * wy * (accepted ? 1.0 : 0.0);\n" +
                "      color += textureLod(uPrevBeauty, tapUV, 0.0).rgb * w;\n" +
                "      support += w;\n" +
                "    }\n" +
                "  }\n" +
                "  fragColor = valid ? vec4(color / max(support, 1e-6), support) : vec4(0.0);\n"
            );
        }

        private static function buildReflectedFs():String
        {
            return baseFs(
                "uniform sampler2D uHistory;\n",
                "uniform vec2 uSize;\n",
                "",
                "  vec2 suv = (uUVFlip > 0.5) ? vec2(vUV.x, 1.0 - vUV.y) : vUV;\n" +
                "  vec2 cuv = (floor(suv * uSize) + 0.5) / uSize;\n" +
                "  vec4 lit = textureLod(uHistory, cuv, 0.0);\n" +
                "  float edge = min(min(suv.x, 1.0 - suv.x), min(suv.y, 1.0 - suv.y));\n" +
                "  fragColor = vec4(lit.rgb, min(1.0, lit.a * 4.0) * smoothstep(0.0, 0.1, edge));\n"
            );
        }

        private static function buildSsrCopyFs():String
        {
            return baseFs(
                "uniform sampler2D uSsrSrc;\n", "",
                "",
                "  vec2 suv = (uUVFlip > 0.5) ? vec2(vUV.x, 1.0 - vUV.y) : vUV;\n" +
                "  fragColor = textureLod(uSsrSrc, suv, 0.0);\n"
            );
        }

        private static function buildSsrBlurFs():String
        {
            // boxBlur with size=blurQuality=1 (3x3) and separation=uSep sampling base mip 0.
            return baseFs(
                "uniform sampler2D uSsrSrc;\n",
                "uniform vec2 uTexel; uniform float uSep;\n",
                "",
                "  vec2 suv = (uUVFlip > 0.5) ? vec2(vUV.x, 1.0 - vUV.y) : vUV;\n" +
                "  vec4 sum = vec4(0.0);\n" +
                "  float sep = max(uSep, 1.0);\n" +
                "  for (int j = -1; j <= 1; j++) {\n" +
                "    for (int i = -1; i <= 1; i++) {\n" +
                "      sum += textureLod(uSsrSrc, suv + vec2(float(i), float(j)) * uTexel * sep, 0.0);\n" +
                "    }\n" +
                "  }\n" +
                "  fragColor = sum / 9.0;\n"
            );
        }

        private static function buildSsrTraceFs():String
        {
            var extra:String =
                "uniform vec2 uNdcZ; uniform mat4 uProjInv; uniform mat4 uProj; uniform vec2 uSize;\n" +
                "uniform float uNear; uniform float uMaxDist; uniform float uThick; uniform float uQuality; uniform float uMaxLum;\n";
            var lib:String =
                "vec3 ssrRayPt(float s, vec3 org, vec3 endP, mat4 pinv, vec2 nz) { return reflViewPos(mix(org.xy, endP.xy, s), mix(org.z, endP.z, s), pinv, nz); }\n" +
                "float ssrPtLineDist(vec3 p, vec3 a, vec3 b) { return length(cross(p - a, p - b)) / max(length(b - a), 1e-6); }\n" +
                "void ssrReach(vec2 uvS, float raw, float thick, mat4 pinv, vec2 nz, vec3 vp0, vec3 d1, out vec3 vP, out float away, out float tk) {\n" +
                "  vP = reflViewPos(uvS, raw, pinv, nz);\n" +
                "  vec3 vpRight = reflViewPos(uvS + vec2(1.0 / uSize.x, 0.0), raw, pinv, nz);\n" +
                "  float minT = (vpRight.x - vP.x) * 3.0;\n" +
                "  away = ssrPtLineDist(vP, vp0, d1);\n" +
                "  tk = max(minT, thick);\n" +
                "}\n";
            // Note: ssrReach references uSize (declared in extraUniforms before extraLib).
            var body:String =
                "  vec2 suv = (uUVFlip > 0.5) ? vec2(vUV.x, 1.0 - vUV.y) : vUV;\n" +
                "  vec2 uvPos = (floor(suv * uSize) + 0.5) / uSize;\n" +
                "  float depth = textureLod(uDepth, uvPos, 0.0).r;\n" +
                "  vec2 gloss = textureLod(uGGloss, uvPos, 0.0).rg;\n" +
                "  float metalN = (gloss.x > " + (1.0 - SSR_ROUGHNESS).toFixed(2) + ") ? gloss.y : 0.0;\n" +
                "  if (isBgDepth(depth) || metalN <= 0.0) { fragColor = vec4(0.0); return; }\n" +
                "  vec3 viewPosition = reflViewPos(uvPos, depth, uProjInv, uNdcZ);\n" +
                "  vec3 viewNormal = unpackNormalOct(textureLod(uGNormal, uvPos, 0.0).rg);\n" +
                "  vec3 viewIncidentDir = normalize(viewPosition);\n" +
                "  vec3 viewReflectDir = normalize(reflect(viewIncidentDir, viewNormal));\n" +
                "  float maxReflectRayLen = uMaxDist / max(dot(-viewIncidentDir, viewNormal), 1e-4);\n" +
                "  vec3 d1viewPosition = viewPosition + viewReflectDir * maxReflectRayLen;\n" +
                "  if (d1viewPosition.z > -uNear) {\n" +
                "    float tNear = (-uNear - viewPosition.z) / (abs(viewReflectDir.z) < 1e-6 ? (viewReflectDir.z < 0.0 ? -1e-6 : 1e-6) : viewReflectDir.z);\n" +
                "    d1viewPosition = viewPosition + viewReflectDir * tNear;\n" +
                "  }\n" +
                "  vec3 origin = vec3(uvPos, depth);\n" +
                "  vec4 clipEnd = uProj * vec4(d1viewPosition, 1.0);\n" +
                "  float wEnd = abs(clipEnd.w) < 1e-6 ? 1e-6 : clipEnd.w;\n" +
                "  vec3 ndcEnd = clipEnd.xyz / wEnd;\n" +
                "  vec3 rayEnd = vec3(ndcEnd.x * 0.5 + 0.5, 0.5 - ndcEnd.y * 0.5, (ndcEnd.z - uNdcZ.y) / uNdcZ.x);\n" +
                "  vec2 extent = rayEnd.xy - uvPos;\n" +
                "  vec2 exitT = vec2(extent.x >= 0.0 ? (1.0 - uvPos.x) : uvPos.x, extent.y >= 0.0 ? (1.0 - uvPos.y) : uvPos.y) / max(abs(extent), vec2(1e-9));\n" +
                "  vec3 endP = mix(origin, rayEnd, min(min(exitT.x, exitT.y), 1.0));\n" +
                "  vec2 pixels = abs(endP.xy - uvPos) * uSize;\n" +
                "  int totalStep = max(int(trunc(max(pixels.x, pixels.y) * uQuality)), 1);\n" +
                "  vec3 delta = endP - origin;\n" +
                "  bool hit = false;\n" +
                "  vec2 hitUV = vec2(0.0);\n" +
                "  float hitRaw = 0.0, hitS = 0.0, hitPrevS = 0.0;\n" +
                "  bool hitPrevInFront = false;\n" +
                "  float prevS = 0.0;\n" +
                "  bool prevInFront = true;\n" +
                "  int marchN = totalStep - 1;\n" +
                "  for (int i = 0; i < 1024; i++) {\n" +
                "    if (i >= marchN) break;\n" +
                "    float s = float(i + 1) / float(totalStep);\n" +
                "    vec2 sampleUV = origin.xy + delta.xy * s;\n" +
                "    if (s > 1.0 || sampleUV.x < 0.0 || sampleUV.y < 0.0 || sampleUV.x > 1.0 || sampleUV.y > 1.0) break;\n" +
                "    float raw = textureLod(uDepth, sampleUV, 0.0).r;\n" +
                "    bool inFront = (origin.z + delta.z * s) < raw;\n" +
                "    float lastS = prevS;\n" +
                "    bool lastInFront = prevInFront;\n" +
                "    prevS = s;\n" +
                "    prevInFront = inFront;\n" +
                "    if (!inFront) {\n" +
                "      vec3 vP; float away; float tk;\n" +
                "      ssrReach(sampleUV, raw, uThick, uProjInv, uNdcZ, viewPosition, d1viewPosition, vP, away, tk);\n" +
                "      float tol = max(tk, distance(ssrRayPt(lastS, origin, endP, uProjInv, uNdcZ), ssrRayPt(s, origin, endP, uProjInv, uNdcZ)));\n" +
                "      bool acc = !isBgDepth(raw) && (away <= tol) && (dot(viewReflectDir, unpackNormalOct(textureLod(uGNormal, sampleUV, 0.0).rg)) < 0.0);\n" +
                "      if (acc) { hit = true; hitUV = sampleUV; hitRaw = raw; hitS = s; hitPrevS = lastS; hitPrevInFront = lastInFront; break; }\n" +
                "    }\n" +
                "  }\n" +
                "  if (hit && hitPrevInFront) {\n" +
                "    for (int b = 0; b < 8; b++) {\n" +
                "      float s = (hitPrevS + hitS) * 0.5;\n" +
                "      vec2 sampleUV = origin.xy + delta.xy * s;\n" +
                "      float raw = textureLod(uDepth, sampleUV, 0.0).r;\n" +
                "      bool inFront = (origin.z + delta.z * s) < raw;\n" +
                "      if (!inFront && dot(viewReflectDir, unpackNormalOct(textureLod(uGNormal, sampleUV, 0.0).rg)) < 0.0) hitS = s;\n" +
                "      else hitPrevS = s;\n" +
                "    }\n" +
                "    hitUV = origin.xy + delta.xy * hitS;\n" +
                "    hitRaw = textureLod(uDepth, hitUV, 0.0).r;\n" +
                "  }\n" +
                "  vec4 outputC = vec4(0.0);\n" +
                "  if (hit) {\n" +
                "    vec3 vP; float away; float tk;\n" +
                "    ssrReach(hitUV, hitRaw, uThick, uProjInv, uNdcZ, viewPosition, d1viewPosition, vP, away, tk);\n" +
                "    bool validHit = !isBgDepth(hitRaw) && (away <= tk) && (dot(viewReflectDir, unpackNormalOct(textureLod(uGNormal, hitUV, 0.0).rg)) < 0.0);\n" +
                "    if (validHit) {\n" +
                "      float distPP = dot(viewNormal, vP - viewPosition);\n" +
                "      if (distPP <= uMaxDist) {\n" +
                "        vec4 rc = textureLod(uHistory, hitUV, 0.0);\n" +
                "        vec3 wc = rc.rgb * rc.a;\n" +
                "        float cov = rc.a;\n" +
                "        float ratio = 1.0 - distPP / uMaxDist;\n" +
                "        float fade = ratio * ratio;\n" +
                "        wc *= fade;\n" +
                "        cov *= min(fade, 1.0);\n" +
                "        outputC = vec4(wc, cov);\n" +
                "      }\n" +
                "    }\n" +
                "  }\n" +
                "  float lum = max(dot(outputC.rgb, vec3(0.2126, 0.7152, 0.0722)), 1e-4);\n" +
                "  outputC.rgb *= min(uMaxLum / lum, 1.0);\n" +
                "  fragColor = max(outputC, vec4(0.0));\n";
            return baseFs("uniform sampler2D uDepth; uniform sampler2D uGNormal; uniform sampler2D uGGloss; uniform sampler2D uHistory;\n", extra, lib, body);
        }

        private static function buildComposeFs():String
        {
            var extra:String =
                "uniform vec2 uNdcZ; uniform mat4 uProjInv; uniform mat4 uCamWorld; uniform vec3 uCamPos;\n" +
                "uniform vec3 uGridOrigin; uniform vec2 uGridDim; uniform vec3 uSunDir;\n" +
                "uniform vec3 uLightColor; uniform vec3 uSkylight; uniform float uSkyIntensity;\n" +
                "uniform int uEnvHas; uniform float uEnvBlend; uniform float uInteriorGlow;\n" +
                "uniform float uSsrOn; uniform float uHasCity;\n";
            var samplers:String =
                "uniform sampler2D uGloss; uniform sampler2D uDepth; uniform sampler2D uGNormal; uniform sampler2D uSsrBlur;\n" +
                "uniform sampler2D uHeights; uniform sampler2D uShadeTex; uniform sampler2D uEnvAtlas; uniform sampler2D uEnvAtlasB;\n";
            var lib:String =
                "float nycReflHash(float seed) {\n" +
                "  uint st = uint(max(seed, 0.0)) * 747796405u + 2891336453u;\n" +
                "  uint wd = (st >> ((st >> 28u) + 4u)) ^ st;\n" +
                "  wd = wd * 277803737u;\n" +
                "  uint res = (wd >> 22u) ^ wd;\n" +
                "  return float(res) * (1.0 / 4294967296.0);\n" +
                "}\n" +
                "float lookHeights(vec2 xz) {\n" +
                "  vec2 atF = floor((xz - uGridOrigin.xy) / uGridOrigin.z);\n" +
                "  ivec2 at = ivec2(atF);\n" +
                "  ivec2 dim = ivec2(uGridDim);\n" +
                "  bool inside = at.x >= 0 && at.y >= 0 && at.x < dim.x && at.y < dim.y;\n" +
                "  return inside ? texelFetch(uHeights, clamp(at, ivec2(0), dim - ivec2(1)), 0).r : 0.0;\n" +
                "}\n" +
                "float lookShade(vec2 xz) {\n" +
                "  vec2 atF = floor((xz - uGridOrigin.xy) / uGridOrigin.z);\n" +
                "  ivec2 at = ivec2(atF);\n" +
                "  ivec2 dim = ivec2(uGridDim);\n" +
                "  bool inside = at.x >= 0 && at.y >= 0 && at.x < dim.x && at.y < dim.y;\n" +
                "  return inside ? texelFetch(uShadeTex, clamp(at, ivec2(0), dim - ivec2(1)), 0).r : 0.0;\n" +
                "}\n" +
                "vec4 traceCityRefl(vec3 origin, vec3 direction, float distanceM, float spread) {\n" +
                "  vec4 result = vec4(0.0);\n" +
                "  float nearT = 0.0; float farT = 0.0; float stepT = 3.0;\n" +
                "  float leftB = 0.0; float hit = 0.0;\n" +
                "  for (int i = 0; i < 24; i++) {\n" +
                "    farT += stepT;\n" +
                "    stepT *= 1.2;\n" +
                "    vec3 p = origin + direction * farT;\n" +
                "    if (p.y < 0.0) { hit = 2.0; break; }\n" +
                "    bool inside = lookHeights(p.xz) > p.y;\n" +
                "    if (inside && leftB > 0.0) { hit = 1.0; break; }\n" +
                "    if (!inside) leftB = 1.0;\n" +
                "    nearT = farT;\n" +
                "  }\n" +
                "  float pi = 3.14159265359;\n" +
                "  if (hit > 1.5) {\n" +
                "    float tG = origin.y / (abs(direction.y) < 1e-6 ? -1e-6 : direction.y);\n" +
                "    vec3 p = origin + direction * tG;\n" +
                "    float lit = nycReflSstep(3.0, 0.0, lookShade(p.xz)) * max(uSunDir.y, 0.0);\n" +
                "    result = vec4((uLightColor * lit + uSkylight * 0.35) * (0.14 / pi), 1.0);\n" +
                "  } else if (hit > 0.5) {\n" +
                "    for (int r = 0; r < 5; r++) {\n" +
                "      float halfT = (nearT + farT) * 0.5;\n" +
                "      vec3 p = origin + direction * halfT;\n" +
                "      if (lookHeights(p.xz) > p.y) farT = halfT; else nearT = halfT;\n" +
                "    }\n" +
                "    vec3 inWall = origin + direction * farT;\n" +
                "    vec3 before = origin + direction * nearT;\n" +
                "    float top = lookHeights(inWall.xz);\n" +
                "    bool onRoof = top < before.y;\n" +
                "    bool throughX = lookHeights(vec2(inWall.x, before.z)) > inWall.y;\n" +
                "    vec3 normal = onRoof ? vec3(0.0, 1.0, 0.0) : (throughX ? vec3(-sign(direction.x), 0.0, 0.0) : vec3(0.0, 0.0, -sign(direction.z)));\n" +
                "    vec2 corner = uGridOrigin.xy;\n" +
                "    float cell = uGridOrigin.z;\n" +
                "    vec2 side = (floor((inWall.xz - corner) / cell) + vec2(direction.x < 0.0 ? 1.0 : 0.0, direction.z < 0.0 ? 1.0 : 0.0)) * cell + corner;\n" +
                "    float exactT = onRoof ? ((top - origin.y) / (abs(direction.y) < 1e-6 ? 1e-6 : direction.y))\n" +
                "      : (throughX ? ((side.x - origin.x) / (abs(direction.x) < 1e-6 ? 1e-6 : direction.x))\n" +
                "                  : ((side.y - origin.z) / (abs(direction.z) < 1e-6 ? 1e-6 : direction.z)));\n" +
                "    farT = clamp(exactT, nearT - 0.5, farT);\n" +
                "    vec3 p = origin + direction * farT;\n" +
                "    float dark = lookShade(p.xz + normal.xz * cell);\n" +
                "    float lit = nycReflSstep(dark - 2.0, dark + 2.0, p.y + 2.0) * max(dot(normal, uSunDir), 0.0);\n" +
                "    vec3 light = uLightColor * lit + uSkylight * mix(0.25, 0.8, smoothstep(0.0, 70.0, p.y));\n" +
                "    float building = fract(top * 7.31);\n" +
                "    bool glassy = building > 0.6;\n" +
                "    vec3 wall = mix(vec3(0.46, 0.4, 0.33), vec3(0.3, 0.13, 0.09), smoothstep(0.35, 0.4, building));\n" +
                "    vec2 grid = vec2((throughX ? p.z : p.x) / 3.0, p.y / 3.8);\n" +
                "    vec2 inBay = fract(grid);\n" +
                "    float width = glassy ? 0.44 : 0.24;\n" +
                "    float height = glassy ? 0.4 : 0.3;\n" +
                "    float pane = nycReflSstep(width + 0.04, width - 0.04, abs(inBay.x - 0.5)) * nycReflSstep(height + 0.04, height - 0.04, abs(inBay.y - 0.5));\n" +
                "    float pixel = farT * spread + (farT + distanceM) * 0.0013;\n" +
                "    float detail = nycReflSstep(1.4, 0.4, pixel);\n" +
                "    float windows = onRoof ? 0.0 : mix(width * height * 4.0, pane, detail);\n" +
                "    vec3 color = mix(glassy ? vec3(0.2, 0.22, 0.24) : wall, vec3(0.05, 0.06, 0.07), windows);\n" +
                "    vec2 cellF = floor(grid);\n" +
                "    float random = nycReflHash(abs(cellF.x + cellF.y * 157.0 + top * 31.0));\n" +
                "    float lamp = smoothstep(0.78, 1.0, random);\n" +
                "    vec3 glow = mix(vec3(1.0, 0.7, 0.38), vec3(0.8, 0.86, 1.0), fract(random * 57.0) > 0.75 ? 1.0 : 0.0) * mix(0.11, lamp, detail) * windows * uInteriorGlow * 0.45;\n" +
                "    result = vec4(light * color / pi + glow, 1.0);\n" +
                "  }\n" +
                "  return result;\n" +
                "}\n";
            var body:String =
                "  vec2 suv = (uUVFlip > 0.5) ? vec2(vUV.x, 1.0 - vUV.y) : vUV;\n" +
                "  vec2 gloss = textureLod(uGloss, suv, 0.0).rg;\n" +
                "  float roughness = 1.0 - gloss.x;\n" +
                "  float rawD = textureLod(uDepth, suv, 0.0).r;\n" +
                "  vec2 encoded = textureLod(uGNormal, suv, 0.0).rg;\n" +
                "  vec4 result = vec4(0.0);\n" +
                "  if (gloss.y > 0.0 && !isBgDepth(rawD)) {\n" +
                "    vec3 viewPosition = reflViewPos(suv, rawD, uProjInv, uNdcZ);\n" +
                "    float distanceM = -viewPosition.z;\n" +
                "    float spread = length(fwidth(encoded)) * 2.0 + max(roughness * roughness - 0.015, 0.0);\n" +
                "    float lod = clamp(roughness * roughness * 5.0, 0.0, 5.0);\n" +
                "    vec4 found = (uSsrOn > 0.5) ? textureLod(uSsrBlur, suv, lod) : vec4(0.0);\n" +
                "    found *= nycReflSstep(" + SSR_DISTANCE.toFixed(1) + ", " + (SSR_DISTANCE * 0.5).toFixed(1) + ", distanceM)\n" +
                "      * nycReflSstep(" + SSR_ROUGHNESS.toFixed(2) + ", 0.55, roughness);\n" +
                "    result = found;\n" +
                "    float amount = nycReflSstep(1100.0, 550.0, distanceM) * nycReflSstep(0.5, 0.3, roughness) * (1.0 - found.a);\n" +
                "    if (amount > 0.01 && uHasCity > 0.5) {\n" +
                "      vec3 normalV = unpackNormalOct(encoded);\n" +
                "      vec3 posW = (uCamWorld * vec4(viewPosition, 1.0)).xyz;\n" +
                "      vec3 normW = normalize(mat3(uCamWorld) * normalV);\n" +
                "      vec3 dirW = reflect(normalize(posW - uCamPos), normW);\n" +
                "      vec4 city = traceCityRefl(posW + normW * 0.5, dirW, distanceM, spread);\n" +
                "      vec3 sky = (uEnvHas != 0 ? nycPmremBlend(uEnvAtlas, uEnvAtlasB, uEnvBlend, dirW, roughness) * uSkyIntensity : vec3(0.0))\n" +
                "        + uSkylight * smoothstep(-0.2, 0.2, dirW.y) / 3.14159265359;\n" +
                "      result += vec4(mix(sky, city.rgb, city.a), 1.0) * amount;\n" +
                "    }\n" +
                "  }\n" +
                "  fragColor = result;\n";
            return baseFs(samplers, extra, NycShaderLib.PMREM_ATLAS + NycShaderLib.AERIAL_FOG + lib, body);
        }
    }
}
