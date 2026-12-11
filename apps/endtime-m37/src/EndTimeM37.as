// EndTimeM37 -- "The End of Time": a black hole devouring time itself.
//
// A faithful port of the reference single-file three.js demo (temp/index.html,
// "时间的尽头 · THE END OF TIME") onto asaot3d's native shader channel:
//   * procedural deep-space background (nebula + two twinkling star layers)
//   * event horizon + camera-facing photon ring + Keplerian accretion disk
//     (shear noise + doppler beaming) + two relativistic jet cones
//   * 30,000 GPU sand-of-time billboards on decaying Keplerian orbits, with a
//     mouse repulsion field and click ripples (reference uses 42k GL points;
//     Stage3D has no point primitive, so each is a view-space-expanded quad,
//     chunked to stay under the 16-bit index limit)
//   * a broken gold clock ring: 7 torus arcs, 60 ticks, 12 Roman numerals,
//     a frozen second hand, 130 tumbling shards (EndClock)
//   * HDR bloom post chain: bright pass -> 4-level separable blur -> composite
//     (chromatic aberration, vignette, film grain, ACES, gamma, fade-in)
//   * orbit camera (damping / wheel dolly / idle auto-rotate), the 14 s
//     collapse finale, and a Planck-time countdown to heat death
//
// NO AGAL FALLBACK. Every material is author-written GLSL ES 3.00; without the
// native-shader feature RendererFactory.hasNativeChannel() is false and this
// demo THROWS at startup (AGENTS.md §0 -- a wrong picture is worse than none).
//
// WHAT IS NOT PORTED, AND WHY (AGENTS.md §1.5 -- report, do not silently drop):
//   * Generative WebAudio (drone / tick / whoosh). as-aot has no audio API; the
//     M key reports this once instead of pretending. The visual tick (the frozen
//     hand's spasm) is kept.
//   * The reference's Chinese DOM HUD is rendered in English for font
//     portability (the web arm injects only Arial; CJK glyphs would be tofu).
//     The Roman numerals on the ring are language-independent and kept.
package
{
    import flash.display.BitmapData;
    import flash.display3D.Context3DTextureFormat;
    import flash.events.Event;
    import flash.events.MouseEvent;
    import flash.geom.Rectangle;
    import flash.text.TextField;
    import flash.text.TextFormat;
    import flash.ui.Keyboard;
    import flash.utils.getTimer;

    import asaot.three.NativeShaderRenderer;
    import asaot.three.RendererFactory;
    import asaot.three.app.Stage3DApp;
    import asaot.three.cameras.PerspectiveCamera;
    import asaot.three.controls.OrbitControls;
    import asaot.three.core.BufferAttribute;
    import asaot.three.core.BufferGeometry;
    import asaot.three.geometries.ConeGeometry;
    import asaot.three.geometries.PlaneGeometry;
    import asaot.three.geometries.RingGeometry;
    import asaot.three.geometries.SphereGeometry;
    import asaot.three.materials.Material;
    import asaot.three.materials.ShaderMaterial;
    import asaot.three.math.Vector3;
    import asaot.three.objects.Group;
    import asaot.three.objects.Mesh;
    import asaot.three.scenes.Scene;

    public class EndTimeM37 extends Stage3DApp
    {
        private static const TAU:Number = Math.PI * 2;
        private static const SAND_COUNT:int = 30000;
        private static const SAND_CHUNK:int = 15000;     // 4 verts each -> 60000 < 65536
        private static const DUST_COUNT:int = 900;
        private static const BLOOM_LEVELS:int = 4;
        private static const COLLAPSE_D:Number = 14;

        // ---- native channel ------------------------------------------------
        private var _nr:NativeShaderRenderer;
        private var _native:Object;
        private var _fnSetTargets:Function;
        private var _fnBackBuffer:Function;

        // ---- shared uniforms (one writer: the frame loop) ------------------
        private var U:Object;

        // ---- scene ---------------------------------------------------------
        private var _controls:OrbitControls;
        private var _clock:EndClock;
        private var _halo:Mesh;
        private var _sand:Array = [];
        private var _sandMat:ShaderMaterial;
        private var _dustMat:ShaderMaterial;
        private var _bgMat:ShaderMaterial;

        // ---- post ----------------------------------------------------------
        private var _quad:Mesh;
        private var _rtScene:Object;
        private var _rtDepth:Object;
        private var _rtBright:Object;
        private var _levels:Array = [];
        private var _mBright:ShaderMaterial;
        private var _mBlur:ShaderMaterial;
        private var _mComposite:ShaderMaterial;
        private var _mProbe:ShaderMaterial;
        private var _rw:int;
        private var _rh:int;
        private var _dpr:Number = 1;

        // ---- interaction / state -------------------------------------------
        private var _mouseNDC:Vector3 = new Vector3();
        private var _mouseInside:Boolean = false;
        private var _downX:Number = 0;
        private var _downY:Number = 0;
        private var _downT:int = 0;
        private var _downMoved:Number = 0;
        private var _lastInteract:int = 0;
        private var _rippleCount:int = 0;
        private var _handSpasm:Number = 0;
        private var _collapseActive:Boolean = false;
        private var _collapseT:Number = 0;
        private var _cdValue:Number = 9223372036854775807;
        private var _cdAccum:Number = 0;
        private var _simTime:Number = 0;
        private var _fade:Number = 0;
        private var _soundReported:Boolean = false;

        // ---- HUD -----------------------------------------------------------
        private var _hudTitle:TextField;
        private var _hudCount:TextField;
        private var _hudHint:TextField;
        private var _caption:TextField;

        // ---- self-check ----------------------------------------------------
        private var _frames:int = 0;
        private var _checked:Boolean = false;
        private var _failures:int = 0;
        private var _draws:int = 0;

        public function EndTimeM37()
        {
            super();
        }

        override protected function frameRateCap():Number { return 60; }
        override protected function showStats():Boolean { return false; }
        override protected function frameDrawCalls():int { return _draws; }
        override protected function frameTriangles():int { return 0; }

        // ==================================================================
        // Scene
        // ==================================================================
        override protected function createScene():void
        {
            _ownsFrame = true;

            if (!RendererFactory.hasNativeChannel() || !(_renderer is NativeShaderRenderer))
            {
                throw new Error("EndTimeM37 requires the native shader channel " +
                    "(--features native-shader). Every material is GLSL ES 3.00; " +
                    "there is no AGAL fallback.");
            }
            _nr = NativeShaderRenderer(_renderer);
            _native = _nr.context3DNative;
            _fnSetTargets = _native["setRenderTargets"];
            _fnBackBuffer = _native["setBackBuffer"];

            U = {
                uTime: { value: 0 },
                uCollapse: { value: 0 },
                uMouse: { value: [0, 0, 0] },
                uMouseActive: { value: 0 },
                uRipple: { value: [0, 0, -100, 0] },
                uDpr: { value: _dpr }
            };

            _rw = stage.stageWidth;
            _rh = stage.stageHeight;
            this.makeTargets();
            this.makePostMaterials();

            _scene = new Scene();
            _camera = new PerspectiveCamera(50, Number(_rw) / _rh, 0.1, 1500);
            this.placeCamera(0.62, 1.02, 88);
            this.makeControls();

            this.buildBackground();
            this.buildBlackHole();
            this.buildParticles();
            _clock = new EndClock(U);
            _scene.add(_clock.group);
            _scene.add(_clock.shards);

            this.buildHud();
            this.installMouse();

            logLine("endtime-m37: " + SAND_COUNT + " sand billboards (" + _sand.length +
                " chunks) + " + DUST_COUNT + " dust; 7 arcs / 60 ticks / 12 numerals / 130 shards; " +
                _rw + "x" + _rh + " HDR; bright + " + BLOOM_LEVELS + "-level blur + composite");
        }

        private function placeCamera(theta:Number, phi:Number, radius:Number):void
        {
            var sp:Number = Math.sin(phi), cp:Number = Math.cos(phi);
            _camera.position.set(Math.sin(theta) * sp * radius, cp * radius, Math.cos(theta) * sp * radius);
            _camera.lookAt(0, 0, 0);
        }

        private function makeControls():void
        {
            _controls = new OrbitControls(_camera, stage);
            _controls.enableDamping = true;
            _controls.dampingFactor = 0.08;
            _controls.minDistance = 26;
            _controls.maxDistance = 140;
            _controls.minPolarAngle = 0.30;
            _controls.maxPolarAngle = 1.48;
            _controls.enablePan = false;
            _controls.autoRotate = true;
            _controls.autoRotateSpeed = 0.5;
            _controls.target.set(0, 0, 0);
            _controls.setSize(stage.stageWidth, stage.stageHeight);
            _controls.update();
            _lastInteract = getTimer();
        }

        // ---- render targets ------------------------------------------------
        private function makeTargets():void
        {
            _rtScene = _native["createTexture"](_rw, _rh, Context3DTextureFormat.RGBA_HALF_FLOAT, true, false);
            _rtDepth = _native["createDepthTexture"](_rw, _rh, "depth32f");
            _rtBright = _native["createTexture"](Math.max(1, _rw >> 1), Math.max(1, _rh >> 1),
                Context3DTextureFormat.RGBA_HALF_FLOAT, true, false);
            _levels = [];
            var w:int = _rw, h:int = _rh;
            for (var i:int = 0; i < BLOOM_LEVELS; i++)
            {
                w = Math.max(1, w >> 1);
                h = Math.max(1, h >> 1);
                _levels.push({
                    out: _native["createTexture"](w, h, Context3DTextureFormat.RGBA_HALF_FLOAT, true, false),
                    tmp: _native["createTexture"](w, h, Context3DTextureFormat.RGBA_HALF_FLOAT, true, false),
                    w: w, h: h
                });
            }
        }

        private function mat(vs:String, fs:String):ShaderMaterial
        {
            var m:ShaderMaterial = new ShaderMaterial();
            m.vertexShader = vs;
            m.fragmentShader = fs;
            m.toneMapped = false;
            return m;
        }

        private function makePostMaterials():void
        {
            _quad = new Mesh(new PlaneGeometry(2, 2), null);
            _quad.frustumCulled = false;

            _mBright = this.mat(EndShaders.QUAD_VS, EndShaders.BRIGHT_FS);
            _mBright.uniforms = { tInput: { value: null }, uThresh: { value: 0.6 } };

            _mBlur = this.mat(EndShaders.QUAD_VS, EndShaders.BLUR_FS);
            _mBlur.uniforms = { tInput: { value: null }, uDir: { value: [0, 0] } };

            _mComposite = this.mat(EndShaders.QUAD_VS, EndShaders.COMPOSITE_FS);
            _mComposite.uniforms = {
                tScene: { value: null }, tB0: { value: null }, tB1: { value: null },
                tB2: { value: null }, tB3: { value: null },
                uBloom: { value: 1.3 }, uTime: U.uTime, uFlash: { value: 0 },
                uFade: { value: 0 }, uCA: { value: 0.012 }, uExposure: { value: 1.1 },
                uRes: { value: [_rw, _rh] }
            };

            _mProbe = this.mat(EndShaders.QUAD_VS, EndShaders.PROBE_FS);
            _mProbe.uniforms = { uSrc: { value: null }, uChan: { value: 0 }, uGain: { value: 1 }, uBias: { value: 0 } };
        }

        // ---- background ----------------------------------------------------
        private function buildBackground():void
        {
            _bgMat = this.mat(EndShaders.WORLD_VS, EndShaders.BG_FS);
            _bgMat.side = Material.BackSide;
            _bgMat.depthWrite = false;
            _bgMat.depthTest = false;
            _bgMat.uniforms = { uTime: U.uTime };
            var bg:Mesh = new Mesh(new SphereGeometry(560, 48, 32), _bgMat);
            bg.frustumCulled = false;
            bg.renderOrder = -10;
            _scene.add(bg);
        }

        // ---- black hole: horizon + photon ring + disk + jets ---------------
        private function buildBlackHole():void
        {
            var holeMat:ShaderMaterial = this.mat(EndShaders.WORLD_VS, EndShaders.HOLE_FS);
            holeMat.uniforms = { uTime: U.uTime, uCollapse: U.uCollapse };
            var hole:Mesh = new Mesh(new SphereGeometry(5, 48, 32), holeMat);
            hole.frustumCulled = false;
            _scene.add(hole);

            var haloMat:ShaderMaterial = this.mat(EndShaders.WORLD_VS, EndShaders.HALO_FS);
            haloMat.transparent = true;
            haloMat.blending = Material.AdditiveBlending;
            haloMat.depthWrite = false;
            haloMat.side = Material.DoubleSide;
            haloMat.uniforms = { uTime: U.uTime, uCollapse: U.uCollapse };
            _halo = new Mesh(new PlaneGeometry(24, 24), haloMat);
            _halo.frustumCulled = false;
            _halo.renderOrder = 1;
            _scene.add(_halo);

            var diskMat:ShaderMaterial = this.mat(EndShaders.WORLD_VS, EndShaders.DISK_FS);
            diskMat.transparent = true;
            diskMat.blending = Material.AdditiveBlending;
            diskMat.depthWrite = false;
            diskMat.side = Material.DoubleSide;
            diskMat.uniforms = { uTime: U.uTime, uCollapse: U.uCollapse };
            var disk:Mesh = new Mesh(new RingGeometry(5.4, 24, 160, 1), diskMat);
            disk.rotation.x = -Math.PI / 2;
            disk.frustumCulled = false;
            disk.renderOrder = 2;
            _scene.add(disk);

            var jetGeo:ConeGeometry = new ConeGeometry(3.4, 52, 40, 1, true);
            var jetUpMat:ShaderMaterial = this.jetMat(1);
            var jetDnMat:ShaderMaterial = this.jetMat(-1);
            var jetUp:Mesh = new Mesh(jetGeo, jetUpMat);
            jetUp.position.y = 27;
            jetUp.frustumCulled = false;
            jetUp.renderOrder = 3;
            var jetDn:Mesh = new Mesh(jetGeo, jetDnMat);
            jetDn.position.y = -27;
            jetDn.rotation.z = Math.PI;
            jetDn.frustumCulled = false;
            jetDn.renderOrder = 3;
            _scene.add(jetUp);
            _scene.add(jetDn);
        }

        private function jetMat(dir:Number):ShaderMaterial
        {
            var m:ShaderMaterial = this.mat(EndShaders.WORLD_VS, EndShaders.JET_FS);
            m.transparent = true;
            m.blending = Material.AdditiveBlending;
            m.depthWrite = false;
            m.side = Material.DoubleSide;
            m.uniforms = { uTime: U.uTime, uCollapse: U.uCollapse, uDir: { value: dir } };
            return m;
        }

        // ---- particles -----------------------------------------------------
        private function buildParticles():void
        {
            _sandMat = this.mat(EndShaders.SAND_VS, EndShaders.SAND_FS);
            _sandMat.transparent = true;
            _sandMat.blending = Material.AdditiveBlending;
            _sandMat.depthWrite = false;
            _sandMat.side = Material.DoubleSide;
            _sandMat.uniforms = {
                uTime: U.uTime, uCollapse: U.uCollapse, uDpr: U.uDpr,
                uPointScale: { value: 0.002 }, uMouse: U.uMouse,
                uMouseActive: U.uMouseActive, uRipple: U.uRipple
            };
            var made:int = 0;
            while (made < SAND_COUNT)
            {
                var n:int = Math.min(SAND_CHUNK, SAND_COUNT - made);
                var sm:Mesh = new Mesh(this.particleGeo(n, false), _sandMat);
                sm.frustumCulled = false;
                sm.renderOrder = 4;
                _scene.add(sm);
                _sand.push(sm);
                made += n;
            }

            _dustMat = this.mat(EndShaders.DUST_VS, EndShaders.DUST_FS);
            _dustMat.transparent = true;
            _dustMat.blending = Material.AdditiveBlending;
            _dustMat.depthWrite = false;
            _dustMat.side = Material.DoubleSide;
            _dustMat.uniforms = { uTime: U.uTime, uDpr: U.uDpr, uPointScale: { value: 0.002 } };
            var dust:Mesh = new Mesh(this.particleGeo(DUST_COUNT, true), _dustMat);
            dust.frustumCulled = false;
            dust.renderOrder = 4;
            _scene.add(dust);
        }

        // Each particle is a quad: position.xyz carries seed.xyz (sand) or the
        // base position (dust); uv.x carries seed.w (sand) or seed (dust); uv.y
        // is the corner id 0..3. The vertex shader expands the quad in view space.
        private function particleGeo(count:int, dust:Boolean):BufferGeometry
        {
            var pos:Vector.<Number> = new Vector.<Number>(count * 4 * 3, true);
            var uv:Vector.<Number> = new Vector.<Number>(count * 4 * 2, true);
            var idx:Vector.<Number> = new Vector.<Number>(count * 6, true);
            for (var i:int = 0; i < count; i++)
            {
                var sx:Number, sy:Number, sz:Number, sw:Number;
                if (dust)
                {
                    var r:Number = 20 + Math.random() * 85;
                    var a:Number = Math.random() * TAU;
                    sx = Math.cos(a) * r;
                    sy = (Math.random() - 0.5) * 50;
                    sz = Math.sin(a) * r;
                    sw = Math.random();
                }
                else
                {
                    sx = Math.random(); sy = Math.random(); sz = Math.random(); sw = Math.random();
                }
                for (var c:int = 0; c < 4; c++)
                {
                    var v:int = i * 4 + c;
                    pos[v * 3] = sx; pos[v * 3 + 1] = sy; pos[v * 3 + 2] = sz;
                    uv[v * 2] = sw; uv[v * 2 + 1] = c;
                }
                var b:int = i * 4;
                idx[i * 6] = b; idx[i * 6 + 1] = b + 1; idx[i * 6 + 2] = b + 2;
                idx[i * 6 + 3] = b; idx[i * 6 + 4] = b + 2; idx[i * 6 + 5] = b + 3;
            }
            var g:BufferGeometry = new BufferGeometry();
            g.setAttribute("position", new BufferAttribute(pos, 3));
            g.setAttribute("uv", new BufferAttribute(uv, 2));
            g.setIndex(new BufferAttribute(idx, 1));
            return g;
        }

        // ==================================================================
        // Mouse / keys
        // ==================================================================
        private function installMouse():void
        {
            stage.addEventListener(MouseEvent.MOUSE_MOVE, this.onMouseMove);
            stage.addEventListener(MouseEvent.MOUSE_DOWN, this.onMouseDown);
            stage.addEventListener(MouseEvent.MOUSE_UP, this.onMouseUp);
            stage.addEventListener(Event.MOUSE_LEAVE, this.onMouseLeave);
        }

        private function onMouseMove(e:MouseEvent):void
        {
            _mouseInside = true;
            _mouseNDC.set((stage.mouseX / stage.stageWidth) * 2 - 1,
                          -(stage.mouseY / stage.stageHeight) * 2 + 1, 0);
            if (_downT != 0)
                _downMoved += Math.abs(e.stageX - _downX) + Math.abs(e.stageY - _downY);
            _downX = e.stageX; _downY = e.stageY;
        }

        private function onMouseDown(e:MouseEvent):void
        {
            _downX = e.stageX; _downY = e.stageY;
            _downT = getTimer();
            _downMoved = 0;
            _lastInteract = getTimer();
        }

        private function onMouseUp(e:MouseEvent):void
        {
            if (_downT != 0 && _downMoved < 7 && getTimer() - _downT < 400)
            {
                _mouseNDC.set((e.stageX / stage.stageWidth) * 2 - 1,
                              -(e.stageY / stage.stageHeight) * 2 + 1, 0);
                var p:Vector3 = this.mouseWorldPoint();
                if (p != null) this.triggerRipple(p.x, p.z);
                else this.triggerRipple(0, 0);
            }
            _downT = 0;
            _lastInteract = getTimer();
        }

        private function onMouseLeave(e:Event):void { _mouseInside = false; }

        // Unproject the mouse NDC to the y=0 plane (the reference's
        // mouseWorldPoint), clamped to radius 70 so the force field stays in
        // the sand ring.
        private function mouseWorldPoint():Vector3
        {
            var pe:Vector.<Number> = _camera.projectionMatrix.elements;
            var tanX:Number = 1.0 / pe[0], tanY:Number = 1.0 / pe[5];
            var dir:Vector3 = new Vector3(_mouseNDC.x * tanX, _mouseNDC.y * tanY, -1);
            dir.transformDirection(_camera.matrixWorld);
            if (Math.abs(dir.y) < 1e-4) return null;
            var o:Vector3 = _camera.position;
            var t:Number = -o.y / dir.y;
            if (t <= 0) return null;
            var p:Vector3 = new Vector3(o.x + dir.x * t, o.y + dir.y * t, o.z + dir.z * t);
            var len:Number = Math.sqrt(p.x * p.x + p.z * p.z);
            if (len > 70) { p.x *= 70 / len; p.z *= 70 / len; }
            return p;
        }

        private function triggerRipple(x:Number, z:Number):void
        {
            U.uRipple.value = [x, z, _simTime, 1];
            _rippleCount++;
            _handSpasm = 1;
        }

        private function resetView():void
        {
            _controls.target.set(0, 0, 0);
            this.placeCamera(0.62, 1.02, 88);
            _controls.update();
            _lastInteract = getTimer();
        }

        // ==================================================================
        // Collapse finale + countdown
        // ==================================================================
        private function startCollapse():void
        {
            if (_collapseActive) return;
            _collapseActive = true;
            _collapseT = 0;
        }

        private static function smoothstep(a:Number, b:Number, x:Number):Number
        {
            var t:Number = (x - a) / (b - a);
            if (t < 0) t = 0; else if (t > 1) t = 1;
            return t * t * (3 - 2 * t);
        }

        private function collapseCurve(t:Number):Number
        {
            if (t < 3) return smoothstep(0, 3, t) * 0.35;
            if (t < 9) return 0.35 + smoothstep(3, 9, t) * 0.65;
            if (t < 10.2) return 1;
            return 1 - smoothstep(10.2, 13.5, t);
        }

        private function flashCurve(t:Number):Number
        {
            if (t < 9.4) return 0;
            if (t < 10.1) return smoothstep(9.4, 10.1, t);
            return 1 - smoothstep(10.1, 12.6, t);
        }

        private function updateCollapse(dt:Number):void
        {
            if (!_collapseActive) return;
            _collapseT += dt;
            var t:Number = _collapseT;
            U.uCollapse.value = this.collapseCurve(t);
            _mComposite.uniforms.uFlash.value = this.flashCurve(t);
            _mComposite.uniforms.uBloom.value = 1.3 + U.uCollapse.value * 0.8 + this.flashCurve(t) * 1.2;
            if (t < 3) this.setCaption("ENTROPY ONLY INCREASES");
            else if (t < 9) this.setCaption("TIME IS LOSING ITS MEANING");
            else if (t < 11.5) this.setCaption("ALL RETURNS TO SILENCE");
            else this.setCaption("...AND THEN, BEGIN AGAIN");
            if (t >= COLLAPSE_D)
            {
                _collapseActive = false;
                U.uCollapse.value = 0;
                _mComposite.uniforms.uFlash.value = 0;
                _mComposite.uniforms.uBloom.value = 1.3;
                this.setCaption("");
                _cdValue = 9223372036854775807 - Math.floor(Math.random() * 1e15);
            }
        }

        private function updateCountdown(dt:Number):void
        {
            var rate:Number = 3.7e13 * (1 + U.uCollapse.value * 2.2e5);
            var dec:Number = rate * dt;
            if (dec < 1) dec = 1;
            _cdValue -= dec;
            if (_cdValue < 0) _cdValue = 0;
            _cdAccum += dt;
            if (_cdAccum > 0.1)
            {
                _cdAccum = 0;
                _hudCount.text = "PLANCK TIMES TO HEAT DEATH\n" + groupDigits(_cdValue.toFixed(0));
            }
        }

        private static function groupDigits(s:String):String
        {
            var out:String = "";
            var n:int = s.length;
            for (var i:int = 0; i < n; i++)
            {
                if (i > 0 && (n - i) % 3 == 0) out += ",";
                out += s.charAt(i);
            }
            return out;
        }

        // ==================================================================
        // HUD
        // ==================================================================
        private function buildHud():void
        {
            _hudTitle = this.makeText(22, 0xffd9a0, 24, 20, 560, 64);
            _hudTitle.text = "THE END OF TIME  /  M37\na black hole devouring time itself";
            _hudCount = this.makeText(18, 0x6fd7ff, 24, 0, 620, 60);
            _hudCount.y = stage.stageHeight - 84;
            _hudHint = this.makeText(13, 0x8b8778, 0, 0, 460, 60);
            _hudHint.wordWrap = true;
            _hudHint.text = "drag orbit   wheel dolly   click ripple\nC collapse   R reset   M sound";
            _caption = this.makeText(26, 0xffe9c4, 0, 0, 720, 48);
            _caption.visible = false;
            this.layoutHud();
        }

        private function makeText(size:int, color:uint, x:Number, y:Number, w:Number, h:Number):TextField
        {
            var tf:TextField = new TextField();
            tf.defaultTextFormat = new TextFormat("Consolas", size, color);
            tf.selectable = false;
            tf.multiline = true;
            tf.wordWrap = false;
            tf.width = w;
            tf.height = h;
            tf.x = x;
            tf.y = y;
            this.addChild(tf);
            return tf;
        }

        private function layoutHud():void
        {
            _hudCount.y = stage.stageHeight - 84;
            _hudHint.x = stage.stageWidth - 480;
            _hudHint.y = stage.stageHeight - 70;
            _caption.x = (stage.stageWidth - 720) / 2;
            _caption.y = stage.stageHeight * 0.72;
        }

        private function setCaption(txt:String):void
        {
            if (txt != null && txt != "")
            {
                _caption.text = txt;
                _caption.visible = true;
            }
            else _caption.visible = false;
        }

        // ==================================================================
        // Frame
        // ==================================================================
        override protected function updateFrame(elapsedMs:Number):void
        {
            var dt:Number = Math.min(elapsedMs / 1000, 0.05);
            _frames++;

            if (keys.justPressed(Keyboard.C)) this.startCollapse();
            if (keys.justPressed(Keyboard.R)) this.resetView();
            if (keys.justPressed(Keyboard.M) && !_soundReported)
            {
                _soundReported = true;
                logLine("endtime-m37: generative audio is not ported -- as-aot has no audio API (M reports this once).");
            }

            this.updateCollapse(dt);
            var timeScale:Number = 1 + U.uCollapse.value * 2.5;
            _simTime += dt * timeScale;
            U.uTime.value = _simTime;
            _fade = Math.min(1, _fade + dt / 2.5);
            _mComposite.uniforms.uFade.value = smoothstep(0, 1, _fade);

            // idle auto-rotate only after 4 s without interaction
            _controls.autoRotate = (getTimer() - _lastInteract > 4000);
            _controls.update(dt);

            // mouse force field
            var target:Number = _mouseInside ? 1 : 0;
            U.uMouseActive.value += (target - U.uMouseActive.value) * Math.min(1, dt * 5);
            var mp:Vector3 = this.mouseWorldPoint();
            if (mp != null) U.uMouse.value = [mp.x, mp.y, mp.z];

            // photon ring billboards to the camera
            _halo.quaternion.copy(_camera.quaternion);

            // clock ring + frozen hand
            _handSpasm = Math.max(0, _handSpasm - dt * 1.2);
            _clock.update(_simTime, dt, U.uCollapse.value, _handSpasm,
                _camera.position.x, _camera.position.y, _camera.position.z);

            // particle pixel->world scale from the projection + viewport height
            var pe:Vector.<Number> = _camera.projectionMatrix.elements;
            var pointScale:Number = 2.0 / (pe[5] * _rh);
            _sandMat.uniforms.uPointScale.value = pointScale;
            _dustMat.uniforms.uPointScale.value = pointScale;

            this.updateCountdown(dt);
            this.renderFrame();
        }

        private function renderFrame():void
        {
            _draws = 0;

            // 1. scene into HDR target
            _fnSetTargets([_rtScene], _rtDepth);
            _context.clear(0, 0, 0, 1, 1, 0, 7);
            _nr.render(_scene, _camera);
            _draws += _nr.drawCalls;

            // 2. bright pass (half res)
            _mBright.uniforms.tInput.value = _rtScene;
            this.pass(_mBright, [_rtBright]);

            // 3. 4-level separable blur pyramid
            var input:Object = _rtBright;
            for (var i:int = 0; i < BLOOM_LEVELS; i++)
            {
                var l:Object = _levels[i];
                _mBlur.uniforms.tInput.value = input;
                _mBlur.uniforms.uDir.value = [1.0 / l.w, 0];
                this.pass(_mBlur, [l.tmp]);
                _mBlur.uniforms.tInput.value = l.tmp;
                _mBlur.uniforms.uDir.value = [0, 1.0 / l.h];
                this.pass(_mBlur, [l.out]);
                input = l.out;
            }

            // 4. composite to the back buffer
            var cu:Object = _mComposite.uniforms;
            cu.tScene.value = _rtScene;
            cu.tB0.value = _levels[0].out;
            cu.tB1.value = _levels[1].out;
            cu.tB2.value = _levels[2].out;
            cu.tB3.value = _levels[3].out;
            cu.uRes.value = [_rw, _rh];
            _fnBackBuffer();
            this.pass(_mComposite, null);
        }

        private function pass(material:ShaderMaterial, colors:Array):void
        {
            if (colors != null) _fnSetTargets(colors, null);
            _context.setDepthTest(false, "always");
            _context.setBlendFactors("one", "zero");
            _context.setCulling("frontAndBack");
            _nr.drawNative(_quad, material);
            _context.setCulling("back");
            _draws++;
        }

        // ==================================================================
        // Self-checks (read the finished back buffer once)
        // ==================================================================
        override protected function afterFrame(elapsedMs:Number):void
        {
            if (_checked || _frames < 180) return;   // after the 2.5 s fade-in (uFade=1)
            _checked = true;
            var w:int = stage.stageWidth, h:int = stage.stageHeight;
            var bmd:BitmapData = new BitmapData(w, h, false, 0x000000);
            _context.drawToBitmapData(bmd);
            var sum:Number = 0, n:int = 0, bright:int = 0;
            var cx:int = w >> 1, cy:int = h >> 1;
            var center:Number = 0;
            for (var y:int = 4; y < h; y += 10)
            {
                for (var x:int = 4; x < w; x += 10)
                {
                    var px:int = bmd.getPixel(x, y);
                    var lum:Number = ((px >> 16) & 0xFF) * 0.2126 + ((px >> 8) & 0xFF) * 0.7152 + (px & 0xFF) * 0.0722;
                    sum += lum; n++;
                    if (lum > 40) bright++;
                    if (Math.abs(x - cx) < 40 && Math.abs(y - cy) < 40) center += lum;
                }
            }
            var mean:Number = sum / (n > 0 ? n : 1);
            var brightPct:Number = 100.0 * bright / (n > 0 ? n : 1);
            this.verdict("scene not black (mean luma " + mean.toFixed(1) + " > 1)", mean > 1);
            this.verdict("photon ring / disk bright at center", center > 200);
            this.verdict("particles + bloom cover > 2% of pixels (" + brightPct.toFixed(1) + "%)", brightPct > 2);
            this.verdict("countdown decreasing", _cdValue < 9223372036854775807);
            this.verdict("no AGAL fallback (native channel)", RendererFactory.hasNativeChannel());
            logLine("endtime-m37 self-check: " + (_failures == 0 ? "ALL PASS" : _failures + " FAIL") +
                "  calls=" + _draws + "  ripples=" + _rippleCount);
        }

        private function verdict(what:String, ok:Boolean):void
        {
            if (ok) logLine("PASS " + what);
            else { _failures++; logLine("FAIL " + what); }
        }

        override protected function onViewportResize(w:int, h:int):void
        {
            _rw = w; _rh = h;
            PerspectiveCamera(_camera).aspect = Number(w) / h;
            _camera.updateProjectionMatrix();
            _controls.setSize(w, h);
            this.makeTargets();
            _mComposite.uniforms.uRes.value = [_rw, _rh];
            this.layoutHud();
        }
    }
}