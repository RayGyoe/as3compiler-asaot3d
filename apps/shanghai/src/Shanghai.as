// Shanghai.as -- Shanghai "一江两岸 + 梧桐西核" cinematic city demo on asaot3d.
//
// P1 vertical slice (native shader channel required, no AGAL fallback):
//   * OSM real-scale city from assets/shanghai/city.bin (SHC1): Huangpu & Suzhou
//     Creek water at y=0 (exact planar-mirror plane), 49k+ extruded footprints with
//     3-source heights, 10k+ roads incl. bridges, 34k plane trees, 15k directed lanes.
//   * SkyRig day/night + painted dome, CityShadow sun shadow map, CityProbe
//     4-face glass reflection probe (ONE face per frame so D3D12 constant ring is
//     never exhausted), CityReflection planar mirror for river and wet asphalt.
//   * Three signature hooks in CityNative: Bund warm uplight + LED light show,
//     advection fog layer (height band), plum-rain wetness.
//   * Right-hand instanced traffic on the lane graph.
//
// Controls:
//   V (Shift+V)    cycle camera viewpoints forward / backward
//   Shift+0..9     jump to viewpoint 0..9
//   W A S D        move camera (arrows too); Space/E up, Q/C down
//   drag / wheel   orbit / zoom around current look target
//   P              cycle 5 Shanghai presets (晴好黄昏 / 灯秀夜景 / 平流雾 / 黄梅雨夜 / 正午)
//   L              Bund / city architectural uplight toggle
//   J              LED light-show toggle
//   F              advection fog layer toggle
//   R              planar reflection toggle (river & wet road)
//   G              sun shadow map toggle
//   T              tone-mapping operator cycle (ACES / AgX / Neutral / Cineon)
//   [ / ]          clock hour back / forward by 1 h
//   1..5           player modes (P3/P4 fill: person / car / bike / heli / boat)
package
{
    import flash.display.BitmapData;
    import flash.events.MouseEvent;
    import flash.events.KeyboardEvent;
    import flash.ui.Keyboard;

    import asaot.three.AGALRenderer;
    import asaot.three.NativeShaderRenderer;
    import asaot.three.RendererFactory;
    import asaot.three.app.Stage3DApp;
    import asaot.three.cameras.PerspectiveCamera;
    import asaot.three.geometries.SphereGeometry;
    import asaot.three.materials.MeshBasicMaterial;
    import asaot.three.materials.MeshStandardMaterial;
    import asaot.three.math.Color;
    import asaot.three.objects.Group;
    import asaot.three.objects.Mesh;
    import asaot.three.loaders.FileLoader;
    import asaot.three.scenes.Scene;
    import asaot.three.textures.Texture;

    import shcity.CityNative;
    import shcity.CityNativeSet;
    import shcity.CityProbe;
    import shcity.CityReflection;
    import shcity.CityShadow;
    import shcity.CityTextures;
    import shcity.ShCityBuilder;
    import shcity.ShData;
    import shcity.ShLandmarks;
    import shcity.ShTraffic;
    import shcity.ShWeatherFX;
    import shcity.LightPresets;
    import shcity.ShRenderPipeline;
    import shcity.ShDrones;
    import shcity.ShBoats;
    import shcity.ShAudio;
    import shcity.ShPlayer;
    import shcity.ShCrowd;
    import shcity.ShAirFleet;
    import shcity.ShRoadPaint;
    import shcity.ShMinimap;
    import shcity.ShHud;
    import shcity.ShCityMap;
    import shcity.ShPanelView;
    import asaot.ui.Dirty;
    import asaot.ui.Theme;
    import asaot.ui.ThemeTokens;
    import asaot.ui.UiApp;
    import shcity.SkyRig;

    public class Shanghai extends Stage3DApp
    {
        // 10 cinematic viewpoints: [posX, posY, posZ, targetX, targetY, targetZ, label]
        private static const VIEWS:Array = [
            [-358, 62, -150,  1020, 235, 50,  "外滩观景平台·陆家嘴天际线"],
            [155, 32, -120,   -420, 55, -60,    "陆家嘴滨江·隔江看万国建筑"],
            [1320, 360, 420,  -420, 50, -120,  "陆家嘴高空俯瞰外滩"],
            [-635, 28, -868,  -350, 22, -742, "北外滩·外白渡桥与苏州河口"],
            [-338, 26, 25,    -434, 52, -46,   "外滩观景平台·海关钟楼"],
            [-286, 23, 1096,  -245, 11, 1055, "豫园湖心亭·九曲桥"],
            [-900, 8, -395,   -520, 30, -395,  "南京路步行街"],
            [-4704, 42, 1550, -4704, 26, 1409, "静安寺金顶·南京西路"],
            [-5434, 16, 3592, -5362, 15, 3530, "武康大楼·淮海中路街口"],
            [660, 78, 3810,   1040, 36, 3400,  "南浦大桥·跨江斜拉桥"]
        ];
        private static const VIEW_COUNT:int = 10;

        private static const PRESET_NAMES:Array = ["晴好黄昏·外滩落日", "璀璨灯秀·陆家嘴之夜", "平流雾穿云·清晨云海", "黄梅雨夜·霓虹湿地", "正午蓝天·都市全景"];
        private static const TONE_MODES:Array = [4, 6, 7, 3]; // ACES, AgX, Neutral, Cineon

        private var _data:ShData = null;
        private var _city:ShCityBuilder = null;
        private var _landmarks:ShLandmarks = null;
        private var _cityFinished:Boolean = false;
        private var _sky:SkyRig = null;
        private var _dome:Mesh = null;
        private var _native:CityNativeSet = null;
        private var _shadow:CityShadow = null;
        private var _reflection:CityReflection = null;
        private var _probe:CityProbe = null;
        private var _pipe:ShRenderPipeline = null;
        private var _traffic:ShTraffic = null;
        private var _weatherFX:ShWeatherFX = null;
        private var _drones:ShDrones = null;
        private var _boats:ShBoats = null;
        private var _player:ShPlayer = null;
        private var _crowd:ShCrowd = null;
        private var _airFleet:ShAirFleet = null;
        private var _bootCam:Array = null;
        private var _minimap:ShMinimap = null;
        private var _hud:ShHud = null;
        private var _cityMap:ShCityMap = null;
        private var _camStyle:int = 0;
        private var _aerialOn:Boolean = false;
        private var _aerialAng:Number = 2.35;
        private var _flyOn:Boolean = false;
        private var _flyT:Number = 0, _flyDur:Number = 1.2;
        private var _flyFromX:Number = 0, _flyFromY:Number = 0, _flyFromZ:Number = 0;
        private var _flyFromLX:Number = 0, _flyFromLY:Number = 0, _flyFromLZ:Number = 0;
        private var _flyToX:Number = 0, _flyToY:Number = 0, _flyToZ:Number = 0;
        private var _flyToLX:Number = 0, _flyToLY:Number = 0, _flyToLZ:Number = 0;
        private var _locCheckT:Number = 0, _locName:String = "陆家嘴核心";
        private var _audio:ShAudio = new ShAudio();
        private var _ui:UiApp = null;
        private var _panelView:ShPanelView = null;
        private var _uiVisible:Boolean = true;
        private var _mapOn:Boolean = true;
        private var _playerMode:int = 0;
        private var _inFwd:Number = 0, _inRight:Number = 0, _inUp:Number = 0, _inBoost:Boolean = false;

        private var _shadowsOn:Boolean = true;
        private var _reflectionOn:Boolean = true;
        private var _uplightOn:Boolean = true;
        private var _lightShowOn:Boolean = false;
        private var _fogLayerOn:Boolean = false;
        private var _weatherPreset:int = 0;
        private var _toneIdx:int = 0;

        private var _clockHour:Number = 17.7;
        private var _windowGlow:Number = 0.5;
        private var _fogScale:Number = 1.0;

        // Camera orbit state (position _camera.position, look target _lookX/Y/Z)
        private var _lookX:Number = 880, _lookY:Number = 210, _lookZ:Number = 60;
        private var _viewIdx:int = 0;
        private var _dragging:Boolean = false;
        private var _dragX:Number = 0, _dragY:Number = 0;

        // Probe anchor tracking
        private var _probeX:Number = 1e9, _probeZ:Number = 1e9, _probeHour:Number = -999;
        private var _probeFace:int = 0, _probeDirty:Boolean = true;

        private var _elapsed:Number = 0;
        private var _frames:int = 0;
        private var _msAvg:Number = 16.7;

        public function Shanghai()
        {
            super();
        }

        override protected function createScene():void
        {
            _scene = new Scene();
            renderer.toneMapping = AGALRenderer.ACESFilmicToneMapping;
            renderer.toneMappingExposure = 1.25;

            var aspect:Number = (stage != null && stage.stageHeight > 0) ? stage.stageWidth / stage.stageHeight : 1.6;
            _camera = new PerspectiveCamera(55, aspect, 0.4, 20000);

            if (!RendererFactory.hasNativeChannel()) {
                throw new Error("Shanghai requires --features native-shader (no AGAL fallback)");
            }

            _sky = new SkyRig(_scene);
            _sky.sun.castShadow = false; // CityShadow renders its own R32F map
            _sky.setHour(_clockHour);
            buildSkyDome();
            _scene.background = new Color(_sky.skyHorizonHex);
            hudCallsMax = 120;
            hudTrisMax = 1200000;

            installMouseInput();

            logLine("Shanghai starting (native channel verified)...");
            var self:Shanghai = this;
            _data = new ShData();
            _data.load("app:/assets/shanghai/city.bin",
                function(d:ShData):void { self.onCityReady(d); },
                function(e:Object):void { self.logLine("Shanghai city.bin error: " + e); });
        }

        private function buildSkyDome():void
        {
            var geo:SphereGeometry = new SphereGeometry(14000, 24, 16);
            var material:MeshBasicMaterial = new MeshBasicMaterial();
            material.color.setHex(0xffffff);
            material.side = MeshBasicMaterial.BackSide;
            material.depthWrite = false;
            material.fog = false;
            var bmp:BitmapData = CityTextures.sky();
            var tex:Texture = new Texture(bmp);
            tex.wrapS = Texture.ClampToEdgeWrapping;
            tex.wrapT = Texture.ClampToEdgeWrapping;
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
            _dome = dome;
            _sky.attachDome(dome, tex, bmp);
        }

        private function onCityReady(d:ShData):void
        {
            _city = new ShCityBuilder();
            _scene.add(_city.build(d));

            var self:Shanghai = this;
            _landmarks = new ShLandmarks();
            _landmarks.load("app:/assets/shanghai/models.bin",
                function(lm:ShLandmarks):void { self.loadBootConfig(d); },
                function(e:Object):void {
                    self.logLine("Shanghai models.bin error (landmarks skipped): " + e);
                    self.loadBootConfig(d);
                });
        }

        // Optional text file assets/shanghai/boot.txt ("view,preset") written by
        // tools/run-dump.cjs for deterministic screenshot runs; absent in normal play.
        private function loadBootConfig(d:ShData):void
        {
            var viewIdx:int = 0, presetIdx:int = 1, uiFlag:int = 1, modeIdx:int = 0;
            var self:Shanghai = this;
            var fl:FileLoader = new FileLoader();
            fl.setResponseType("text");
            fl.load("app:/assets/shanghai/boot.txt", function(txt:Object):void {
                try {
                    var lines:Array = String(txt).split("\n");
                    var parts:Array = String(lines[0]).split(",");
                    if (parts.length >= 1) viewIdx = int(parts[0]);
                    if (parts.length >= 2) presetIdx = int(parts[1]);
                    if (parts.length >= 3) uiFlag = int(parts[2]);
                    if (parts.length >= 4) modeIdx = int(parts[3]);
                    if (parts.length >= 10) {
                        self._bootCam = [Number(parts[4]), Number(parts[5]), Number(parts[6]),
                                         Number(parts[7]), Number(parts[8]), Number(parts[9])];
                    }
                } catch (err:Error) {}
                self.finishCityInit(d, viewIdx, presetIdx, uiFlag, modeIdx);
            }, null, function(e:Object):void {
                self.finishCityInit(d, 0, 1, 1, 0);
            });
        }

        private function finishCityInit(d:ShData, viewIdx:int, presetIdx:int, uiFlag:int, modeIdx:int):void
        {
            if (_cityFinished) return;
            _cityFinished = true;
            var t0:Number = new Date().getTime();
            if (_landmarks != null && _landmarks.drawMeshes > 0) {
                _scene.add(_landmarks.root);
            }

            // Native mirror set for city + landmark + traffic materials (all native channel)
            _native = CityNative.install(_city.root);
            if (_landmarks != null && _landmarks.drawMeshes > 0) {
                CityNative.addTree(_native, _landmarks.root);
            }
            _native.toneMode = TONE_MODES[_toneIdx];
            _native.envMap = _sky.skyTexture;

            _traffic = new ShTraffic(d, 3000);
            _scene.add(_traffic.root);
            CityNative.addTree(_native, _traffic.root);
            _weatherFX = new ShWeatherFX();
            _scene.add(_weatherFX.root);
            CityNative.addTree(_native, _weatherFX.root);

            var nr:NativeShaderRenderer = renderer as NativeShaderRenderer;
            if (nr != null) {
                _shadow = new CityShadow(nr, _context);
                _reflection = new CityReflection(nr, _context);
                _probe = new CityProbe(nr, _context);
                if (_probe != null && _probe.ok) {
                    _native.probePx = _probe.facePx;
                    _native.probeNx = _probe.faceNx;
                    _native.probePz = _probe.facePz;
                    _native.probeNz = _probe.faceNz;
                }
            }

            _boats = new ShBoats(d);
            _scene.add(_boats.root);
            CityNative.addTree(_native, _boats.root);

            _drones = new ShDrones();
            _scene.add(_drones.root);
            CityNative.addTree(_native, _drones.root);

            _player = new ShPlayer(d, _boats);
            _scene.add(_player.root);
            CityNative.addTree(_native, _player.root);
            _crowd = new ShCrowd(d, _player);
            _scene.add(_crowd.root);
            CityNative.addTree(_native, _crowd.root);
            _airFleet = new ShAirFleet(d);
            _scene.add(_airFleet.root);
            CityNative.addTree(_native, _airFleet.root);
            var roadPaint:ShRoadPaint = new ShRoadPaint(d);
            _scene.add(roadPaint.root);
            CityNative.addTree(_native, roadPaint.root);

            applyViewpoint(viewIdx);
            applyWeatherPreset(presetIdx);
            _drones.setOn(_lightShowOn);

            // Interactive UI: asaotui Chinese panel + bottom-left radar minimap
            _uiVisible = (uiFlag != 0);
            if (nr != null && _reflection != null && _probe != null) {
                try {
                    _pipe = new ShRenderPipeline(nr, _context, _scene, _camera, _native, _sky, d);
                    _pipe.setHelpers(_reflection, _probe);
                    _pipe.csmEnabled = _shadowsOn;
                    
                    _ownsFrame = true;
                } catch (pipeErr:Error) {
                    _pipe = null;
                    _ownsFrame = false;
                    logLine("Shanghai HDR pipeline init failed: " + pipeErr.message + " " + pipeErr.getStackTrace());
                }
            }

            buildChineseUI(d);
            if (modeIdx > 0) setPlayerMode(modeIdx);
            if (_bootCam != null) {
                setPlayerMode(0);
                _camera.position.set(_bootCam[0], _bootCam[1], _bootCam[2]);
                _lookX = _bootCam[3]; _lookY = _bootCam[4]; _lookZ = _bootCam[5];
                _camera.lookAt(_lookX, _lookY, _lookZ);
                _probeDirty = true;
            }

            var buildMs:Number = new Date().getTime() - t0;
            logLine("Shanghai city ready: buildings=" + d.nB + " roads=" + d.nR +
                    " landmarksDraws=" + (_landmarks != null ? _landmarks.drawMeshes : 0) +
                    " landmarkTris=" + (_landmarks != null ? _landmarks.totalTris : 0) +
                    " lmLoadMs=" + (_landmarks != null ? _landmarks.loadMs : -1) +
                    " drawMeshes=" + _city.drawMeshes + " nativeMaterials=" + _native.count +
                    " parseMs=" + d.loadMs + " postBuildMs=" + buildMs);
            trace("[Shanghai] READY buildings=" + d.nB + " materials=" + _native.count);
        }

        private function applyViewpoint(idx:int, animate:Boolean = false):void
        {
            _aerialOn = false;
            if (_playerMode != 0) setPlayerMode(0);
            _viewIdx = ((idx % VIEW_COUNT) + VIEW_COUNT) % VIEW_COUNT;
            var v:Array = VIEWS[_viewIdx];
            if (animate) {
                startFlyTo(Number(v[0]), Number(v[1]), Number(v[2]), Number(v[3]), Number(v[4]), Number(v[5]), 1.2);
                if (_hud != null) _hud.showToast(String(v[6]));
            } else {
                _flyOn = false;
                _camera.position.set(v[0], v[1], v[2]);
                _lookX = v[3]; _lookY = v[4]; _lookZ = v[5];
                _camera.lookAt(_lookX, _lookY, _lookZ);
            }
            if (_dome != null) _dome.position.set(v[0], 0, v[2]);
            _probeDirty = true;
            syncPanelModel();
            logLine("Shanghai view " + _viewIdx + ": " + v[6]);
            trace("[Shanghai] view " + _viewIdx + " " + v[6]);
        }

        // 5 signature presets (P cycles; weather & lighting work together).
        private function applyWeatherPreset(idx:int):void
        {
            _weatherPreset = ((idx % 5) + 5) % 5;
            _sky.presetMode = false;
            _sky.fogOn = true;
            if (_weatherPreset == 0) {
                // 晴好黄昏
                _clockHour = 18.4; _fogScale = 0.95; _windowGlow = 0.7;
                _sky.setHour(_clockHour);
                _sky.applyLightState(LightPresets.presetState(0, {}));
                _sky.setFog(true, _fogScale);
                _uplightOn = true; _lightShowOn = false; _fogLayerOn = false;
                _native.uplightOn = 1.0; _native.lightShow = 0.0;
                _native.fogLayerOn = false; _native.rain = 0;
                _native.reflectStrength = 0.55;
            } else if (_weatherPreset == 1) {
                // 璀璨灯秀夜景
                _clockHour = 20.4; _fogScale = 0.9; _windowGlow = 1.0;
                _sky.setHour(_clockHour); _sky.setFog(true, _fogScale);
                _uplightOn = true; _lightShowOn = true; _fogLayerOn = false;
                _native.uplightOn = 1.35; _native.lightShow = 1.0;
                _native.fogLayerOn = false; _native.rain = 0;
                _native.reflectStrength = 0.70;
            } else if (_weatherPreset == 2) {
                // 平流雾穿云清晨
                _clockHour = 6.65; _fogScale = 0.75; _windowGlow = 0.55;
                _sky.setHour(_clockHour); _sky.setFog(true, _fogScale);
                _uplightOn = true; _lightShowOn = false; _fogLayerOn = true;
                _native.uplightOn = 0.45; _native.lightShow = 0.0;
                _native.fogLayerOn = true;
                _native.fogLayerBase = 74; _native.fogLayerTop = 212;
                _native.fogLayerDensity = 1.35;
                _native.fogLayerColor = [0.90, 0.93, 0.97];
                _native.rain = 0; _native.reflectStrength = 0.42;
            } else if (_weatherPreset == 3) {
                // 黄梅雨夜
                _clockHour = 21.15; _fogScale = 1.05; _windowGlow = 1.0;
                _sky.setHour(_clockHour); _sky.setFog(true, _fogScale);
                _uplightOn = true; _lightShowOn = false; _fogLayerOn = true;
                _native.uplightOn = 1.2; _native.lightShow = 0.0;
                _native.fogLayerOn = true;
                _native.fogLayerBase = 0; _native.fogLayerTop = 32;
                _native.fogLayerDensity = 0.18;
                _native.fogLayerColor = [0.22, 0.28, 0.38];
                _native.rain = 1.0; _native.reflectStrength = 0.95;
            } else {
                // 正午晴空
                _clockHour = 12.2; _fogScale = 0.85; _windowGlow = 0.0;
                _sky.setHour(_clockHour); _sky.setFog(true, _fogScale);
                _uplightOn = false; _lightShowOn = false; _fogLayerOn = false;
                _native.uplightOn = 0.0; _native.lightShow = 0.0;
                _native.fogLayerOn = false; _native.rain = 0;
                _native.reflectStrength = 0.40;
            }
            if (_city != null) {
                _city.applyNightGlow(_windowGlow, _sky.nightFactor, _native.lightShow);
                _city.applyWetness(_native.rain);
            }
            if (_landmarks != null) _landmarks.applyNightGlow(_windowGlow, _sky.nightFactor, _native.lightShow);
            if (_drones != null) _drones.setOn(_lightShowOn);
            _probeDirty = true;
            syncPanelModel();
            logLine("Shanghai preset " + _weatherPreset + ": " + PRESET_NAMES[_weatherPreset] +
                    " hour=" + _clockHour.toFixed(2));
            if (_hud != null) _hud.showToast("招牌预设：" + PRESET_NAMES[_weatherPreset]);
            trace("[Shanghai] preset " + _weatherPreset + " " + PRESET_NAMES[_weatherPreset]);
        }

        private function applyHourOffset(delta:Number):void
        {
            _clockHour = (_clockHour + delta + 24) % 24;
            _sky.presetMode = false;
            _sky.setHour(_clockHour);
            _sky.setFog(true, _fogScale);
            if (_city != null) _city.applyNightGlow(_windowGlow, _sky.nightFactor, _native.lightShow);
            if (_landmarks != null) _landmarks.applyNightGlow(_windowGlow, _sky.nightFactor, _native.lightShow);
            _probeDirty = true;
            syncPanelModel();
            logLine("Shanghai hour -> " + _clockHour.toFixed(2));
        }

        private function handleKeys():void
        {
            if (keys == null) return;
            if (_cityMap != null && _cityMap.isOpen) {
                if (keys.justPressed(Keyboard.ESCAPE) || keys.justPressed(Keyboard.TAB)) _cityMap.close();
                _inFwd = 0; _inRight = 0; _inUp = 0; _inBoost = false;
                return;
            }
            if (keys.justPressed(Keyboard.TAB) && _cityMap != null) { openCityMap(); return; }
            var shift:Boolean = keys.isDown(Keyboard.SHIFT);
            if (keys.justPressed(Keyboard.V)) applyViewpoint(_viewIdx + (shift ? -1 : 1), true);

            if (shift) {
                for (var k:int = 0; k < 10; k++) {
                    if (keys.justPressed(Keyboard.NUMBER_0 + k)) applyViewpoint(k, true);
                }
            } else {
                if (keys.justPressed(Keyboard.NUMBER_0)) setPlayerMode(0);
                for (var m:int = 1; m <= 5; m++) {
                    if (keys.justPressed(Keyboard.NUMBER_0 + m)) setPlayerMode(m);
                }
            }

            if (keys.justPressed(Keyboard.P)) applyWeatherPreset(_weatherPreset + 1);
            if (keys.justPressed(Keyboard.L)) {
                _uplightOn = !_uplightOn;
                _native.uplightOn = _uplightOn ? 1.2 : 0.0;
                syncPanelModel();
                logLine("Shanghai uplight " + (_uplightOn ? "on" : "off"));
            }
            if (keys.justPressed(Keyboard.J)) {
                _lightShowOn = !_lightShowOn;
                _native.lightShow = _lightShowOn ? 1.0 : 0.0;
                if (_drones != null) _drones.setOn(_lightShowOn);
                if (_city != null) _city.applyNightGlow(_windowGlow, _sky.nightFactor, _native.lightShow);
                if (_landmarks != null) _landmarks.applyNightGlow(_windowGlow, _sky.nightFactor, _native.lightShow);
                syncPanelModel();
                logLine("Shanghai LED show & drones " + (_lightShowOn ? "on" : "off"));
            }
            if (keys.justPressed(Keyboard.K)) {
                if (_drones != null) {
                    _drones.setOn(!_drones.isOn);
                    syncPanelModel();
                    logLine("Shanghai drones only " + (_drones.isOn ? "on" : "off"));
                }
            }
            if (keys.justPressed(Keyboard.B)) {
                triggerHorn();
            }
            if (keys.justPressed(Keyboard.N)) {
                _audio.setOn(!_audio.on);
                syncPanelModel();
                logLine("Shanghai audio " + (_audio.on ? "on" : "off"));
            }
            if (keys.justPressed(Keyboard.M)) {
                _mapOn = !_mapOn;
                if (_minimap != null) _minimap.setVisible(_mapOn);
                syncPanelModel();
            }
            if (keys.justPressed(Keyboard.H)) {
                _uiVisible = !_uiVisible;
                syncPanelModel();
            }
            if (keys.justPressed(Keyboard.F)) {
                _fogLayerOn = !_fogLayerOn;
                _native.fogLayerOn = _fogLayerOn;
                if (_fogLayerOn) {
                    _native.fogLayerBase = 40; _native.fogLayerTop = 200;
                    _native.fogLayerDensity = 0.7; _native.fogLayerColor = [0.8, 0.85, 0.9];
                }
                syncPanelModel();
            }
            if (keys.justPressed(Keyboard.R)) {
                _reflectionOn = !_reflectionOn;
                syncPanelModel();
            }
            if (keys.justPressed(Keyboard.O)) toggleGtao();
                if (keys.justPressed(Keyboard.G)) {
                _shadowsOn = !_shadowsOn;
                if (_pipe != null) _pipe.csmEnabled = _shadowsOn;
                syncPanelModel();
            }
            if (keys.justPressed(Keyboard.F8)) toggleHdrPost();
            if (keys.justPressed(Keyboard.T)) {
                if (_pipe != null && _pipe.postEnabled && _pipe.post != null) {
                    _pipe.post.postMode = (_pipe.post.postMode + 1) % 3;
                    logLine("Shanghai post grade style " + _pipe.post.postMode);
                } else {
                    _toneIdx = (_toneIdx + 1) % TONE_MODES.length;
                    _native.toneMode = TONE_MODES[_toneIdx];
                }
                syncPanelModel();
            }
            if (keys.justPressed(Keyboard.Z)) toggleCamStyle();
            if (keys.justPressed(Keyboard.U)) toggleAerial();
            if (keys.justPressed(Keyboard.F9) && _hud != null) { _hud.setVisible(!_hud.isVisible); logLine("Shanghai HUD " + (_hud.isVisible ? "on" : "off")); }
            if (keys.justPressed(Keyboard.LEFTBRACKET)) applyHourOffset(-1);
            if (keys.justPressed(Keyboard.RIGHTBRACKET)) applyHourOffset(1);

            // Continuous inputs: free camera WASD only in mode 0; otherwise routed to player
            _inFwd = 0; _inRight = 0; _inUp = 0; _inBoost = shift;
            if (keys.isDown(Keyboard.W) || keys.isDown(Keyboard.UP)) _inFwd += 1;
            if (keys.isDown(Keyboard.S) || keys.isDown(Keyboard.DOWN)) _inFwd -= 1;
            if (keys.isDown(Keyboard.D) || keys.isDown(Keyboard.RIGHT)) _inRight += 1;
            if (keys.isDown(Keyboard.A) || keys.isDown(Keyboard.LEFT)) _inRight -= 1;
            if (keys.isDown(Keyboard.SPACE) || keys.isDown(Keyboard.E)) _inUp += 1;
            if (keys.isDown(Keyboard.Q) || keys.isDown(Keyboard.C)) _inUp -= 1;

            if (_inFwd != 0 || _inRight != 0 || _inUp != 0) { _aerialOn = false; _flyOn = false; }
            if (_playerMode == 0) {
                var dtMove:Number = 1.0 / 60.0;
                var ox:Number = _camera.position.x - _lookX;
                var oy:Number = _camera.position.y - _lookY;
                var oz:Number = _camera.position.z - _lookZ;
                var dist:Number = Math.sqrt(ox * ox + oy * oy + oz * oz);
                var speed:Number = Math.max(14, Math.min(420, dist * 0.35)) * dtMove * 60 * (shift ? 2.4 : 1.0);
                var fx:Number = _lookX - _camera.position.x, fz:Number = _lookZ - _camera.position.z;
                var fl:Number = Math.sqrt(fx * fx + fz * fz);
                if (fl > 1e-4) { fx /= fl; fz /= fl; } else { fx = 0; fz = -1; }
                var rx:Number = -fz, rz:Number = fx;
                var mx:Number = 0, mz:Number = 0, my:Number = 0;
                if (_inFwd != 0) { mx += fx * _inFwd; mz += fz * _inFwd; }
                if (_inRight != 0) { mx += rx * _inRight; mz += rz * _inRight; }
                my = _inUp;
                if (mx != 0 || mz != 0 || my != 0) {
                    var ml:Number = Math.sqrt(mx * mx + mz * mz);
                    if (ml > 1) { mx /= ml; mz /= ml; }
                    var moveSp:Number = speed * 0.016;
                    _camera.position.x += mx * moveSp; _camera.position.z += mz * moveSp;
                    _camera.position.y = Math.max(1.6, _camera.position.y + my * moveSp * 0.7);
                    _lookX += mx * moveSp; _lookZ += mz * moveSp; _lookY += my * moveSp * 0.7;
                    if (_lookY < 1) _lookY = 1;
                }
                _camera.lookAt(_lookX, _lookY, _lookZ);
            }
        }

        override protected function updateFrame(ms:Number):void
        {
            var dt:Number = ms * 0.001;
            if (dt <= 0 || dt > 0.25) dt = 1.0 / 60.0;
            _elapsed += dt;
            _msAvg = _msAvg * 0.92 + ms * 0.08;
            _frames++;

            handleKeys();

            if (_player != null && _playerMode > 0) {
                var camDx:Number = _lookX - _camera.position.x, camDz:Number = _lookZ - _camera.position.z;
                // In mode 5 use chase view direction for nothing; modes 1..4 forward input relative to camera yaw
                var relFwd:Number = _inFwd, relRight:Number = _inRight;
                _player.updateAvatar(dt, relFwd, relRight, _inUp, _inBoost, Math.atan2(camDx, camDz));
            }
            if (_boats != null) {
                _boats.update(dt, _sky.nightFactor, _playerMode == 5, _inFwd, _inRight);
            }
            if (_player != null && _playerMode > 0) {
                _player.applyCamera(_camera, dt, _sky.nightFactor);
            }
            if (_aerialOn) {
                updateAerial(dt);
            } else if (_flyOn) {
                updateFly(dt);
            } else if (_playerMode > 0 && _player != null) {
                applyCamStyle(dt);
            } else {
                restoreFreeFov(dt);
            }
            if (_drones != null) {
                _drones.update(dt, _sky.nightFactor, _camera.position.x, _camera.position.y, _camera.position.z);
            }
            if (_crowd != null && _player != null) {
                _crowd.update(dt, _sky.nightFactor, _native != null ? _native.rain : 0,
                              _camera.position.x, _camera.position.z,
                              _playerMode == 1, _player.x, _player.y, _player.z,
                              _player.yaw, _player.walkPhase, _player.speed);
            }
            if (_airFleet != null) _airFleet.update(dt, _sky.nightFactor);
            if (_audio != null && _native != null) {
                _audio.update(_native.rain);
            }
            if (_minimap != null && _player != null) {
                _minimap.update(_camera.position.x, _camera.position.z,
                                _playerMode > 0 ? _camera.position.x + (_player != null ? Math.sin(_player.yaw) * 50 : 0) : _lookX,
                                _playerMode > 0 ? _camera.position.z + (_player != null ? Math.cos(_player.yaw) * 50 : 0) : _lookZ,
                                _player.x, _player.z, _playerMode, _drones != null && _drones.isOn,
                                _drones != null ? _drones.centerX : 0, _drones != null ? _drones.centerZ : 0);
            }

            _updateExperienceUi(dt);

            if (_dome != null) {
                _dome.position.x = _camera.position.x;
                _dome.position.z = _camera.position.z;
            }

            if (_city != null) {
                var dx:Number = _lookX - _camera.position.x;
                var dz:Number = _lookZ - _camera.position.z;
                _city.updateCulling(_camera.position.x, _camera.position.z, dx, dz);
                var dCam:Number = Math.sqrt(dx * dx + dz * dz);
                _sky.setFocus(_lookX, _lookZ, Math.max(400, Math.min(1500, dCam * 1.8)));
            }

            if (_weatherFX != null) {
                _weatherFX.update(_elapsed, _camera.position, _native != null ? _native.rain : 0);
            }
            if (_traffic != null) {
                _traffic.setFocus(_camera.position.x, _camera.position.z);
                var poOn:Boolean = _player != null && (_playerMode == 2 || _playerMode == 3);
                if (poOn) _traffic.setPlayerObstacle(true, _player.x, _player.z, _player.yaw, _player.speed, _playerMode == 3);
                else _traffic.setPlayerObstacle(false, 0, 0, 0, 0, false);
                _traffic.update(dt, _sky.nightFactor);
            }

            if (_native != null) {
                _native.time = _elapsed;
                _native.envMap = _sky.skyTexture;
                if (_shadow != null && (_pipe == null || !_pipe.postEnabled)) {
                    _shadow.render(_scene, _sky.sun, _shadowsOn);
                    _native.shadowMap = _shadow.map;
                    _native.shadowMatrix = _shadow.matrix;
                    _native.shadowOn = _shadowsOn && _shadow.map != null;
                    _native.shadowBias = _sky.sun.shadow.bias;
                    _native.shadowNormalBias = _sky.sun.shadow.normalBias;
                    _native.shadowIntensity = _sky.sun.shadow.intensity;
                    _native.shadowTexel = _shadow.texel;
                }
                if (_probe != null && _probe.ok && (_pipe == null || !_pipe.postEnabled)) {
                    // Refresh probe when camera anchor moved far, weather changed, or on startup;
                    // ONE face per frame (and only on even frames) to protect D3D12 constant ring.
                    if (Math.abs(_camera.position.x - _probeX) > 90 || Math.abs(_camera.position.z - _probeZ) > 90
                        || Math.abs(_clockHour - _probeHour) > 0.4) {
                        _probeDirty = true;
                    }
                    if (_probeDirty && (_frames % 2) == 0) {
                        _probeX = _camera.position.x; _probeZ = _camera.position.z;
                        _probeHour = _clockHour;
                        _probe.renderFace(_scene, _native, _probeX, 10.0, _probeZ, _probeFace);
                        _probeFace++;
                        if (_probeFace >= CityProbe.COUNT) {
                            _probeFace = 0;
                            _probeDirty = false;
                        }
                    }
                }
                if (_pipe == null || !_pipe.postEnabled) {
                    _native.sync(_sky, renderer.toneMappingExposure);
                    if (_reflection != null) {
                        _reflection.render(_scene, _camera, _native, _reflectionOn,
                                           stage.stageWidth, stage.stageHeight);
                    }
                } else {
                    _native.time = _elapsed;
                    _native.envMap = _sky.skyTexture;
                    _pipe.renderFrame(dt, _frames, _weatherPreset, _clockHour,
                                      stage.stageWidth, stage.stageHeight,
                                      _reflectionOn, true);
                }
            }

            if (_frames === 30 || _frames === 120 || _frames % 300 === 0) {
                trace("[Shanghai] frame=" + _frames + " msAvg=" + _msAvg.toFixed(2) +
                      " fps~" + (1000 / (_msAvg > 1 ? _msAvg : 16.7)).toFixed(1) +
                      " cars=" + (_traffic != null ? _traffic.activeCars : 0) +
                      " buses=" + (_traffic != null ? _traffic.activeBuses : 0) +
                      " peds=" + (_crowd != null ? _crowd.activeDrawn : 0) + " redCross=" + (_traffic != null ? _traffic.redCrossTotal : 0) + " minGap=" + (_traffic != null ? _traffic.minGapReport : 99).toFixed(1) + " sRedStop=" + (_traffic != null ? _traffic.stoppedRedNow : 0) +
                      " dc=" + frameDrawCalls() + " tris=" + frameTriangles());
            }
        }

        private function startFlyTo(tx:Number, ty:Number, tz:Number, lx:Number, ly:Number, lz:Number, dur:Number):void
        {
            _flyFromX = _camera.position.x; _flyFromY = _camera.position.y; _flyFromZ = _camera.position.z;
            _flyFromLX = _lookX; _flyFromLY = _lookY; _flyFromLZ = _lookZ;
            _flyToX = tx; _flyToY = ty; _flyToZ = tz;
            _flyToLX = lx; _flyToLY = ly; _flyToLZ = lz;
            _flyT = 0; _flyDur = dur; _flyOn = true; _aerialOn = false;
        }

        private function updateFly(dt:Number):void
        {
            _flyT += dt;
            var u:Number = Math.min(1, _flyT / (_flyDur > 0.05 ? _flyDur : 0.05));
            var e:Number = u * u * (3 - 2 * u);
            _camera.position.set(_flyFromX + (_flyToX - _flyFromX) * e,
                _flyFromY + (_flyToY - _flyFromY) * e, _flyFromZ + (_flyToZ - _flyFromZ) * e);
            _lookX = _flyFromLX + (_flyToLX - _flyFromLX) * e;
            _lookY = _flyFromLY + (_flyToLY - _flyFromLY) * e;
            _lookZ = _flyFromLZ + (_flyToLZ - _flyFromLZ) * e;
            _camera.lookAt(_lookX, _lookY, _lookZ);
            if (u >= 1) { _flyOn = false; _probeDirty = true; }
        }

        private function updateAerial(dt:Number):void
        {
            _aerialAng += dt * 0.075;
            var r:Number = 980 + Math.sin(_aerialAng * 2) * 90;
            var tx:Number = 80 + Math.cos(_aerialAng) * r;
            var tz:Number = 90 + Math.sin(_aerialAng) * r * 1.12;
            var ty:Number = 210 + Math.sin(_aerialAng * 3) * 35;
            var k:Number = Math.min(1, dt * 2.0);
            _camera.position.x += (tx - _camera.position.x) * k;
            _camera.position.y += (ty - _camera.position.y) * k;
            _camera.position.z += (tz - _camera.position.z) * k;
            _lookX = 560; _lookY = 150; _lookZ = 80;
            _camera.lookAt(_lookX, _lookY, _lookZ);
            restoreFreeFov(dt);
        }

        private function toggleAerial():void
        {
            if (_aerialOn) {
                _aerialOn = false;
            } else {
                if (_playerMode != 0) setPlayerMode(0);
                _flyOn = false;
                _camStyle = 0;
                _aerialAng = Math.atan2(_camera.position.z - 90, _camera.position.x - 80);
                _aerialOn = true;
            }
            if (_hud != null) _hud.showToast(_aerialOn ? "黄浦江航拍巡航开启" : "航拍巡航结束");
            logLine("Shanghai aerial director " + (_aerialOn ? "on" : "off"));
        }

        private function toggleCamStyle():void
        {
            _camStyle = (_camStyle + 1) % 3;
            _flyOn = false;
            _aerialOn = false;
            if (_camStyle != 0 && _playerMode == 0) setPlayerMode(2);
            var names:Array = ["镜头：标准跟随", "镜头：第一人称 POV", "镜头：低角度动感"];
            if (_hud != null) _hud.showToast(String(names[_camStyle]));
            logLine("Shanghai camera style " + _camStyle);
        }

        private function applyCamStyle(dt:Number):void
        {
            if (_player == null) return;
            var sp:Number = Math.abs(_player.speed);
            var targetFov:Number = 55 + Math.min(16, sp * 0.25);
            if (_camStyle == 1 && _playerMode != 5) {
                targetFov = 66 + Math.min(14, sp * 0.22);
                var fx:Number = Math.sin(_player.yaw);
                var fz:Number = Math.cos(_player.yaw);
                var eyeH:Number = 1.35, eyeOff:Number = 0.5;
                if (_playerMode == 1) { eyeH = 1.75; eyeOff = 0.05; }
                else if (_playerMode == 2) { eyeH = 1.65; eyeOff = 0.85; }
                else if (_playerMode == 3) { eyeH = 1.5; eyeOff = 0.25; }
                else if (_playerMode == 4) { eyeH = 1.2; eyeOff = 0.2; }
                var ex:Number = _player.x + fx * eyeOff;
                var ey:Number = _player.y + eyeH;
                var ez:Number = _player.z + fz * eyeOff;
                _camera.position.set(ex, ey, ez);
                _lookX = ex + fx * 100; _lookY = ey; _lookZ = ez + fz * 100;
                _camera.lookAt(_lookX, _lookY, _lookZ);
            } else if (_camStyle == 2) {
                targetFov = 60 + Math.min(18, sp * 0.3);
                _camera.position.y = Math.max(1.5, _camera.position.y - 1.3);
                _camera.lookAt(_lookX, _lookY, _lookZ);
            }
            var pc:PerspectiveCamera = _camera as PerspectiveCamera;
            if (pc != null && Math.abs(pc.fov - targetFov) > 0.05) {
                pc.fov += (targetFov - pc.fov) * Math.min(1, dt * 6);
                pc.updateProjectionMatrix();
            }
        }

        private function restoreFreeFov(dt:Number):void
        {
            var pc:PerspectiveCamera = _camera as PerspectiveCamera;
            if (pc != null && Math.abs(pc.fov - 55) > 0.05) {
                pc.fov += (55 - pc.fov) * Math.min(1, dt * 6);
                pc.updateProjectionMatrix();
            }
        }

        private function toggleGtao():void
        {
            if (_pipe == null) return;
            _pipe.aoEnabled = !_pipe.aoEnabled;
            logLine("Shanghai GTAO: " + (_pipe.aoEnabled ? "on" : "off"));
            if (_hud != null) _hud.showToast(_pipe.aoEnabled ? "环境光遮蔽 GTAO：开启" : "环境光遮蔽 GTAO：关闭");
        }

        private function toggleHdrPost():void
        {
            if (_pipe == null) return;
            _pipe.applyHdrMode(!_pipe.postEnabled);
            logLine("Shanghai HDR post " + (_pipe.postEnabled ? "on" : "off"));
            if (_hud != null) _hud.showToast(_pipe.postEnabled ? "电影 HDR 后处理：开启" : "电影 HDR 后处理：关闭");
        }

        private function openCityMap():void
        {
            if (_cityMap == null) return;
            _dragging = false;
            _aerialOn = false;
            _flyOn = false;
            _cityMap.layout(stage.stageWidth, stage.stageHeight);
            _cityMap.open(_camera.position.x, _camera.position.z, _lookX, _lookZ, stage);
            _cityMap.update(_camera.position.x, _camera.position.z, _lookX, _lookZ, _player != null ? _player.x : 0, _player != null ? _player.z : 0, _playerMode);
            logLine("Shanghai city map open");
        }

        private function buildExperienceUi():void
        {
            if (stage == null || _hud != null) return;
            var self:Shanghai = this;
            _hud = new ShHud(
                function ():void { self.toggleCamStyle(); },
                function ():void { self.toggleAerial(); },
                function ():void {
                    if (self._cityMap != null && self._cityMap.isOpen) self._cityMap.close();
                    else self.openCityMap();
                },
                function ():void { self.toggleGtao(); },
                function ():void { self.toggleHdrPost(); }
            );
            _cityMap = new ShCityMap(_data, function (wx:Number, wz:Number, label:String):void {
                if (self._playerMode != 0) self.setPlayerMode(0);
                var dx:Number = wx - self._camera.position.x, dz:Number = wz - self._camera.position.z;
                var dist:Number = Math.sqrt(dx * dx + dz * dz);
                var dur:Number = Math.max(1.1, Math.min(2.6, 0.9 + dist / 3200));
                self.startFlyTo(wx - 150, 150, wz - 210, wx, 20, wz, dur);
                self._probeDirty = true;
                if (self._hud != null && label != "") self._hud.showToast("传送到：" + label);
            }, function ():void {
                self.logLine("Shanghai city map closed");
            });
            stage.addChild(_hud.container);
            stage.addChild(_cityMap.container);
        }

        private function _updateExperienceUi(dt:Number):void
        {
            if (_hud == null) return;
            _hud.setPanelState(_uiVisible, _mapOn && _uiVisible);
            _hud.setPillActive(0, _camStyle != 0);
            _hud.setPillActive(1, _aerialOn);
            if (_cityMap != null) _hud.setPillActive(2, _cityMap.isOpen);
            if (_pipe != null) {
                _hud.setPillActive(3, _pipe.aoEnabled);
                _hud.setPillActive(4, _pipe.postEnabled);
            }
            _locCheckT += dt;
            if (_locCheckT >= 0.5) {
                _locCheckT = 0;
                var best:Number = 1e20;
                var bestIdx:int = 0;
                for (var i:int = 0; i < VIEWS.length; i++) {
                    var vv:Array = VIEWS[i];
                    var dx:Number = Number(vv[0]) - _camera.position.x;
                    var dz:Number = Number(vv[2]) - _camera.position.z;
                    var d2:Number = dx * dx + dz * dz;
                    if (d2 < best) { best = d2; bestIdx = i; }
                }
                _locName = "附近：" + String(VIEWS[bestIdx][6]);
            }
            var altY:Number = (_player != null && _playerMode > 0) ? _player.y : _camera.position.y;
            _hud.update(dt, _msAvg, _playerMode, (_player != null && _playerMode > 0) ? _player.speed : 0, altY, altY, _locName);
            if (_cityMap != null && _cityMap.isOpen) {
                _cityMap.update(_camera.position.x, _camera.position.z, _lookX, _lookZ,
                    _player != null ? _player.x : 0, _player != null ? _player.z : 0, _playerMode);
            }
        }

        private function setPlayerMode(m:int):void
        {
            m = ((m % 6) + 6) % 6;
            var prev:int = _playerMode;
            _playerMode = m;
            if (_player != null) _player.setMode(m);
            _camOrbitYaw = 0;
            _aerialOn = false; _flyOn = false;
            if (m == 0) _camStyle = 0;
            if (m == 0 && prev != 0) {
                applyViewpoint(_viewIdx);
            }
            syncPanelModel();
            logLine("Shanghai player mode " + _playerMode);
        }

        private function triggerHorn():void
        {
            if (_audio != null && !_audio.on) _audio.setOn(true);
            var dist:Number = 300;
            if (_boats != null) {
                dist = _boats.triggerHornOnNearest(_camera.position.x, _camera.position.z);
            }
            if (_audio != null) _audio.playShipHorn(dist);
            syncPanelModel();
            logLine("Shanghai ship horn nearestDist=" + dist.toFixed(0) + " audioOn=" + (_audio != null && _audio.on));
        }

        private function buildChineseUI(d:ShData):void
        {
            var self:Shanghai = this;
            Theme.setTheme(ThemeTokens.dark());
            var actions:Object = {
                onPreset: function (idx:int):void { self.applyWeatherPreset(idx); },
                onView: function (idx:int):void { self.applyViewpoint(idx); },
                onMode: function (m:int):void { self.setPlayerMode(m); },
                onHour: function (h:Number):void {
                    _clockHour = ((h % 24) + 24) % 24;
                    _sky.presetMode = false;
                    _sky.setHour(_clockHour);
                    _sky.setFog(true, _fogScale);
                    if (_city != null) _city.applyNightGlow(_windowGlow, _sky.nightFactor, _native.lightShow);
                    if (_landmarks != null) _landmarks.applyNightGlow(_windowGlow, _sky.nightFactor, _native.lightShow);
                    syncPanelModel();
                },
                onHorn: function ():void { self.triggerHorn(); },
                onToggle: function (key:String):void {
                    if (key == "uplight") {
                        _uplightOn = !_uplightOn;
                        _native.uplightOn = _uplightOn ? 1.2 : 0.0;
                    } else if (key == "lightShow") {
                        _lightShowOn = !_lightShowOn;
                        _native.lightShow = _lightShowOn ? 1.0 : 0.0;
                        if (_drones != null) _drones.setOn(_lightShowOn);
                        if (_city != null) _city.applyNightGlow(_windowGlow, _sky.nightFactor, _native.lightShow);
                        if (_landmarks != null) _landmarks.applyNightGlow(_windowGlow, _sky.nightFactor, _native.lightShow);
                    } else if (key == "drones") {
                        if (_drones != null) _drones.setOn(!_drones.isOn);
                    } else if (key == "fog") {
                        _fogLayerOn = !_fogLayerOn;
                        _native.fogLayerOn = _fogLayerOn;
                    } else if (key == "reflect") {
                        _reflectionOn = !_reflectionOn;
                    } else if (key == "shadow") {
                        _shadowsOn = !_shadowsOn;
                    } else if (key == "sound") {
                        _audio.setOn(!_audio.on);
                    } else if (key == "map") {
                        _mapOn = !_mapOn;
                        if (_minimap != null) _minimap.setVisible(_mapOn);
                    }
                    self.syncPanelModel();
                }
            };
            _panelView = new ShPanelView(actions, function (dd:int):void {
                if (self._ui != null) self._ui.invalidate(dd);
            });
            _panelView.setStageSize(stage.stageWidth, stage.stageHeight);
            _ui = new UiApp(_panelView);
            _ui.mount(stage);
            _ui.attachRoot();
            _ui.invalidate(Dirty.ALL);
            _ui.reflow();

            _minimap = new ShMinimap(d, _boats, function (wx:Number, wz:Number):void {
                if (self._playerMode != 0) self.setPlayerMode(0);
                self.startFlyTo(wx - 180, Math.max(120, _camera.position.y), wz - 220, wx, 15, wz, 1.15);
                self._probeDirty = true;
            });
            _minimap.setVisible(_mapOn && _uiVisible);
            _minimap.layout(stage.stageWidth, stage.stageHeight);
            stage.addChild(_minimap.container);
            _minimap.installClick(stage);
            buildExperienceUi();
            syncPanelModel();
        }

        private function syncPanelModel():void
        {
            if (_minimap != null) _minimap.setVisible(_mapOn && _uiVisible);
            if (_panelView == null) return;
            _panelView.panelVisible = _uiVisible;
            _panelView.presetIdx = _weatherPreset;
            _panelView.viewIdx = _viewIdx;
            _panelView.playerMode = _playerMode;
            _panelView.hour = _clockHour;
            _panelView.uplight = _uplightOn;
            _panelView.lightShow = _lightShowOn;
            _panelView.dronesOn = (_drones != null && _drones.isOn);
            _panelView.fogOn = _fogLayerOn;
            _panelView.reflectOn = _reflectionOn;
            _panelView.shadowOn = _shadowsOn;
            _panelView.soundOn = (_audio != null && _audio.on);
            _panelView.mapOn = _mapOn && _uiVisible;
            if (_ui != null) _ui.invalidate(Dirty.ALL);
        }

        override protected function onViewportResize(w:int, h:int):void
        {
            super.onViewportResize(w, h);
            if (_panelView != null) {
                _panelView.setStageSize(w, h);
                if (_ui != null) _ui.invalidate(Dirty.ALL);
            }
            if (_minimap != null) _minimap.layout(w, h);
            if (_hud != null) _hud.layout(w, h);
            if (_cityMap != null) _cityMap.layout(w, h);
        }

        private var _camOrbitYaw:Number = 0;

        private function installMouseInput():void
        {
            if (stage == null) return;
            stage.addEventListener(MouseEvent.MOUSE_DOWN, onMouseDown);
            stage.addEventListener(MouseEvent.MOUSE_UP, onMouseUp);
            stage.addEventListener(MouseEvent.MOUSE_MOVE, onMouseMove);
            stage.addEventListener(MouseEvent.MOUSE_WHEEL, onMouseWheel);
        }

        private function onMouseDown(e:MouseEvent):void
        {
            if (_uiVisible && _panelView != null && _panelView.blocksPointer(e.stageX, e.stageY)) return;
            if (_minimap != null && _minimap.blocksPointer(e.stageX, e.stageY)) return;
            if (_cityMap != null && _cityMap.isOpen) return;
            if (_hud != null && _hud.blocksPointer(e.stageX, e.stageY)) return;
            _dragging = true;
            _dragX = stage.mouseX;
            _dragY = stage.mouseY;
        }
        private function onMouseUp(e:MouseEvent):void
        {
            _dragging = false;
        }
        private function onMouseMove(e:MouseEvent):void
        {
            if (_cityMap != null && _cityMap.isOpen) { _dragging = false; return; }
            if (!_dragging) return;
            _aerialOn = false; _flyOn = false;
            var dx:Number = stage.mouseX - _dragX;
            var dy:Number = stage.mouseY - _dragY;
            _dragX = stage.mouseX; _dragY = stage.mouseY;
            if (_playerMode != 0 && _player != null) {
                _player.orbit(dx, dy);
                return;
            }
            var ox:Number = _camera.position.x - _lookX;
            var oy:Number = _camera.position.y - _lookY;
            var oz:Number = _camera.position.z - _lookZ;
            var dist:Number = Math.sqrt(ox * ox + oy * oy + oz * oz);
            var yaw:Number = Math.atan2(ox, oz);
            var pitch:Number = Math.asin(Math.max(-0.999, Math.min(0.999, oy / (dist > 0.001 ? dist : 1))));
            yaw -= dx * 0.0045;
            pitch = Math.max(-0.15, Math.min(1.48, pitch + dy * 0.0045));
            _camera.position.x = _lookX + dist * Math.cos(pitch) * Math.sin(yaw);
            _camera.position.y = _lookY + dist * Math.sin(pitch);
            _camera.position.z = _lookZ + dist * Math.cos(pitch) * Math.cos(yaw);
        }
        private function onMouseWheel(e:MouseEvent):void
        {
            if (_uiVisible && _panelView != null && _panelView.blocksPointer(e.stageX, e.stageY)) return;
            if (_minimap != null && _minimap.blocksPointer(e.stageX, e.stageY)) return;
            if (_cityMap != null && _cityMap.isOpen) return;
            if (_hud != null && _hud.blocksPointer(e.stageX, e.stageY)) return;
            _aerialOn = false;
            var factor:Number = e.delta > 0 ? 0.90 : 1.11;
            if (_playerMode != 0 && _player != null) {
                _player.zoomWheel(factor);
                return;
            }
            var ox:Number = _camera.position.x - _lookX;
            var oy:Number = _camera.position.y - _lookY;
            var oz:Number = _camera.position.z - _lookZ;
            var dist:Number = Math.sqrt(ox * ox + oy * oy + oz * oz) * factor;
            if (dist < 4) factor = 4 / Math.max(0.1, Math.sqrt(ox * ox + oy * oy + oz * oz));
            if (dist > 9000) factor *= 9000 / dist;
            _camera.position.x = _lookX + ox * factor;
            _camera.position.y = Math.max(1.6, _lookY + oy * factor);
            _camera.position.z = _lookZ + oz * factor;
        }
    }}
