// NycM36.as -- M36: mrdoob/slop-newyork (the "Slop New York" street simulation),
// rebuilt on asaot3d.
//
// WHAT IS PORTED, AND WHAT IS NOT
//
// The reference is ~34 k lines of three.js WebGPU + TSL: 37,353 surveyed building
// footprints, an audio engine, SSR/bloom post-processing and a clustered-light
// renderer. This port keeps the part that is actually a 3D-engine problem --
// real Manhattan massing, street-level detail, moving traffic and crowds, a
// day/night cycle, and cameras you can put anywhere -- and rebuilds it with the
// tools this kit has:
//
//   * geometry is WELDED, not instanced (the kit has no InstancedMesh, and a
//     Stage3D index buffer is 16-bit). See CityBuilder.
//   * facades are a generated tiling BITMAP, not a TSL shader. See CityTextures.
//   * cars and pedestrians are merged DYNAMIC buffers rewritten in place every
//     frame, not 150 draw calls with per-object matrices. See DynMesh, Traffic,
//     Crowd.
//   * NOT ported, deliberately: audio, SSR/bloom, the full 37 k-building island
//     (the fixture is the midtown window tools/gen-nyc.cjs clips), and per-lamp
//     lighting (the standard program sums only two directional lights).
//
// The data fixture is the reference's own, clipped to a 1.8 x 2.5 km midtown
// window by tools/gen-nyc.cjs -- see that file's header for provenance.
//
// CONTROLS
//   drag / wheel      orbit and dolly around the current target
//   W A S D           fly (shift = fast); moves the orbit target with you
//   1 .. 6            camera presets: 5th Ave, Times Square, ESB deck,
//                     Bryant Park, helicopter, Central Park south
//   [ / ]             clock back / forward one hour
//   N                 jump to night
//   L                 toggle window glow + street lights
//   G                 toggle the sun shadow cascade (a native R32F shadow map
//                     rendered by CityShadow and sampled in CityNative.FS)
//   H                 toggle the HUD
//
// Build/run from asaot3d/:
//   ./apps/nyc-m36/build.sh aot --run
//   ./apps/nyc-m36/build.sh air --run
package
{
    import flash.display.BitmapData;
    import flash.text.TextField;
    import flash.text.TextFormat;
    import flash.ui.Keyboard;

    import asaot.three.AGALRenderer;
    import asaot.three.NativeShaderRenderer;
    import asaot.three.RendererFactory;
    import asaot.three.app.Stage3DApp;
    import asaot.three.cameras.PerspectiveCamera;
    import asaot.three.controls.OrbitControls;
    import asaot.three.core.Box3;
    import asaot.three.core.Object3D;
    import asaot.three.geometries.SphereGeometry;
    import asaot.three.materials.MeshBasicMaterial;
    import asaot.three.math.Color;
    import asaot.three.math.Vector3;
    import asaot.three.objects.Mesh;
    import asaot.three.scenes.Scene;
    import asaot.three.textures.Texture;

    import asaot.ui.Dirty;
    import asaot.ui.Theme;
    import asaot.ui.ThemeTokens;
    import asaot.ui.UiApp;

    import city.City;
    import city.CityBuilder;
    import city.CityData;
    import city.CityNative;
    import city.CityNativeSet;
    import city.CityReflection;
    import city.CityShadow;
    import city.CityTextures;
    import city.Crowd;
    import city.NycPanelState;
    import city.NycPanelView;
    import city.SkyRig;
    import city.Traffic;

    public class NycM36 extends Stage3DApp
    {
        // One row per preset: camera position, orbit target, shadow/fog extent.
        // Positions are real world metres in the fixture's frame (origin at 5th
        // Ave & 42nd St, +x east, +z south), so the shots are repeatable and the
        // numbers can be checked against the map.
        private static const EYE_Y:Number = 1.7;

        private static const PRESET_NAMES:Array = [
            "5th Ave - Empire State", "Times Square", "Empire State deck",
            "Bryant Park", "Helicopter", "Central Park south"
        ];
        // The three street-level viewpoints stand ON THE PAVEMENT, not in the middle
        // of the carriageway. That is where a person would stand, and it is also what
        // removed the long-standing "dark wedge across the bottom of the frame":
        // with the eye on the centreline, a passing car ends up 0.5 m from the camera
        // and its dark roof fills the lower third of the frame for a few frames. The
        // offset is curb + 2.6 m: clear of the outer lane (18.3/2 and 14.6/2 wide
        // avenues, a car is 1.86 m) and clear of the pedestrian lane at 1.7 m.
        private static const PRESET_POS:Array = [
            [12.0, 1.75, 316], [-569.0, 1.75, -184], [-91, 330, 660],
            [-318, 1.75, 205], [640, 470, 1010], [13.4, 1.75, -1166]
        ];
        private static const PRESET_TGT:Array = [
            [-70, 120, 690], [-560, 55, 30], [280, 20, -60],
            [-40, 35, 40], [-90, 30, -180], [-140, 45, -1500]
        ];
        // Fog range per viewpoint, and NOTHING else now that the shadow map is off
        // (it used to size the shadow cascade too). SkyRig maps it to near=extent*0.55,
        // far=extent*8.5, so 140 gives a street view that hazes at 77 m and clears by
        // 1.2 km. The deck used to be 700, which started the haze at 385 m and washed
        // the whole city into the sky colour -- from 330 m up you can see 4 km.
        private static const PRESET_EXTENT:Array = [140, 130, 1500, 150, 1200, 260];

        private var _data:CityData;
        private var _city:City;
        private var _sky:SkyRig;
        // Non-null only when the build carries the E6 native shader channel
        // (--features native-shader + extra-roots). Null means the city is drawn
        // by the AGAL standard program, exactly as before.
        private var _native:CityNativeSet = null;
        // The native shadow pass (CityShadow) and the panel's shadows knob applied
        // to the scene. sun.castShadow stays FALSE so AGALRenderer's own shadow
        // prepass (broken on D3D12) never runs; this pass owns the map instead.
        private var _shadow:CityShadow = null;
        private var _shadowsOn:Boolean = false;
        // The wet road's planar reflection (CityReflection): a mirror-camera pass
        // into a half-res colour target the asphalt samples in screen space. R toggles.
        private var _reflection:CityReflection = null;
        private var _reflectionOn:Boolean = true;
        private var _traffic:Traffic;
        private var _crowd:Crowd;
        private var _controls:OrbitControls;

        private var _preset:int = -1;
        private var _clockHour:Number = 15.5;
        private var _glow:Boolean = true;

        private var _frames:int = 0;
        private var _slowFrames:int = 0;
        private var _reportAt:int = 120;

        // HUD: a TextField over the Stage3D surface (the kit's Stats bars own the
        // top-left, so this panel starts below them). `_msAvg` is an exponential
        // average of the frame interval -- Stats exposes no fps accessor and the
        // number that matters for acceptance is "what does this scene cost".
        private var _hud:TextField = null;
        private var _hudShown:Boolean = true;
        private var _msAvg:Number = 0;

        // Control panel (asaotui). The model is the single source of truth for
        // hour / densities / fog / shadows / viewpoint; the frame loop is the only
        // writer of the scene, so a key press and a slider cannot disagree.
        private var _panelState:NycPanelState;
        private var _panelView:NycPanelView;
        private var _ui:UiApp;
        private var _appliedView:int = -1;
        private var _appliedViewReq:int = -1;
        private var _appliedHour:Number = -999;

        // First-person walk (F): eye height and a building-collision test, off by
        // default because the six presets are the documented way to see the city.
        private var _walk:Boolean = false;


        override protected function createScene():void
        {
            _scene = new Scene();
            renderer.toneMapping = AGALRenderer.ACESFilmicToneMapping;
            // 1.05 -> 1.30 after the reference comparison: our canyon interiors
            // read muddy next to slop-newyork, which gets a hemisphere light + env
            // map worth roughly this much. ACES rolls off rather than clipping, so
            // the sunlit roofs on the deck view survive (verified there, not here).
            renderer.toneMappingExposure = 1.30;

            var aspect:Number = stage.stageWidth / stage.stageHeight;
            _camera = new PerspectiveCamera(55, aspect, 0.35, 16000);

            // The stats bars share the top-left corner; give the triangle bar a
            // ceiling that suits a city (the inherited default of 8000 pegs it at
            // full width from the first frame and stops meaning anything).
            hudCallsMax = 60;
            hudTrisMax = 160000;

            _sky = new SkyRig(_scene);
            _sky.setHour(_clockHour);
            buildSkyDome();
            buildHud();
            buildPanel();

            _scene.background = new Color(_sky.skyHorizonHex);

            _controls = new OrbitControls(_camera, stage);
            _controls.enableDamping = true;
            _controls.dampingFactor = 0.08;
            _controls.minDistance = 2;
            _controls.maxDistance = 6000;
            // NOTE: no maxPolarAngle clamp. Most presets aim the target ABOVE the
            // camera (you look up at the Empire State from the street), and the
            // orbit constraint is expressed as the polar angle of pos-target: a
            // half-space clamp would silently relocate such a camera to the other
            // side of its target, i.e. render the ground plane and nothing else.
            // Free flight is allowed to go below the street for the same reason.
            installPointerFilter();

            var self:NycM36 = this;
            _data = new CityData();
            _data.load("app:/assets/nyc/city.json",
                function(d:CityData):void { self.onCityData(d); },
                function(e:Object):void { self.logLine("NycM36 asset error: " + e); });
        }

        // The dome is a plain textured sphere: SphereGeometry's own uv puts v = 0 at
        // the zenith (north pole), and SkyRig paints row 0 of the bitmap as the
        // zenith, so the texture must NOT be flipped. It is drawn unlit, with depth
        // writes off, so it can never occlude the city even though it is the
        // farthest thing in the scene.
        private function buildSkyDome():void
        {
            var geo:SphereGeometry = new SphereGeometry(12000, 24, 16);
            var material:MeshBasicMaterial = new MeshBasicMaterial();
            material.color.setHex(0xffffff);
            material.side = MeshBasicMaterial.BackSide;
            material.depthWrite = false;
            material.fog = false;
            var bmp:BitmapData = CityTextures.sky();
            var tex:Texture = new Texture(bmp);
            tex.wrapS = Texture.ClampToEdgeWrapping;
            tex.wrapT = Texture.ClampToEdgeWrapping;
            // NO mip chain for the sky. A 256-row gradient on a sphere 12 km away
            // has a uv derivative far below one texel, so a mip filter samples the
            // COARSEST level -- the average of the whole gradient -- and the sky
            // renders as one flat grey-blue. Measured: with the chain on, the sky
            // was (196,206,214) everywhere; the gradient only survives at 1:1.
            tex.magFilter = Texture.LinearFilter;
            tex.minFilter = Texture.LinearFilter;
            tex.generateMipmaps = false;
            tex.colorSpace = Texture.SRGBColorSpace;
            material.map = tex;

            var dome:Mesh = new Mesh(geo, material);
            dome.name = "sky-dome";
            dome.renderOrder = -1000;
            dome.frustumCulled = false;
            _scene.add(dome);
            _sky.attachDome(dome, tex, bmp);
        }

        // --------------------------------------------------------------- the HUD
        //
        // Text is drawn by the display list, not by the Stage3D scene: the kit's
        // Stage3DApp is a Sprite, so a TextField added to `this` composites over
        // the 3D surface after the renderer presents (same layering as Stats).
        // `build.sh` picks up the flash.text import and links the Skia text
        // backend ("+ flash.text: text engine linked") -- without that the whole
        // panel would be a silently un-laid-out no-op.
        private function buildHud():void
        {
            var fmt:TextFormat = new TextFormat("Consolas", 14, 0xd6dde6);
            _hud = new TextField();
            _hud.defaultTextFormat = fmt;
            _hud.selectable = false;
            // A TextField does NOT honour '\n' until `multiline` is on: the first
            // version of this panel rendered all five lines joined with spaces on
            // one row (measured in temp/hud-test.png).
            _hud.multiline = true;
            _hud.wordWrap = false;
            _hud.background = true;
            _hud.backgroundColor = 0x0a0e14;
            _hud.width = 648;
            _hud.height = 96;
            _hud.x = 8;
            _hud.y = 104;
            _hud.text = hudString();
            this.addChild(_hud);
        }

        private function hudString():String
        {
            var p:int = _preset < 0 ? 0 : _preset;
            var fps:Number = _msAvg > 0 ? 1000 / _msAvg : 0;
            var s:String = "";
            s += "SLOP NEW YORK / M36    " + PRESET_NAMES[p] + "\n";
            s += "time " + round1(_clockHour) + "h   sun " + round1(_sky.altitudeDeg)
                 + " deg   night " + round1(_sky.nightFactor * 100) + "%\n";
            s += "calls " + frameDrawCalls() + "   tris " + frameTriangles()
                 + "   " + round1(fps) + " fps\n";
            s += "shadows " + (_shadowsOn ? "on (native)" : "off")
                 + "   reflection " + (_reflectionOn ? "on" : "off") + "\n";
            s += "1-6 presets   [ ] hour   N night   L glow   G shadows   R reflect   H hud\n";
            s += "drag orbit   wheel dolly   W A S D fly (shift fast)  Q / E down-up  F walk";
            return s;
        }

        private function onCityData(d:CityData):void
        {
            _data = d;
            _city = new CityBuilder().build(d);
            _scene.add(_city.root);

            // This demo requires the native channel: the city is authored for it
            // (CityNative.FS carries the environment probe, and the unlit pass has
            // no tone map on purpose). A build without --features native-shader is
            // a build error, not a fallback -- there is no second renderer to fall
            // back to, so pretending otherwise would silently ship a different
            // image under the same name.
            if (!RendererFactory.hasNativeChannel())
            {
                throw new Error("nyc-m36 requires --features native-shader "
                                + "(the city has no AGAL fallback)");
            }
            // Mirror every lit material into the native channel BEFORE anything
            // reads the city: setHour() below writes night emissive through the
            // ORIGINAL MeshStandardMaterials, and the mirrors read through to them.
            _native = CityNative.install(_city.root);
            logLine("NycM36 native channel: " + _native.count
                    + " materials mirrored to GLSL ES 3.00");

            _traffic = new Traffic(d);
            _scene.add(_traffic.root);
            _crowd = new Crowd(d);
            _scene.add(_crowd.root);
            _traffic.update(0);
            _crowd.update(0);

            // Everything else that draws joins here, in one walk of the scene: the
            // traffic and crowd meshes only exist after their first update, and the sky
            // dome belongs to _scene rather than to _city.root. addTree() dedups on the
            // source material, so re-walking the city is a no-op.
            if (_native != null)
            {
                CityNative.addTree(_native, _scene);
                logLine("NycM36 native channel: " + _native.count
                        + " materials native (lit + unlit)");
            }

            // The shadow pass draws casters through the native renderer and binds
            // its own render target, so it needs both handles. Created once.
            var nr:NativeShaderRenderer = renderer as NativeShaderRenderer;
            if (nr != null) _shadow = new CityShadow(nr, _context);
            if (nr != null) _reflection = new CityReflection(nr, _context);

            setHour(_clockHour);
            applyPreset(0);

            logLine("NycM36 city: " + d.buildingCount + " buildings, " + _city.wallTriangles
                    + " building triangles, " + _city.drawMeshes + " static meshes, "
                    + Traffic.CAR_COUNT + " cars, " + Crowd.PED_COUNT + " pedestrians, "
                    + (d.trees.length / 2) + " trees, " + (d.subway.length / 2) + " subway entrances");
        }

        // ------------------------------------------------------------------ clock

        private function setHour(h:Number):void
        {
            _clockHour = h - Math.floor(h / 24) * 24;
            // The panel's slider and the clock are the SAME value: setHour is the
            // only applier, and it writes the model back so a `[`/`]`/`N` press
            // moves the slider instead of leaving the two showing different hours
            // (measured: HUD 21.5 h next to a panel reading "Time 15:30").
            if (_panelState != null && _panelState.hour != _clockHour)
            {
                _panelState.hour = _clockHour;
                if (_ui != null) _ui.invalidate(Dirty.ALL);
            }
            _sky.setHour(_clockHour);
            if (_city != null)
            {
                _city.setNight(_glow ? _sky.nightFactor : 0);
                if (_traffic != null) _traffic.setNight(_glow ? _sky.nightFactor : 0);
            }
            logLine("NycM36 time " + round1(_clockHour) + "h  sun " + round1(_sky.altitudeDeg)
                    + "deg  night " + round1(_sky.nightFactor));
        }

        // ---------------------------------------------------------------- presets

        // Every viewpoint change goes through here: the panel's select, the number
        // keys and reset() all write the model, and applyPanel() is the one place
        // that moves the camera.
        private function pickView(i:int):void
        {
            if (_panelState != null)
            {
                _panelState.pickView(i);
                if (_ui != null) _ui.invalidate(Dirty.ALL);
            }
            else
            {
                applyPreset(i);
            }
        }

        private function applyPreset(i:int):void
        {
            _preset = i;
            // Same single-source rule as setHour(): the select has to follow a
            // number key / a scripted applyPreset, or it keeps advertising the last
            // viewpoint the panel itself picked.
            if (_panelState != null && _panelState.view != i)
            {
                _panelState.view = i;
                if (_ui != null) _ui.invalidate(Dirty.ALL);
            }
            var p:Array = PRESET_POS[i] as Array;
            var t:Array = PRESET_TGT[i] as Array;
            _camera.position.set(Number(p[0]), Number(p[1]), Number(p[2]));
            _controls.target.set(Number(t[0]), Number(t[1]), Number(t[2]));
            _sky.setFocus(Number(t[0]), Number(t[2]), Number(PRESET_EXTENT[i]));
            _controls.update();
            logLine("NycM36 preset " + (i + 1) + "/6: " + PRESET_NAMES[i]);
        }

        // ------------------------------------------------------------------ frame

        override protected function updateFrame(elapsedMs:Number):void
        {
            _frames++;
            var dt:Number = elapsedMs / 1000;
            if (dt > 0.25) dt = 0.25;

            applyPanel();
            handleKeys();
            fly(dt);
            _controls.update();

            if (_traffic != null) _traffic.update(dt);
            if (_crowd != null) _crowd.update(dt);

            if (_sky != null)
            {
                // The shadow cascade follows whatever the camera is looking at, and
                // widens with the camera's height: a street shot gets 12 texels/m,
                // a helicopter shot gets the whole grid.
                var focus:Vector3 = _controls.target;
                var d:Number = _camera.position.distanceTo(focus);
                var extent:Number = Math.max(90, Math.min(1300, d * 2.2));
                _sky.setFocus(focus.x, focus.z, extent);
            }

            // Per frame, not per knob change: setFocus() above retunes the fog range
            // from this frame's extent, and the native fog has to be the same fog.
            // sync() rewrites its value arrays in place, so this allocates nothing.
            if (_native != null)
            {
                // The dome bitmap is also the environment probe; assigning it per
                // frame keeps the two in step across sky repaints (a repaint marks
                // the Texture version, which is what re-uploads it).
                _native.envMap = _sky.skyTexture;
                // Shadow prepass: render the casters into the native R32F map and
                // hand the lookup matrix to the mirrors BEFORE sync copies it into
                // every lit uniform. Runs after traffic/crowd update and setFocus
                // (which sizes the light frustum), before the base render.
                if (_shadow != null)
                {
                    _shadow.render(_scene, _sky.sun, _shadowsOn);
                    _native.shadowMap = _shadow.map;
                    _native.shadowMatrix = _shadow.matrix;
                    _native.shadowOn = _shadowsOn && _shadow.map != null;
                    _native.shadowBias = _sky.sun.shadow.bias;
                    _native.shadowNormalBias = _sky.sun.shadow.normalBias;
                    _native.shadowTexel = _shadow.texel;
                }
                _native.sync(_sky, renderer.toneMappingExposure);
                // Planar reflection: a mirror-camera pass into a half-res colour
                // target, run AFTER sync (so the mirror sees this frame's lighting)
                // and BEFORE the base render (which samples the target on the road).
                if (_reflection != null)
                    _reflection.render(_scene, _camera, _native, _reflectionOn,
                                       stage.stageWidth, stage.stageHeight);
            }
        }

        private function handleKeys():void
        {
            if (keys == null) return;
            if (keys.justPressed(Keyboard.NUMBER_1)) pickView(0);
            if (keys.justPressed(Keyboard.NUMBER_2)) pickView(1);
            if (keys.justPressed(Keyboard.NUMBER_3)) pickView(2);
            if (keys.justPressed(Keyboard.NUMBER_4)) pickView(3);
            if (keys.justPressed(Keyboard.NUMBER_5)) pickView(4);
            if (keys.justPressed(Keyboard.NUMBER_6)) pickView(5);
            if (keys.justPressed(Keyboard.RIGHTBRACKET)) setHour(_clockHour + 1);
            if (keys.justPressed(Keyboard.LEFTBRACKET)) setHour(_clockHour - 1);
            if (keys.justPressed(Keyboard.N)) setHour(21.5);
            if (keys.justPressed(Keyboard.L))
            {
                _glow = !_glow;
                if (_panelState != null)
                {
                    _panelState.glow = _glow ? 1 : 0;
                    if (_ui != null) _ui.invalidate(Dirty.ALL);
                }
                if (_city != null) _city.setGlow(_glow ? 1 : 0);
                logLine("NycM36 window glow " + (_glow ? "on" : "off"));
            }
            if (keys.justPressed(Keyboard.G))
            {
                // Write the MODEL only; applyPanel() is the sole scene writer.
                if (_panelState != null)
                {
                    _panelState.shadows = !_panelState.shadows;
                    if (_ui != null) _ui.invalidate(Dirty.ALL);
                }
                else
                {
                    _shadowsOn = !_shadowsOn;
                }
            }
            if (keys.justPressed(Keyboard.R))
            {
                _reflectionOn = !_reflectionOn;
                logLine("NycM36 road reflection " + (_reflectionOn ? "on (native planar)" : "off"));
            }
            if (keys.justPressed(Keyboard.F))
            {
                _walk = !_walk;
                if (_walk)
                {
                    // Drop to eye height and keep looking where we were looking.
                    _camera.position.y = EYE_Y;
                    _controls.target.y = EYE_Y;
                }
                logLine("NycM36 walk mode " + (_walk ? "on (4.2 m/s, building collision)" : "off"));
            }
            if (keys.justPressed(Keyboard.H))
            {
                _hudShown = !_hudShown;
                if (_hud != null) _hud.visible = _hudShown;
                logLine("NycM36 hud " + (_hudShown ? "on" : "off"));
            }
        }

        // Free flight: move the camera AND its orbit target together, so switching
        // to a preset afterwards re-anchors instead of snapping back. Vertical
        // movement rides on the view direction, which is what "fly" means; the
        // collision-free version is deliberate -- the city is 3,384 boxes and this
        // is a camera, not a player.
        private function fly(dt:Number):void
        {
            if (keys == null) return;
            var fwd:Number = 0;
            var strafe:Number = 0;
            var rise:Number = 0;
            if (keys.isDown(Keyboard.W) || keys.isDown(Keyboard.UP)) fwd += 1;
            if (keys.isDown(Keyboard.S) || keys.isDown(Keyboard.DOWN)) fwd -= 1;
            if (keys.isDown(Keyboard.D)) strafe += 1;
            if (keys.isDown(Keyboard.A)) strafe -= 1;
            if (keys.isDown(Keyboard.E)) rise += 1;
            if (keys.isDown(Keyboard.Q)) rise -= 1;
            if (fwd == 0 && strafe == 0 && rise == 0) return;

            // WALK MODE (F) is the same input mapping at human scale, with the
            // vertical axis taken away and the building footprints as walls. Without
            // that the eye height drifts the moment you look up (the fly camera
            // moves along its own view vector), which makes a street-level walk
            // unusable: you end up 40 m above 5th Ave looking at a roof.
            if (_walk)
            {
                walkMove(fwd, strafe, dt);
                return;
            }

            var speed:Number = keys.isDown(Keyboard.SHIFT) ? 180 : 34;
            var step:Number = speed * dt;
            var dir:Vector3 = new Vector3(
                _controls.target.x - _camera.position.x,
                _controls.target.y - _camera.position.y,
                _controls.target.z - _camera.position.z);

            // Horizontal component for W/S (a street-level camera should not fly
            // into the ground when it looks up at a tower).
            var hx:Number = dir.x;
            var hz:Number = dir.z;
            var hl:Number = Math.sqrt(hx * hx + hz * hz);
            if (hl < 0.001) { hx = 0; hz = -1; } else { hx /= hl; hz /= hl; }

            var mx:Number = hx * fwd * step + hz * strafe * step;
            var mz:Number = hz * fwd * step - hx * strafe * step;
            var my:Number = rise * step;

            _camera.position.x += mx;
            _camera.position.y = Math.max(0.6, _camera.position.y + my);
            _camera.position.z += mz;
            _controls.target.x += mx;
            _controls.target.y += my;
            _controls.target.z += mz;
        }

        // Walk: horizontal only, eye height pinned, and sliding along a wall the
        // way a person does. The axis-separated retry is why you keep moving when
        // you walk into a corner at 45 degrees instead of sticking to it.
        private function walkMove(fwd:Number, strafe:Number, dt:Number):void
        {
            var dir:Vector3 = new Vector3(
                _controls.target.x - _camera.position.x,
                0,
                _controls.target.z - _camera.position.z);
            var hl:Number = Math.sqrt(dir.x * dir.x + dir.z * dir.z);
            if (hl < 0.001) { dir.x = 0; dir.z = -1; } else { dir.x /= hl; dir.z /= hl; }

            var speed:Number = keys.isDown(Keyboard.SHIFT) ? 11 : 4.2;
            var step:Number = speed * dt;
            var mx:Number = dir.x * fwd * step + dir.z * strafe * step;
            var mz:Number = dir.z * fwd * step - dir.x * strafe * step;

            var px:Number = _camera.position.x;
            var pz:Number = _camera.position.z;
            var nx:Number = px + mx;
            var nz:Number = pz + mz;
            if (_data != null)
            {
                if (_data.blocked(nx, nz, 0.5))
                {
                    if (!_data.blocked(nx, pz, 0.5)) { nz = pz; }
                    else if (!_data.blocked(px, nz, 0.5)) { nx = px; }
                    else { return; }
                }
            }

            var dy:Number = EYE_Y - _camera.position.y;
            _camera.position.x = nx;
            _camera.position.z = nz;
            _camera.position.y = EYE_Y;
            _controls.target.x += nx - px;
            _controls.target.z += nz - pz;
            _controls.target.y += dy;
        }

        // One diagnostic line per milestone, on the same stdout channel as the
        // rest of the demo's log. This is what the acceptance screenshots are read
        // against: camera pose, calls, triangles.
        // ------------------------------------------------------------ control panel

        private function buildPanel():void
        {
            Theme.setTheme(ThemeTokens.dark());
            var self:NycM36 = this;
            _panelState = new NycPanelState();
            _panelState.hour = _clockHour;
            _panelView = new NycPanelView(_panelState, function (d:int):void {
                self._ui.invalidate(d);
            });
            _panelView.setStageSize(stage.stageWidth, stage.stageHeight);

            _ui = new UiApp(_panelView);
            _ui.mount(stage);
            _ui.attachRoot();
            _ui.invalidate(Dirty.ALL);
            _ui.reflow();

        }

        // The panel's own mouse-down bubbles to the same stage listener that orbits
        // the camera, so the gesture has to be refused AT THE START -- otherwise
        // dragging a slider also swings the city. Same hook, same reason, as
        // apps/panel-m24 (see OrbitControls.pointerFilter). Installed here, after
        // the controls exist, and not in buildPanel().
        private function installPointerFilter():void
        {
            _controls.pointerFilter = function (x:Number, y:Number):Boolean {
                return !_panelView.blocksPointer(x, y);
            };
        }

        // Read the model, write the scene. Called every frame; the expensive
        // sub-steps (repainting the sky gradient, re-running the camera preset) are
        // guarded so that only an actual change pays for them.
        private function applyPanel():void
        {
            if (_panelState == null) return;
            var s:NycPanelState = _panelState;

            if (s.hour != _appliedHour)
            {
                _appliedHour = s.hour;
                _clockHour = s.hour;
                setHour(s.hour);
            }
            if (_city != null && _city.glowScale != s.glow) _city.setGlow(s.glow);
            if (_traffic != null) _traffic.density = s.traffic;
            if (_crowd != null) _crowd.density = s.crowd;
            if (_sky != null)
            {
                if (_sky.fogOn != s.fogOn || _sky.fogScale != s.fogScale)
                {
                    _sky.setFog(s.fogOn, s.fogScale);
                }
                // The native shadow pass reads this flag; sun.castShadow stays
                // false so the base renderer's AGAL shadow prepass never runs.
                if (_shadowsOn != s.shadows)
                {
                    _shadowsOn = s.shadows;
                    logLine("NycM36 shadows " + (_shadowsOn ? "on (native R32F map)" : "off"));
                }
            }
            if (s.view != _appliedView || s.viewRequest != _appliedViewReq)
            {
                _appliedView = s.view;
                _appliedViewReq = s.viewRequest;
                applyPreset(s.view);
                _controls.update();
            }
        }

        override protected function afterFrame(elapsedMs:Number):void
        {
            // Smoothed frame interval for the HUD. The first sample seeds it; a
            // window resize or a GC pause would otherwise take many frames to
            // leave the average.
            if (elapsedMs > 0 && elapsedMs < 1000)
            {
                _msAvg = (_msAvg <= 0) ? elapsedMs : (_msAvg * 0.9 + elapsedMs * 0.1);
            }
            if (_hud != null && _hudShown && (_frames % 12) == 0)
            {
                _hud.text = hudString();
            }

            if (_frames == 12 || _frames == 120)
            {
                logLine("NycM36 frame " + _frames + ": cam " + round1(_camera.position.x) + ","
                        + round1(_camera.position.y) + "," + round1(_camera.position.z)
                        + " -> " + round1(_controls.target.x) + "," + round1(_controls.target.y)
                        + "," + round1(_controls.target.z)
                        + "  calls=" + frameDrawCalls() + " tris=" + frameTriangles());
            }
        }

        override protected function onViewportResize(w:int, h:int):void
        {
            if (_panelView != null)
            {
                _panelView.setStageSize(w, h);
            }
            if (_ui != null) _ui.invalidate(Dirty.ALL);
        }

        override protected function frameRateCap():Number
        {
            return 0;
        }

        private static function round1(v:Number):Number
        {
            return Math.round(v * 10) / 10;
        }
    }
}