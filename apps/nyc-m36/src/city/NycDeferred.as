// NycDeferred -- nyc-m36 batch 36 (roadmap P1 / threejs-gap.md §3.1-§3.4):
// 6-MRT G-buffer at resolutionScale = min(0.75, 1/dpr), the reference's own
// `samples <= 1` deferred-lighting branch, and the Forward scene pass sharing
// the G-buffer's depth32f attachment without clearing color or depth.
//
// Pass order (reference deferred.js:79-361):
//   1. G-buffer pass -> 6 attachments + shared depth32f. Opaque standard mirrors
//      write emissive / oct normal / velocity.xy=0 & z=viewZ & a=AO / sqrt(albedo)
//      & a=0 (deferred coverage) / gloss=(1-rough, metal) / |octN|^2*0.5. Targets
//      clear to (0,0,0,1) (surface.a=1 -> coverage = 1-surface.a = 0 on sky).
//      Ground asphalt, tree/foliage materials, unlit (sky dome, signs), custom-
//      lighting materials and transparent materials stay in Forward, matching
//      deferred.js's layer split. Facade normal maps are batch 42's job; batch 36
//      stores geometric view-space normals.
//   2. Deferred lighting (one full-screen triangle, samples<=1 branch -> no
//      edge/neighbor separation). r188 MeshStandard physical BRDF (GGX + DFG LUT
//      + Fdez-Aguera computeMultiscattering + multiBounceOcclusion + specular AO),
//      sun (with current CityShadow PCF until batch 38 PCSS), HemisphereLight
//      (exact irradiance + radianceAt Student-t lobe), environment IBL from the
//      16-slice PMREM atlas (samplePmremAtlas), and lighting.js's exact aerial
//      height fog + Henyey-Greenstein sun inscatter (MIE_DIRECTIONAL_G = 0.7).
//      `linearDebug = true` (or opts.linear) sets uToneMode=0 / uEncodeSrgb=0 to
//      output raw linear HDR for probe verification (and later post batch 37).
//   3. Lighting color -> sceneColor copy (DeferredBackground equivalent), then
//      Forward meshes drawn with drawNative on setRenderTargets([sceneColor],
//      sharedDepth) with NO clear. Background copy runs with setDepthTest(false,
//      "always") (no DSV attached -> never touches shared depth). Depth state is
//      applied per material from depthTest/depthWrite/blending/side because
//      drawNative deliberately does not apply AGAL material state.
//
// TRANSITION (explicit, batch 37/38/41-43 own the replacements):
//   - `lightingColor` / `sceneColor` currently hold display-encoded sRGB in batch
//     36 so Forward's CityNative.FS (which tone-maps and sRGB-encodes per material
//     today) composites 1:1 over deferred pixels; present pass is a plain
//     bilinear upscale 0.75->1.0. Batch 37 switches deferred lighting AND Forward
//     materials to linear HDR and moves AgX + sRGB + auto-exposure + LOOKS +
//     Bloom + FSR1 to the single post chain.
//   - Sun shadows still read CityShadow's 3x3 PCF R32F map (batch 38 = two-level
//     PCSS + heightmap `shade`). GTAO (batch 39), SSR (batch 40) and motion
//     vectors (velocity.xy currently 0) plug into the already-allocated
//     attachments/uniform slots without reworking the pipeline.
package city
{
    import flash.display3D.Context3D;
    import flash.display3D.Context3DNative;
    import flash.display3D.textures.Texture;
    import flash.display3D.textures.TextureBase;

    import flash.utils.Dictionary;

    import asaot.three.AGALRenderer;
    import asaot.three.NativeShaderRenderer;
    import asaot.three.cameras.Camera;
    import asaot.three.core.BufferAttribute;
    import asaot.three.core.BufferGeometry;
    import asaot.three.core.Object3D;
    import asaot.three.materials.Material;
    import asaot.three.materials.MeshBasicMaterial;
    import asaot.three.materials.ShaderMaterial;
    import asaot.three.materials.ToneMappingChunks;
    import asaot.three.math.Color;
    import asaot.three.math.Matrix4;
    import asaot.three.objects.Mesh;

    public class NycDeferred
    {
        public var scale:Number = 0.75;
        public var linearDebug:Boolean = false;

        public var gOut:Texture = null;
        public var gNormal:Texture = null;
        public var gVelocity:Texture = null;
        public var gSurface:Texture = null;
        public var gGloss:Texture = null;
        public var gNormalSq:Texture = null;
        public var depthTex:Texture = null;
        public var lightingColor:Texture = null;
        public var sceneColor:Texture = null;

        public var width:int = 0;
        public var height:int = 0;
        public var gbMeshCount:int = 0;
        public var fwdMeshCount:int = 0;

        public var lightMat:ShaderMaterial = null;
        public var presentMat:ShaderMaterial = null;
        public var sky:NycSky = null;
        public var post:NycPost = null;
        public var postEnabled:Boolean = true;
        public var aoEnabled:Boolean = true;
        public var streetLightEnabled:Boolean = true;
        public var screenLightEnabled:Boolean = true;
        public var gtao:NycAo = null;
        public var streetLight:NycStreetLight = null;
        public var screenLight:NycScreenLight = null;
        public var tables:NycTables = null;
        public var gbCustomMeshCount:int = 0;
                public var skyEnabled:Boolean = true;

        private var _fwdLinMats:Dictionary = new Dictionary();
        private var _sunShadow:NycSunShadow = null;
        private var _fwdShadowOn:Boolean = true;
        private var _warmedUp:Boolean = false;
        private var _fCamWorld:Vector.<Number> = null;
        private var _fProjInv:Vector.<Number> = null;
        private var _fCamPos:Array = null;
        private var _fHazeDir:Array = null;
        private var _fHazeC:Array = null;
        private var _fEnvA:TextureBase = null;
        private var _fEnvB:TextureBase = null;
        private var _fHasEnv:int = 0;
        private var _fEnvBlend:Number = 0.0;
        private var _fFogD:Number = 0.0;
        private var _fFogH:Number = 900.0;
        private var _fFallbackFog:Array = [0.5, 0.5, 0.5];

        private var _nr:NativeShaderRenderer = null;
        private var _c:Context3D = null;
        private var _n:Context3DNative = null;

        private var _gbColors:Array = null;
        private var _lightColors:Array = null;
        private var _sceneColors:Array = null;
        private var _dfgFallback:Texture = null;

        private var _fsMesh:Mesh = null;
        private var _gbClearMat:ShaderMaterial = null;
        private var _copyMat:ShaderMaterial = null;
        private var _gbMats:Array = null;
        private var _fwdFallbackMat:ShaderMaterial = null;

        private var _projInv:Matrix4 = new Matrix4();
        private var _loggedStats:Boolean = false;
        private var _backW:int = 0;
        private var _backH:int = 0;

        private var _gbList:Array = [];
        private var _fwdOpaque:Array = [];
        public var reflectionsEnabled:Boolean = true;
        public var ssrEnabled:Boolean = true;
        public var reflections:NycReflections = null;
        private var _gbPrevModel:Dictionary = new Dictionary();
        private var _prevProjM:Vector.<Number> = null;
        private var _prevViewM:Vector.<Number> = null;
        private var _fwdTrans:Array = [];
        private var _distCache:Dictionary = new Dictionary();

        public static function resolutionScaleForDpr(dpr:Number):Number
        {
            if (!(dpr > 0)) dpr = 1.0;
            return Math.min(0.75, 1.0 / dpr);
        }

        public static function computeDprScale(stageW:int, backW:int, dprOverride:Number = 0):Number
        {
            if (dprOverride > 0) return resolutionScaleForDpr(dprOverride);
            var dpr:Number = (stageW > 0 && backW > 0) ? (Number(backW) / Number(stageW)) : 1.0;
            return resolutionScaleForDpr(dpr);
        }

        public function NycDeferred(renderer:NativeShaderRenderer, context:Context3D)
        {
            _nr = renderer;
            _c = context;
            _n = renderer.context3DNative as Context3DNative;
            if (_n == null) throw new Error("NycDeferred requires Context3DNative on NativeShaderRenderer");

            var g:BufferGeometry = new BufferGeometry();
            g.setAttribute("position", new BufferAttribute(makeVec([-1, 3, 0, -1, -1, 0, 3, -1, 0]), 3));
            g.setIndex(new BufferAttribute(makeVec([0, 1, 2]), 1));
            _fsMesh = new Mesh(g, null);
            _fsMesh.frustumCulled = false;

            _gbClearMat = makeMat("DeferredGBufferClear", FULLSCREEN_VS, FS_GB_CLEAR, {}, {});
            // Stage3D render-target texture UV v=0 is the top row on BOTH D3D12 and WebGL2
            // in this engine (verified by probes/nyc-deferred on both backends);
            // FULLSCREEN_VS vUV is bottom-up NDC UV, so sampling textures uses 1-vUV.y.
            var uvf:Number = 1.0;
            _copyMat = makeMat("DeferredBackground", FULLSCREEN_VS, FS_COPY,
                               { uSrc: { value: null }, uUVFlip: { value: uvf } }, { uSrc: "clamp/linear/none" });
            presentMat = makeMat("DeferredPresent", FULLSCREEN_VS, FS_COPY,
                                 { uSrc: { value: null }, uUVFlip: { value: uvf } }, { uSrc: "clamp/linear/none" });
            lightMat = makeMat("DeferredLighting", FULLSCREEN_VS, buildLightingFs(),
                               buildLightUniforms(),
                               { uGOutput: "clamp/nearest/none", uGNormal: "clamp/nearest/none",
                                 uGVelocity: "clamp/nearest/none", uGSurface: "clamp/nearest/none",
                                 uGGloss: "clamp/nearest/none", uDepth: "clamp/nearest/none",
                                 uDfgLut: "clamp/linear/none", uEnvAtlas: "clamp/nearest/none",
                                 uReflTex: "clamp/linear/none" });
            NycReflections.addUniformSlots(lightMat.uniforms);
            reflections = new NycReflections(renderer, context);
            lightMat.uniforms["uUVFlip"]["value"] = uvf;
            _gbMats = [buildGbMat(0), buildGbMat(1), buildGbMat(2), buildGbMat(3)];
            _dfgFallback = _n.createTexture(16, 16, "rg16f", false, false);
            lightMat.samplers["uEnvAtlasB"] = "clamp/nearest/none";
            NycSunShadow.addSamplerSlots(lightMat.samplers);
            gtao = new NycAo(_nr, _c);
            streetLight = new NycStreetLight(_nr, _c);
            screenLight = new NycScreenLight(_nr, _c);
            NycAo.addSamplerSlots(lightMat.samplers);
            NycStreetLight.addSamplerSlots(lightMat.samplers);
            NycScreenLight.addSamplerSlots(lightMat.samplers);
            NycAo.addUniformSlots(lightMat.uniforms);
            NycStreetLight.addUniformSlots(lightMat.uniforms);
            NycScreenLight.addUniformSlots(lightMat.uniforms);
            NycScreenLight.addVolumeMinSizeSlots(lightMat.uniforms);
            var lsCnt:int = 0;
            for (var lsKey:String in lightMat.samplers) lsCnt++;
            trace("[NycDeferred] batch40 lightMat sampler slots=" + lsCnt);
            trace("[NycDeferred] batch41 custom G-buffer program cache active, templates=" + NycFacadeMaterials.programCount() + "/" + NycFacadeMaterials.MAX_PROGRAMS);
            sky = new NycSky(context, _n);
            post = new NycPost(renderer, context);
        }

        public function loadScreenLight(baseV2Url:String, onReady:Function = null, onFail:Function = null):void
        {
            if (screenLight != null) screenLight.loadFromBase(baseV2Url, onReady, onFail);
        }

        public function ensureTargets(backW:int, backH:int):Boolean
        {
            var ws:int = int(Math.round(Number(backW) * scale));
            var hs:int = int(Math.round(Number(backH) * scale));
            if (ws < 1) ws = 1;
            if (hs < 1) hs = 1;
            if (ws == width && hs == height && gOut != null && depthTex != null) return true;

            disposeTargets();
            width = ws;
            height = hs;
            gOut = _n.createTexture(ws, hs, "rgbaHalfFloat", true, false);
            gNormal = _n.createTexture(ws, hs, "rg16f", true, false);
            gVelocity = _n.createTexture(ws, hs, "rgbaHalfFloat", true, false);
            gSurface = _n.createTexture(ws, hs, "bgra", true, false);
            gGloss = _n.createTexture(ws, hs, "bgra", true, false);
            gNormalSq = _n.createTexture(ws, hs, "r8", true, false);
            depthTex = _n.createDepthTexture(ws, hs, "depth32f");
            lightingColor = _n.createTexture(ws, hs, "rgbaHalfFloat", true, false);
            sceneColor = _n.createTexture(ws, hs, "rgbaHalfFloat", true, false);
            _gbColors = [gOut, gNormal, gVelocity, gSurface, gGloss, gNormalSq];
            _lightColors = [lightingColor];
            _sceneColors = [sceneColor];
            return gOut != null && gNormal != null && gVelocity != null && gSurface != null
                && gGloss != null && gNormalSq != null && depthTex != null
                && lightingColor != null && sceneColor != null;
        }

        private function disposeTargets():void
        {
            var list:Array = [gOut, gNormal, gVelocity, gSurface, gGloss, gNormalSq, depthTex, lightingColor, sceneColor];
            for (var i:int = 0; i < list.length; i++) {
                var t:Texture = list[i] as Texture;
                if (t != null) t.dispose();
            }
            gOut = null; gNormal = null; gVelocity = null; gSurface = null;
            gGloss = null; gNormalSq = null; depthTex = null;
            lightingColor = null; sceneColor = null;
            _gbColors = null; _lightColors = null; _sceneColors = null;
            width = 0; height = 0;
        }

        public function render(sceneRoot:Object3D, camera:Camera, opts:Object):void
        {
            if (sceneRoot == null || camera == null) return;
            var bw:int = _c.backBufferWidth;
            var bh:int = _c.backBufferHeight;
            if (bw < 1 || bh < 1) {
                if (opts != null && opts["backW"] !== undefined) { bw = int(opts["backW"]); bh = int(opts["backH"]); }
            }
            _backW = bw; _backH = bh;
            if (!ensureTargets(bw, bh)) {
                trace("[NycDeferred] FATAL: target creation failed at " + width + "x" + height);
                return;
            }
            sceneRoot.updateMatrixWorld(true);
            camera.updateMatrixWorld(true);
            camera.updateMatrixWorldInverse();
            _nr.setDrawCamera(camera);

            var warmList:Array = [];
            var doWarm:Boolean = !_warmedUp && (opts == null || opts["warmup"] !== false);
            if (doWarm) {
                _warmedUp = true;
                collectFrustumDisabled(sceneRoot, warmList);
                trace("[NycDeferred] shader warmup frame: " + warmList.length + " culled meshes included");
            }
            if (opts != null && opts["sunShadow"] != null) _sunShadow = opts["sunShadow"] as NycSunShadow;
            var reflOnB:Boolean = (opts != null && opts["reflections"] != null) ? Boolean(opts["reflections"]) : reflectionsEnabled;
            var ssrOnB:Boolean = (opts != null && opts["ssr"] != null) ? Boolean(opts["ssr"]) : ssrEnabled;
            reflectionsEnabled = reflOnB;
            ssrEnabled = ssrOnB;
            renderGBuffer(sceneRoot, camera, opts);
            if (reflections != null) {
                reflections.enabled = reflOnB;
                reflections.ssrEnabled = ssrOnB;
                if (reflOnB) {
                    var tRefl:NycTables = (opts != null && opts["tables"] != null) ? (opts["tables"] as NycTables) : tables;
                    var shadeRefl:Texture = null;
                    if (_sunShadow != null && _sunShadow.shadeTexture != null) shadeRefl = _sunShadow.shadeTexture as Texture;
                    reflections.render(_fsMesh, camera, opts, width, height, depthTex, gNormal, gVelocity, gGloss, sceneColor, tRefl, shadeRefl);
                }
            }
            renderLighting(camera, opts);
            renderForward(sceneRoot, camera, opts);
            for (var wi:int = 0; wi < warmList.length; wi++) {
                (warmList[wi] as Mesh).frustumCulled = true;
            }
            var linearPass:Boolean = linearDebug || (opts != null && opts["linear"] == true);
            if (linearPass || !(postEnabled && post != null)) {
                presentToBackBuffer();
            } else {
                var dtMs:Number = opts != null && opts["dt"] !== undefined ? Number(opts["dt"]) : (1.0 / 60.0);
                post.renderPost(_fsMesh, sceneColor, dtMs, width, height, bw, bh);
            }
            if (!_loggedStats) {
                _loggedStats = true;
                trace("[NycDeferred] first frame stats: size=" + width + "x" + height + " gbMeshes=" + gbMeshCount + " gbCustom=" + gbCustomMeshCount + " fwdMeshes=" + fwdMeshCount + " driver=" + _c.driverInfo);
            }

            _c.setDepthTest(true, "lessEqual");
            _c.setCulling("none");
            _c.setBlendFactors("one", "zero");
        }

        public function renderGBuffer(sceneRoot:Object3D, camera:Camera, opts:Object):int
        {
            collect(sceneRoot, camera);
            _n.setRenderTargets(_gbColors, depthTex, 0);
            _c.clear(0, 0, 0, 1, 1.0, 0, 3);
            _c.setDepthTest(false, "always");
            _c.setBlendFactors("one", "zero");
            _c.setCulling("none");

            // Deterministic clear draw (depthTest false / depthWrite false so the
            // cleared depth 1.0 in shared depthTex is NOT overwritten by a fullscreen
            // quad; the draw still consumes the deferred color clear on all 6 MRTs): writes exact clear constants to
            // all 6 attachments and depth 1.0 immediately on both backends, and
            // consumes the deferred clear state even when there are 0 G-buffer meshes.
            _nr.drawNative(_fsMesh, _gbClearMat);

            var curProjV:Vector.<Number> = copyVec16(camera.projectionMatrix.elements);
            var curViewV:Vector.<Number> = copyVec16(camera.matrixWorldInverse.elements);
            var prevProjV:Vector.<Number> = _prevProjM != null ? _prevProjM : curProjV;
            var prevViewV:Vector.<Number> = _prevViewM != null ? _prevViewM : curViewV;
            var nextModels:Dictionary = new Dictionary();

            var n:int = _gbList.length;
            gbCustomMeshCount = 0;
            for (var i:int = 0; i < n; i++) {
                var mesh:Mesh = _gbList[i] as Mesh;
                var src:ShaderMaterial = mesh.material as ShaderMaterial;
                var kind:int = instKindOf(mesh);
                var gm:ShaderMaterial = _gbMats[kind] as ShaderMaterial;
                if (src != null && src.name != null && src.name.indexOf("GbCustom_") == 0) {
                    gm = src;
                    fillCustomGbUniforms(gm, prevProjV, prevViewV, mesh, nextModels, camera, opts);
                    _c.setCulling(AGALRenderer.cullingFor(src.side));
                    _c.setDepthTest(true, "lessEqual");
                    _nr.drawNative(mesh, gm);
                    gbCustomMeshCount++;
                    continue;
                }
                copyGbUniforms(src, gm);
                fillGbVelocityUniforms(gm, prevProjV, prevViewV, curProjV, mesh, nextModels);
                gm.uniforms["uForwardSurface"]["value"] = 0.0;
                gm.uniforms["uGbReflect"]["value"] = 0.0;
                _c.setCulling(AGALRenderer.cullingFor(src.side));
                _c.setDepthTest(true, "lessEqual");
                _nr.drawNative(mesh, gm);
            }
            // Reference deferred.js G-buffer also draws opaque forward surfaces for normal /
            // velocity / gloss / depth, writing surface = vec4(0,0,0,1) so lightingPass skips them.
            // Here forward-owned CityNative surfaces (wet asphalt, ground, etc.) trace SSR in G-buffer
            // and are still shaded by renderForward into sceneColor.
            var drawnTrace:int = 0;
            for (var fi:int = 0; fi < _fwdOpaque.length; fi++) {
                var fmesh:Mesh = _fwdOpaque[fi] as Mesh;
                var fsm:ShaderMaterial = fmesh.material as ShaderMaterial;
                if (!isForwardTraceSurface(fmesh, fsm)) continue;
                var fkind:int = instKindOf(fmesh);
                var fgm:ShaderMaterial = _gbMats[fkind] as ShaderMaterial;
                copyGbUniforms(fsm, fgm);
                fillGbVelocityUniforms(fgm, prevProjV, prevViewV, curProjV, fmesh, nextModels);
                fgm.uniforms["uForwardSurface"]["value"] = 1.0;
                // SSR traces wet forward surfaces via the 1/255 metalness floor (deferred.js gloss:
                // metalness > 0 ? max(metalness, 1/255) : 0) regardless of the legacy planar mirror flag.
                fgm.uniforms["uGbReflect"]["value"] = reflectionsEnabled ? 1.0 : 0.0;
                _c.setCulling(AGALRenderer.cullingFor(fsm.side));
                _c.setDepthTest(true, "lessEqual");
                _nr.drawNative(fmesh, fgm);
                drawnTrace++;
            }
            _gbPrevModel = nextModels;
            _prevProjM = curProjV;
            _prevViewM = curViewV;
            gbMeshCount = n;
            return n;
        }

        private function fillGbVelocityUniforms(gm:ShaderMaterial, prevProjV:Vector.<Number>, prevViewV:Vector.<Number>, curProjV:Vector.<Number>, mesh:Mesh, nextModels:Dictionary):void
        {
            var u:Object = gm.uniforms;
            u["uPrevProj"]["value"] = prevProjV;
            u["uPrevView"]["value"] = prevViewV;
            var pm:Vector.<Number> = _gbPrevModel[mesh] as Vector.<Number>;
            u["uPrevModel"]["value"] = pm != null ? pm : mesh.matrixWorld.elements;
            var curM:Vector.<Number> = copyVec16(mesh.matrixWorld.elements);
            nextModels[mesh] = curM;
        }

        // Batch 41: per-material custom G-buffer programs (NycFacadeMaterials).
        // The shared template material IS drawn directly (one program per key);
        // only frame/mesh state (velocity, camera pos, interior glow, noise table)
        // is refreshed per draw so per-building look stays in vertex attributes.
        private function fillCustomGbUniforms(gm:ShaderMaterial, prevProjV:Vector.<Number>, prevViewV:Vector.<Number>,
                                             mesh:Mesh, nextModels:Dictionary, camera:Camera, opts:Object):void
        {
            var u:Object = gm.uniforms;
            u["uPrevProj"]["value"] = prevProjV;
            u["uPrevView"]["value"] = prevViewV;
            var pm:Vector.<Number> = _gbPrevModel[mesh] as Vector.<Number>;
            u["uPrevModel"]["value"] = pm != null ? pm : mesh.matrixWorld.elements;
            nextModels[mesh] = copyVec16(mesh.matrixWorld.elements);
            if (u["uCamPos"] != null && camera != null) {
                var ce:Vector.<Number> = camera.matrixWorld.elements;
                put3(u, "uCamPos", ce[12], ce[13], ce[14]);
            }
            var ls:Object = (opts != null && opts["lightState"] != null) ? opts["lightState"] : null;
            if (ls == null) ls = LightPresets.presetState(0, null);
            if (u["uInteriorGlow"] != null && ls != null && ls["interiorGlow"] !== undefined) {
                u["uInteriorGlow"]["value"] = Number(ls["interiorGlow"]);
            }
            if (u["uRoadWetness"] != null && ls != null && ls["roadWetness"] !== undefined) {
                u["uRoadWetness"]["value"] = Number(ls["roadWetness"]);
            }
            if (ls != null && u["uSkyHorizon"] != null && ls["skyHorizon"] != null) u["uSkyHorizon"]["value"] = ls["skyHorizon"];
            if (ls != null && u["uSkyTop"] != null && ls["skyTop"] != null) u["uSkyTop"]["value"] = ls["skyTop"];
            if (u["uNoise"] != null) {
                u["uNoise"]["value"] = (tables != null && tables.noiseTable != null) ? tables.noiseTable : _dfgFallback;
            }
        }

        private static function isForwardTraceSurface(mesh:Mesh, sm:ShaderMaterial):Boolean
        {
            if (mesh == null || sm == null || sm.uniforms == null) return false;
            if (sm.transparent || !sm.depthWrite) return false;
            var u:Object = sm.uniforms;
            return u["uRoughness"] != null && u["uColor"] != null && u["uEmissive"] != null
                && u["uEmissiveIntensity"] != null && u["uMetalness"] != null && u["uOpacity"] != null
                && u["uAlphaTest"] != null && u["uHasMap"] != null && u["uHasEmissiveMap"] != null
                && u["uMap"] != null && u["uEmissiveMap"] != null;
        }

        public function renderLighting(camera:Camera, opts:Object):void
        {
            var aoOnB:Boolean = (opts != null && opts["ao"] != null) ? Boolean(opts["ao"]) : aoEnabled;
            var slOnB:Boolean = (opts != null && opts["streetLight"] != null) ? Boolean(opts["streetLight"]) : streetLightEnabled;
            var scrOnB:Boolean = (opts != null && opts["screenLight"] != null) ? Boolean(opts["screenLight"]) : screenLightEnabled;
            var tLoc:NycTables = (opts != null && opts["tables"] != null) ? (opts["tables"] as NycTables) : tables;
            if (tLoc != null) tables = tLoc;
            var sunShB:NycSunShadow = (opts != null && opts["sunShadow"] != null) ? (opts["sunShadow"] as NycSunShadow) : _sunShadow;
            if (sunShB != null) _sunShadow = sunShB;
            var aoFW:int = _backW > 0 ? _backW : Math.max(1, int(Math.round(Number(width) / Math.max(scale, 0.01))));
            var aoFH:int = _backH > 0 ? _backH : Math.max(1, int(Math.round(Number(height) / Math.max(scale, 0.01))));
            if (opts != null && opts["aoFullW"] != null) aoFW = int(opts["aoFullW"]);
            if (opts != null && opts["aoFullH"] != null) aoFH = int(opts["aoFullH"]);
            if (gtao != null) gtao.render(depthTex, gNormal, width, height, aoFW, aoFH, camera, aoOnB);
            var lsB:Object = (opts != null && opts["lightState"] != null) ? opts["lightState"] : null;
            if (lsB == null) lsB = LightPresets.presetState(0, null);
            var ldB:Array = lsB["lightDir"] as Array;
            var shadeTexB:Texture = (sunShB != null && sunShB.shadeTexture != null) ? (sunShB.shadeTexture as Texture) : null;
            var shadeVerB:Number = sunShB != null ? Number(sunShB.shadeSweepCount) : 0;
            var camE:Vector.<Number> = camera.matrixWorld.elements;
            if (streetLight != null) streetLight.update(Number(camE[12]), Number(camE[14]), Number(ldB[0]), Number(ldB[1]), Number(ldB[2]), tLoc, shadeTexB, shadeVerB, slOnB);
            var tSecB:Number = (opts != null && opts["time"] != null) ? Number(opts["time"]) : 0.0;
            if (screenLight != null) screenLight.update(tSecB, scrOnB);

            _n.setRenderTargets(_lightColors, null, 0);
            _c.setDepthTest(false, "always");
            _c.setBlendFactors("one", "zero");
            _c.setCulling("none");
            resetGBufferRasterState();

            _projInv.copy(camera.projectionMatrix).invert();
            var projInvV:Vector.<Number> = _projInv.elements;
            var camWorldV:Vector.<Number> = camera.matrixWorld.elements;
            var isWebGL:Boolean = _c.driverInfo != null && _c.driverInfo.toLowerCase().indexOf("webgl") >= 0;
            var ndcV:Array = isWebGL ? [2.0, -1.0] : [1.0, 0.0];

            var u:Object = lightMat.uniforms;
            u["uGOutput"]["value"] = gOut;
            u["uGNormal"]["value"] = gNormal;
            u["uGVelocity"]["value"] = gVelocity;
            u["uGSurface"]["value"] = gSurface;
            u["uGGloss"]["value"] = gGloss;
            u["uDepth"]["value"] = depthTex;
            u["uProjInv"]["value"] = projInvV;
            u["uCamWorld"]["value"] = camWorldV;
            u["uNdcZ"]["value"] = ndcV;
            put3(u, "uCamPos", camWorldV[12], camWorldV[13], camWorldV[14]);

            var ls:Object = (opts != null && opts["lightState"] != null) ? opts["lightState"] : null;
            if (ls == null) ls = LightPresets.presetState(0, null);
            var lightDir:Array = ls["lightDir"] as Array;
            var lc:Array = ls["lightColor"] as Array;
            var hs:Array = ls["hemiSky"] as Array;
            var hg:Array = ls["hemiGround"] as Array;
            var li:Number = Number(ls["lightIntensity"]);
            var hi:Number = Number(ls["hemiIntensity"]);
            put3(u, "uSunDir", Number(lightDir[0]), Number(lightDir[1]), Number(lightDir[2]));
            put3(u, "uLightColor", Number(lc[0]) * li, Number(lc[1]) * li, Number(lc[2]) * li);
            put3(u, "uHazeSunColor", Number(lc[0]) * li * 0.5, Number(lc[1]) * li * 0.5, Number(lc[2]) * li * 0.5);
            put3(u, "uHemiSky", Number(hs[0]) * hi, Number(hs[1]) * hi, Number(hs[2]) * hi);
            put3(u, "uHemiGround", Number(hg[0]) * hi, Number(hg[1]) * hi, Number(hg[2]) * hi);
            put3(u, "uHemiDir", 0.0, 1.0, 0.0);
            if (gtao != null) {
                u["uAoTex"]["value"] = (aoOnB && gtao.aoOut != null) ? gtao.aoOut : depthTex;
                var aoArr:Array = u["uAoMisc"]["value"] as Array;
                aoArr[0] = (aoOnB && gtao.aoOut != null) ? 1 : 0; aoArr[1] = 0; aoArr[2] = 0; aoArr[3] = 0;
            }
            if (streetLight != null) { u["uStreetVol"]["value"] = streetLight.volTex; streetLight.fillLightUniforms(u); }
            if (screenLight != null) {
                u["uScreenVol"]["value"] = screenLight.volTex;
                screenLight.fillLightUniforms(u); screenLight.fillVolumeMinSizeUniforms(u);
            }

            var envAtlas:TextureBase = opts != null ? (opts["envAtlasA"] as TextureBase) : null;
            if (envAtlas == null) envAtlas = opts != null ? (opts["envAtlas"] as TextureBase) : null;
            var envAtlasB:TextureBase = opts != null ? (opts["envAtlasB"] as TextureBase) : null;
            if (envAtlasB == null) envAtlasB = envAtlas;
            var dfg:TextureBase = opts != null ? (opts["dfgLut"] as TextureBase) : null;
            u["uEnvAtlas"]["value"] = envAtlas != null ? envAtlas : _dfgFallback;
            u["uEnvAtlasB"]["value"] = envAtlasB != null ? envAtlasB : _dfgFallback;
            u["uEnvBlend"]["value"] = opts != null && opts["envBlend"] !== undefined ? Number(opts["envBlend"]) : 0.0;
            u["uDfgLut"]["value"] = (dfg != null) ? dfg : _dfgFallback;
            u["uEnvHas"]["value"] = (envAtlas != null) ? 1 : 0;
            u["uEnvIntensity"]["value"] = Number(ls["envIntensity"]);
            u["uFogDensity"]["value"] = Number(ls["fogDensity"]);
            u["uFogHeight"]["value"] = 900.0;
            var fc:Array = ls["fogColor"] as Array;
            put3(u, "uFogColor", Number(fc[0]), Number(fc[1]), Number(fc[2]));

            var reflReadyB:Boolean = reflectionsEnabled && reflections != null && reflections.ready && reflections.reflectionTex != null;
            u["uReflTex"]["value"] = reflReadyB ? reflections.reflectionTex : _dfgFallback;
            u["uReflOn"]["value"] = reflReadyB ? 1.0 : 0.0;
            u["uShadowOn"]["value"] = 0;
            if (opts != null && opts["sunShadow"] != null) _sunShadow = opts["sunShadow"] as NycSunShadow;
            var csmEnabled:Boolean = (opts == null || opts["shadowOn"] === undefined || opts["shadowOn"] == null || opts["shadowOn"] == true);
            if (_sunShadow != null) _sunShadow.fillUniforms(u, csmEnabled);
            else NycSunShadow.clearUniforms(u, _dfgFallback);

            var linear:Boolean = linearDebug || (opts != null && opts["linear"] == true);
            u["uToneMode"]["value"] = linear ? 0 : (opts != null && opts["toneMode"] !== undefined ? int(opts["toneMode"]) : 4);
            u["toneMappingExposure"]["value"] = linear ? 1.0 : (opts != null && opts["toneMappingExposure"] !== undefined ? Number(opts["toneMappingExposure"]) : 1.0);
            u["uEncodeSrgb"]["value"] = 0.0;

            _nr.drawNative(_fsMesh, lightMat);
        }

        public function renderForward(sceneRoot:Object3D, camera:Camera, opts:Object):int
        {
            _projInv.copy(camera.projectionMatrix).invert();
            _fCamWorld = camera.matrixWorld.elements;
            _fProjInv = _projInv.elements;
            _fCamPos = [_fCamWorld[12], _fCamWorld[13], _fCamWorld[14]];
            var ls:Object = (opts != null && opts["lightState"] != null) ? opts["lightState"] : LightPresets.presetState(0, null);
            var lightDir:Array = ls["lightDir"] as Array;
            var lc:Array = ls["lightColor"] as Array;
            var li:Number = Number(ls["lightIntensity"]);
            _fHazeDir = lightDir;
            _fHazeC = [Number(lc[0]) * li * 0.5, Number(lc[1]) * li * 0.5, Number(lc[2]) * li * 0.5];
            _fFogD = Number(ls["fogDensity"]);
            _fFogH = 900.0;
            _fFallbackFog = ls["fogColor"] as Array;
            var ea:TextureBase = opts != null ? (opts["envAtlasA"] as TextureBase) : null;
            if (ea == null) ea = opts != null ? (opts["envAtlas"] as TextureBase) : null;
            var eb:TextureBase = opts != null ? (opts["envAtlasB"] as TextureBase) : null;
            if (eb == null) eb = ea;
            _fHasEnv = ea != null ? 1 : 0;
            _fEnvA = ea != null ? ea : _dfgFallback;
            _fEnvB = eb != null ? eb : _dfgFallback;
            _fEnvBlend = opts != null && opts["envBlend"] !== undefined ? Number(opts["envBlend"]) : 0.0;
            if (opts != null && opts["sunShadow"] != null) _sunShadow = opts["sunShadow"] as NycSunShadow;
            _fwdShadowOn = (opts == null || opts["shadowOn"] === undefined || opts["shadowOn"] == null || opts["shadowOn"] == true);
            _fwdReflOn = (reflectionsEnabled && reflections != null && reflections.ready && reflections.reflectionTex != null) ? 1.0 : 0.0;
            _fwdReflTex = _fwdReflOn > 0.5 ? reflections.reflectionTex : _dfgFallback;

            _n.setRenderTargets(_sceneColors, depthTex, 0);
            _c.setBlendFactors("one", "zero");
            _c.setCulling("none");
            _c.setDepthTest(false, "always");
            _copyMat.uniforms["uSrc"]["value"] = lightingColor;
            _nr.drawNative(_fsMesh, _copyMat);
            // NycSky fullscreen pass on background depth pixels (DSV = null so uDepth
            // sampling never aliases an attached depth render target on D3D12/WebGL2).
            if (skyEnabled && sky != null && (opts == null || opts["sky"] !== false)) {
                _n.setRenderTargets(_sceneColors, null, 0);
                _c.setDepthTest(false, "always");
                _c.setCulling("none");
                _c.setBlendFactors("one", "zero");
                                var tSec:Number = opts != null && opts["time"] !== undefined ? Number(opts["time"]) : 0.0;
                sky.fillUniforms(depthTex, _fCamWorld, _fProjInv, camera.projectionMatrix.elements[5], height, tSec, ls);
                _nr.drawNative(_fsMesh, sky.material);
            }

            _n.setRenderTargets(_sceneColors, depthTex, 0);
            _c.setBlendFactors("one", "zero");
            _c.setCulling("none");

            var drawn:int = 0;
            var n:int = _fwdOpaque.length;
            for (var i:int = 0; i < n; i++) {
                drawForwardMesh(_fwdOpaque[i] as Mesh, opts);
                drawn++;
            }
            var nt:int = _fwdTrans.length;
            for (var j:int = 0; j < nt; j++) {
                drawForwardMesh(_fwdTrans[j] as Mesh, opts);
                drawn++;
            }
            fwdMeshCount = drawn;
            return drawn;
        }

        public function presentToBackBuffer():void
        {
            _n.setBackBuffer();
            _c.clear(0, 0, 0, 1, 1.0, 0, 3);
            _c.setDepthTest(false, "always");
            _c.setCulling("none");
            _c.setBlendFactors("one", "zero");
            presentMat.uniforms["uSrc"]["value"] = sceneColor;
            _nr.drawNative(_fsMesh, presentMat);
        }

        private function drawForwardMesh(mesh:Mesh, opts:Object):void
        {
            var mat:Material = mesh.material;
            var sm:ShaderMaterial = mat as ShaderMaterial;
            var useMat:ShaderMaterial = sm;
            if (sm == null) {
                useMat = getFallbackForwardMat();
                fillFallbackUniforms(useMat, mat, opts);
            }
            var transparent:Boolean = mat.transparent;
            var blend:int = transparent ? mat.blending : Material.NoBlending;
            var linearPath:Boolean = !(linearDebug || (opts != null && opts["linear"] == true));
            if (sm != null && sm.name != null && sm.name.indexOf("NycBillboardLed") == 0)
            {
                var uLed:Object = sm.uniforms;
                var lsLed:Object = opts != null && opts["lightState"] != null ? opts["lightState"] : LightPresets.presetState(0, null);
                if (uLed["uNycTime"] != null) uLed["uNycTime"]["value"] = opts != null && opts["time"] != null ? Number(opts["time"]) : 0.0;
                if (uLed["uInteriorGlow"] != null && lsLed != null && lsLed["interiorGlow"] != null) uLed["uInteriorGlow"]["value"] = Number(lsLed["interiorGlow"]);
            }
            if (linearPath) {
                useMat = getLinearForwardVariant(useMat);
            }
            var depthOn:Boolean = mat.depthTest;
            var cmp:String = depthOn ? "lessEqual" : "always";
            applyRasterState(mat.side, mat.depthWrite, cmp, transparent && blend != Material.NoBlending, blend, mat.premultipliedAlpha);
            if (linearPath) fillLinearUniforms(useMat, transparent, blend);
            _nr.drawNative(mesh, useMat);
        }

        private function collectFrustumDisabled(o:Object3D, outList:Array):void
        {
            if (o == null) return;
            var m:Mesh = o as Mesh;
            if (m != null && m.frustumCulled) {
                outList.push(m);
                m.frustumCulled = false;
            }
            var ch:Vector.<Object3D> = o.children;
            for (var i:int = 0; i < ch.length; i++) collectFrustumDisabled(ch[i] as Object3D, outList);
        }

        private var _fwdReflOn:Number = 0.0;
        private var _fwdReflTex:Texture = null;

        private function fillLinearUniforms(vm:ShaderMaterial, transparent:Boolean, blend:int):void
        {
            var u:Object = vm.uniforms;
            u["uN37EnvA"]["value"] = _fEnvA;
            u["uN37EnvB"]["value"] = _fEnvB;
            u["uN37EnvBlend"]["value"] = _fEnvBlend;
            u["uN37HasEnv"]["value"] = _fHasEnv;
            u["uN37FallbackFogCol"]["value"] = _fFallbackFog;
            u["uN37FogD"]["value"] = _fFogD;
            u["uN37FogH"]["value"] = _fFogH;
            u["uN37HazeD"]["value"] = _fHazeDir;
            u["uN37HazeC"]["value"] = _fHazeC;
            u["uN37CamP"]["value"] = _fCamPos;
            u["uN37CamW"]["value"] = _fCamWorld;
            u["uN37ProjInv"]["value"] = _fProjInv;
            u["uN37FogOn"]["value"] = (transparent && blend == Material.AdditiveBlending) ? 0.0 : 1.0;
            if (u["uReflOn"] != null) {
                u["uReflOn"]["value"] = _fwdReflOn;
                u["uReflTex"]["value"] = _fwdReflTex != null ? _fwdReflTex : _dfgFallback;
            }
            if (u["uCsmMap0"] != null) {
                if (_sunShadow != null) _sunShadow.fillUniforms(u, _fwdShadowOn);
                else NycSunShadow.clearUniforms(u, _dfgFallback);
            }
            if (u["uTreeEnvA"] != null) {
                u["uTreeEnvA"]["value"] = _fEnvA != null ? _fEnvA : _dfgFallback;
                u["uTreeEnvB"]["value"] = _fEnvB != null ? _fEnvB : _dfgFallback;
                u["uTreeEnvBlend"]["value"] = _fEnvBlend;
                u["uTreeEnvOn"]["value"] = _fHasEnv;
            }
            if (u["uNoise"] != null && tables != null && tables.noiseTable != null) {
                u["uNoise"]["value"] = tables.noiseTable;
            }
        }

        private static function insertAfterPrecision(src:String, block:String):String
        {
            var marker:String = "precision highp float;";
            var idx:int = src.indexOf(marker);
            if (idx >= 0) {
                var endp:int = idx + marker.length;
                return src.slice(0, endp) + "\n" + block + "\n" + src.slice(endp);
            }
            var nl:int = src.indexOf("\n");
            if (nl < 0) return "precision highp float;\n" + block + "\n" + src;
            return src.slice(0, nl + 1) + "precision highp float;\n" + block + "\n" + src.slice(nl + 1);
        }


        private static function mustReplace(s:String, a:String, b:String):String
        {
            if (s.indexOf(a) < 0) throw new Error("linear forward variant anchor missing: " + a);
            return s.replace(a, b);
        }

        private static function n37Decls():String
        {
            return "uniform sampler2D uN37EnvA; uniform sampler2D uN37EnvB; " +
                "uniform float uN37EnvBlend; uniform int uN37HasEnv; uniform vec3 uN37FallbackFogCol; " +
                "uniform float uN37FogD; uniform float uN37FogH; uniform vec3 uN37HazeD; uniform vec3 uN37HazeC; " +
                "uniform vec3 uN37CamP; uniform mat4 uN37CamW; uniform mat4 uN37ProjInv; " +
                "uniform float uN37SrgbIn; uniform float uN37FogOn; " +
                "float nycFwd37ToL(float x) { return x <= 0.04045 ? (x / 12.92) : pow((x + 0.055) / 1.055, 2.4); } " +
                "vec3 nycFwd37S2L(vec3 v) { return vec3(nycFwd37ToL(v.r), nycFwd37ToL(v.g), nycFwd37ToL(v.b)); }";
        }

        private static function identityM4():Vector.<Number>
        {
            var m:Vector.<Number> = new Vector.<Number>(16, false);
            m[0] = 1; m[5] = 1; m[10] = 1; m[15] = 1;
            return m;
        }

        private function getLinearForwardVariant(sm:ShaderMaterial):ShaderMaterial
        {
            if (sm == null) return null;
            var cached:ShaderMaterial = _fwdLinMats[sm] as ShaderMaterial;
            if (cached != null) return cached;
            var srcFs:String = sm.fragmentShader;
            var fs:String = null;
            var vs:String = sm.vertexShader;
            var srgbIn:Number = 0.0;
            var lib:String = "#define NYC_FWD_N37_DECLS 1\n\n" + NycShaderLib.COMMON + "\n" + NycShaderLib.PMREM_ATLAS + "\n" + NycShaderLib.AERIAL_FOG + "\n" + n37Decls() + "\n";

            if (srcFs.indexOf("color = toneMapColor(color);") >= 0) {
                var isCityCsm:Boolean = srcFs.indexOf("float shadowTerm(vec3 wp") >= 0;
                var fullLib:String = isCityCsm ? (lib + "\n" + (srcFs.indexOf("uniform mat4 viewMatrix") < 0 ? "uniform mat4 viewMatrix;\n" : "") + NycSunShadow.PCSS_GLSL + "\nfloat nycCitySunVis(vec3 wp, vec3 N) { float vd = -(viewMatrix * vec4(wp, 1.0)).z; return nycSunCsmFactor(wp, N, vd); }\n") : lib;
                var wantRoadRefl:Boolean = srcFs.indexOf("uHasReflection") >= 0 && srcFs.indexOf("wetReflection(") >= 0;
                fs = insertAfterPrecision(srcFs, fullLib + (wantRoadRefl ? "uniform sampler2D uReflTex; uniform float uReflOn; in vec4 vNycClip;\n" : ""));
                if (isCityCsm) fs = mustReplace(fs, "float sh = shadowTerm(vWorld, N);", "float sh = (uCsmMisc.x > 0.5 || uCsmData0.w > 0.5) ? nycCitySunVis(vWorld, N) : 1.0;");
                fs = mustReplace(fs, "if (uFogOn != 0)", "if (false)");
                var fogCall:String = "if (uN37FogOn > 0.5) color = nycAerialFog(uN37EnvA, uN37EnvB, uN37EnvBlend, uN37FogD, uN37FogH, uN37HazeD, uN37HazeC, color, vWorld, uN37CamP, uN37HasEnv, uN37FallbackFogCol);";
                fs = mustReplace(fs, "color = toneMapColor(color);", fogCall);
                fs = mustReplace(fs, "vec3 outSrgb = linearToSrgb(color);", "vec3 outSrgb = color;");
                fs = mustReplace(fs, "outSrgb = mix(outSrgb, reflSrgb,", "outSrgb = mix(outSrgb, srgbToLinear(reflSrgb),");
                if (wantRoadRefl) {
                    fs = mustReplace(fs,
                        "if (uHasProbe != 0) {",
                        "if (uReflOn > 0.5) { " +
                        "vec2 nycRuv = clamp(vNycClip.xy / max(abs(vNycClip.w), 1e-6) * vec2(0.5, -0.5) + 0.5, 0.001, 0.999); " +
                        "vec4 nycRf = textureLod(uReflTex, nycRuv, 0.0); " +
                        "if (nycRf.a > 0.01) { " +
                        "float nycRFres = F_Schlick(vec3(0.04), max(dot(N, V), 0.0)).r; " +
                        "float nycRWet = wetNoise(vWorld.xz * 0.16) * 0.62 + wetNoise(vWorld.xz * 0.85) * 0.38; " +
                        "nycRWet = mix(0.30, 1.0, smoothstep(0.34, 0.72, nycRWet)); " +
                        "float nycRW = clamp(nycRFres * uReflectStrength * nycRWet * min(nycRf.a * 2.0, 1.0), 0.0, 0.85); " +
                        "outSrgb = mix(outSrgb, nycRf.rgb / max(nycRf.a, 1e-3), nycRW); " +
                        "} } if (uHasProbe != 0) {");
                    if (vs.indexOf("out vec4 vNycClip;") < 0) {
                        var nl1:int = vs.indexOf("\n");
                        var lb1:int = vs.lastIndexOf("}");
                        if (nl1 < 0 || lb1 < 0) throw new Error("CityNative VS layout unexpected for vNycClip");
                        vs = vs.slice(0, nl1 + 1) + "out vec4 vNycClip;\n" + vs.slice(nl1 + 1, lb1) + "\n  vNycClip = gl_Position;\n" + vs.slice(lb1);
                    }
                }
                fs = mustReplace(fs, "outSrgb = mix(outSrgb, pc,", "outSrgb = mix(outSrgb, srgbToLinear(pc),");
            } else {
                var fBody:String = srcFs;
                if (srcFs.indexOf("void main()") >= 0) fBody = mustReplace(fBody, "void main()", "void nycFwdOrigMain()");
                if (fBody.indexOf("c = nycToneFb(c);") >= 0) fBody = mustReplace(fBody, "c = nycToneFb(c);", "");
                if (fBody.indexOf("fragColor = vec4(nycLinearToSrgb(c), 1.0);") >= 0)
                    fBody = mustReplace(fBody, "fragColor = vec4(nycLinearToSrgb(c), 1.0);", "fragColor = vec4(c, 1.0);");

                var oi:int = fBody.lastIndexOf("out vec4 ");
                if (oi < 0) throw new Error("forward FS has no 'out vec4' output: " + sm.name);
                var semi:int = fBody.indexOf(";", oi);
                var outName:String = fBody.slice(oi + 9, semi);
                while (outName.indexOf(" ") >= 0) outName = outName.replace(" ", "");

                srgbIn = (srcFs.indexOf("nycSrgbToLinear") >= 0 || srcFs.indexOf("srgbToLinear(") >= 0) ? 0.0 : 1.0;
                if (sm.name != null && sm.name.indexOf("signal") == 0) srgbIn = 0.0;
                if (sm.uniforms != null && sm.uniforms["uLinearForwardOut"] != null) srgbIn = 0.0;

                fs = insertAfterPrecision(fBody, lib + "\nin vec3 vNycViewPos;\n");
                fs += "\nvoid main() {\n" +
                    "  nycFwdOrigMain();\n" +
                    "  vec3 c = max(" + outName + ".rgb, vec3(0.0));\n" +
                    "  if (uN37SrgbIn > 0.5) c = nycFwd37S2L(c);\n" +
                    "  if (uN37FogOn > 0.5) {\n" +
                    "    vec3 wp = (uN37CamW * vec4(vNycViewPos, 1.0)).xyz;\n" +
                    "    c = nycAerialFog(uN37EnvA, uN37EnvB, uN37EnvBlend, uN37FogD, uN37FogH, uN37HazeD, uN37HazeC, c, wp, uN37CamP, uN37HasEnv, uN37FallbackFogCol);\n" +
                    "  }\n" +
                    "  c = max(c, vec3(0.0));\n" +
                    "  " + outName + " = vec4(c, " + outName + ".a);\n" +
                    "}\n";

                if (vs.indexOf("vNycViewPos") < 0) {
                var cands:Array = ["aPos", "position", "aPosition", "aVertex"];
                var pName:String = "aPos";
                for (var ci:int = 0; ci < cands.length; ci++) {
                    if (vs.indexOf("vec3 " + String(cands[ci])) >= 0) { pName = String(cands[ci]); break; }
                }
                var nl:int = vs.indexOf("\n");
                if (nl < 0) throw new Error("forward VS missing newline: " + sm.name);
                var mvDecl:String = vs.indexOf("modelViewMatrix") < 0 ? "uniform mat4 modelViewMatrix;\n" : "";
                vs = vs.slice(0, nl + 1) + mvDecl + "out vec3 vNycViewPos;\n" + vs.slice(nl + 1);
                var lb:int = vs.lastIndexOf("}");
                if (lb < 0) throw new Error("forward VS missing closing brace: " + sm.name + " " + sm.name);
                vs = vs.slice(0, lb) + "\n  vNycViewPos = (modelViewMatrix * vec4(" + pName + ", 1.0)).xyz;\n" + vs.slice(lb);
                }
            }

            var vu:Object = {};
            var su:Object = sm.uniforms;
            if (su != null) for (var uk:String in su) vu[uk] = su[uk];
            vu["uN37EnvA"] = { value: null };
            vu["uN37EnvB"] = { value: null };
            vu["uN37EnvBlend"] = { value: 0 };
            vu["uN37HasEnv"] = { value: 0 };
            vu["uN37FallbackFogCol"] = { value: [0.5, 0.5, 0.5] };
            vu["uN37FogD"] = { value: 0 };
            vu["uN37FogH"] = { value: 900 };
            vu["uN37HazeD"] = { value: [0, 1, 0] };
            vu["uN37HazeC"] = { value: [0, 0, 0] };
            vu["uN37CamP"] = { value: [0, 0, 0] };
            vu["uN37CamW"] = { value: identityM4() };
            vu["uN37ProjInv"] = { value: identityM4() };
            vu["uN37SrgbIn"] = { value: srgbIn };
            vu["uN37FogOn"] = { value: 1 };
            if (srcFs.indexOf("float shadowTerm(vec3 wp") >= 0 || srcFs.indexOf("uCsmMap0") >= 0) NycSunShadow.addUniformSlots(vu);
            if (fs.indexOf("uniform sampler2D uReflTex;") >= 0) NycReflections.addUniformSlots(vu);

            var s2:Object = {};
            var ss:Object = sm.samplers;
            if (ss != null) for (var sk:String in ss) s2[sk] = ss[sk];
            s2["uN37EnvA"] = "clamp/nearest/none";
            s2["uN37EnvB"] = "clamp/nearest/none";
            if (srcFs.indexOf("float shadowTerm(vec3 wp") >= 0 || srcFs.indexOf("uCsmMap0") >= 0) NycSunShadow.addSamplerSlots(s2);
            if (fs.indexOf("uniform sampler2D uReflTex;") >= 0) NycReflections.addSamplerSlots(s2);
            if (srcFs.indexOf("float shadowTerm(vec3 wp") >= 0) {
                for (var swk:String in vu) { if (swk.indexOf("uShadow") == 0) { delete vu[swk]; delete s2[swk]; } }
            }
            var vm:ShaderMaterial = makeMat("L37_" + (sm.name != null ? sm.name : "mat"), vs, fs, vu, s2);
            _fwdLinMats[sm] = vm;
            return vm;
        }

                private function getFallbackForwardMat():ShaderMaterial
        {
            if (_fwdFallbackMat == null) {
                var vs:String = "layout(location = 0) in vec3 aPos;\nlayout(location = 2) in vec2 aUV;\nuniform mat4 modelViewMatrix;\nuniform mat4 projectionMatrix;\nout vec2 vUV;\nvoid main() { vUV = aUV; gl_Position = projectionMatrix * modelViewMatrix * vec4(aPos, 1.0); }\n";
                var fs:String = "#version 300 es\nprecision highp float;\nin vec2 vUV;\nuniform vec3 uColor;\nuniform float uOpacity;\nuniform float uAlphaTest;\nuniform int uHasMap;\nuniform sampler2D uMap;\nuniform float toneMappingExposure;\nuniform int uToneMode;\nout vec4 fragColor;\n" +
                    ToneMappingChunks.PARS + FS_COMMON_COLOR_TAIL +
                    "vec3 nycToneFb(vec3 c) { if (uToneMode == 1) return LinearToneMapping(c); if (uToneMode == 2) return ReinhardToneMapping(c); if (uToneMode == 3) return CineonToneMapping(c); if (uToneMode == 4) return ACESFilmicToneMapping(c); if (uToneMode == 6) return AgXToneMapping(c); if (uToneMode == 7) return NeutralToneMapping(c); return c; }\n" +
                    "void main() { vec3 c = uColor; float a = uOpacity; if (uHasMap != 0) { vec4 t = texture(uMap, vUV); c *= nycSrgbToLinear(t.rgb); a *= t.a; } if (a < uAlphaTest) discard; c = nycToneFb(c); fragColor = vec4(nycLinearToSrgb(c), 1.0); }\n";
                _fwdFallbackMat = makeMat("ForwardFallback", vs, fs,
                    { uColor: { value: [1, 1, 1] }, uOpacity: { value: 1 }, uAlphaTest: { value: 0 },
                      uHasMap: { value: 0 }, uMap: { value: null },
                      toneMappingExposure: { value: 1 }, uToneMode: { value: 4 } },
                    { uMap: "clamp/linear/linear" });
            }
            return _fwdFallbackMat;
        }

        private function fillFallbackUniforms(fm:ShaderMaterial, mat:Material, opts:Object):void
        {
            var u:Object = fm.uniforms;
            var col:Color = null;
            var mb:MeshBasicMaterial = mat as MeshBasicMaterial;
            if (mb != null) col = mb.color;
            if (col != null) put3(u, "uColor", col.r, col.g, col.b);
            else put3(u, "uColor", 0.8, 0.8, 0.8);
            u["uOpacity"]["value"] = mat.opacity;
            u["uAlphaTest"]["value"] = mat.alphaTest;
            var mapObj:Object = mb != null ? mb.map : null;
            u["uHasMap"]["value"] = mapObj != null ? 1 : 0;
            u["uMap"]["value"] = mapObj;
            u["uToneMode"]["value"] = opts != null && opts["toneMode"] !== undefined ? int(opts["toneMode"]) : 4;
            u["toneMappingExposure"]["value"] = opts != null && opts["toneMappingExposure"] !== undefined ? Number(opts["toneMappingExposure"]) : 1.0;
        }

        private function resetGBufferRasterState():void
        {
            _c.setDepthTest(false, "always");
            _c.setBlendFactors("one", "zero");
            _c.setCulling("none");
        }

        private function isWebGL():Boolean
        {
            return _c.driverInfo != null && _c.driverInfo.toLowerCase().indexOf("webgl") >= 0;
        }

        private function applyRasterState(side:int, depthWrite:Boolean, cmp:String, transparent:Boolean, blending:int, premul:Boolean):void
        {
            _c.setCulling(AGALRenderer.cullingFor(side));
            var dt:Boolean = (cmp != "always");
            _c.setDepthTest(AGALRenderer.depthMaskFor(dt, depthWrite), AGALRenderer.depthCompareFor(dt));
            if (!transparent || blending == Material.NoBlending) {
                _c.setBlendFactors("one", "zero");
            } else {
                _c.setBlendFactors(AGALRenderer.blendSrcForMaterial(blending, premul), AGALRenderer.blendDstFor(blending));
            }
        }

        private static function instKindOf(mesh:Mesh):int
        {
            var g:BufferGeometry = mesh.geometry;
            if (g == null) return 0;
            if (g.getAttribute("iXform") != null) {
                if (g.getAttribute("iRot") != null) return 3;
                if (g.getAttribute("iColor") != null) return 2;
                return 1;
            }
            return 0;
        }

        private function copyGbUniforms(src:ShaderMaterial, dst:ShaderMaterial):void
        {
            var su:Object = src.uniforms;
            var du:Object = dst.uniforms;
            du["uColor"]["value"] = su["uColor"]["value"];
            du["uEmissive"]["value"] = su["uEmissive"]["value"];
            du["uEmissiveIntensity"]["value"] = su["uEmissiveIntensity"]["value"];
            du["uRoughness"]["value"] = su["uRoughness"]["value"];
            du["uMetalness"]["value"] = su["uMetalness"]["value"];
            du["uOpacity"]["value"] = su["uOpacity"]["value"];
            du["uAlphaTest"]["value"] = su["uAlphaTest"]["value"];
            du["uHasMap"]["value"] = su["uHasMap"]["value"];
            du["uHasEmissiveMap"]["value"] = su["uHasEmissiveMap"]["value"];
            du["uMap"]["value"] = su["uMap"]["value"];
            du["uEmissiveMap"]["value"] = su["uEmissiveMap"]["value"];
            var ss:Object = src.samplers;
            var ds:Object = dst.samplers;
            if (ss != null && ss["uMap"] != null) ds["uMap"] = ss["uMap"];
            if (ss != null && ss["uEmissiveMap"] != null) ds["uEmissiveMap"] = ss["uEmissiveMap"];
        }

        private function collect(rootObj:Object3D, camera:Camera):void
        {
            _gbList.length = 0;
            _fwdOpaque.length = 0;
            _fwdTrans.length = 0;
            _distCache = new Dictionary();
            walkCollect(rootObj, camera.matrixWorldInverse.elements);
            sortMeshes(_fwdOpaque, false);
            sortMeshes(_fwdTrans, true);
        }

        private function walkCollect(o:Object3D, ve:Vector.<Number>):void
        {
            if (o == null || !o.visible) return;
            var mesh:Mesh = o as Mesh;
            if (mesh != null && mesh.geometry != null && mesh.geometry.getAttribute("position") != null) {
                var m:Material = mesh.material;
                if (m != null && !isShadowProxy(mesh)) {
                    var e:Vector.<Number> = mesh.matrixWorld.elements;
                    var vz:Number = ve[2] * e[12] + ve[6] * e[13] + ve[10] * e[14] + ve[14];
                    _distCache[mesh] = -vz;
                    if (isDeferredMesh(mesh, m)) _gbList.push(mesh);
                    else if (m.transparent) _fwdTrans.push(mesh);
                    else _fwdOpaque.push(mesh);
                }
            }
            var ch:Vector.<Object3D> = o.children;
            for (var i:int = 0; i < ch.length; i++) walkCollect(ch[i], ve);
        }

        private static function isShadowProxy(mesh:Mesh):Boolean
        {
            var ud:Object = mesh.userData;
            return ud != null && (ud["shadowProxy"] == true || ud["occlusionQuery"] == true);
        }

        public static function isDeferredMesh(mesh:Mesh, mat:Material):Boolean
        {
            var sm:ShaderMaterial = mat as ShaderMaterial;
            if (sm == null || sm.uniforms == null) return false;
            if (mat.transparent || !mat.depthWrite) return false;
            if (sm.name != null && sm.name.indexOf("GbCustom_") == 0) return true;
            var u:Object = sm.uniforms;
            if (u["uRoughness"] == null || u["uHasMap"] == null || u["uColor"] == null) return false;
            var mn:String = (mat.name != null) ? mat.name.toLowerCase() : "";
            if (isForwardName(mn)) return false;
            var meshN:String = (mesh.name != null) ? mesh.name.toLowerCase() : "";
            if (isForwardMeshName(meshN)) return false;
            return true;
        }

        private static function isForwardName(mn:String):Boolean
        {
            var prefixes:Array = ["asphalt", "ground", "road", "terrain", "tree", "leaf", "leaves", "bark", "trunk", "water", "park"];
            for (var i:int = 0; i < prefixes.length; i++) {
                var p:String = prefixes[i] as String;
                if (mn.indexOf(p) == 0) return true;
            }
            return false;
        }

        private static function isForwardMeshName(mn:String):Boolean
        {
            var prefixes:Array = ["ground", "terrain", "road", "tree", "water", "islandground", "islandland"];
            for (var i:int = 0; i < prefixes.length; i++) {
                var p:String = prefixes[i] as String;
                if (mn.indexOf(p) == 0) return true;
            }
            return false;
        }

        private function sortMeshes(list:Array, backToFront:Boolean):void
        {
            var n:int = list.length;
            for (var i:int = 1; i < n; i++) {
                var cur:Mesh = list[i] as Mesh;
                var j:int = i - 1;
                while (j >= 0 && comesAfter(list[j] as Mesh, cur, backToFront)) {
                    list[j + 1] = list[j];
                    j--;
                }
                list[j + 1] = cur;
            }
        }

        private function comesAfter(a:Mesh, b:Mesh, backToFront:Boolean):Boolean
        {
            var ra:int = a.renderOrder, rb:int = b.renderOrder;
            if (ra != rb) return ra > rb;
            var da:Number = Number(_distCache[a]), db:Number = Number(_distCache[b]);
            if (da != db) return backToFront ? da < db : da > db;
            return false;
        }

        private function buildGbMat(kind:int):ShaderMaterial
        {
            var u:Object = {
                uColor: { value: [1, 1, 1] },
                uEmissive: { value: [0, 0, 0] },
                uEmissiveIntensity: { value: 1 },
                uRoughness: { value: 1 },
                uMetalness: { value: 0 },
                uOpacity: { value: 1 },
                uAlphaTest: { value: 0 },
                uHasMap: { value: 0 },
                uHasEmissiveMap: { value: 0 },
                uMap: { value: null },
                uEmissiveMap: { value: null },
                uPrevProj: { value: identityM4() },
                uPrevView: { value: identityM4() },
                uPrevModel: { value: identityM4() },
                uForwardSurface: { value: 0 },
                uGbReflect: { value: 0 }
            };
            return makeMat("DeferredGBuffer_" + kind, buildGbVs(kind), FS_GB, u,
                           { uMap: "repeat/linear/linear", uEmissiveMap: "repeat/linear/linear" });
        }

        private static function buildGbVs(kind:int):String
        {
            var s:String = "#version 300 es\n" +
                "layout(location = 0) in vec3 aPos;\n" +
                "layout(location = 1) in vec3 aNormal;\n" +
                "layout(location = 2) in vec2 aUV;\n";
            if (kind >= 1) s += "layout(location = 3) in vec4 iXform;\nlayout(location = 4) in vec4 iSize;\n";
            if (kind >= 2) s += "layout(location = 5) in vec4 iColor;\n";
            if (kind == 3) s += "layout(location = 6) in vec4 iRot;\n";
            s += "uniform mat4 modelMatrix;\nuniform mat4 modelViewMatrix;\nuniform mat4 projectionMatrix;\n" +
                "uniform mat4 uPrevProj;\nuniform mat4 uPrevView;\nuniform mat4 uPrevModel;\n" +
                "out vec3 vWorld;\nout vec3 vNormalV;\nout vec3 vViewPos;\nout vec2 vUV;\nout vec4 vColor;\nout vec3 vVel;\n" +
                "void main() {\n";
            if (kind == 3) {
                s += "  vColor = iColor;\n" +
                    "  vec3 q = iRot.xyz; float qw = iRot.w;\n" +
                    "  vec3 lp = aPos * iSize.xyz;\n" +
                    "  vec3 t = 2.0 * cross(q, lp);\n" +
                    "  vec3 wp = iXform.xyz + lp + qw * t + cross(q, t);\n" +
                    "  vec3 tn = 2.0 * cross(q, aNormal);\n" +
                    "  vec3 ln = aNormal + qw * tn + cross(q, tn);\n";
            } else if (kind >= 1) {
                s += (kind >= 2) ? "  vColor = iColor;\n" : "  vColor = vec4(1.0);\n";
                s += "  float c = cos(iXform.w); float s = sin(iXform.w);\n" +
                    "  vec3 lp = aPos * iSize.xyz;\n" +
                    "  vec3 wp = vec3(iXform.x + lp.x * c + lp.z * s, iXform.y + lp.y, iXform.z - lp.x * s + lp.z * c);\n" +
                    "  vec3 ln = vec3(aNormal.x * c + aNormal.z * s, aNormal.y, -aNormal.x * s + aNormal.z * c);\n";
            } else {
                s += "  vColor = vec4(1.0);\n  vec3 wp = aPos;\n  vec3 ln = aNormal;\n";
            }
            s += "  vec4 world = modelMatrix * vec4(wp, 1.0);\n" +
                "  vWorld = world.xyz;\n" +
                "  vec4 mv = modelViewMatrix * vec4(wp, 1.0);\n" +
                "  vViewPos = mv.xyz;\n" +
                "  vNormalV = mat3(modelViewMatrix) * ln;\n" +
                "  vUV = aUV;\n" +
                "  vec4 curClip = projectionMatrix * mv;\n" +
                "  vec4 prevViewP = uPrevView * uPrevModel * vec4(wp, 1.0);\n" +
                "  vec4 prevClip = uPrevProj * prevViewP;\n" +
                "  if (curClip.w > 1e-4 && prevClip.w > 1e-4) {\n" +
                "    vVel = vec3(curClip.xy / curClip.w - prevClip.xy / prevClip.w, mv.z - prevViewP.z);\n" +
                "  } else { vVel = vec3(0.0); }\n" +
                "  gl_Position = curClip;\n}\n";
            return s;
        }

        private static function makeMat(nm:String, vs:String, fs:String, u:Object, samplers:Object):ShaderMaterial
        {
            var m:ShaderMaterial = new ShaderMaterial();
            m.name = nm;
            m.vertexShader = vs;
            m.fragmentShader = fs;
            m.uniforms = (u != null) ? u : {};
            m.samplers = (samplers != null) ? samplers : {};
            m.lights = false;
            m.transparent = false;
            m.depthTest = true;
            m.depthWrite = true;
            m.side = Material.DoubleSide;
            return m;
        }

        private static function put3(u:Object, key:String, a:Number, b:Number, c:Number):void
        {
            var arr:Array = u[key]["value"] as Array;
            if (arr == null || arr.length != 3) { u[key]["value"] = [a, b, c]; return; }
            arr[0] = a; arr[1] = b; arr[2] = c;
        }

        private static function makeVec(arr:Array):Vector.<Number>
        {
            var v:Vector.<Number> = new Vector.<Number>();
            for (var i:int = 0; i < arr.length; i++) v.push(Number(arr[i]));
            return v;
        }

        private static function copyVec16(src:Vector.<Number>):Vector.<Number>
        {
            var out:Vector.<Number> = new Vector.<Number>(16, false);
            for (var i:int = 0; i < 16; i++) out[i] = src[i];
            return out;
        }

        private static function buildLightUniforms():Object
        {
            var m4:Vector.<Number> = new Vector.<Number>(16, false);
            m4[0] = 1; m4[5] = 1; m4[10] = 1; m4[15] = 1;
            var uo:Object = {
                uGOutput: { value: null }, uGNormal: { value: null }, uGVelocity: { value: null },
                uGSurface: { value: null }, uGGloss: { value: null }, uDepth: { value: null },
                uDfgLut: { value: null }, uEnvAtlas: { value: null }, uEnvAtlasB: { value: null },
                uEnvBlend: { value: 0 }, uShadowMap: { value: null },
                uProjInv: { value: m4 }, uCamWorld: { value: copyVec16(m4) },
                uNdcZ: { value: [1.0, 0.0] }, uCamPos: { value: [0, 0, 0] },
                uSunDir: { value: [0, 1, 0] }, uLightColor: { value: [0, 0, 0] },
                uHazeSunColor: { value: [0, 0, 0] },
                uHemiSky: { value: [0, 0, 0] }, uHemiGround: { value: [0, 0, 0] }, uHemiDir: { value: [0, 1, 0] },
                uEnvHas: { value: 1 }, uEnvIntensity: { value: 1 },
                uFogDensity: { value: 0.00024 }, uFogHeight: { value: 900.0 }, uFogColor: { value: [0.5, 0.5, 0.5] },
                uShadowOn: { value: 0 },
                toneMappingExposure: { value: 1 }, uToneMode: { value: 4 }, uEncodeSrgb: { value: 1 }, uUVFlip: { value: 1 }
            };
            NycSunShadow.addUniformSlots(uo);
            return uo;
        }

        public static const FULLSCREEN_VS:String =
            "#version 300 es\n" +
            "layout(location = 0) in vec3 aPos;\n" +
            "out vec2 vUV;\n" +
            "void main() { vUV = aPos.xy * 0.5 + 0.5; gl_Position = vec4(aPos.xy, 0.0, 1.0); }\n";

        public static const FS_COMMON_COLOR_TAIL:String =
            "vec3 nycSrgbToLinear(vec3 c) { return pow((max(c, vec3(0.0)) + 0.055) / 1.055, vec3(2.4)); }\n" +
            "vec3 nycLinearToSrgb(vec3 c) { c = clamp(c, 0.0, 1.0); return clamp(pow(c, vec3(1.0 / 2.4)) * 1.055 - 0.055, vec3(0.0), vec3(1.0)); }\n";

        private static const FS_GB:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "in vec3 vWorld;\n" +
            "in vec3 vNormalV;\n" +
            "in vec3 vViewPos;\n" +
            "in vec2 vUV;\n" +
            "in vec4 vColor;\n" +
            "uniform vec3 uColor;\n" +
            "uniform vec3 uEmissive;\n" +
            "uniform float uEmissiveIntensity;\n" +
            "uniform float uRoughness;\n" +
            "uniform float uMetalness;\n" +
            "uniform float uOpacity;\n" +
            "uniform float uAlphaTest;\n" +
            "uniform int uHasMap;\n" +
            "uniform int uHasEmissiveMap;\n" +
            "uniform sampler2D uMap;\n" +
            "uniform sampler2D uEmissiveMap;\n" +
            "uniform float uForwardSurface;\nuniform float uGbReflect;\n" +
            "in vec3 vVel;\n" +
            "layout(location = 0) out vec4 o0;\n" +
            "layout(location = 1) out vec4 o1;\n" +
            "layout(location = 2) out vec4 o2;\n" +
            "layout(location = 3) out vec4 o3;\n" +
            "layout(location = 4) out vec4 o4;\n" +
            "layout(location = 5) out vec4 o5;\n" +
            NycShaderLib.COMMON +
            "void main() {\n" +
            "  vec3 texel = vec3(1.0);\n" +
            "  float alpha = uOpacity;\n" +
            "  if (uHasMap != 0) { vec4 t = texture(uMap, vUV); texel = pow((max(t.rgb, vec3(0.0)) + 0.055) / 1.055, vec3(2.4)); alpha *= t.a; }\n" +
            "  if (alpha < uAlphaTest) discard;\n" +
            "  vec3 albedo = uColor * vColor.rgb * texel;\n" +
            "  vec3 nv = normalize(vNormalV);\n" +
            "  vec3 viewDirV = normalize(-vViewPos);\n" +
            "  if (dot(nv, viewDirV) < 0.0) nv = -nv;\n" +
            "  vec3 em = uEmissive;\n" +
            "  if (uHasEmissiveMap != 0) em *= pow((max(texture(uEmissiveMap, vUV).rgb, vec3(0.0)) + 0.055) / 1.055, vec3(2.4));\n" +
            "  em *= uEmissiveIntensity;\n" +
            "  vec2 oct = packNormalOct(nv);\n" +
            "  vec2 gloss = vec2(clamp(1.0 - uRoughness, 0.0, 1.0), uMetalness > 0.0 ? max(uMetalness, 1.0 / 255.0) : 0.0);\n" +
            "  if (uForwardSurface > 0.5) { o0 = vec4(0.0, 0.0, 0.0, 1.0); o3 = vec4(0.0, 0.0, 0.0, 1.0); }\n" +
            "  else { o0 = vec4(em, 1.0); o3 = vec4(sqrt(max(albedo, vec3(0.0))), 0.0); }\n" +
            "  o1 = vec4(oct, 0.0, 0.0);\n" +
            "  o2 = vec4(vVel, 1.0);\n" +
            "  float metalBase = (uGbReflect > 0.5 && gloss.y <= 0.0) ? (1.0 / 255.0) : gloss.y;\n" +
            "  float metalOut = metalBase > 0.0 ? max(metalBase, 1.0 / 255.0) : 0.0;\n" +
            "  o4 = vec4(gloss.x, metalOut, 0.0, 1.0);\n" +
            "  o5 = vec4(dot(oct, oct) * 0.5, 0.0, 0.0, 1.0);\n" +
            "}\n";

        private static const FS_GB_CLEAR:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "layout(location = 0) out vec4 o0;\n" +
            "layout(location = 1) out vec4 o1;\n" +
            "layout(location = 2) out vec4 o2;\n" +
            "layout(location = 3) out vec4 o3;\n" +
            "layout(location = 4) out vec4 o4;\n" +
            "layout(location = 5) out vec4 o5;\n" +
            "void main() { o0 = vec4(0.0); o1 = vec4(0.0); o2 = vec4(0.0, 0.0, 0.0, 1.0); o3 = vec4(0.0, 0.0, 0.0, 1.0); o4 = vec4(0.0, 0.0, 0.0, 1.0); o5 = vec4(0.0, 0.0, 0.0, 1.0); }\n";

        private static const FS_COPY:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "in vec2 vUV;\n" +
            "uniform sampler2D uSrc;\n" +
            "uniform float uUVFlip;\n" +
            "out vec4 fragColor;\n" +
            "void main() { vec2 suv = (uUVFlip > 0.5) ? vec2(vUV.x, 1.0 - vUV.y) : vUV; fragColor = vec4(textureLod(uSrc, suv, 0.0).rgb, 1.0); }\n";

        private static function buildLightingFs():String
        {
            return "#version 300 es\n" +
                "precision highp float;\n" +
                "in vec2 vUV;\n" +
                "uniform sampler2D uGOutput;\nuniform sampler2D uGNormal;\nuniform sampler2D uGVelocity;\n" +
                "uniform sampler2D uGSurface;\nuniform sampler2D uGGloss;\nuniform sampler2D uDepth;\n" +
                "uniform sampler2D uDfgLut;\nuniform sampler2D uEnvAtlas;uniform sampler2D uEnvAtlasB;\nuniform sampler2D uReflTex;\nuniform float uReflOn;\n" +
                "uniform mat4 uProjInv;\nuniform mat4 uCamWorld;\nuniform vec2 uNdcZ;\nuniform vec3 uCamPos;\n" +
                "uniform vec3 uSunDir;\nuniform vec3 uLightColor;\nuniform vec3 uHazeSunColor;\n" +
                "uniform vec3 uHemiSky;\nuniform vec3 uHemiGround;\nuniform vec3 uHemiDir;\n" +
                "uniform int uEnvHas;\nuniform float uEnvIntensity;\n" +
                "uniform float uFogDensity;uniform float uEnvBlend;\nuniform float uFogHeight;\nuniform vec3 uFogColor;\n" +
                "uniform int uShadowOn;\n" +
                "uniform int uToneMode;\nuniform float uEncodeSrgb;\nuniform float uUVFlip;\n" +
                "layout(location = 0) out vec4 fragColor;\n" +
                NycShaderLib.COMMON + NycShaderLib.ENV_BRDF + NycShaderLib.PMREM_ATLAS + NycShaderLib.AERIAL_FOG +
                ToneMappingChunks.PARS + NycSunShadow.PCSS_GLSL +
                NycAo.LIGHT_AO_GLSL + NycStreetLight.LIGHT_STREET_GLSL + NycScreenLight.LIGHT_SCREEN_GLSL +
                "vec3 nycToneMapD(vec3 c) {\n" +
                "  if (uToneMode == 1) return LinearToneMapping(c);\n" +
                "  if (uToneMode == 2) return ReinhardToneMapping(c);\n" +
                "  if (uToneMode == 3) return CineonToneMapping(c);\n" +
                "  if (uToneMode == 4) return ACESFilmicToneMapping(c);\n" +
                "  if (uToneMode == 6) return AgXToneMapping(c);\n" +
                "  if (uToneMode == 7) return NeutralToneMapping(c);\n" +
                "  return c;\n}\n" +
                "vec3 nycLinToSrgbD(vec3 c) { c = clamp(c, 0.0, 1.0); return clamp(pow(c, vec3(1.0 / 2.4)) * 1.055 - 0.055, vec3(0.0), vec3(1.0)); }\n" +
                "vec3 nycFresnel(vec3 f, float f90, float dotVH) { float x = clamp(1.0 - dotVH, 0.0, 1.0); float x5 = x * x * x * x * x; return mix(f, vec3(f90), x5); }\n" +

                "vec3 nycMultiBounce(float v, vec3 albedo) {\n" +
                "  vec3 a = albedo * 2.0404 - 0.3324;\n" +
                "  vec3 b = albedo * (-4.7951) + 0.6417;\n" +
                "  vec3 c = albedo * 2.7552 + 0.6903;\n" +
                "  vec3 t = v * a + b;\n" +
                "  t = t * v + c;\n" +
                "  t = t * v;\n" +
                "  return max(t, vec3(v));\n}\n" +
                "vec3 nycSpecMulti(vec2 fab, vec3 f0, float f90) {\n" +
                "  vec3 ss = vec3(0.0); vec3 ms = vec3(0.0);\n" +
                "  computeMultiscattering(fab, f0, f90, ss, ms);\n" +
                "  return ss + ms;\n}\n" +
                "vec3 nycBrdfGGX(vec3 lightDir, vec3 viewDir, vec3 normal, vec3 f0, float f90, float rough) {\n" +
                "  float r = max(rough, 0.045);\n" +
                "  float alpha = r * r;\n" +
                "  float a2 = alpha * alpha;\n" +
                "  vec3 halfDir = normalize(lightDir + viewDir);\n" +
                "  float dotNL = clamp(dot(normal, lightDir), 0.0, 1.0);\n" +
                "  float dotNV = clamp(dot(normal, viewDir), 0.0, 1.0);\n" +
                "  float dotNH = clamp(dot(normal, halfDir), 0.0, 1.0);\n" +
                "  float dotVH = clamp(dot(viewDir, halfDir), 0.0, 1.0);\n" +
                "  vec3 F = nycFresnel(f0, f90, dotVH);\n" +
                "  float gv = dotNL * sqrt(a2 + (1.0 - a2) * (dotNV * dotNV));\n" +
                "  float gl = dotNV * sqrt(a2 + (1.0 - a2) * (dotNL * dotNL));\n" +
                "  float V = 0.5 / max(gv + gl, 1e-6);\n" +
                "  float denom = dotNH * dotNH * (a2 - 1.0) + 1.0;\n" +
                "  float D = (1.0 / NYC_PI) * a2 / (denom * denom);\n" +
                "  return F * (V * D);\n}\n" +
                "void main() {\n" +
                "  vec2 suv = (uUVFlip > 0.5) ? vec2(vUV.x, 1.0 - vUV.y) : vUV;\n" +
                "  vec2 nOct = textureLod(uGNormal, suv, 0.0).rg;\n" +
                "  vec2 gloss = textureLod(uGGloss, suv, 0.0).rg;\n" +
                "  vec4 surface = textureLod(uGSurface, suv, 0.0);\n" +
                "  float depth = textureLod(uDepth, suv, 0.0).r;\n" +
                "  vec4 emissionOcclusion = vec4(textureLod(uGOutput, suv, 0.0).rgb, textureLod(uGVelocity, suv, 0.0).a);\n" +
                "  float coverage = 1.0 - surface.a;\n" +
                "  if (coverage <= 0.001 || isBgDepth(depth)) { fragColor = vec4(0.0, 0.0, 0.0, 1.0); return; }\n" +
                "  vec3 albedo = pow(clamp(surface.rgb / max(coverage, 0.001), vec3(0.0), vec3(1.0)), vec3(2.0));\n" +
                "  float roughness = clamp(1.0 - gloss.x, 0.0, 1.0);\n" +
                "  float metalness = clamp(gloss.y, 0.0, 1.0);\n" +
                "  float ao = clamp((emissionOcclusion.a - surface.a) / max(coverage, 0.001), 0.0, 1.0);\n" +
                "  vec3 emissive = emissionOcclusion.rgb / max(coverage, 0.001);\n" +
                "  vec3 normalV = unpackNormalOct(nOct);\n" +
                "  vec3 viewPos = viewPosFromDepthZ(vUV, depth, uProjInv, uNdcZ.x, uNdcZ.y);\n" +
                "  vec3 positionW = (uCamWorld * vec4(viewPos, 1.0)).xyz;\n" +
                "  vec3 normalW = normalize(mat3(uCamWorld) * normalV);\n" +
                "  vec3 viewDirW = normalize(uCamPos - positionW);\n" +
                "  vec3 specularColor = vec3(0.04);\n" +
                "  vec3 specularColorBlended = mix(vec3(0.04), albedo, metalness);\n" +
                "  float specularF90 = 1.0;\n" +
                "  vec3 diffuseContribution = albedo * (1.0 - metalness);\n" +
                "  vec2 dfg = sampleDfgLut(uDfgLut, roughness, clamp(dot(normalW, viewDirW), 0.0, 1.0));\n" +
                "  float Ess = max(dfg.x + dfg.y, 1e-4);\n" +
                "  vec3 multiScatteringCompensation = specularColorBlended * (1.0 / Ess - 1.0) + 1.0;\n" +
                "  vec3 totalScatteringDielectric = nycSpecMulti(dfg, specularColor, specularF90);\n" +
                "  vec3 totalScatteringMetallic = nycSpecMulti(dfg, albedo, specularF90);\n" +
                "  vec3 totalScattering = mix(totalScatteringDielectric, totalScatteringMetallic, metalness);\n" +
                "  float dotNL = clamp(dot(normalW, uSunDir), 0.0, 1.0);\n" +
                "  float sh = (uCsmMisc.x > 0.5 || uCsmData0.w > 0.5) ? nycSunCsmFactor(positionW, normalW, -viewPos.z) : 1.0;\n" +
                "  vec3 irrDir = dotNL * uLightColor * sh;\n" +
                "  vec3 halfDir = normalize(uSunDir + viewDirW);\n" +
                "  vec3 Fdir = nycFresnel(specularColor, specularF90, clamp(dot(viewDirW, halfDir), 0.0, 1.0));\n" +
                "  vec3 specBRDF = nycBrdfGGX(uSunDir, viewDirW, normalW, specularColorBlended, specularF90, roughness);\n" +
                "  vec3 directSpecular = irrDir * specBRDF * multiScatteringCompensation;\n" +
                "  vec3 directDiffuse = irrDir * (diffuseContribution / NYC_PI) * (1.0 - Fdir);\n" +
                "  float streetVis = nycStreetVisibility(positionW, normalW);\n" +
                "  vec3 screenIrr = (uScreenParams.x > 0.5) ? nycScreenIrradiance(positionW, normalW) : vec3(0.0);\n" +
                "  directDiffuse += screenIrr * uScreenParams.y * (diffuseContribution / NYC_PI);\n" +
                "  float hemiW = clamp(dot(normalW, uHemiDir) * 0.5 + 0.5, 0.0, 1.0);\n" +
                "  vec3 hemiIrr = mix(uHemiGround, uHemiSky, hemiW);\n" +
                "  vec3 viewDirV = normalize(-viewPos);\n" +
                "  vec3 reflV = reflect(-viewDirV, normalV);\n" +
                "  float r4 = pow(roughness, 4.0);\n" +
                "  vec3 Rv = normalize(mix(reflV, normalV, r4));\n" +
                "  vec3 Rw = normalize(mat3(uCamWorld) * Rv);\n" +
                "  float alphaH = roughness * roughness;\n" +
                "  float tH = alphaH * 2.0 / (alphaH + 1.0);\n" +
                "  float dotRL = dot(Rw, uHemiDir);\n" +
                "  float pixelHalfWidth = length(vec2(dFdx(dotRL), dFdy(dotRL))) * 0.5;\n" +
                "  float lobeWidth2 = tH * tH * (1.0 - dotRL * dotRL);\n" +
                "  float upper = sqrt(pow(dotRL + pixelHalfWidth, 2.0) + lobeWidth2);\n" +
                "  float lower = sqrt(pow(dotRL - pixelHalfWidth, 2.0) + lobeWidth2);\n" +
                "  float hemiSpecW = clamp(dotRL / max(upper + lower, 2e-4) + 0.5, 0.0, 1.0);\n" +
                "  vec3 hemiRadiance = mix(uHemiGround, uHemiSky, hemiSpecW) / NYC_PI;\n" +
                "  vec3 envRadiance = vec3(0.0);\n" +
                "  vec3 envIrr = vec3(0.0);\n" +
                "  if (uEnvHas != 0) {\n" +
                "    envRadiance = nycPmremBlend(uEnvAtlas, uEnvAtlasB, uEnvBlend, Rw, roughness) * uEnvIntensity;\n" +
                "    envIrr = nycPmremBlend(uEnvAtlas, uEnvAtlasB, uEnvBlend, normalW, 1.0) * NYC_PI * uEnvIntensity;\n" +
                "  }\n" +
                "  vec3 irradiance = hemiIrr + envIrr;\n" +
                "  vec3 specRadiance = hemiRadiance + envRadiance;\n" +
                "  float contactAO = nycSampleContactAO(suv);\n" +
                "  float aoTotal = ao * contactAO * streetVis;\n" +
                "  vec3 streetBnc = nycStreetBounce(positionW, normalW, uLightColor);\n" +
                "  vec3 diffuseIrradiance = irradiance * nycMultiBounce(aoTotal, diffuseContribution) + streetBnc * contactAO;\n" +
                "  vec3 indirectDiffuse = diffuseIrradiance * (diffuseContribution / NYC_PI) * (1.0 - totalScatteringDielectric);\n" +
                "  float aoNV = clamp(dot(normalW, viewDirW), 0.0, 1.0) + aoTotal;\n" +
                "  float aoExp = exp2(-16.0 * roughness - 1.0);\n" +
                "  float soNode = clamp(aoTotal - (1.0 - pow(max(aoNV, 0.0), aoExp)), 0.0, 1.0);\n" +
                "  if (uReflOn > 0.5 && metalness > 0.0) {\n" +
                "    vec4 reflHit = textureLod(uReflTex, suv, 0.0);\n" +
                "    if (reflHit.a > 0.0) {\n" +
                "      vec3 rmb = nycMultiBounce(soNode, specularColorBlended);\n" +
                "      rmb = max(rmb, vec3(soNode));\n" +
                "      specRadiance = specRadiance * (1.0 - reflHit.a) + reflHit.rgb / max(rmb, vec3(0.05));\n" +
                "    }\n" +
                "  }\n" +
                "  vec3 indirectSpecular = specRadiance * totalScattering;\n" +
                "  indirectSpecular *= nycMultiBounce(soNode, specularColorBlended);\n" +
                "  vec3 outgoing = directDiffuse + directSpecular + indirectDiffuse + indirectSpecular + emissive;\n" +
                "vec3 toFrag = positionW - uCamPos; float dist = length(toFrag); vec3 dir = toFrag / max(dist, 0.001); vec3 fogged = nycAerialFog(uEnvAtlas, uEnvAtlasB, uEnvBlend, uFogDensity, uFogHeight, uSunDir, uHazeSunColor, outgoing, positionW, uCamPos, uEnvHas, uFogColor); vec3 outC = (uEncodeSrgb > 0.5) ? nycLinToSrgbD(nycToneMapD(fogged)) : max(fogged, vec3(0.0)); fragColor = vec4(outC, 1.0);\n" +
                "}\n";
        }
    }
}
