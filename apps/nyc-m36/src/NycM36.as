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
//   * the static city is WELDED, not instanced: one CityGeo per era bucket,
//     chunked at 60k vertices because a Stage3D index buffer is 16-bit. The
//     kit gained InstancedMesh in M40, but the welded bucket meshes are
//     already the draw-count floor (47 static meshes), so welding stays.
//     See CityBuilder.
//   * facades are a generated tiling BITMAP, not a TSL shader. See CityTextures.
//   * cars and pedestrians ARE instanced: DynMesh rewrites per-instance
//     iXform/iSize rows every frame and the native VS_INSTANCED stage expands
//     them -- not 150 draw calls with per-object matrices, and not a merged
//     vertex rewrite. See DynMesh, Traffic, Crowd.
//   * audio: a synthesized 4 s ambience loop (CitySound, flash.media
//     Sound.loadPCMFromByteArray), not a WAV/MP3 asset and not the reference's
//     full engine.
//   * NOT ported, deliberately: SSR/bloom, the full 37 k-building island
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
//   C                 third-person chase camera on the nearest car (C releases)
//   V                 drive the chased car: W/S throttle, A/D steer, V releases
//                     (the camera stays the chase rig; a speedometer shows km/h)
//   M                 toggle the minimap (bottom-left plan of the fixture)
//   S                 toggle the synthesized ambience bed (off by default)
//   T                 cycle the tone-mapping operator (ACES / AgX / Neutral / ...)
//   H                 toggle the HUD
//
// Build/run from asaot3d/:
//   ./apps/nyc-m36/build.sh aot --run
//   ./apps/nyc-m36/build.sh air --run
package
{
    import flash.display.Bitmap;
    import flash.display.BitmapData;
    import flash.geom.Rectangle;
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
    import city.CityProbe;
    import city.CityReflection;
    import city.CityShadow;
    import city.CitySound;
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
        // Batch 18: seconds fed to the steam plume's vertex stage (uTime); batch
        // 20 reuses the same FX clock for the god-ray shafts.
        private var _steamTime:Number = 0;
        // Batch 20: seconds fed to the traffic-signal lenses and walk panels
        // (the reference's signalClock, main.js:755).
        private var _signalTime:Number = 0;
        // The native shadow pass (CityShadow) and the panel's shadows knob applied
        // to the scene. sun.castShadow stays FALSE so AGALRenderer's own shadow
        // prepass (broken on D3D12) never runs; this pass owns the map instead.
        private var _shadow:CityShadow = null;
        private var _shadowsOn:Boolean = false;
        private var _appliedShadowIntensity:Number = -1;
        // The wet road's planar reflection (CityReflection): a mirror-camera pass
        // into a half-res colour target the asphalt samples in screen space. R toggles.
        private var _reflection:CityReflection = null;
        private var _reflectionOn:Boolean = true;
        // Curtain-wall reflection probe (CityProbe): four 256 px faces around an
        // anchor near the camera, re-rendered only when the anchor moves > 45 m or
        // the sky changed by > 0.5 h. The glass bucket samples them along
        // reflect(-V, N).
        private var _probe:CityProbe = null;
        private var _probeX:Number = 1e9;
        private var _probeZ:Number = 1e9;
        private var _probeHour:Number = -999;
        // Refresh cursor: one face per frame across four frames (a whole probe in
        // one frame exhausts the D3D12 constant ring -- measured).
        private var _probeFace:int = 0;
        private var _probeDirty:Boolean = false;
        // Ambience (S): CitySound synthesizes a 4 s loop at first play. The MODEL
        // (NycPanelState.soundOn/soundVol) is the only input; applyPanel() writes
        // it through, so key and panel cannot disagree.
        private var _sound:CitySound = null;
        private var _appliedSoundOn:Boolean = false;
        private var _appliedSoundVol:Number = 0.55;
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
        private var _appliedToneMode:int = -1;
        // Batch 22: lighting presets (reference TIME_PRESETS / LOOKS). A preset
        // owns the light rig and the interior glow; _lightCur is what is shown,
        // cross-faded from _lightFrom to _lightTo over _lightDur seconds with the
        // reference's t*t*(3-2t) ease.
        private var _lightPreset:int = -1;
        private var _appliedLightPreset:int = -999;
        private var _lightCur:Object = null;
        private var _lightFrom:Object = null;
        private var _lightTo:Object = null;
        private var _lightT:Number = 1;
        private var _lightDur:Number = 2.0;

        // First-person walk (F): eye height and a building-collision test, off by
        // default because the six presets are the documented way to see the city.
        private var _walk:Boolean = false;

        // Third-person chase (C): _chaseCar is an index into Traffic's fleet.
        // _savedCam is the orbit pose to restore on release ([px,py,pz,tx,ty,tz]).
        private var _chase:Boolean = false;
        private var _chaseCar:int = -1;
        private var _savedCam:Array = null;
        // Drive mode (V): the player takes over the chased car (W/S throttle, A/D
        // steer across the carriageway). The camera stays the chase rig; the
        // speedometer is its own TextField so the 12-frame HUD cadence is untouched.
        private var _driving:Boolean = false;
        private var _speedo:TextField = null;
        private var _speedoShown:int = -1;

        // Minimap (M): a 172 px plan of the fixture window painted ONCE into a
        // BitmapData; only the marker Bitmap moves per frame, so the map is not a
        // per-frame allocation. _mapScale / _mapOffX|Y map world metres to pixels.
        private static const MAP_SIZE:int = 172;
        private var _map:Bitmap = null;
        private var _mapDotData:BitmapData = null;
        private var _mapDot:Bitmap = null;
        private var _mapShown:Boolean = true;
        private var _mapX0:Number = 0;
        private var _mapZ0:Number = 0;
        private var _mapScale:Number = 1;
        private var _mapOffX:Number = 0;
        private var _mapOffY:Number = 0;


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
            _sound = new CitySound();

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
            // 760, not 648: the key hint line now carries "V drive" too and at 648
            // it clipped right after "Q/E down-u" (inspected, temp/d1.png). Still inside
            // the 3D view (the asaotui panel starts at ~1113 stage px).
            _hud.width = 760;
            // 114, not 96: the control hints now need two rows (C chase / M map)
            // and the chase mode adds a speedometer line.
            _hud.height = 114;
            _hud.x = 8;
            _hud.y = 104;
            _hud.text = hudString();
            this.addChild(_hud);

            // Standalone speedometer (drive mode): hidden until V starts driving.
            _speedo = new TextField();
            _speedo.defaultTextFormat = new TextFormat("Consolas", 22, 0xf0b402);
            _speedo.selectable = false;
            _speedo.background = true;
            _speedo.backgroundColor = 0x0a0e14;
            _speedo.multiline = false;
            _speedo.width = 220;
            _speedo.height = 36;
            _speedo.visible = false;
            this.addChild(_speedo);
        }

        private function hudString():String
        {
            var p:int = _preset < 0 ? 0 : _preset;
            var fps:Number = _msAvg > 0 ? 1000 / _msAvg : 0;
            var s:String = "";
            s += "SLOP NEW YORK / M36    " + PRESET_NAMES[p] + "\n";
            if (_lightPreset >= 0)
            {
                s += "light " + String(LightPresets.IDS[_lightPreset]) + "   sun "
                     + round1(_sky.altitudeDeg) + " deg   night "
                     + round1(_sky.nightFactor * 100) + "%\n";
            }
            else
            {
                s += "time " + round1(_clockHour) + "h   sun " + round1(_sky.altitudeDeg)
                     + " deg   night " + round1(_sky.nightFactor * 100) + "%\n";
            }
            s += "calls " + frameDrawCalls() + "   tris " + frameTriangles()
                 + "   " + round1(fps) + " fps\n";
            s += "shadows " + (_shadowsOn ? "on (native " + Math.round(_sky.sun.shadow.intensity * 100) + "%)" : "off")
                 + "   reflection " + (_reflectionOn ? "on" : "off")
                 + "   tone " + NycPanelState.toneLabel(_panelState != null ? _panelState.toneMode : 4)
                 + "   sound " + ((_sound != null && _sound.on)
                     ? "on " + Math.round(_sound.volume * 100) + "%" : "off") + "\n";
            if (_chase && _traffic != null && _chaseCar >= 0 && _chaseCar < _traffic.carCount())
            {
                if (_driving)
                {
                    s += "drive car #" + _chaseCar + "   W/S throttle  A/D steer   (V releases)\n";
                }
                else
                {
                    s += "chase car #" + _chaseCar + "   " + Math.round(_traffic.carSpeed(_chaseCar) * 3.6)
                         + " km/h   (C releases)\n";
                }
            }
            s += "1-6 views  [ ] hour  P light preset  N night  L glow  G shadows  R reflect  H hud  S sound\n";
            s += "C chase  M map  F walk  V drive  |  drag orbit  wheel dolly  WASD fly  Q/E down-up  T tone";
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

            // Batch 23: the road graph marks a node signalised exactly where
            // CityBuilder placed signal furniture (the 218 crossings in City.signalNodes).
            _traffic = new Traffic(d, _city.signalNodes);
            _scene.add(_traffic.root);
            _crowd = new Crowd(d, _traffic);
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
            if (nr != null)
            {
                _probe = new CityProbe(nr, _context);
                if (_probe.ok && _native != null)
                {
                    _native.probePx = _probe.facePx;
                    _native.probeNx = _probe.faceNx;
                    _native.probePz = _probe.facePz;
                    _native.probeNz = _probe.faceNz;
                }
            }

            setHour(_clockHour);
            applyPreset(0);
            buildMinimap();

            logLine("NycM36 city: " + d.buildingCount + " buildings, " + _city.wallTriangles
                    + " building triangles, " + _city.drawMeshes + " static meshes, "
                    + Traffic.CAR_COUNT + " cars + " + Traffic.BUS_COUNT + " buses, "
                    + Crowd.PED_COUNT + " pedestrians, "
                    + (d.trees.length / 2) + " trees, " + (d.subway.length / 2) + " subway entrances");
        }

        // ------------------------------------------------------------------ clock

        private function setHour(h:Number):void
        {
            // Any clock move leaves preset mode (batch 22): the 24 h rig owns the
            // rig again, and a change of the preset's own hour is ignored because
            // applyPanel() set _appliedHour to it.
            if (_panelState != null && _panelState.lightPreset != -1)
            {
                _panelState.lightPreset = -1;
                if (_ui != null) _ui.invalidate(Dirty.ALL);
            }
            _appliedLightPreset = -1;
            _lightPreset = -1;
            _lightT = 1;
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
            applyRigToCity(_glow ? _sky.nightFactor : 0);
            logLine("NycM36 time " + round1(_clockHour) + "h  sun " + round1(_sky.altitudeDeg)
                    + "deg  night " + round1(_sky.nightFactor));
        }

        // Push the sky rig's current sky / sun colours and the glow level into the
        // city: window / lamp / god-ray emissives (City.setNight) and the traffic
        // night state. Shared by the 24 h clock and the lighting presets.
        private function applyRigToCity(nightV:Number, interiorGlow:Number = -1):void
        {
            if (_city != null)
            {
                if (interiorGlow >= 0) _city.setInteriorGlow(interiorGlow);
                else _city.setNight(nightV);
                if (_city.godRays != null)
                {
                    _city.godRays.setSky(_sky.sunHex, _sky.skyHorizonHex);
                }
                if (_city.steam != null)
                {
                    _city.steam.setSky(_sky.skyZenithHex, _sky.skyHorizonHex, _sky.sunHex);
                }
            }
            if (_traffic != null) _traffic.setNight(nightV);
        }

        // ---------------------------------------------------- lighting presets (batch 22)

        // Start a lighting preset. seconds = 0 jumps (first apply); the panel asks
        // for the reference's 2 s cross-fade (eased in updateLightTransition).
        private function startLightPreset(id:int, seconds:Number):void
        {
            var target:Object = LightPresets.presetState(id, null);
            _lightPreset = id;
            if (_lightCur == null || !(seconds > 0))
            {
                if (_lightCur == null) _lightCur = LightPresets.copyState(target, null);
                else LightPresets.copyState(target, _lightCur);
                if (_lightFrom == null) _lightFrom = LightPresets.copyState(target, null);
                if (_lightTo == null) _lightTo = LightPresets.copyState(target, null);
                LightPresets.copyState(target, _lightTo);
                _lightT = 1;
                applyLightState(_lightCur);
                return;
            }
            LightPresets.copyState(_lightCur, _lightFrom);
            LightPresets.copyState(target, _lightTo);
            _lightT = 0;
            _lightDur = seconds;
        }

        // Apply one blended preset state to the rig, the city's emissives, the road
        // wetness (reflectStrength) and the probe weight (probeStrength). The
        // reference LOOK's exposure / balance / contrast / saturation / vignette /
        // bloom need a screen-space post pass this present path does not have
        // (threejs-gap.md §4); the exposure is folded into LightPresets' calibrated
        // light constants and renderer.toneMappingExposure stays 1.30.
        private function applyLightState(s:Object):void
        {
            _sky.applyLightState(s);
            var ig:Number = Number(s["interiorGlow"]);
            var v:Number = (ig - 0.24) / 1.31;
            if (v < 0) v = 0; else if (v > 1) v = 1;
            // City.setInteriorGlow is the reference's uInteriorGlow (windows
            // linear in ig; lamps / pools / god-ray sun on the 24 h curve).
            applyRigToCity(v, _glow ? ig : 0);
            if (_native != null)
            {
                // roadWetness 0.28 (golden) <-> the 0.60 the reflection was tuned
                // at; envIntensity 0.54 (golden) <-> probe weight 1.0.
                var wet:Number = Number(s["roadWetness"]) * 2.14;
                if (wet < 0.05) wet = 0.05; else if (wet > 1.4) wet = 1.4;
                _native.reflectStrength = wet;
                _native.probeStrength = Number(s["envIntensity"]) / 0.54;
            }
        }

        private function updateLightTransition(dt:Number):void
        {
            if (_lightCur == null || _lightT >= 1) return;
            _lightT += dt / _lightDur;
            if (_lightT > 1) _lightT = 1;
            var t:Number = _lightT;
            var e:Number = t * t * (3 - 2 * t);
            LightPresets.blendStates(_lightFrom, _lightTo, e, _lightCur);
            applyLightState(_lightCur);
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
            // A preset always leaves chase mode: the preset's pose is the contract
            // of the number key / panel select, and a live chase would overwrite it
            // on the next frame.
            cancelChase();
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
            updateLightTransition(dt);

            if (_traffic != null)
            {
                // Drive input (V): held keys, read here so the INPUT and the drive
                // physics (Traffic.update) are in the same frame as the camera.
                if (_driving && keys != null)
                {
                    var th:Number = 0;
                    if (keys.isDown(Keyboard.W) || keys.isDown(Keyboard.UP)) th += 1;
                    if (keys.isDown(Keyboard.S) || keys.isDown(Keyboard.DOWN)) th -= 1;
                    var st:Number = 0;
                    if (keys.isDown(Keyboard.A) || keys.isDown(Keyboard.LEFT)) st -= 1;
                    if (keys.isDown(Keyboard.D) || keys.isDown(Keyboard.RIGHT)) st += 1;
                    _traffic.driveThrottle = th;
                    _traffic.driveSteer = st;
                }
                // Batch 23: focus (respawn centre) and camera view (frustum test
                // for vehicle spawn protection + the frustum cull of the reference).
                var cp:Vector3 = _camera.position;
                var ct:Vector3 = _controls.target;
                _traffic.setFocus(ct.x, ct.z);
                var asp:Number = 1.6;
                if (stage != null && stage.stageHeight > 0) asp = stage.stageWidth / stage.stageHeight;
                _traffic.setCamera(cp.x, cp.y, cp.z, ct.x, ct.y, ct.z, 55 * Math.PI / 180, asp);
                _traffic.update(dt);
            }
            if (_crowd != null) _crowd.update(dt);
            // The plume's whole animation lives in its vertex stage; the only
            // per-frame write is one float.
            _steamTime += dt;
            _signalTime += dt;
            if (_city != null && _city.steam != null) _city.steam.update(_steamTime);
            if (_city != null) _city.setSignalClock(_signalTime);
            if (_city != null && _city.godRays != null) _city.godRays.update(_steamTime);

            // Chase drives the camera from THIS frame's car position, so it runs
            // after the traffic update and replaces fly() + OrbitControls.update():
            // update() recomputes the camera from its own spherical offset and
            // would drag the chase pose back to the old orbit.
            if (_chase) chaseCamera(dt);
            else
            {
                fly(dt);
                _controls.update();
            }
            updateMinimap();
            updateSpeedo();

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
                    _native.shadowIntensity = _sky.sun.shadow.intensity;
                    _native.shadowTexel = _shadow.texel;
                }
                // Curtain-wall reflection probe: 4 horizontal faces at an anchor that
                // follows the camera. Re-rendered only when the anchor moved more than
                // 45 m or the hour (sky) changed -- each face is a full scene walk, so
                // this must not run every frame. Before sync() so the re-armed probe
                // flag reaches the uniforms the main pass uses.
                if (_probe != null && _probe.ok)
                {
                    var ppx:Number = _camera.position.x;
                    var ppz:Number = _camera.position.z;
                    // Hour hysteresis: a refresh takes four frames, so restarting
                    // on every slider tick would keep the probe on face 0 forever
                    // (and pay the extra scene walk every frame of the drag).
                    if (Math.abs(_clockHour - _probeHour) > 0.5
                        || Math.abs(ppx - _probeX) > 45 || Math.abs(ppz - _probeZ) > 45)
                    {
                        _probeHour = _clockHour;
                        _probeX = ppx;
                        _probeZ = ppz;
                        _probeFace = 0;
                        _probeDirty = true;
                    }
                    if (_probeDirty)
                    {
                        _probe.renderFace(_scene, _native, _probeX, 8.0, _probeZ, _probeFace);
                        _probeFace++;
                        if (_probeFace >= CityProbe.COUNT)
                        {
                            _probeFace = 0;
                            _probeDirty = false;
                        }
                    }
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
            if (keys.justPressed(Keyboard.P))
            {
                // Batch 22: cycle the four lighting presets (golden -> midday ->
                // twilight -> midnight), the same buttons the panel's CLOCK row
                // carries. Writes the MODEL only; applyPanel() starts the fade.
                if (_panelState != null)
                {
                    _panelState.lightPreset = (_panelState.lightPreset + 1) % LightPresets.COUNT;
                    if (_ui != null) _ui.invalidate(Dirty.ALL);
                }
            }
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
            if (keys.justPressed(Keyboard.C))
            {
                if (_driving) endDrive();
                else if (_chase) endChase();
                else beginChase();
            }
            if (keys.justPressed(Keyboard.V))
            {
                if (_driving) endDrive();
                else beginDrive();
            }
            if (keys.justPressed(Keyboard.M))
            {
                _mapShown = !_mapShown;
                updateMinimap();
                logLine("NycM36 minimap " + (_mapShown ? "on" : "off"));
            }
            if (keys.justPressed(Keyboard.F))
            {
                if (_driving) endDrive();
                else if (_chase) endChase();
                _walk = !_walk;
                if (_walk)
                {
                    // Drop to eye height and keep looking where we were looking.
                    _camera.position.y = EYE_Y;
                    _controls.target.y = EYE_Y;
                }
                logLine("NycM36 walk mode " + (_walk ? "on (4.2 m/s, building collision)" : "off"));
            }
            if (keys.justPressed(Keyboard.T))
            {
                // Cycle the tone-mapping operator (the same list the panel select offers).
                // Writes the MODEL only; applyPanel() writes uToneMode / renderer.toneMapping.
                if (_panelState != null)
                {
                    var ti:int = NycPanelState.TONE_VALUES.indexOf(_panelState.toneMode);
                    var tn:int = (ti < 0) ? 0 : (ti + 1) % NycPanelState.TONE_VALUES.length;
                    _panelState.toneMode = NycPanelState.TONE_VALUES[tn];
                    if (_ui != null) _ui.invalidate(Dirty.ALL);
                }
            }
            // S is the brake while driving (batch 15): the sound toggle yields to
            // the drive controls, otherwise every brake application flipped the
            // ambience on or off.
            if (keys.justPressed(Keyboard.S) && !_driving)
            {
                if (_panelState != null)
                {
                    _panelState.soundOn = !_panelState.soundOn;
                    if (_ui != null) _ui.invalidate(Dirty.ALL);
                }
                else if (_sound != null)
                {
                    _sound.setOn(!_sound.on);
                }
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

        // ----------------------------------------------------------- chase camera
        // Third-person follow (C): rides 7.4 m behind the nearest drawn car at roof
        // height and looks 6.5 m ahead of it. OrbitControls is DISABLED for the
        // duration (its update() would pull the camera back around its old target)
        // and the pose it was entered from is restored on release. The car's speed
        // is shown on the HUD's chase line.
        private function beginChase():void
        {
            if (_traffic == null) return;
            var idx:int = _traffic.nearestCar(_controls.target.x, _controls.target.z);
            if (idx < 0) return;
            _savedCam = [_camera.position.x, _camera.position.y, _camera.position.z,
                         _controls.target.x, _controls.target.y, _controls.target.z];
            _chase = true;
            _chaseCar = idx;
            _walk = false;
            _controls.enabled = false;
            logLine("NycM36 chase car #" + idx + " (third-person follow, C releases)");
        }

        private function endChase():void
        {
            if (!_chase) return;
            _chase = false;
            _chaseCar = -1;
            _controls.enabled = true;
            if (_savedCam != null)
            {
                _camera.position.x = Number(_savedCam[0]);
                _camera.position.y = Number(_savedCam[1]);
                _camera.position.z = Number(_savedCam[2]);
                _controls.target.x = Number(_savedCam[3]);
                _controls.target.y = Number(_savedCam[4]);
                _controls.target.z = Number(_savedCam[5]);
                _savedCam = null;
            }
            _controls.update();
            logLine("NycM36 chase released");
        }

        // ------------------------------------------------------------ drive mode
        // V: take over the car the chase camera is on (entering chase first if
        // needed, so the rig is always the third-person follow). The drive physics
        // live in Traffic.update(); this class only feeds throttle/steer and shows
        // the speedometer.
        private function beginDrive():void
        {
            if (_traffic == null || _driving) return;
            if (!_chase) beginChase();
            if (!_chase || _chaseCar < 0) return;
            if (!_traffic.beginDrive(_chaseCar)) return;
            _driving = true;
            _walk = false;
            logLine("NycM36 drive mode on (car #" + _chaseCar + " at x=" + Math.round(_traffic.carX(_chaseCar))
                    + " z=" + Math.round(_traffic.carZ(_chaseCar)) + ", W/S throttle, A/D steer, V releases)");
        }

        private function endDrive():void
        {
            if (!_driving) return;
            // Read the pose BEFORE Traffic.endDrive(): it hands the car back to a
            // lane, after which carX / carHeading are the AI's again. The release
            // line is the acceptance readout for free roam (position, heading,
            // speed): a turn onto a cross street shows up as a heading near
            // +/-90 deg and an x outside the avenue's half width.
            var ex:Number = 0;
            var ez:Number = 0;
            var eh:Number = 0;
            var ek:Number = 0;
            if (_traffic != null && _chaseCar >= 0)
            {
                ex = _traffic.carX(_chaseCar);
                ez = _traffic.carZ(_chaseCar);
                eh = _traffic.carHeading(_chaseCar);
                ek = _traffic.driveSpeed() * 3.6;
                _traffic.endDrive();
            }
            _driving = false;
            if (_chase) endChase();
            logLine("NycM36 drive mode off at x=" + Math.round(ex) + " z=" + Math.round(ez)
                    + " heading " + Math.round(eh * 180 / Math.PI) + " deg, "
                    + Math.round(ek) + " km/h");
        }

        // Leaving chase without restoring the pose (a preset is about to set one).
        private function cancelChase():void
        {
            if (_driving)
            {
                if (_traffic != null) _traffic.endDrive();
                _driving = false;
            }
            if (!_chase) return;
            _chase = false;
            _chaseCar = -1;
            _savedCam = null;
            _controls.enabled = true;
        }

        private function chaseCamera(dt:Number):void
        {
            if (_traffic == null || _chaseCar < 0 || _chaseCar >= _traffic.carCount())
            {
                endChase();
                return;
            }
            // Follow the car's HEADING, not the lane sign: while driving (V) the
            // car can face any direction, and the camera has to swing round behind
            // it when the player turns onto a cross street. For an AI car the
            // heading is 0 or PI, i.e. exactly the old lane-sign offsets.
            var h:Number = _traffic.carHeading(_chaseCar);
            var fx:Number = Math.sin(h);
            var fz:Number = Math.cos(h);
            var x:Number = _traffic.carX(_chaseCar);
            var z:Number = _traffic.carZ(_chaseCar);
            var px:Number = x - fx * 7.4;
            var py:Number = 3.15;
            var pz:Number = z - fz * 7.4;
            var tx:Number = x + fx * 6.5;
            var ty:Number = 1.05;
            var tz:Number = z + fz * 6.5;
            // Frame-rate independent exponential smoothing. Snap instead of easing
            // when the car jumps (lane wrap at the end of the avenue, or entering
            // chase): easing across a 1-2 km wrap would fly the camera backwards
            // through the whole block.
            var k:Number = 1 - Math.exp(-dt * 9);
            if (Math.abs(px - _camera.position.x) > 30 || Math.abs(pz - _camera.position.z) > 30) k = 1;
            _camera.position.x += (px - _camera.position.x) * k;
            _camera.position.y += (py - _camera.position.y) * k;
            _camera.position.z += (pz - _camera.position.z) * k;
            _controls.target.x += (tx - _controls.target.x) * k;
            _controls.target.y += (ty - _controls.target.y) * k;
            _controls.target.z += (tz - _controls.target.z) * k;
            _camera.lookAt(_controls.target.x, _controls.target.y, _controls.target.z);
        }

        // Standalone speedometer (drive mode): bottom-centre of the 3D view, its
        // own TextField so the speed can change every frame without rewriting the
        // HUD text (which runs on a 12-frame cadence for allocation reasons).
        private function updateSpeedo():void
        {
            if (_speedo == null) return;
            if (!_driving || _traffic == null || _chaseCar < 0)
            {
                if (_speedo.visible) _speedo.visible = false;
                _speedoShown = -1;
                return;
            }
            var kmh:int = Math.round(_traffic.carSpeed(_chaseCar) * 3.6);
            if (kmh != _speedoShown)
            {
                _speedoShown = kmh;
                var g:String = "D";
                if (_traffic.driveSpeed() < -0.3) g = "R";
                else if (kmh < 1) g = "N";
                _speedo.text = " " + kmh + " km/h   " + g;
            }
            _speedo.visible = true;
            _speedo.x = Math.round(stage.stageWidth * 0.30);
            _speedo.y = stage.stageHeight - 56;
        }

        // ------------------------------------------------------------------ minimap
        // Functional item from the reference: a plan of the fixture window in the
        // bottom-left corner. The base image is static (parks -> blocks -> avenues
        // -> buildings -> frame) and painted once; updateMinimap() only moves the
        // 7x7 marker Bitmap, so the per-frame cost is two property writes.
        private function buildMinimap():void
        {
            if (_data == null || _map != null) return;
            var w:Number = _data.windowX1 - _data.windowX0;
            var z:Number = _data.windowZ1 - _data.windowZ0;
            if (!(w > 0 && z > 0)) return;
            _mapX0 = _data.windowX0;
            _mapZ0 = _data.windowZ0;
            _mapScale = Math.min(MAP_SIZE / w, MAP_SIZE / z);
            _mapOffX = (MAP_SIZE - w * _mapScale) * 0.5;
            _mapOffY = (MAP_SIZE - z * _mapScale) * 0.5;

            var base:BitmapData = new BitmapData(MAP_SIZE, MAP_SIZE, false, 0x0b1017);
            var i:int;
            var j:int;
            // Parks: bounding boxes are enough at 172 px -- both parks read as green
            // blocks either way.
            var parks:Array = _data.parks;
            for (i = 0; i < parks.length; i++)
            {
                var park:Object = parks[i];
                var pring:Array = park["ring"] as Array;
                if (pring != null) fillSpan(base, pring, 0x1c2e20);
            }
            // Sidewalk islands: the street grid shows through as the darker gaps.
            var blocks:Array = _data.blocks;
            for (i = 0; i < blocks.length; i++)
            {
                fillSpan(base, blocks[i] as Array, 0x121922);
            }
            // Avenues: one vertical band per segment (they all run along z).
            var avenues:Array = _data.avenues;
            for (i = 0; i < avenues.length; i++)
            {
                var ave:Object = avenues[i];
                var ax:Number = Number(ave["x"]);
                var segs:Array = ave["segs"] as Array;
                if (segs == null) continue;
                for (j = 0; j < segs.length; j++)
                {
                    var seg:Array = segs[j] as Array;
                    var z0:Number = Number(seg[0]);
                    var z1:Number = Number(seg[1]);
                    var wd:Number = Number(seg[2]);
                    if (z1 < z0) { var zt:Number = z0; z0 = z1; z1 = zt; }
                    fillWorld(base, ax - wd * 0.5, z0, ax + wd * 0.5, z1, 0x2c3a4a);
                }
            }
            // Building footprints.
            var n:int = _data.buildingCount;
            for (i = 0; i < n; i++)
            {
                fillWorld(base, _data.minX[i], _data.minZ[i], _data.maxX[i], _data.maxZ[i], 0x4b5767);
            }
            // Frame.
            base.fillRect(new Rectangle(0, 0, MAP_SIZE, 2), 0x2a3544);
            base.fillRect(new Rectangle(0, MAP_SIZE - 2, MAP_SIZE, 2), 0x2a3544);
            base.fillRect(new Rectangle(0, 0, 2, MAP_SIZE), 0x2a3544);
            base.fillRect(new Rectangle(MAP_SIZE - 2, 0, 2, MAP_SIZE), 0x2a3544);

            _map = new Bitmap(base);
            _map.x = 8;
            _map.y = stage.stageHeight - MAP_SIZE - 8;
            _map.visible = _mapShown;
            this.addChild(_map);

            // 5x5 marker on a transparent 7x7 bitmap. fillRect HONOURS the colour's
            // alpha byte on a transparent BitmapData (adl 51.4.1: fillRect(...,
            // 0xffb347) on new BitmapData(7,7,true,0) stores 0x00FFB347, i.e. an
            // INVISIBLE pixel) -- the first version passed the bare 24-bit literal
            // and the marker never painted. 0xFFFFB347 is the same orange, opaque.
            _mapDotData = new BitmapData(7, 7, true, 0);
            _mapDotData.fillRect(new Rectangle(1, 1, 5, 5), 0xffffb347);
            _mapDot = new Bitmap(_mapDotData);
            _mapDot.visible = _mapShown;
            this.addChild(_mapDot);
            logLine("NycM36 minimap " + MAP_SIZE + " px, " + _mapScale.toFixed(4) + " px per metre");
            updateMinimap();
        }

        private function fillSpan(bmp:BitmapData, ring:Array, color:uint):void
        {
            if (ring == null) return;
            var n:int = ring.length / 2;
            if (n < 1) return;
            var x0:Number = Number.MAX_VALUE;
            var x1:Number = -Number.MAX_VALUE;
            var z0:Number = Number.MAX_VALUE;
            var z1:Number = -Number.MAX_VALUE;
            var i:int;
            for (i = 0; i < n; i++)
            {
                var x:Number = Number(ring[i * 2]);
                var z:Number = Number(ring[i * 2 + 1]);
                if (x < x0) x0 = x;
                if (x > x1) x1 = x;
                if (z < z0) z0 = z;
                if (z > z1) z1 = z;
            }
            fillWorld(bmp, x0, z0, x1, z1, color);
        }

        private function fillWorld(bmp:BitmapData, x0:Number, z0:Number, x1:Number, z1:Number, color:uint):void
        {
            var px0:Number = _mapOffX + (x0 - _mapX0) * _mapScale;
            var py0:Number = _mapOffY + (z0 - _mapZ0) * _mapScale;
            var px1:Number = _mapOffX + (x1 - _mapX0) * _mapScale;
            var py1:Number = _mapOffY + (z1 - _mapZ0) * _mapScale;
            var ix:int = Math.floor(px0);
            var iy:int = Math.floor(py0);
            var iw:int = Math.round(px1 - px0);
            var ih:int = Math.round(py1 - py0);
            if (iw < 1) iw = 1;
            if (ih < 1) ih = 1;
            if (ix < 1) ix = 1;
            if (iy < 1) iy = 1;
            if (ix + iw > MAP_SIZE - 1) iw = MAP_SIZE - 1 - ix;
            if (iy + ih > MAP_SIZE - 1) ih = MAP_SIZE - 1 - iy;
            if (iw <= 0 || ih <= 0) return;
            bmp.fillRect(new Rectangle(ix, iy, iw, ih), color);
        }

        private function updateMinimap():void
        {
            if (_mapDot != null)
            {
                _mapDot.visible = _mapShown;
            }
            if (_map != null)
            {
                _map.visible = _mapShown;
            }
            if (_map == null || _mapDot == null || _camera == null) return;
            _map.x = 8;
            _map.y = stage.stageHeight - MAP_SIZE - 8;
            var px:Number = _mapOffX + (_camera.position.x - _mapX0) * _mapScale;
            var py:Number = _mapOffY + (_camera.position.z - _mapZ0) * _mapScale;
            if (px < 4) px = 4;
            if (px > MAP_SIZE - 4) px = MAP_SIZE - 4;
            if (py < 4) py = 4;
            if (py > MAP_SIZE - 4) py = MAP_SIZE - 4;
            _mapDot.x = _map.x + px - 3.5;
            _mapDot.y = _map.y + py - 3.5;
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

            if (s.lightPreset != _appliedLightPreset)
            {
                _appliedLightPreset = s.lightPreset;
                if (s.lightPreset >= 0)
                {
                    // A preset owns the clock: move the slider to the preset's hour
                    // WITHOUT calling setHour() (setHour clears the preset).
                    var ph:Number = Number(LightPresets.HOURS[s.lightPreset]);
                    _appliedHour = ph;
                    _clockHour = ph;
                    if (s.hour != ph)
                    {
                        s.hour = ph;
                        if (_ui != null) _ui.invalidate(Dirty.ALL);
                    }
                    startLightPreset(s.lightPreset, _lightCur == null ? 0 : 2.0);
                    logLine("NycM36 light preset " + String(LightPresets.IDS[s.lightPreset]) + "  "
                            + String(LightPresets.LABELS[s.lightPreset]));
                }
            }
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
                if (_sky != null && s.shadowIntensity != _appliedShadowIntensity)
                {
                    // M42: the shadow strength lives on the LIGHT (three.js r187
                    // DirectionalLightShadow.intensity); the frame loop copies it
                    // into the native uniform. One write point, like every other knob.
                    _appliedShadowIntensity = s.shadowIntensity;
                    _sky.sun.shadow.intensity = s.shadowIntensity;
                    logLine("NycM36 shadow intensity " + Math.round(s.shadowIntensity * 100) + "%");
                }
            }
            if (_native != null && s.toneMode != _appliedToneMode)
            {
                _appliedToneMode = s.toneMode;
                // One operator value across both channels (r187 numbering): the
                // native city shader reads uToneMode, and the AGAL renderer gets the
                // same number so a leftover AGAL draw can never disagree.
                _native.toneMode = s.toneMode;
                renderer.toneMapping = s.toneMode;
                logLine("NycM36 tone mapping " + NycPanelState.toneLabel(s.toneMode) + " (" + s.toneMode + ")");
            }
            if (_sound != null)
            {
                if (s.soundVol != _appliedSoundVol)
                {
                    _appliedSoundVol = s.soundVol;
                    _sound.setVolume(s.soundVol);
                }
                if (s.soundOn != _appliedSoundOn)
                {
                    _appliedSoundOn = s.soundOn;
                    _sound.setOn(s.soundOn);
                    if (s.soundOn && !_sound.on)
                    {
                        // Sound.play() returned null: AIR's no-sound-card answer
                        // (or a build with no audio backend). Put the model back so
                        // the checkbox does not claim a sound that is not playing.
                        s.soundOn = false;
                        _appliedSoundOn = false;
                        if (_ui != null) _ui.invalidate(Dirty.ALL);
                        logLine("NycM36 ambience off -- no audio device");
                    }
                    else
                    {
                        logLine("NycM36 ambience " + (_sound.on
                            ? "on (" + Math.round(_sound.volume * 100) + "%)" : "off"));
                    }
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
            updateMinimap();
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