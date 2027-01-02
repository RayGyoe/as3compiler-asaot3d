// ShRenderPipeline -- custom HDR frame owner for Shanghai (ported NYC forward+HDR chain).
//
// Frame order (all material shaders stay in CityNative so material buckets stay fixed):
//   1. CSM dual 2048 cascades + offline 8m city height-map sweep (ShSunShadow, PCSS in FS).
//   2. Curtain-wall reflection probe: one 256 px linear HDR face per frame when dirty.
//   3. Wet-road planar reflection into half-res linear HDR mirror RT.
//   4. Main scene forward pass into rgbaHalfFloat linear HDR color + depth32f
//      (uHdrLinearOut=1 skips tone-map/sRGB tail; SkyRig dome draws linear first).
//   5. NycSky-style physical sky + volumetric clouds on background depth pixels only
//      (DSV = null so depth32f is only sampled, never attached -> D3D12/WebGL2 safe).
//   6. GTAO (depth->view-normal reconstruction + 16-sample GTAO + a-trous denoise).
//   7. ShPost: meter auto-exposure -> 5-mip Bloom -> AgX grade (AO composited on diffuse
//      radiance before bloom) -> FSR1 EASU + RCAS -> backbuffer, then Stage3DApp present().
package shcity
{
    import flash.display3D.Context3D;
    import flash.display3D.Context3DNative;
    import flash.utils.ByteArray;
    import flash.utils.Endian;
    import flash.utils.getTimer;

    import asaot.three.NativeShaderRenderer;
    import asaot.three.loaders.FileLoader;
    import asaot.three.cameras.Camera;
    import asaot.three.core.BufferGeometry;
    import asaot.three.core.Object3D;
    import asaot.three.core.BufferAttribute;
    import asaot.three.math.Matrix4;
    import asaot.three.objects.Mesh;
    import asaot.three.scenes.Scene;
    import flash.display3D.textures.Texture;
    import asaot.three.materials.ShaderMaterial;
    import asaot.three.materials.Material;

    public class ShRenderPipeline
    {
        private var _renderer:NativeShaderRenderer;
        private var _ctx:Context3D;
        private var _n:Context3DNative;
        private var _scene:Scene;
        private var _camera:Camera;
        private var _set:CityNativeSet;
        private var _sky:SkyRig;
        private var _refl:CityReflection = null;
        private var _probe:CityProbe = null;

        public var postEnabled:Boolean = true;
        public var aoEnabled:Boolean = true;
        public var csmEnabled:Boolean = true;
        public var skyEnabled:Boolean = true;
        public var renderScale:Number = 0.85;
        public var aoStrength:Number = 0.65;
        public var skyPassLs:Object = null;

        public var post:ShPost = null;
        public var ao:ShAo = null;
        public var skyPass:ShSky = null;
        public var csm:ShSunShadow = null;

        private var _sceneColor:Texture = null;
        private var _sceneDepth:Texture = null;
        private var _depthColorDummy:Texture = null;
        private var _depthMat:ShaderMaterial = null;
        private var _depthInstMat:ShaderMaterial = null;
        private var _depthRotInstMat:ShaderMaterial = null;
        private var _prepassMs:Number = 0;
        private var _vpM:Matrix4 = new Matrix4();
        private var _mvpM:Matrix4 = new Matrix4();
        private var _depthMeshes:Array = [];
        private var _lastDepthCollectFrame:int = -999;
        private var _loggedDepthCount:Boolean = false;
        private var _sceneColors:Array = [];
        private var _sceneW:int = 0;
        private var _sceneH:int = 0;
        private var _fsMesh:Mesh = null;
        private var _projInv:Matrix4 = new Matrix4();
        private var _probeDirty:Boolean = true;
        private var _probeFace:int = 0;
        private var _probeX:Number = 1e9, _probeZ:Number = 1e9, _probeHour:Number = -999;
        private var _shadeBound:Boolean = false;
        private var _mirrorPrimed:Boolean = false;
        private var _loggedHdr:Boolean = false;
        private var _lastLookIdx:int = -1;

        public function ShRenderPipeline(renderer:NativeShaderRenderer, context:Context3D,
                                         scene:Scene, camera:Camera, set:CityNativeSet,
                                         sky:SkyRig, d:ShData)
        {
            _renderer = renderer;
            _ctx = context;
            _n = renderer.context3DNative as Context3DNative;
            _scene = scene;
            _camera = camera;
            _set = set;
            _sky = sky;

            post = initStep("ShPost", function():Object { return new ShPost(renderer, context); }) as ShPost;
            ao = initStep("ShAo", function():Object { return new ShAo(renderer, context); }) as ShAo;
            skyPass = initStep("ShSky", function():Object { return new ShSky(context, _n); }) as ShSky;
            csm = initStep("ShSunShadow", function():Object { return new ShSunShadow(renderer, context); }) as ShSunShadow;
            csm.shadowIntensity = 0.85;
            csm.normalBias = 0.06;
            if (d != null) csm.setCityData(d);

            var g:BufferGeometry = new BufferGeometry();
            g.setAttribute("position", new BufferAttribute(vecOf([-1, 3, 0, -1, -1, 0, 3, -1, 0]), 3));
            g.setIndex(new BufferAttribute(vecOf([0, 1, 2]), 1));
            _fsMesh = new Mesh(g, null);
            _fsMesh.frustumCulled = false;

            _depthMat = makeDepthMat("ShDepthPrepass", ShSunShadow.SOLID_VS);
            _depthInstMat = makeDepthMat("ShDepthPrepassInst", ShSunShadow.SOLID_INST_VS);
            _depthRotInstMat = makeDepthMat("ShDepthPrepassRotInst", ShSunShadow.SOLID_INST_ROT_VS);

            try { applyHdrMode(true); logNow("[ShanghaiHdr] init OK: applyHdrMode"); }
            catch (em:Error) { logNow("[ShanghaiHdr] init FAIL applyHdrMode: " + em.message + " " + em.getStackTrace()); throw em; }

            loadShadeGrid();
        }


        private static function makeDepthMat(nm:String, vs:String):ShaderMaterial
        {
            var m:ShaderMaterial = new ShaderMaterial();
            m.name = nm;
            m.vertexShader = vs;
            m.fragmentShader = ShSunShadow.DEPTH_FS;
            m.uniforms = { uLightMVP: { value: null } };
            m.lights = false;
            m.depthTest = true; m.depthWrite = true;
            m.transparent = false; m.side = Material.DoubleSide;
            return m;
        }

        // Pick a depth material matching the geometry's instanced vertex layout, or
        // null to skip (alpha-blended non-depth materials with no solid volume).
        private function depthMatFor(m:Mesh):ShaderMaterial
        {
            var g:BufferGeometry = m.geometry;
            if (g == null || g.attributes == null) return null;
            var iX:BufferAttribute = g.attributes["iXform"] as BufferAttribute;
            if (iX != null && iX.divisor > 0) {
                var iRot:BufferAttribute = g.attributes["iRot"] as BufferAttribute;
                if (iRot != null && iRot.divisor > 0) return _depthRotInstMat;
                return _depthInstMat;
            }
            for (var k:Object in g.attributes) {
                var at:BufferAttribute = g.attributes[k] as BufferAttribute;
                if (at != null && at.divisor > 0) return null;
            }
            return _depthMat;
        }

        private function collectDepthMeshes(o:Object3D):void
        {
            if (o == null || !o.visible) return;
            if (o is Mesh) {
                var m:Mesh = o as Mesh;
                var mat:Material = m.material as Material;
                if (m.geometry != null && mat != null && mat.depthWrite
                    && depthMatFor(m) != null) {
                    _depthMeshes.push(m);
                }
            }
            var n:int = o.children.length;
            for (var i:int = 0; i < n; i++) collectDepthMeshes(o.children[i] as Object3D);
        }

        // Pure native drawNative pass: nativeMode stays 1 for every draw, so the backend
        // binds _sceneDepth (nativeDepth) consistently for all draws and depth clears.
        private function renderDepthPrepass(frameIdx:int):void
        {
            var tp:int = getTimer();
            if (frameIdx - _lastDepthCollectFrame >= 30 || _depthMeshes.length == 0) {
                _lastDepthCollectFrame = frameIdx;
                _depthMeshes.length = 0;
                collectDepthMeshes(_scene);
            }
            _vpM.multiplyMatrices(_camera.projectionMatrix, _camera.matrixWorldInverse);
            _n.setRenderTargets([_depthColorDummy], _sceneDepth, 0);
            clearScissor();
            _ctx.setDepthTest(true, "lessEqual");
            _ctx.setCulling("none");
            _ctx.setBlendFactors("one", "zero");
            _ctx.clear(0, 0, 0, 1, 1.0, 0, 3);
            _renderer.setDrawCamera(_camera);
            var drawn:int = 0;
            var n:int = _depthMeshes.length;
            for (var i:int = 0; i < n; i++) {
                var m:Mesh = _depthMeshes[i] as Mesh;
                if (!m.visible || (m.parent != null && !m.parent.visible)) continue;
                var dm:ShaderMaterial = depthMatFor(m);
                if (dm == null) continue;
                _mvpM.multiplyMatrices(_vpM, m.matrixWorld);
                dm.uniforms["uLightMVP"]["value"] = _mvpM.elements;
                _renderer.drawNative(m, dm);
                drawn++;
            }
            _prepassMs = _prepassMs * 0.85 + (getTimer() - tp) * 0.15;
            if (!_loggedDepthCount) {
                _loggedDepthCount = true;
                logNow("[ShanghaiHdr] depth prepass meshes=" + drawn);
            }
        }

        private static function logNow(s:String):void { System.output(s + "\n"); }

        private static function vecOf(a:Array):Vector.<Number>
        {
            var v:Vector.<Number> = new Vector.<Number>();
            for (var i:int = 0; i < a.length; i++) v.push(Number(a[i]));
            return v;
        }

        private static function initStep(label:String, fn:Function):Object
        {
            try {
                var r:Object = fn();
                logNow("[ShanghaiHdr] init OK: " + label);
                return r;
            } catch (e:Error) {
                logNow("[ShanghaiHdr] init FAIL at " + label + ": " + e.message + " " + e.getStackTrace());
                throw e;
            }
        }

        public function setHelpers(refl:CityReflection, probe:CityProbe):void
        {
            _refl = refl;
            _probe = probe;
            applyHdrMode(postEnabled);
        }

        private function loadShadeGrid():void
        {
            var self:ShRenderPipeline = this;
            logNow("[ShanghaiHdr] loadShadeGrid start");
            var loader:FileLoader = new FileLoader();
            logNow("[ShanghaiHdr] setResponseType ok");
            loader.setResponseType("arraybuffer");
            logNow("[ShanghaiHdr] calling load");
            loader.load("app:/assets/shanghai/shade.bin", function(data:Object):void {
                try {
                    var ba:ByteArray = data as ByteArray;
                    ba.endian = Endian.BIG_ENDIAN;
                    ba.position = 0;
                    var magic:String = ba.readUTFBytes(4);
                    if (magic != "SHH1") {
                        logNow("[ShanghaiHdr] shade.bin bad magic " + magic);
                        return;
                    }
                    var w:int = ba.readUnsignedInt();
                    var h:int = ba.readUnsignedInt();
                    var minX:Number = ba.readFloat();
                    var minZ:Number = ba.readFloat();
                    var cell:Number = ba.readFloat();
                    var packed:ByteArray = new ByteArray();
                    ba.readBytes(packed);
                    self.csm.bindHeightBytes(packed, w, h, minX, minZ, cell, 4.0);
                    self._shadeBound = true;
                    logNow("[ShanghaiHdr] shadeGrid loaded " + w + "x" + h + " cell=" + cell);
                } catch (err:Error) {
                    logNow("[ShanghaiHdr] shade.bin parse failed: " + err.message);
                }
            }, null, function(e:Object):void {
                logNow("[ShanghaiHdr] shade.bin load error: " + e);
            });
        }

        public function markProbeDirty():void { _probeDirty = true; }
        public function get shadeReady():Boolean { return _shadeBound && csm != null && csm.shadeReady; }
        public function get csmReady():Boolean { return csm != null && csm.ready; }

        public function applyHdrMode(on:Boolean):void
        {
            postEnabled = on;
            _set.hdrLinear = on;
            _set.sunShadow = csm;
            _set.sunShadowOn = on && csmEnabled;
            if (_refl != null) _refl.linearHdr = false;
            if (_probe != null) {
                _probe.setLinearHdr(on);
                _set.probePx = _probe.facePx;
                _set.probeNx = _probe.faceNx;
                _set.probePz = _probe.facePz;
                _set.probeNz = _probe.faceNz;
            }
        }

        private function ensureTargets(backW:int, backH:int):void
        {
            var scale:Number = renderScale;
            if (scale < 0.5) scale = 0.5; else if (scale > 1.0) scale = 1.0;
            var sw:int = Math.max(64, int(Math.round(backW * scale)));
            var sh:int = Math.max(64, int(Math.round(backH * scale)));
            if (_sceneColor != null && _sceneW == sw && _sceneH == sh) return;
            if (_sceneColor != null) _sceneColor.dispose();
            if (_sceneDepth != null) _sceneDepth.dispose();
            if (_depthColorDummy != null) _depthColorDummy.dispose();
            _sceneW = sw; _sceneH = sh;
            _sceneColor = _n.createTexture(sw, sh, "rgbaHalfFloat", true, false) as Texture;
            _sceneDepth = _n.createDepthTexture(sw, sh, "depth32f") as Texture;
            _depthColorDummy = _n.createTexture(sw, sh, "rgbaHalfFloat", true, false) as Texture;
            _sceneColors = [_sceneColor];
            logNow("[ShanghaiHdr] scene HDR RT " + sw + "x" + sh + " back=" + backW + "x" + backH);
        }

        private function updateSkyLs(hour:Number):void
        {
            var ls:Object;
            if (hour >= 5.5 && hour < 8.5) {
                var a:Object = LightPresets.presetState(2, {});
                var b:Object = LightPresets.presetState(0, {});
                ls = LightPresets.blendStates(a, b, (hour - 5.5) / 3.0, {});
                ls["skyExposure"] = 0.22;
            } else if (hour >= 8.5 && hour < 16.5) {
                ls = LightPresets.presetState(1, {});
            } else if (hour >= 16.5 && hour < 19.2) {
                ls = LightPresets.presetState(0, {});
            } else {
                ls = LightPresets.presetState(3, {});
                ls["skyExposure"] = 0.22;
                ls["cloudCoverage"] = 0.28;
            }
            ls["sunDir"] = [_sky.sunDirX, _sky.sunDirY, _sky.sunDirZ];
            ls["nightFactor"] = _sky.nightFactor;
            if (_sky != null && hour >= 5 && hour < 19.5) {
                ls["cloudCoverage"] = Math.min(0.85, Math.max(Number(ls["cloudCoverage"]), _sky.cloudCoverage * 0.8));
            }
            skyPassLs = ls;
        }

        private static function csmPresetIndex(hour:Number):int
        {
            if (hour >= 5.5 && hour < 8.5) return 0;
            if (hour >= 8.5 && hour < 16.5) return 1;
            if (hour >= 16.5 && hour < 19.2) return 0;
            return 3;
        }

        private function clearScissor():void { _ctx.setScissorRectangle(null); }

        public function renderFrame(dt:Number, frameIdx:int, presetIdx:int, clockHour:Number,
                                    backW:int, backH:int, reflectOn:Boolean, probeEnabledFlag:Boolean):void
        {
            var t0:int = getTimer();
            if (!postEnabled) {
                _set.hdrLinear = false;
                _set.sunShadowOn = false;
                _n.setBackBuffer();
                _renderer.render(_scene, _camera);
                return;
            }

            _camera.updateMatrixWorld(true);
            if (backW < 2 || backH < 2) return;
            ensureTargets(backW, backH);

            _set.hdrLinear = true;
            _set.sunShadow = csm;
            _set.sunShadowOn = csmEnabled;

            updateSkyLs(clockHour);
            var ls:Object = skyPassLs;
            csm.shadowIntensity = (clockHour >= 5.5 && clockHour < 19.5) ? 0.8 : 0.28;


            // 1. Sun CSM cascades
            if (csmEnabled && csm != null) {
                csm.render(_scene, _camera, ls, true);
            }

            // 2. Curtain-wall reflection probe (one face per frame when dirty).
            if (_probe != null && _probe.ok && probeEnabledFlag) {
                if (Math.abs(_camera.position.x - _probeX) > 90 || Math.abs(_camera.position.z - _probeZ) > 90
                    || Math.abs(clockHour - _probeHour) > 0.4) _probeDirty = true;
                if (_probeDirty && (frameIdx % 2) == 0) {
                    _probeX = _camera.position.x; _probeZ = _camera.position.z;
                    _probeHour = clockHour;
                    _probe.renderFace(_scene, _set, _probeX, 10.0, _probeZ, _probeFace);
                    _probeFace++;
                    if (_probeFace >= 4) { _probeFace = 0; _probeDirty = false; }
                }
            }

            // 3. Planar road reflection (linear HDR mirror target when postEnabled).
            if (_refl != null && (!_mirrorPrimed || (frameIdx % 2) == 0)) {
                // Mirror pass uses the legacy tone-mapped sRGB material tail + bgra RT so
                // SkyRig's AGAL dome and CityNative share one encoding; main FS linearizes it.
                _set.hdrLinear = false;
                _set.sync(_sky, 1.0);
                _refl.render(_scene, _camera, _set, reflectOn, _sceneW, _sceneH);
                _set.hdrLinear = true;
                _mirrorPrimed = true;
            }

            _set.sync(_sky, 1.0);

            // 4. Depth prepass (pure native) fills _sceneDepth for sky + GTAO.
            if (_refl != null && _mirrorPrimed && reflectOn) _set.setRoadReflection(_refl.map, _sceneW, _sceneH, true);
            renderDepthPrepass(frameIdx);

            // 5. Forward main scene color into rgbaHalfFloat HDR RT. Use Stage3D
            // setRenderToTexture so nativeDepth is null and BOTH nativeMode=0 (AGAL
            // standard materials) and nativeMode=1 draws share one rtDepth DSV.
            _ctx.setRenderToTexture(_sceneColor, true);
            clearScissor();
            _ctx.setDepthTest(true, "lessEqual");
            _ctx.setBlendFactors("one", "zero");
            _renderer.render(_scene, _camera);

            // 5. Physical sky + volumetric clouds on background pixels (DSV=null avoids depth feedback).
            clearScissor();
            if (skyEnabled) {
                _projInv.copy(_camera.projectionMatrix).invert();
                skyPass.fillUniforms(_sceneDepth, _camera.matrixWorld.elements, _projInv.elements,
                                     Number(_camera.projectionMatrix.elements[5]), _sceneH, _set.time, skyPassLs);
                _n.setRenderTargets(_sceneColors, null, 0);
                _ctx.setDepthTest(false, "always");
                _ctx.setCulling("none");
                _ctx.setBlendFactors("one", "zero");
                _renderer.drawNative(_fsMesh, skyPass.material);
            }

            // 6. GTAO contact ambient occlusion from depth (normal reconstruction inside ShAo).
            clearScissor();
            if (aoEnabled) {
                ao.renderFromSceneDepth(_sceneDepth, _sceneW, _sceneH, _camera, true);
                post.aoTexture = ao.aoOut;
                post.aoStrength = aoStrength;
            } else {
                post.aoTexture = null;
                post.aoStrength = 0.0;
            }

            // 7. Auto-exposure + Bloom + AgX + FSR1 -> backbuffer.
            post.update(dt);
            if (_lastLookIdx != presetIdx) {
                _lastLookIdx = presetIdx;
                post.transitionTo(presetIdx, 1.2);
            }
            clearScissor();
            post.renderPost(_fsMesh, _sceneColor, dt, _sceneW, _sceneH, backW, backH);

            if (frameIdx <= 5 || frameIdx == 59) {
            }
            if (!_loggedHdr) {
                _loggedHdr = true;
                logNow("[ShanghaiHdr] first HDR frame done in " + (getTimer() - t0) + "ms (CPU submit) prepassMs=" + _prepassMs.toFixed(2));
            }
        }
    }
}
