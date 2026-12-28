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
// CONTROLS (batch 25: the reference key map, main.js:590-636)
//   1 2 3 4           player mode: person / car / cyclist / helicopter
//   5 6 7 8 9 0       cameras: chase / action / pov / fifthAve / timesSquare / chryslerGCT
//   V  (Shift+V)      cycle all 11 camera presets forward (back)
//   W A S D (arrows)  move; Space or E = jump / ascend, Q or C = descend
//   drag / wheel      orbit (yaw 0.0065 rad/px, pitch -0.32..0.68), zoom 0.45..2.4
//   H                 toggle the HUD
//   N                 toggle the synthesized ambience bed (off by default)
//   B                 honk (audio events arrive in batch 27)
//   M                 toggle the minimap (full-screen map arrives in batch 26)
//   [ / ]             clock back / forward one hour
//   P                 cycle the four lighting presets
//   L                 toggle window glow + street lights
//   G                 toggle the sun shadow cascade (CityShadow R32F map)
//   R                 toggle the planar road reflection
//   T                 cycle the tone-mapping operator (ACES / AgX / Neutral / ...)
//   S                 ambience alias (batch 13 made S the drive brake; kept)
//   Shift+1..9        teleport to the 9 reference TELEPORT_LOCATIONS
//
// Build/run from asaot3d/:
//   ./apps/nyc-m36/build.sh aot --run
//   ./apps/nyc-m36/build.sh air --run
package
{
    import flash.display.Bitmap;
    import flash.events.MouseEvent;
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

    import city.Cameras;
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
    import city.Controllers;
    import city.Crowd;
    import city.ModeInput;
    import city.PedNav;
    import city.PlayerEntity;
    import city.PlayerRender;
    import city.NycPanelState;
    import city.NycPanelView;
    import city.SkyRig;
    import city.Traffic;

    public class NycM36 extends Stage3DApp
    {
        // Batch 25: the 9 teleport points of reference city-config.js:568-583
        // (TELEPORT_LOCATIONS), resolved against this fixture's avenue/street
        // coordinates (5th Ave x=0.4 -> +3.6 = 4; streetZ(37) = 398.6; ...). The
        // reference reaches them from HUD buttons; ours are Shift+1..9 (there is
        // no popover in the asaotui panel until batch 26).
        private static const TELEPORT_NAMES:Array = [
            "Empire State Building", "Times Square", "Chrysler Building", "Grand Central Terminal",
            "Bryant Park", "Flatiron Building", "Central Park", "Manhattanhenge", "One World Trade Center"
        ];
        private static const TELEPORT_X:Array = [4, -581.2, 470.8, 303, -306.7, 4, -306.7, 233.1, -305.7];
        private static const TELEPORT_Z:Array = [477, -324.1, 163.4, 163.4, 84.5, 1352.7, -1204.3, 636.9, 5210];
        private static const TELEPORT_H:Array = [0, 0, 3.141592653589793, 3.141592653589793,
            1.5707963267948966, 0, 3.141592653589793, -1.5707963267948966, 1.152571997215669];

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
        // Batch 25: the player (4 modes, reference controllers.js) and the camera
        // system (11 presets, reference cameras.js) replace OrbitControls and the
        // six fly presets.
        private var _nav:PedNav = null;
        private var _ctl:Controllers = null;
        private var _cam:Cameras = null;
        private var _pview:PlayerRender = null;
        private var _elapsed:Number = 0;
        private var _camDrag:Boolean = false;
        private var _camDragX:Number = 0;
        private var _camDragY:Number = 0;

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

        // Speedometer (batch 25): shown while a follow camera is active; the HUD
        // panel itself stays on its 12-frame cadence.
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

            // Batch 25: orbit input goes to Cameras through the stage listeners
            // installed below (the reference binds DOM pointer events in
            // cameras.js:56-116).
            installCameraInput();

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
            _hud.height = 134;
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
            var fps:Number = _msAvg > 0 ? 1000 / _msAvg : 0;
            var camName:String = _cam != null ? _cam.presetName(_cam.activePreset) : "";
            var modeLabel:String = _ctl != null ? _ctl.getActiveEntity().label : "";
            var s:String = "";
            s += "SLOP NEW YORK / M36    " + camName + "   " + modeLabel + "\n";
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
            s += "1-4 mode 5-0 cameras  V cycle cam  H hud  N sound  B honk  M map  [ ] hour  P light\n";
            s += "L glow  G shadows  R reflect  T tone  Shift+1-9 teleport  |  drag orbit  wheel dolly  WASD move  Space/E jump  Q/C down";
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

            // Batch 25: player controllers + camera system + player-model renderer.
            // Built before CityNative.addTree so the player meshes are mirrored too.
            _nav = new PedNav(d);
            _ctl = new Controllers(d, _nav);
            _pview = new PlayerRender(_scene);
            // _camera lives on Stage3DApp typed as the Camera base; Cameras needs the PerspectiveCamera.
            _cam = new Cameras(_camera as PerspectiveCamera, _ctl);
            _cam.onResize(stage.stageWidth, stage.stageHeight);
            logLine("NycM36 player: mode " + _ctl.activeMode + ", camera " + _cam.activePreset);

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
            pickView(0);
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

        // ------------------------------------------------------------ cameras + modes

        // Batch 25 (reference main.js selectCamera / cycleCamera): switch one of the
        // 11 camera presets by index (Cameras.PRESETS order) and snap to it.
        private function applyCameraIndex(i:int):void
        {
            if (_cam == null) return;
            if (i < 0 || i >= Cameras.COUNT) i = 0;
            var id:String = String((Cameras.PRESETS[i] as Object)["id"]);
            _cam.setPreset(id, true);
            logLine("NycM36 camera " + (i + 1) + "/" + Cameras.COUNT + ": " + _cam.presetName(id));
        }

        private function pickView(i:int):void
        {
            if (_cam == null) return;
            if (i < 0 || i >= Cameras.COUNT) return;
            if (_panelState != null)
            {
                _panelState.pickView(i);
                _appliedView = i;
                _appliedViewReq = _panelState.viewRequest;
                if (_ui != null) _ui.invalidate(Dirty.ALL);
            }
            else
            {
                applyCameraIndex(i);
            }
            if (_panelState != null) applyCameraIndex(i);
        }

        // Batch 25 (reference main.js selectMode, main.js:370-388): switch the
        // player mode; a scenic camera falls back to chase (non-snapping glide).
        private function selectMode(mode:String):void
        {
            if (_ctl == null) return;
            _ctl.setMode(mode);
            if (_cam != null)
            {
                if (_cam.presetCategory(_cam.activePreset) != "follow") _cam.setPreset("chase", false);
                var ci:int = _cam.presetIndex(_cam.activePreset);
                if (ci >= 0)
                {
                    _appliedView = ci;
                    if (_panelState != null)
                    {
                        _panelState.view = ci;
                        _appliedViewReq = _panelState.viewRequest;
                        if (_ui != null) _ui.invalidate(Dirty.ALL);
                    }
                }
            }
            var e:PlayerEntity = _ctl.getActiveEntity();
            logLine("NycM36 mode " + mode + " (" + e.label + ")");
        }

        // Batch 25 (reference main.js teleportTo, main.js:534-546 + TELEPORT_LOCATIONS
        // city-config.js:568-583): move the active entity and reset the orbit.
        private function teleportTo(i:int):void
        {
            if (_ctl == null) return;
            if (i < 0 || i >= TELEPORT_NAMES.length) return;
            var ok:Boolean = _ctl.teleportActiveTo(Number(TELEPORT_X[i]), Number(TELEPORT_Z[i]), Number(TELEPORT_H[i]));
            if (!ok)
            {
                logLine("NycM36 teleport " + String(TELEPORT_NAMES[i]) + ": no free spot");
                return;
            }
            if (_cam != null)
            {
                _cam.resetForTeleport();
                _cam.setPreset("chase", true);
                _appliedView = 0;
                if (_panelState != null)
                {
                    _panelState.view = 0;
                    _appliedViewReq = _panelState.viewRequest;
                    if (_ui != null) _ui.invalidate(Dirty.ALL);
                }
            }
            logLine("NycM36 teleport " + String(TELEPORT_NAMES[i]) + " (mode " + _ctl.activeMode + ")");
        }

        // ------------------------------------------------------------------ frame

        override protected function updateFrame(elapsedMs:Number):void
        {
            _frames++;
            var dt:Number = elapsedMs / 1000;
            if (dt > 0.25) dt = 0.25;
            _elapsed += dt;

            applyPanel();
            handleKeys();
            updateLightTransition(dt);

            if (_ctl != null && _cam != null)
            {
                // Reference controller input map (controllers.js:254-295):
                // W/Up forward, S/Down back, A/Left left, D/Right right, Space/E up, Q/C down.
                if (keys != null)
                {
                    var mi:ModeInput = _ctl.input;
                    mi.forward = (keys.isDown(Keyboard.W) || keys.isDown(Keyboard.UP)) ? 1 : 0;
                    mi.backward = (keys.isDown(Keyboard.S) || keys.isDown(Keyboard.DOWN)) ? 1 : 0;
                    mi.left = (keys.isDown(Keyboard.A) || keys.isDown(Keyboard.LEFT)) ? 1 : 0;
                    mi.right = (keys.isDown(Keyboard.D) || keys.isDown(Keyboard.RIGHT)) ? 1 : 0;
                    mi.up = (keys.isDown(Keyboard.SPACE) || keys.isDown(Keyboard.E)) ? 1 : 0;
                    mi.down = (keys.isDown(Keyboard.Q) || keys.isDown(Keyboard.C)) ? 1 : 0;
                }
                _ctl.update(dt, _elapsed);
                _cam.update(dt, _elapsed);
                if (_pview != null) _pview.draw(_ctl, dt, _elapsed);
            }

            if (_traffic != null && _ctl != null && _cam != null)
            {
                var pe:PlayerEntity = _ctl.getActiveEntity();
                var hw:Number = 0.86;
                var hl:Number = 2.18;
                if (pe.mode == "person") { hw = 0.48; hl = 0.48; }
                else if (pe.mode == "cyclist") { hw = 0.65; hl = 0.65; }
                else if (pe.mode == "helicopter") { hw = 2.4; hl = 3.5; }
                // Batch 25: the active player entity is what traffic yields to, and
                // the focus follows it so cars respawn around the player.
                _traffic.setPlayerEntity(true, pe.x, pe.z, Math.sin(pe.heading), Math.cos(pe.heading),
                                         pe.vx, pe.vz, pe.angularVel, hw, hl);
                _traffic.setFocus(pe.x, pe.z);
                var cp:Vector3 = _camera.position;
                var asp:Number = 1.6;
                if (stage != null && stage.stageHeight > 0) asp = stage.stageWidth / stage.stageHeight;
                _traffic.setCamera(cp.x, cp.y, cp.z, _cam.lookX, _cam.lookY, _cam.lookZ, 55 * Math.PI / 180, asp);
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

            updateMinimap();
            updateSpeedo();

            if (_sky != null && _cam != null)
            {
                // The shadow cascade follows whatever the camera is looking at, and
                // widens with the view distance: a street shot gets 12 texels/m,
                // a helicopter shot gets the whole grid.
                var ddx:Number = _cam.lookX - _camera.position.x;
                var ddy:Number = _cam.lookY - _camera.position.y;
                var ddz:Number = _cam.lookZ - _camera.position.z;
                var d:Number = Math.sqrt(ddx * ddx + ddy * ddy + ddz * ddz);
                var extent:Number = Math.max(90, Math.min(1300, d * 2.2));
                _sky.setFocus(_cam.lookX, _cam.lookZ, extent);
            }

            // Per frame, not per knob change: setFocus() above retunes the fog range
            // from this frame's extent, and the native fog has to be the same fog.
            // sync() rewrites its value arrays in place, so this allocates nothing.
            if (_native != null)
            {
                _native.envMap = _sky.skyTexture;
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
                if (_probe != null && _probe.ok)
                {
                    var ppx:Number = _camera.position.x;
                    var ppz:Number = _camera.position.z;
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
                if (_reflection != null)
                    _reflection.render(_scene, _camera, _native, _reflectionOn,
                                       stage.stageWidth, stage.stageHeight);
            }
        }

        private function handleKeys():void
        {
            if (keys == null) return;
            // Batch 25: the reference main.js key map (main.js:590-636).
            // 1-4 modes, 5-0 cameras, V cycle camera (Shift+V back), H hud,
            // N sound, B honk (batch 27), M map; ours on top: [ ] hour, P light
            // preset, L glow, G shadows, R reflection, T tone, S sound alias,
            // Shift+1..9 teleports.
            var shift:Boolean = keys.isDown(Keyboard.SHIFT);
            if (keys.justPressed(Keyboard.NUMBER_1)) { if (shift) teleportTo(0); else selectMode("person"); }
            if (keys.justPressed(Keyboard.NUMBER_2)) { if (shift) teleportTo(1); else selectMode("car"); }
            if (keys.justPressed(Keyboard.NUMBER_3)) { if (shift) teleportTo(2); else selectMode("cyclist"); }
            if (keys.justPressed(Keyboard.NUMBER_4)) { if (shift) teleportTo(3); else selectMode("helicopter"); }
            if (keys.justPressed(Keyboard.NUMBER_5)) { if (shift) teleportTo(4); else pickView(0); }
            if (keys.justPressed(Keyboard.NUMBER_6)) { if (shift) teleportTo(5); else pickView(1); }
            if (keys.justPressed(Keyboard.NUMBER_7)) { if (shift) teleportTo(6); else pickView(2); }
            if (keys.justPressed(Keyboard.NUMBER_8)) { if (shift) teleportTo(7); else pickView(4); }
            if (keys.justPressed(Keyboard.NUMBER_9)) { if (shift) teleportTo(8); else pickView(5); }
            if (keys.justPressed(Keyboard.NUMBER_0)) pickView(6);
            if (keys.justPressed(Keyboard.V) && _cam != null)
            {
                _cam.cycle(shift ? -1 : 1);
                var ci:int = _cam.presetIndex(_cam.activePreset);
                if (ci >= 0)
                {
                    _appliedView = ci;
                    if (_panelState != null)
                    {
                        _panelState.view = ci;
                        _appliedViewReq = _panelState.viewRequest;
                        if (_ui != null) _ui.invalidate(Dirty.ALL);
                    }
                }
                logLine("NycM36 camera " + (ci + 1) + "/" + Cameras.COUNT + ": " + _cam.presetName(_cam.activePreset));
            }
            if (keys.justPressed(Keyboard.RIGHTBRACKET)) setHour(_clockHour + 1);
            if (keys.justPressed(Keyboard.LEFTBRACKET)) setHour(_clockHour - 1);
            if (keys.justPressed(Keyboard.P))
            {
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
            if (keys.justPressed(Keyboard.M))
            {
                _mapShown = !_mapShown;
                updateMinimap();
                logLine("NycM36 minimap " + (_mapShown ? "on" : "off"));
            }
            if (keys.justPressed(Keyboard.T))
            {
                if (_panelState != null)
                {
                    var ti:int = NycPanelState.TONE_VALUES.indexOf(_panelState.toneMode);
                    var tn:int = (ti < 0) ? 0 : (ti + 1) % NycPanelState.TONE_VALUES.length;
                    _panelState.toneMode = NycPanelState.TONE_VALUES[tn];
                    if (_ui != null) _ui.invalidate(Dirty.ALL);
                }
            }
            if (keys.justPressed(Keyboard.N) || keys.justPressed(Keyboard.S))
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
            if (keys.justPressed(Keyboard.B))
            {
                logLine("NycM36 honk (audio events arrive in batch 27)");
            }
            if (keys.justPressed(Keyboard.H))
            {
                _hudShown = !_hudShown;
                if (_hud != null) _hud.visible = _hudShown;
                logLine("NycM36 hud " + (_hudShown ? "on" : "off"));
            }
        }

        // Batch 25 speed readout: shown while a follow camera (chase / action / pov)
        // is active; helicopter shows altitude in feet like the reference HUD.
        private function updateSpeedo():void
        {
            if (_speedo == null) return;
            if (_ctl == null || _cam == null || _cam.presetCategory(_cam.activePreset) != "follow")
            {
                if (_speedo.visible) _speedo.visible = false;
                _speedoShown = -1;
                return;
            }
            var e:PlayerEntity = _ctl.getActiveEntity();
            var kmh:int = Math.round(Math.abs(e.speed) * 3.6);
            var altFt:int = e.mode == "helicopter" ? Math.round(e.y * 3.281) : 0;
            var key:int = kmh * 1000 + altFt;
            if (key != _speedoShown)
            {
                _speedoShown = key;
                var g:String = "D";
                if (e.mode == "helicopter") g = "ALT " + altFt + " ft";
                else if (e.speed < -0.3) g = "R";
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

        // Batch 25: the camera system (Cameras) takes orbit input through its own
        // methods; the stage listeners live here. The panel filter rule is the
        // same one OrbitControls.pointerFilter enforced: a press or wheel over the
        // panel never reaches the camera. AIR wheel delta is positive scrolling UP
        // (OrbitControls comment) while the reference documents DOM deltaY; hence
        // the negation in the wheel handler.
        private function installCameraInput():void
        {
            var self:NycM36 = this;
            stage.addEventListener(MouseEvent.MOUSE_DOWN, function (e:MouseEvent):void {
                if (self._cam == null) return;
                if (self._panelView != null && self._panelView.blocksPointer(e.stageX, e.stageY)) return;
                self._camDrag = true;
                self._camDragX = e.stageX;
                self._camDragY = e.stageY;
                self._cam.beginDrag();
            });
            stage.addEventListener(MouseEvent.MOUSE_MOVE, function (e:MouseEvent):void {
                if (!self._camDrag || self._cam == null) return;
                var dx:Number = e.stageX - self._camDragX;
                var dy:Number = e.stageY - self._camDragY;
                self._camDragX = e.stageX;
                self._camDragY = e.stageY;
                self._cam.drag(dx, dy);
            });
            stage.addEventListener(MouseEvent.MOUSE_UP, function (e:MouseEvent):void {
                if (!self._camDrag) return;
                self._camDrag = false;
                if (self._cam != null) self._cam.endDrag();
            });
            stage.addEventListener(MouseEvent.MOUSE_WHEEL, function (e:MouseEvent):void {
                if (self._cam == null) return;
                if (self._panelView != null && self._panelView.blocksPointer(e.stageX, e.stageY)) return;
                self._cam.wheel(-e.delta);
            });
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
                applyCameraIndex(s.view);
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
                        + " -> " + round1(_cam != null ? _cam.lookX : 0) + "," + round1(_cam != null ? _cam.lookY : 0)
                        + "," + round1(_cam != null ? _cam.lookZ : 0)
                        + "  calls=" + frameDrawCalls() + " tris=" + frameTriangles());
            }
        }

        override protected function onViewportResize(w:int, h:int):void
        {
            // Batch 25: the camera system owns the aspect and re-derives the follow FOV.
            if (_cam != null) _cam.onResize(w, h);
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