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
//   * audio: the procedural city sound system (CityAudio + AudioSynth,
//     flash.media Sound.loadPCMFromByteArray; batch 27: fixed-sample pools,
//     10 Hz control tick, collision/footstep/horn/signal events).
//   * batch 28: the rest of New York is loaded from assets/nyc/island.bin
//     (NYI1, 3.7 MB: 37 352 buildings, 70 680 street trees, 530 subway
//     entrances, land / islands / boroughs / blocks / parks / Central Park /
//     piers) by CityIsland, underneath the midtown window, with distance +
//     frustum chunk culling. Landmark models, bridges, park roads and outer
//     street furniture are still deliberately not built (threejs-gap §4).
//   * NOT ported, deliberately: SSR/bloom, lofted landmark models and per-lamp
//     lighting (the standard program sums only two directional lights).
//
// The data fixtures are the reference's own: city.json is clipped to the
// 1.8 x 2.5 km playable midtown window and island.bin is the whole-island
// layer -- both written by tools/gen-nyc.cjs (see its header for provenance).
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
//   F8                toggle batch-36 deferred rendering (default on)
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
    import flash.filesystem.File;
    import flash.system.System;
    import flash.filesystem.FileMode;
    import flash.filesystem.FileStream;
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
    import asaot.three.core.BufferAttribute;
    import asaot.three.core.BufferGeometry;
    import asaot.three.core.Object3D;
    import asaot.three.geometries.SphereGeometry;
    import asaot.three.materials.MeshBasicMaterial;
    import asaot.three.math.Color;
    import asaot.three.math.Vector3;
    import asaot.three.objects.Mesh;
    import asaot.three.objects.Group;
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
    import city.CityIsland;
    import city.CityNative;
    import city.CityNativeSet;
    import city.CityProbe;
    import city.CityReflection;
    import city.CityShadow;
    import city.NycDeferred;
    import flash.display3D.Context3DNative;
import city.NycTables;
    import city.NycGroundTex;
    import city.CityB44;
    import city.CityTrees;
    import city.CityAudio;
    import city.CityTextures;
    import city.Controllers;
    import city.Crowd;
    import city.ModeInput;
    import city.NycHud;
    import city.NycMap;
    import city.NycPlaces;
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
        private var _island:CityIsland;
        private var _b44:CityB44 = null;
        private var _trees:CityTrees = null;
        private var _treesStarted:Boolean = false;
        public var treesMounted:Boolean = false;
        private var _b44RetireDone:Boolean = false;
        private var _b44Started:Boolean = false;
        private var _b44Mounted:Boolean = false;
        private var _islandFinished:Boolean = false;
        private var _b44Finalized:Boolean = false;
        public var b44StatsPublic:Object = null;
        private var _islandLoadAt:int = 0;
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
        private var _sunShadow:NycSunShadow = null;
        private var _shadowsOn:Boolean = true;
        private var _appliedShadowIntensity:Number = -1;
        // The wet road's planar reflection (CityReflection): a mirror-camera pass
        // into a half-res colour target the asphalt samples in screen space. R toggles.
        private var _reflection:CityReflection = null;
        private var _reflectionOn:Boolean = true;
        private var _planarMirrorForce:Boolean = false;
        private var _planarMirrorOff:Boolean = false;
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
        // Ambience (S): CityAudio builds its buffers at first play. The MODEL
        // (NycPanelState.soundOn/soundVol) is the only input; applyPanel() writes
        // it through, so key and panel cannot disagree.
        private var _sound:CityAudio = null;
        private var _appliedSoundOn:Boolean = false;
        private var _soundLogAt:Number = 0;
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
        private var _abPose:Object = null;
        private var _abBackBufferSet:Boolean = false;
        private var _abLightDone:Boolean = false;
        private var _abChromeDone:Boolean = false;
        private var _elapsed:Number = 0;
        private var _camDrag:Boolean = false;
        private var _camDragX:Number = 0;
        private var _camDragY:Number = 0;

        private var _clockHour:Number = 15.5;
        private var _glow:Boolean = true;

        private var _frames:int = 0;
        private var _slowFrames:int = 0;
        private var _reportAt:int = 120;

        // Batch 26: HUD chrome (NycHud), radar card + full-screen map (NycMap)
        // and the place/road label index (NycPlaces) replace the old text HUD,
        // speedometer TextField and 172 px fixture plan. `_msAvg` is an
        // exponential average of the frame interval, fed to the HUD fps readout.
        private var _hudUI:NycHud = null;
        private var _mapUI:NycMap = null;
        private var _places:NycPlaces = null;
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
        // Batch 36: P1 deferred pipeline (6-MRT G-buffer + samples<=1 lighting +
        // shared-depth Forward). Default ON once NycTables (PMREM + DFG) is loaded;
        // F8 toggles live; NycM36Ab.json "deferred":false disables.
        private var _deferred:NycDeferred = null;
        private var _tables:NycTables = null;
        private var _pmremFromIdx:int = 0;
        private var _pmremToIdx:int = 0;
        private var _pmremT:Number = 1;
        private var _pmremDur:Number = 1;
        private var _tablesReady:Boolean = false;
        private var _deferredF8Down:Boolean = false;
        public var deferredEnabled:Boolean = true;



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
            loadAbPose();
            if (_abPose == null) buildPanel();
            _sound = new CityAudio();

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
            // Batch 27: the audio system reads the controllers, traffic and
            // crowd every 10 Hz control tick; attach() installs the collision
            // listeners on Traffic and Crowd (reference setCollisionListener).
            if (_sound != null) _sound.attach(_ctl, _traffic, _crowd, _city.signalNodes);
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
            if (nr != null) { _shadow = new CityShadow(nr, _context); _sunShadow = new NycSunShadow(nr, _context); }
            if (nr != null) _reflection = new CityReflection(nr, _context);
            if (nr != null)
            {
                try
                {
                    _deferred = new NycDeferred(nr, _context);
                    var isWebSL:Boolean = _context != null && _context.driverInfo != null && _context.driverInfo.toLowerCase().indexOf("webgl") >= 0;
                    var slBase:String = isWebSL ? "./assets/nyc/v2/" : ("file:///" + File.applicationDirectory.resolvePath("assets/nyc/v2").nativePath.replace(/\\/g, "/") + "/");
                    _deferred.loadScreenLight(slBase, function(sl:Object):void {
                        logLine("[NycScreenLight] ready after loadScreenLight"); }, function(msg:String):void {
                        logLine("[NycScreenLight] load failed: " + msg); });
                    var isWebB:Boolean = _context != null && _context.driverInfo != null
                        && _context.driverInfo.toLowerCase().indexOf("webgl") >= 0;
                    var tabBase:String = isWebB ? "./assets/nyc/v2/" : ("file:///" + File.applicationDirectory.resolvePath("assets/nyc/v2").nativePath.replace(/\\/g, "/"));
                    trace("[NycDeferred] init on context=" + (_context.driverInfo || "?") + " base=" + tabBase);
                    _tables = NycTables.loadFromBase(_context, tabBase, function(inst:NycTables):void
                    {
                        _tablesReady = true;
                        if (_sunShadow != null && _tables != null) _sunShadow.bindHeightMap(_tables);
                        if (_deferred != null) _deferred.tables = _tables;
                        logLine("[NycDeferred] NycTables ready: PMREM + DFG + heightmap loaded from " + tabBase);
                        if (_deferred != null && _deferred.post != null)
                            _deferred.post.applyPreset(_lightPreset >= 0 ? _lightPreset : 0);
                        NycTables.loadPresetEnvs(Context3DNative.fromContext(_context), tabBase, inst, function(inst2:NycTables):void {
                            logLine("[NycDeferred] preset PMREM atlases (midday/twilight/midnight) ready");
                        }, function(err2:Error):void {
                            logLine("[NycDeferred] preset PMREM load failed (golden fallback): " + err2.message);
                        });
                    }, function(err:Error):void
                    {
                        logLine("[NycDeferred] NycTables load FAILED: " + err.message);
                    }, true);
                }
                catch (eDef:Error)
                {
                    trace("[NycDeferred] init EXCEPTION: " + eDef.message);
                    _deferred = null;
                }
            }
            // Batch 43: offline ground / storefront / signage texture pack upload.
            if (_context != null) {
                NycGroundTex.load(_context, function():void {
                    logLine("[NycGroundTex] b43 textures ready");
                }, function(errG:Error):void {
                    logLine("[NycGroundTex] FAILED: " + errG.message);
                });
                // startB44() deferred until island build finishes to avoid overlapping VA peaks.
            }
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

            // Batch 26: the HUD chrome, the radar card + full-screen map and the
            // place/road index (reference index.html, nyc-map.js, main.js HUD code).
            // NycMap is added AFTER NycHud so the full-screen modal covers both the
            // HUD and the asaotui panel. The HUD is laid out in the viewport left of
            // the 268 px panel so its right-hand groups do not sit under it.
            var self:NycM36 = this;
            _places = new NycPlaces(d);
            _hudUI = new NycHud(this, _places);
            _hudUI.onMode = function (mode:String):void { self.selectMode(mode); };
            _hudUI.onCamera = function (step:int):void { self.stepCamera(step); };
            _hudUI.onCameraPick = function (id:String):void { self.pickCamera(id); };
            _hudUI.onTeleport = function (i:int):void { self.teleportTo(i); };
            _hudUI.onTime = function (pr:int):void { self.pickLightPreset(pr); };
            _hudUI.onSound = function ():void { self.toggleSound(); };
            _hudUI.onHudToggle = function ():void { self.toggleHud(); };
            _hudUI.onOpenMap = function ():void { self.toggleFullMap(); };
            _mapUI = new NycMap(d, _places, this);
            _mapUI.onTeleport = function (x:Number, z:Number):void { self.mapTeleport(x, z); };
            _mapUI.onOpenChange = function (open:Boolean):void {
                // The panel root is re-attached on every invalidate, so it can sit
                // above the modal. Hide it while the map is open; pickAt() skips
                // invisible backings, so its pointer input is off for free.
                if (self._ui != null && self._ui.rootDisplay() != null)
                {
                    self._ui.rootDisplay().visible = !open;
                }
                if (self._hudUI != null) self._hudUI.setFullMapOpen(open);
            };
            _mapUI.hudVisible = _hudShown;
            _mapUI.setStageSize(stage.stageWidth, stage.stageHeight);
            _hudUI.setHudShown(_hudShown);
            _hudUI.setStageSize(stage.stageWidth - NycPanelView.PANEL_W, stage.stageHeight);

            logLine("NycM36 city: " + d.buildingCount + " buildings, " + _city.wallTriangles
                    + " building triangles, " + _city.drawMeshes + " static meshes, "
                    + Traffic.CAR_COUNT + " cars + " + Traffic.BUS_COUNT + " buses, "
                    + Crowd.PED_COUNT + " pedestrians, "
                    + (d.trees.length / 2) + " trees, " + (d.subway.length / 2) + " subway entrances");

            // Batch 28: the whole-island layer loads asynchronously after the
            // playable window, so startup time is unchanged when it is absent.
            _island = new CityIsland();
            _islandLoadAt = getTimer();
            _island.load("app:/assets/nyc/island.bin",
                function(isl:CityIsland):void { self.onIslandReady(isl); },
                function(e:Object):void {
                    self.logLine("NycM36 island error: " + e);
                    self._islandFinished = true;
                    self.startB44();
                    self.maybeFinalizeB44Scene();
                });
        }

        private function startB44():void
        {
            var self:NycM36 = this;
            if (_b44Started || _context == null) return;
            _b44Started = true;
            _b44 = new CityB44();
            _b44.load(_context, function():void { self.retireForB44(); },
                function(b:CityB44):void {
                    _scene.add(b.root);
                    _b44Mounted = true;
                    b44StatsPublic = b.summary();
                    logLine("[CityB44] mounted " + b.statsText);
                    maybeFinalizeB44Scene();
                }, function(errB:Error):void {
                    logLine("[CityB44] FAILED: " + errB.message);
                });
        }

        private function retireForB44():void
        {
            _b44RetireDone = true;
            var prefixes:Array = ["buildings-gb", "roofs-b41-flatroof", "fire-escapes", "storefronts-b43",
                "cornices-b41", "water-tower-legs-b41", "water-tower-barrels-b41", "water-tower-caps-b41",
                "hvac-units-b41", "scaffold-sheds-b41", "island-water"];
            var removed:int = 0;
            if (_city != null && _city.root != null) removed = retireMatchingChildren(_city.root, prefixes);
            var islK:int = _island != null ? _island.retireB44Layers() : 0;
            System.gc();
            var freedKeys:int = NycFacadeMaterials.releaseRetiredKeys(
                ["roof.flat.v1", "stone.cornice.v1", "wt.barrel.v1", "wt.cap.v1", "wt.leg.v1", "hvac.detail.v1"]);
            logLine("[CityB44] retired legacy meshes city=" + removed + " island=" + islK +
                " freedProgramSlots=" + freedKeys + " facadePrograms=" + NycFacadeMaterials.programCount());
            logB44RegisteredKeys();
        }

        private static function retireMatchingChildren(parent:Object3D, prefixes:Array):int
        {
            var count:int = 0;
            for (var j:int = parent.children.length - 1; j >= 0; j--) {
                var ch:Object3D = parent.children[j] as Object3D;
                if (ch == null) continue;
                var nm:String = ch.name != null ? ch.name : "";
                var hit:Boolean = (nm == "landmarks" && ch is Group);
                for (var p:int = 0; !hit && p < prefixes.length; p++) {
                    if (nm.indexOf(String(prefixes[p])) == 0) { hit = true; break; }
                }
                if (hit) {
                    ch.visible = false;
                    clearRetiredSubtreeCpu(ch);
                    parent.remove(ch);
                    count++;
                } else {
                    count += retireMatchingChildren(ch, prefixes);
                }
            }
            return count;
        }

        private static function clearRetiredSubtreeCpu(n:Object3D):void
        {
            if (n is Mesh) clearRetiredGeoCpu(n as Mesh);
            for (var i:int = 0; i < n.children.length; i++) clearRetiredSubtreeCpu(n.children[i] as Object3D);
        }

        private static function logB44RegisteredKeys():void
        {
            trace("[CityB44] NycFacadeMaterials keys(" + NycFacadeMaterials.programCount() + "): " +
                NycFacadeMaterials.registeredKeys().join(", "));
        }

        private static function clearRetiredGeoCpu(m:Mesh):void
        {
            var g:BufferGeometry = m.geometry;
            if (g == null) return;
            var names:Array = ["position", "normal", "uv", "color", "aBox", "aWall", "aShopWall", "aShop"];
            for (var k:int = 0; k < names.length; k++) {
                var a:BufferAttribute = g.getAttribute(names[k]) as BufferAttribute;
                if (a != null) a.array = new Vector.<Number>(0, true);
            }
            var ix:BufferAttribute = g.getIndex() as BufferAttribute;
            if (ix != null) ix.array = new Vector.<Number>(0, true);
        }

        private function maybeFinalizeB44Scene():void
        {
            if (_b44Finalized || !_b44Mounted || !_islandFinished) return;
            _b44Finalized = true;
            retireForB44();
            if (_sunShadow != null) _sunShadow.invalidateShadowCasters();
            System.gc();
            b44StatsPublic = _b44.summary();
            logLine("[CityB44] finalized scene+shadow programs=" + NycFacadeMaterials.programCount());
            startTrees();
        }

        private function startTrees():void
        {
            if (_treesStarted || _context == null) return;
            _treesStarted = true;
            var self:NycM36 = this;
            _trees = new CityTrees();
            _trees.load(_context, _sunShadow, function(t:CityTrees):void {
                _scene.add(t.root);
                treesMounted = true;
                if (_sunShadow != null) _sunShadow.invalidateShadowCasters();
                System.gc();
                logLine("[CityTrees] mounted " + t.statsText);
                logLine("[CityTrees] finalized");
            }, function(errT:Error):void {
                logLine("[CityTrees] FAILED: " + errT.message);
            });
        }
        
        public function b44Info():Object
        {
            return _b44 != null ? _b44.summary() : null;
        }

        private function onIslandReady(isl:CityIsland):void
        {
            _island = isl;
            if (_city == null) return;
            var t0:int = getTimer();
            _island.build(_city);
            if (_b44RetireDone) {
                var postK:int = _island.retireB44Layers();
                if (postK > 0) logLine("[CityB44] island post-ready retired=" + postK);
                System.gc();
            }
            var tBuild:int = getTimer() - t0;
            if (_island.root != null)
            {
                _scene.add(_island.root);
                if (_native != null) CityNative.addTree(_native, _island.root);
            }
            // The island materials joined the city's facade / ground lists, so a
            // re-apply of the current clock gives them their night emissive.
            setHour(_clockHour);
            logLine("NycM36 island: " + _island.stats()
                    + " native materials " + (_native != null ? _native.count : 0)
                    + " ms(load " + (getTimer() - _islandLoadAt) + ", build " + tBuild + ")");
            _islandFinished = true;
            startB44();
            maybeFinalizeB44Scene();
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
            if (_deferred != null && _deferred.post != null) {
                if (seconds > 0) {
                    _deferred.post.transitionTo(id, seconds);
                } else {
                    _deferred.post.applyPreset(id);
                }
            }
            if (_lightPreset < 0 || !(seconds > 0)) {
                _pmremFromIdx = id;
                _pmremToIdx = id;
                _pmremT = 1;
            } else {
                _pmremFromIdx = _pmremToIdx;
                _pmremToIdx = id;
                _pmremT = 0;
                _pmremDur = seconds;
            }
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

        // Batch 26: HUD chrome entry points (NycHud callbacks). Each mirrors the
        // key shortcut so keyboard and HUD stay a single writer of the model.
        private function syncPanelView():void
        {
            if (_cam == null) return;
            var ci:int = _cam.presetIndex(_cam.activePreset);
            if (ci < 0) return;
            _appliedView = ci;
            if (_panelState != null)
            {
                _panelState.view = ci;
                _appliedViewReq = _panelState.viewRequest;
                if (_ui != null) _ui.invalidate(Dirty.ALL);
            }
        }

        private function stepCamera(step:int):void
        {
            if (_cam == null) return;
            _cam.cycle(step);
            syncPanelView();
            logLine("NycM36 camera " + (_cam.presetIndex(_cam.activePreset) + 1) + "/" + Cameras.COUNT
                    + ": " + _cam.presetName(_cam.activePreset));
        }

        private function pickCamera(id:String):void
        {
            if (_cam == null) return;
            _cam.setPreset(id, true);
            syncPanelView();
            logLine("NycM36 camera " + (_cam.presetIndex(_cam.activePreset) + 1) + "/" + Cameras.COUNT
                    + ": " + _cam.presetName(id));
        }

        private function pickLightPreset(pr:int):void
        {
            if (_panelState == null) return;
            if (pr < 0 || pr >= LightPresets.COUNT) return;
            _panelState.lightPreset = pr;
            if (_ui != null) _ui.invalidate(Dirty.ALL);
        }

        private function toggleSound():void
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

        private function toggleHud():void
        {
            _hudShown = !_hudShown;
            if (_hudUI != null) _hudUI.setHudShown(_hudShown);
            if (_mapUI != null) _mapUI.hudVisible = _hudShown;
            logLine("NycM36 hud " + (_hudShown ? "on" : "off"));
        }

        private function toggleFullMap():void
        {
            if (_mapUI == null) return;
            if (_mapUI.isOpen) _mapUI.close(); else _mapUI.open();
            logLine("NycM36 map " + (_mapUI.isOpen ? "open" : "closed"));
        }

        // Reference main.js: a map click calls teleportTo(x, z) with the default
        // heading (pi); the modal closes and the orbit resets, like teleportTo().
        private function mapTeleport(x:Number, z:Number):void
        {
            if (_ctl == null) return;
            var ok:Boolean = _ctl.teleportActiveTo(x, z, Math.PI);
            if (!ok)
            {
                logLine("NycM36 map teleport (" + round1(x) + "," + round1(z) + "): no free spot");
                return;
            }
            if (_cam != null)
            {
                _cam.resetForTeleport();
                _cam.setPreset("chase", true);
                syncPanelView();
            }
            if (_mapUI != null) _mapUI.close();
            logLine("NycM36 map teleport (" + round1(x) + "," + round1(z) + ") (mode " + _ctl.activeMode + ")");
        }

        // True when the pointer is over chrome that owns it: the panel, the HUD,
        // the radar card or the open full-screen map. Orbit drag and wheel refuse it.
        private function pointerBlocked(x:Number, y:Number):Boolean
        {
            if (_panelView != null && _panelView.blocksPointer(x, y)) return true;
            if (_hudUI != null && _hudUI.blocksPointer(x, y)) return true;
            if (_mapUI != null && _mapUI.blocksPointer(x, y)) return true;
            return false;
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

            if (_abPose != null) applyAbPose();
            if (_traffic != null && _ctl != null && _cam != null && !(_abPose != null && _abPose["dynamic"] === false))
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
            if (_crowd != null && !(_abPose != null && _abPose["dynamic"] === false)) _crowd.update(dt);
            // The plume's whole animation lives in its vertex stage; the only
            // per-frame write is one float.
            _steamTime += dt;
            _signalTime += dt;
            if (_city != null && _city.steam != null) _city.steam.update(_steamTime);
            if (_city != null) _city.setSignalClock(_signalTime);
            if (_city != null && _city.godRays != null) _city.godRays.update(_steamTime);
            // Batch 28: chunk culling / LOD for the whole-island layer.
            if (_island != null && _island.root != null && _cam != null)
            {
                var ip:Vector3 = _camera.position;
                var ifx:Number = _cam.lookX - ip.x;
                var ifz:Number = _cam.lookZ - ip.z;
                var il:Number = Math.sqrt(ifx * ifx + ifz * ifz);
                if (il > 1e-6) { ifx /= il; ifz /= il; }
                _island.update(ip.x, ip.z, ifx, ifz, _camera as PerspectiveCamera);
            }
            if (_b44 != null && _b44.ready)
            {
                var bp:Vector3 = _camera.position;
                if (!_b44Started && _elapsed > 15.0) { _islandFinished = true; startB44(); }
                _b44.update(_camera, (_abPose != null ? 0.0 : _elapsed), bp.x, bp.z);
            }
            if (_trees != null && _trees.isReady)
            {
                var tvp:Vector3 = _camera.position;
                var tls:Object = (_lightCur != null) ? _lightCur : LightPresets.presetState(0, null);
                _trees.update(tvp.x, tvp.y, tvp.z, (_abPose != null ? 0.0 : _elapsed), false, tls);
            }
            if (_sound != null && _ctl != null && _cam != null)
            {
                var acp:Vector3 = _camera.position;
                _sound.update(dt, _elapsed, acp.x, acp.y, acp.z,
                              _cam.lookX - acp.x, _cam.lookZ - acp.z,
                              _city != null ? _city.night : 0);
                if (_sound.on && _elapsed >= _soundLogAt)
                {
                    _soundLogAt = _elapsed + 2.0;
                    logLine("NycM36 audio " + _sound.stats());
                }
            }

            // Batch 26: minimap radar card + full-screen map, then the HUD chrome
            // (frame stats / street badge run on their own 0.25 s cadence).
            if (_mapUI != null && _ctl != null && _cam != null) _mapUI.refresh(dt, _ctl, _cam);
            if (_hudUI != null && _ctl != null && _cam != null)
            {
                _hudUI.refresh(dt, _elapsed, _ctl, _cam, _msAvg,
                               _panelState != null ? _panelState.lightPreset : -1,
                               _panelState != null ? _panelState.soundOn : false);
            }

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
                if (_sunShadow != null)
                {
                    if (_tablesReady && _tables != null) _sunShadow.bindHeightMap(_tables);
                    _sunShadow.shadowIntensity = (_sky != null && _sky.sun != null) ? _sky.sun.shadow.intensity : 1.0;
                    var shLs:Object = (_lightCur != null) ? _lightCur : LightPresets.presetState(0, null);
                    _sunShadow.render(_scene, _camera, shLs, _shadowsOn);
                    _native.shadowMap = _sunShadow.map0;
                    _native.shadowMatrix = _sunShadow.cascadeMatrix(0);
                    _native.shadowOn = false;
                    _native.shadowNormalBias = _sunShadow.normalBias;
                    _native.shadowIntensity = _sunShadow.shadowIntensity;
                    _native.shadowTexel = _sunShadow.texel;
                }
                else if (_shadow != null)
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
                {
                    var roadSsr:Boolean = _deferred != null && deferredEnabled && _tablesReady
                        && _deferred.reflections != null && _deferred.reflections.ready
                        && _deferred.reflectionsEnabled && _deferred.ssrEnabled && !_planarMirrorForce;
                    _reflection.render(_scene, _camera, _native, _reflectionOn && !roadSsr && !_planarMirrorOff,
                                       stage.stageWidth, stage.stageHeight);
                }
            }
            if (_deferred != null && deferredEnabled && _tablesReady)
            {
                if (!_ownsFrame) logLine("[NycDeferred] ACTIVE: 6-MRT G-buffer + samples<=1 lighting + shared depth Forward");
                _ownsFrame = true;
                var dls:Object = (_lightCur != null) ? _lightCur : LightPresets.presetState(0, null);
                var dtm:int = (_native != null && _native.materials.length > 0) ? int(_native.materials[0].uniforms["uToneMode"].value) : 4;
                if (_pmremT < 1) {
                    _pmremT += dt / Math.max(0.001, _pmremDur);
                    if (_pmremT > 1) _pmremT = 1;
                }
                var pIdxA:int = _pmremT >= 1 ? _pmremToIdx : _pmremFromIdx;
                var pmA:Object = (_tables != null) ? _tables.presetAtlas(pIdxA) : null;
                var pmB:Object = (_tables != null) ? _tables.presetAtlas(_pmremToIdx) : null;
                var pmBlend:Number = _pmremT >= 1 ? 0.0 : (_pmremT * _pmremT * (3.0 - 2.0 * _pmremT));
                var dOpts:Object = {
                    lightState: dls,
                    envAtlas: pmA,
                    envAtlasA: pmA,
                    envAtlasB: pmB,
                    envBlend: pmBlend,
                    dfgLut: (_tables != null) ? _tables.dfgLut : null,
                    shadowMap: (_shadow != null) ? _shadow.map : null,
                    shadowOn: (_shadowsOn && _sunShadow != null && _sunShadow.ready),
                    sunShadow: _sunShadow,
                    shadowMatrix: (_shadow != null) ? _shadow.matrix : null,
                    shadowBias: (_sky != null && _sky.sun != null) ? _sky.sun.shadow.bias : 0,
                    shadowNormalBias: (_sky != null && _sky.sun != null) ? _sky.sun.shadow.normalBias : 0,
                    shadowIntensity: (_sky != null && _sky.sun != null) ? _sky.sun.shadow.intensity : 1,
                    shadowTexel: (_shadow != null) ? _shadow.texel : (1.0 / 2048),
                    tables: _tables,
                    dt: dt,
                    time: (_abPose != null ? 0.0 : _elapsed),
                    backW: stage.stageWidth,
                    backH: stage.stageHeight
                };
                var domeVis:Boolean = true;
                if (_sky != null && _sky.dome != null) { domeVis = _sky.dome.visible; _sky.dome.visible = false; }
                try
                {
                    _deferred.render(_scene, _camera, dOpts);
                    if (_sky != null && _sky.dome != null) _sky.dome.visible = domeVis;
                }
                catch (eDr:Error)
                {
                    if (_sky != null && _sky.dome != null) _sky.dome.visible = domeVis;
                    trace("[NycDeferred] render EXCEPTION: " + eDr.message);
                    _deferred = null;
                    deferredEnabled = false;
                    _ownsFrame = false;
                }
            }
            else
            {
                _ownsFrame = false;
            }
        }

        // Batch 33 (A/B harness): when <exe-dir>/NycM36Ab.json exists, pin camera pose, FOV,
        // near plane and light preset, hide HUD chrome and moving cars/pedestrians so
        // native captures match ab-baselines.json shot specs. Delete the file to restore normal play.
        private function loadAbPose():void
        {
            try
            {
                var f:File = File.applicationDirectory.resolvePath("NycM36Ab.json");
                if (f == null || !f.exists) return;
                var fs:FileStream = new FileStream();
                fs.open(f, FileMode.READ);
                var txt:String = fs.readUTFBytes(f.size);
                fs.close();
                var spec:Object = JSON.parse(txt);
                if (spec != null && spec["deferred"] === false) deferredEnabled = false;
                if (spec != null && spec["shadows"] !== undefined) _shadowsOn = Boolean(spec["shadows"]);
                if (spec != null && spec["pos"] != null && spec["lookPos"] != null)
                {
                    _abPose = spec;
                    logLine("NycM36 AB fixed pose: " + spec["pos"]);
                }
            }
            catch (err:Error)
            {
                logLine("NycM36 AB pose load error: " + err);
            }
        }

        private function applyAbPose():void
        {
            var pos:Array = _abPose["pos"] as Array;
            var look:Array = _abPose["lookPos"] as Array;
            if (pos == null || look == null || pos.length < 3 || look.length < 3) return;
            _camera.position.set(Number(pos[0]), Number(pos[1]), Number(pos[2]));
            _camera.lookAt(Number(look[0]), Number(look[1]), Number(look[2]));
            if (!_abBackBufferSet)
            {
                _abBackBufferSet = true;
                stage.nativeWindow.width = 974; stage.nativeWindow.height = 637;
            }
            var pc:PerspectiveCamera = _camera as PerspectiveCamera;
            if (pc != null)
            {
                if (_abPose["fov"] !== undefined) pc.fov = Number(_abPose["fov"]);
                if (_abPose["near"] !== undefined && Number(_abPose["near"]) > 0) pc.near = Number(_abPose["near"]);
                pc.aspect = 1440 / 900;
                pc.updateProjectionMatrix();
            }
            if (_cam != null)
            {
                _cam.currentX = Number(pos[0]); _cam.currentY = Number(pos[1]); _cam.currentZ = Number(pos[2]);
                _cam.lookX = Number(look[0]); _cam.lookY = Number(look[1]); _cam.lookZ = Number(look[2]);
                _cam.orbitYawOffset = 0; _cam.orbitPitchOffset = 0; _cam.zoomMultiplier = 1;
            }
            if (_city != null && !_abLightDone)
            {
                _abLightDone = true;
                var wantP:String = String(_abPose["look"]);
                for (var pi:int = 0; pi < LightPresets.IDS.length; pi++)
                {
                    if (String(LightPresets.IDS[pi]) == wantP) { startLightPreset(pi, 0); break; }
                }
            }
            if (_hudUI != null && !_abChromeDone)
            {
                _abChromeDone = true;
                if (_hudShown) toggleHud();
            }
            if (_sunShadow != null)
            {
                if (_abPose["csm"] !== undefined) _sunShadow.csmActive = Boolean(_abPose["csm"]);
                if (_abPose["shade"] !== undefined) _sunShadow.shadeActive = Boolean(_abPose["shade"]);
                if (_abPose["proxyCasters"] !== undefined) _sunShadow.drawProxies = Boolean(_abPose["proxyCasters"]);
                if (_abPose["directCasters"] !== undefined) _sunShadow.drawDirect = Boolean(_abPose["directCasters"]);
            }
            if (_deferred != null)
            {
                if (_abPose["ao"] !== undefined) _deferred.aoEnabled = Boolean(_abPose["ao"]);
                if (_abPose["streetLight"] !== undefined) _deferred.streetLightEnabled = Boolean(_abPose["streetLight"]);
                if (_abPose["screenLight"] !== undefined) _deferred.screenLightEnabled = Boolean(_abPose["screenLight"]);
                if (_abPose["reflections"] !== undefined) _deferred.reflectionsEnabled = Boolean(_abPose["reflections"]);
                if (_abPose["ssr"] !== undefined) _deferred.ssrEnabled = Boolean(_abPose["ssr"]);
                if (_abPose["planarMirror"] !== undefined) { _planarMirrorForce = _abPose["planarMirror"] === true; _planarMirrorOff = _abPose["planarMirror"] === false; }
            }
            if (_abPose["dynamic"] === false)
            {
                if (_traffic != null && _traffic.root != null) _traffic.root.visible = false;
                if (_crowd != null && _crowd.root != null) _crowd.root.visible = false;
                if (_pview != null && _pview.group != null) _pview.group.visible = false;
            }
        }

        private function handleKeys():void
        {
            if (keys == null) return;
            var f8Down:Boolean = keys.isDown(Keyboard.F8);
            if (f8Down && !_deferredF8Down)
            {
                deferredEnabled = !deferredEnabled;
                logLine("[NycDeferred] deferredEnabled=" + deferredEnabled);
            }
            _deferredF8Down = f8Down;
            // Batch 25: the reference main.js key map (main.js:590-636).
            // 1-4 modes, 5-0 cameras, V cycle camera (Shift+V back), H hud,
            // N sound, B honk (batch 27), M map; ours on top: [ ] hour, P light
            // preset, L glow, G shadows, R reflection, T tone, S sound alias,
            // Shift+1..9 teleports.
            // Batch 26: while the full-screen map is open it owns the keyboard
            // (reference nyc-map.js search input): letters / digits / space /
            // backspace type into the search box, Escape or M closes it.
            if (_mapUI != null && _mapUI.isOpen)
            {
                if (keys.justPressed(Keyboard.ESCAPE)
                    || (keys.justPressed(Keyboard.M) && !_mapUI.hasQuery()))
                {
                    toggleFullMap();
                    return;
                }
                var ki:int;
                for (ki = 0; ki < 26; ki++)
                {
                    if (keys.justPressed(Keyboard.A + ki)) { _mapUI.keyChar(Keyboard.A + ki); break; }
                }
                for (ki = 0; ki < 10; ki++)
                {
                    if (keys.justPressed(Keyboard.NUMBER_0 + ki)) { _mapUI.keyChar(Keyboard.NUMBER_0 + ki); break; }
                }
                if (keys.justPressed(Keyboard.SPACE)) _mapUI.keyChar(Keyboard.SPACE);
                if (keys.justPressed(Keyboard.BACKSPACE)) _mapUI.keyChar(Keyboard.BACKSPACE);
                return;
            }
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
                toggleFullMap();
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
                toggleSound();
            }
            if (keys.justPressed(Keyboard.B))
            {
                if (_sound != null && _ctl != null)
                {
                    var he:PlayerEntity = _ctl.getActiveEntity();
                    _sound.honk(he.x, he.z, he.mode);
                    logLine("NycM36 honk (mode " + he.mode + ")");
                }
            }
            if (keys.justPressed(Keyboard.H))
            {
                toggleHud();
            }
        }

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
                if (self.pointerBlocked(e.stageX, e.stageY)) return;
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
                if (self.pointerBlocked(e.stageX, e.stageY)) return;
                self._cam.wheel(-e.delta);
            });
        }

        // Read the model, write the scene. Called every frame; the expensive
        // sub-steps (repainting the sky gradient, re-running the camera preset) are
        // guarded so that only an actual change pays for them.
        private function applyPanel():void
        {
            if (_panelView == null) return;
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
                            ? "on (" + Math.round(_sound.volume * 100) + "%) " + _sound.stats() : "off"));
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
            // Batch 26: the map modal uses the full stage, the HUD the viewport
            // left of the panel.
            if (_mapUI != null) _mapUI.setStageSize(w, h);
            if (_hudUI != null) _hudUI.setStageSize(w - NycPanelView.PANEL_W, h);
        }

        override protected function frameRateCap():Number
        {
            return 0;
        }

        // Batch 26: the reference HUD (NycHud brand panel) carries the fps readout;
        // the kit's Stats tile at the same corner would sit under it.
        override protected function showStats():Boolean
        {
            return false;
        }

        private static function round1(v:Number):Number
        {
            return Math.round(v * 10) / 10;
        }
    }
}