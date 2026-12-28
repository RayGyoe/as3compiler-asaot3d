// NycHud -- the slop-newyork HUD chrome, drawn with the Flash display list.
//
// Port of temp/refnew/slop's index.html:126-239 + css/style.css:5-999 +
// js/main.js:309-400, 423-533, 578-587, 739-743, 819-842. Everything the
// reference paints in DOM for the HUD corners is here:
//
//   * top-left  brand panel (MTA bullet "NY", title, "asaot3d . native . N fps");
//   * top-right toolbar (4 time presets, Teleport + popover, Map, sound, eye);
//   * bottom-left street-sign location badge (NycPlaces.label, sampled at 0.25 s);
//   * bottom-centre key-hint row + the 4-button mode switcher with its taxi-yellow
//     indicator pill (0.45 s cubic-bezier(.22,1,.36,1) glide);
//   * bottom-right gauge (mode label, altitude in helicopter mode, 42 px mph, the
//     0.25 s linear speed meter) + camera switcher + camera popover.
//
// NOT drawn here: the minimap radar card and the full-screen map -- that is
// NycMap, which owns the rect (x 20..308, y stageH-204..stageH-20) this class
// deliberately leaves empty (the location badge is stacked 10 px above it) and
// whose blocksPointer() answers for that rect. Also not ported: the loading
// overlay, the touch controls, the "GitHub" repo link in the brand row, and the
// full map's own chrome.
//
// DEVIATIONS from the DOM original (registered in threejs-gap.md section 4):
//
//   1. No backdrop-filter / grain / inset box-shadow / text-shadow: Graphics has
//      no blur, no blur-behind and no gradient fills here. A panel is the flat
//      rgba(18,19,22,0.62) fill + 1 px rgba(255,255,255,0.09) border the tokens
//      name; the two stage scrims (body::before/::after, style.css:132-153) are
//      skipped entirely, so the HUD sits on the raw 3D frame.
//   2. No web fonts: Inter/Overpass are not embeddable, every field is
//      "Segoe UI". Font weights 600-800 collapse onto the bold flag, so
//      "semibold" and "bold" render identically.
//   3. Text colour alpha: a TextField's glyph run carries no alpha (the
//      textColor setter drops the byte), so the reference's rgba() text tokens
//      are PRE-BLENDED against the panel colour into solid 24-bit colours --
//      see C_TXT2/C_TXT3 below. Over the live 3D frame the composite therefore
//      differs from a DOM rgba() by the scene's own contribution.
//   4. Transitions: the mode indicator's 0.45 s cubic-bezier(0.22,1,0.36,1)
//      glide and the speed meter's 0.25 s linear ease ARE implemented (the two
//      the reference's own CSS singles out); the hover/colour eases, the
//      popover's scale-in, the rise-in entrance animation and the :active
//      press-scale are dropped -- state changes are instant repaints.
//   5. A TextField CLIPS its text to its own box (as_skia_canvas_clip_rect in
//      the renderer), so every field's width/height tracks its text
//      (setFieldText). Consequence: the DOM's text-overflow:ellipsis on the
//      place label / street signs / gauge label has no counterpart, long names
//      widen their box instead of being cut with "...".
//   6. The inactive time buttons keep a 13 px label (the reference collapses it
//      to max-width:0); every time button is sized to its ACTIVE width so the
//      toolbar width is a constant and never reflows when the preset changes.
//   7. Tooltips (title=) and the DOM's focus-visible outline have no
//      counterpart; the popover flip heuristic (main.js:445, "above vs below
//      by 160 px") is replaced by the fixed sides the task pins: teleport opens
//      below the toolbar, the camera list opens above the cluster.
//   8. .location and .controls-hint are pointer-events:none in the reference
//      and stay so here: neither appears in blocksPointer(), so an orbit drag
//      may start over them (the panels DO block).
//
// The layout is baked: every geometry number is derived from the measured text
// of fields created once in the constructor, and recomputed only from
// setStageSize() or a state change (hudShown, mode, active camera). refresh()
// touches fields only when a string actually changed and repaints a Shape only
// when the value behind it moved.
package city
{
    import flash.display.Graphics;
    import flash.display.Shape;
    import flash.display.Sprite;
    import flash.events.EventDispatcher;
    import flash.events.MouseEvent;
    import flash.text.TextField;
    import flash.text.TextFormat;

    public class NycHud
    {
        // ---- public API ----------------------------------------------------
        public var onMode:Function = null;          // function(mode:String):void
        public var onCamera:Function = null;        // function(step:int):void
        public var onCameraPick:Function = null;    // function(id:String):void
        public var onTeleport:Function = null;      // function(index:int):void
        public var onTime:Function = null;          // function(preset:int):void
        public var onSound:Function = null;         // function():void
        public var onHudToggle:Function = null;     // function():void
        public var onOpenMap:Function = null;       // function():void
        public var hudShown:Boolean = true;         // NycM36's H key

        // ---- design tokens (css/style.css:5-41) ----------------------------
        private static const FONT:String = "Segoe UI";
        private static const EDGE:Number = 20;      // --edge
        private static const BAR_H:Number = 50;     // --bar-h
        private static const R_PANEL:Number = 16;   // --r-panel
        private static const BTN_H:Number = 36;     // .tool-btn / .time-btn / .icon-btn
        private static const KBD_H:Number = 19;     // kbd

        // --text #f6f5f2, --text-2/.44 pre-blended over the panel (see header 3)
        private static const C_TXT:uint = 0xf6f5f2;
        private static const C_TXT2:uint = 0xadadac;
        private static const C_TXT3:uint = 0x767677;
        private static const C_DARK:uint = 0x121314;      // .time-btn.active color
        private static const C_INK:uint = 0x17140a;       // --taxi-ink
        private static const C_INK62:uint = 0x6f5610;     // rgba(23,20,10,0.62) over --taxi
        private static const C_TAXI:uint = 0xffc21a;
        private static const C_SIGN:uint = 0x0b6a46;      // --sign-green
        private static const C_OK:uint = 0x5ee08f;        // .fps-ok
        private static const C_WARN:uint = 0xffc857;      // .fps-warn
        private static const C_BAD:uint = 0xff7a6b;       // .fps-bad
        private static const C_HINT_TXT:uint = 0xe3e3e3;  // rgba(255,255,255,0.88) over scene
        private static const C_PLACE_TXT:uint = 0xededed; // rgba(255,255,255,0.92) over scene
        private static const C_NEAR_TXT:uint = 0xdcdcdc;  // rgba(255,255,255,0.85) over scene
        private static const C_GLASS:uint = 0x121316;     // --glass
        private static const C_GLASS_STRONG:uint = 0x101114;  // --glass-strong
        private static const A_GLASS:Number = 0.62;
        private static const A_GLASS_STRONG:Number = 0.88;
        private static const A_BORDER:Number = 0.09;      // --glass-border
        private static const A_HOVER:Number = 0.08;       // --hover / --glass-highlight
        private static const A_DIVIDER:Number = 0.10;     // --divider
        private static const C_HINT_KBD:uint = 0x0c0d0f;  // .hint kbd background
        private static const A_HINT_KBD:Number = 0.55;

        // ---- geometry of the reference's rows -------------------------------
        private static const MODE_PANEL_H:Number = 52;   // .mode-switch: 5 + 42 + 5
        private static const MODE_BTN_H:Number = 42;
        private static const HINT_H:Number = 19;         // the kbd pill height
        private static const TP_ROW:Number = 44;         // teleport item row
        private static const CAM_ROW:Number = 32;        // camera item row
        private static const POP_W:Number = 264;         // .popover min-width
        private static const CLUSTER_W:Number = 272;     // .cluster width
        private static const RADAR_W:Number = 288;       // NycMap's card (for the badge anchor)
        private static const RADAR_H:Number = 184;
        private static const LOC_GAP:Number = 10;        // .hud-bottom-left gap
        private static const IND_DUR:Number = 0.45;      // .mode-indicator transition

        // ---- data tables ---------------------------------------------------
        private static const MODES:Array = ["person", "car", "cyclist", "helicopter"];
        private static const MODE_LABELS:Array = ["Walk", "Drive", "Cycle", "Fly"];
        private static const MODE_ICONS:Array = ["walk", "car", "bike", "heli"];
        private static const MODE_KEYS:Array = ["1", "2", "3", "4"];
        // main.js:341 -- the meter's full scale in mph, per mode.
        private static const TOP_SPEED:Array = [18, 81, 43, 116];
        private static const TIME_LABELS:Array = ["Golden Hour", "Midday", "Blue Hour", "Night"];
        private static const TIME_ICONS:Array = ["golden", "sun", "twilight", "moon"];
        // index.html:265-275 -- the six camera shortcuts of the camera popover
        // (chase 5, action 6, pov 7, fifthAve 8, timesSquare 9, chryslerGCT 0).
        private static const CAM_KEYS:Array = ["5", "6", "7", "", "8", "9", "0", "", "", "", ""];
        // main.js:334-339.
        private static const HINT_LABELS:Array = [
            ["Walk / Run", "Turn", "Jump", "Orbit"],
            ["Drive / Reverse", "Steer", "Horn", "Orbit"],
            ["Pedal / Brake", "Brake", "Lean & Turn", "Orbit"],
            ["Pitch", "Yaw", "Ascend", "Descend"]
        ];
        private static const HINT_K1:Array = [
            ["W", "A", "Space", "Drag"],
            ["W", "A", "B", "Drag"],
            ["W", "Space", "A", "Drag"],
            ["W", "A", "Space", "Q"]
        ];
        private static const HINT_K2:Array = [
            ["S", "D", "", ""],
            ["S", "D", "", ""],
            ["S", "", "D", ""],
            ["S", "D", "E", "C"]
        ];

        // ---- shared --------------------------------------------------------
        private var _places:NycPlaces;
        private var _root:Sprite;
        private var _evt:EventDispatcher;
        private var _stageW:Number = 1280;
        private var _stageH:Number = 720;

        // ---- pointer state -------------------------------------------------
        private var _hover:String = "";
        private var _pressed:String = "";
        private var _tpOpen:Boolean = false;
        private var _camOpen:Boolean = false;
        private var _fullMapOpen:Boolean = false;
        private var _lastShown:Boolean = true;

        // ---- hit rects, [x0, y0, x1, y1] (rebuilt in the layout pass) ------
        private var _rBrand:Array = null;
        private var _rBar:Array = null;
        private var _rTime:Array = null;      // 4
        private var _rTp:Array = null;
        private var _rMap:Array = null;
        private var _rSound:Array = null;
        private var _rEye:Array = null;
        private var _rTpPop:Array = null;
        private var _rTpItem:Array = null;    // 9
        private var _rCamPop:Array = null;
        private var _rCamItem:Array = null;   // 11
        private var _rMode:Array = null;      // 4
        private var _rModePanel:Array = null;
        private var _rCamPrev:Array = null;
        private var _rCamCur:Array = null;
        private var _rCamNext:Array = null;
        private var _rCluster:Array = null;

        // the ids the hit tests compare against (never built on a hot path)
        private var _idTime:Array = null;
        private var _idMode:Array = null;
        private var _idTpItem:Array = null;
        private var _idCamItem:Array = null;

        // ---- group A: brand ------------------------------------------------
        private var _gTL:Sprite = null;
        private var _brandBg:Shape = null;
        private var _tfNY:TextField = null;
        private var _tfTitle:TextField = null;
        private var _tfSubPre:TextField = null;
        private var _tfFps:TextField = null;
        private var _tfSubPost:TextField = null;
        private var _fpsW:Number = 0;

        // ---- group B: toolbar ----------------------------------------------
        private var _gTR:Sprite = null;
        private var _tbRest:Sprite = null;
        private var _tbBase:Shape = null;
        private var _tbHover:Shape = null;
        private var _tbIcon:Shape = null;
        private var _tbEye:Sprite = null;
        private var _eyeShape:Shape = null;
        private var _tfTime:Array = null;     // 4 labels
        private var _tfTp:TextField = null;
        private var _tfMap:TextField = null;
        private var _tfMapK:TextField = null;
        private var _tbCy:Number = 45;
        private var _barX:Number = 0;
        private var _barY:Number = 0;
        private var _barW:Number = 0;
        private var _icTime:Array = null;     // 4 icon x
        private var _icTpX:Number = 0;
        private var _icChevX:Number = 0;
        private var _icMapX:Number = 0;
        private var _icSoundX:Number = 0;
        private var _mapKX:Number = 0;
        private var _mapKY:Number = 0;
        private var _mapKW:Number = 19;
        private var _div1X:Number = 0;
        private var _div2X:Number = 0;
        private var _tbColIdx:int = -1;

        // ---- popovers ------------------------------------------------------
        private var _tpPop:Sprite = null;
        private var _tpPopBg:Shape = null;
        private var _tpPopHover:Shape = null;
        private var _tfTpTitle:TextField = null;
        private var _tfTpName:Array = null;   // 9
        private var _tfTpSub:Array = null;    // 9
        private var _camPop:Sprite = null;
        private var _camPopBg:Shape = null;
        private var _camPopHover:Shape = null;
        private var _tfCamT1:TextField = null;
        private var _tfCamT2:TextField = null;
        private var _tfCamName:Array = null;  // 11
        private var _tfCamKbd:Array = null;   // 11 ("" for the ones without a key)
        private var _camKbdX:Array = null;
        private var _camKbdW:Array = null;
        private var _camIdx:int = 0;          // the active camera preset's index
        private var _camColIdx:int = -1;

        // ---- group C: location badge ---------------------------------------
        private var _gBL:Sprite = null;
        private var _locShape:Shape = null;
        private var _tfPlace:TextField = null;
        private var _tfNear:TextField = null;
        private var _locSigns:Array = null;   // 3 sign labels
        private var _locText:String = null;   // the last label() string
        private var _locPlaceStr:String = "";
        private var _locNearOn:Boolean = false;
        private var _locNames:Array = [];

        // ---- group D: hints + mode switcher --------------------------------
        private var _gBC:Sprite = null;
        private var _hintShape:Shape = null;
        private var _hintK1:Array = null;     // 4
        private var _hintK2:Array = null;     // 4
        private var _hintLbl:Array = null;    // 4
        private var _modeBg:Shape = null;
        private var _modeInd:Shape = null;
        private var _modeIcon:Shape = null;
        private var _tfModeL:Array = null;    // 4 labels
        private var _tfModeK:Array = null;    // 4 kbd
        private var _modeIconX:Array = null;  // 4
        private var _modeKbdX:Array = null;   // 4
        private var _moColIdx:int = -1;

        // ---- group E: cluster ----------------------------------------------
        private var _gBR:Sprite = null;
        private var _gbBg:Shape = null;
        private var _gbHover:Shape = null;
        private var _gbBar:Shape = null;
        private var _tfEnt:TextField = null;
        private var _tfAltL:TextField = null;
        private var _tfAlt:TextField = null;
        private var _tfAltU:TextField = null;
        private var _tfSpeed:TextField = null;
        private var _tfUnit:TextField = null;
        private var _tfCam:TextField = null;
        private var _tfCamK:TextField = null;
        private var _clX:Number = 0;
        private var _clY:Number = 0;
        private var _spdX:Number = 0;
        private var _spdY:Number = 0;
        private var _altR:Number = 0;
        private var _altY:Number = 0;
        private var _mtrX:Number = 0;
        private var _mtrY:Number = 0;
        private var _mtrW:Number = 0;
        private var _camRowY:Number = 0;
        private var _camIconX:Number = 0;
        private var _camKW:Number = 19;

        // ---- live values ---------------------------------------------------
        private var _fps:int = 60;
        private var _fpsCls:int = 0;
        private var _acc:Number = 0;
        private var _frames:int = 0;
        private var _timeIdx:int = 0;
        private var _soundOn:Boolean = true;
        private var _modeIdx:int = 1;
        private var _modeSynced:Boolean = false;
        private var _modeSeen:String = "";
        private var _entSeen:String = "";
        private var _camSeen:String = "";
        private var _speedSeen:int = -1;
        private var _altSeen:int = -1;
        private var _entY:Number = 0;
        private var _altVis:Boolean = false;
        private var _fill:Number = 0;
        private var _fillDrawn:Number = -1;
        // the mode indicator's glide (0.45 s cubic-bezier(0.22,1,0.36,1))
        private var _indX:Number = 0;
        private var _indW:Number = 0;
        private var _indY:Number = 0;
        private var _indFX:Number = 0;
        private var _indFW:Number = 0;
        private var _indTX:Number = 0;
        private var _indTW:Number = 0;
        private var _indT:Number = 1;

        // place/road name tables for the reference's renderLocation branch
        private var _placeNames:Object = null;
        private var _roadNames:Object = null;

        // ====================================================================
        // Construction
        // ====================================================================

        public function NycHud(stage:Sprite, places:NycPlaces)
        {
            _root = stage;
            _places = places;
            _idTime = ["t0", "t1", "t2", "t3"];
            _idMode = ["m0", "m1", "m2", "m3"];
            _idTpItem = ["tpi0", "tpi1", "tpi2", "tpi3", "tpi4", "tpi5", "tpi6", "tpi7", "tpi8"];
            _idCamItem = ["cami0", "cami1", "cami2", "cami3", "cami4", "cami5",
                          "cami6", "cami7", "cami8", "cami9", "cami10"];
            buildNameTables();
            resolveDispatcher();
            buildBrand();
            buildToolbar();
            buildLocation();
            buildBottomCentre();
            buildCluster();
            // the popovers mount last so they paint over every corner group
            buildPopovers();
            installInput();
            _lastShown = hudShown;
            layoutAll();
        }

        // The listeners go on the Stage, like every other pointer consumer in this
        // kit (NycMap.installInput, NycM36.installCameraInput): a MOUSE_DOWN over
        // empty space is dispatched to the Stage itself.
        private function resolveDispatcher():void
        {
            var st:Object = _root != null ? _root.stage : null;
            if (st != null) _evt = st as EventDispatcher;
            if (_evt == null) _evt = _root as EventDispatcher;
        }

        // renderLocation's two Set lookups (main.js:490-491): the landmark names
        // and the road names. NycPlaces.label already only emits strings in those
        // shapes, but the branch has to ask the same question the reference asks.
        private function buildNameTables():void
        {
            var i:int;
            _placeNames = {};
            _roadNames = {};
            for (i = 0; i < NycPlaces.LM_NAMES.length; i++)
            {
                _placeNames[String(NycPlaces.LM_NAMES[i])] = true;
            }
            if (_places != null)
            {
                var rs:Array = _places.roads();
                for (i = 0; i < rs.length; i++)
                {
                    var rd:Object = rs[i] as Object;
                    _roadNames[String(rd["name"])] = true;
                }
            }
        }

        private function mount(d:Sprite):void
        {
            if (_root != null && d != null) _root.addChild(d);
        }

        // ====================================================================
        // Stage size / visibility
        // ====================================================================

        public function setStageSize(w:Number, h:Number):void
        {
            if (!(w > 0)) w = 1;
            if (!(h > 0)) h = 1;
            _stageW = w;
            _stageH = h;
            layoutAll();
        }

        public function setHudShown(v:Boolean):void
        {
            hudShown = v;
            _lastShown = v;
            if (!v)
            {
                _tpOpen = false;
                _camOpen = false;
                _hover = "";
                _pressed = "";
            }
            if (_gTL != null) _gTL.visible = v;
            if (_tbRest != null) _tbRest.visible = v;
            if (_gBL != null) _gBL.visible = v;
            if (_gBC != null) _gBC.visible = v;
            if (_gBR != null) _gBR.visible = v;
            // the eye button stays: the toolbar shrinks to it alone
            paintToolbar();
            paintPopovers();
            paintCluster();
        }

        public function setFullMapOpen(v:Boolean):void
        {
            _fullMapOpen = v;
            if (v)
            {
                _tpOpen = false;
                _camOpen = false;
                _hover = "";
                _pressed = "";
                paintToolbar();
                paintPopovers();
                paintCluster();
            }
        }

        // True when (x, y) is over HUD chrome the parent must not treat as a
        // camera drag: the panels (brand, toolbar + eye, mode switcher, cluster)
        // and an open popover's own rect. NOT the radar card (NycMap owns it) and
        // NOT the location badge / key hints (.location and .controls-hint are
        // pointer-events:none in the reference).
        public function blocksPointer(x:Number, y:Number):Boolean
        {
            if (_fullMapOpen) return false;
            if (_tpOpen && inRect(_rTpPop, x, y)) return true;
            if (_camOpen && inRect(_rCamPop, x, y)) return true;
            if (inRect(_rEye, x, y)) return true;
            if (!hudShown) return false;
            if (inRect(_rBrand, x, y)) return true;
            if (inRect(_rBar, x, y)) return true;
            if (inRect(_rModePanel, x, y)) return true;
            if (inRect(_rCluster, x, y)) return true;
            return false;
        }

        // ====================================================================
        // Per frame
        // ====================================================================

        public function refresh(dt:Number, elapsed:Number, ctl:Controllers, cam:Cameras,
                                minutesFps:Number, timePreset:int, soundOn:Boolean):void
        {
            // The parent may write the field directly (NycM36's H key) or call
            // setHudShown(); either way the chrome follows.
            if (hudShown != _lastShown) setHudShown(hudShown);
            // Time preset + sound state are owned by the app (its own keyboard
            // shortcuts), so the toolbar follows whatever it passes in.
            if (timePreset != _timeIdx)
            {
                _timeIdx = timePreset;
                paintToolbar();
            }
            if (soundOn != _soundOn)
            {
                _soundOn = soundOn;
                paintToolbar();
            }
            // ---- mode (1-4 go through NycM36, so read it back from Controllers)
            var mode:String = (ctl != null) ? ctl.activeMode : String(MODES[_modeIdx]);
            if (mode != _modeSeen)
            {
                _modeSeen = mode;
                var mi:int = modeIndex(mode);
                if (mi != _modeIdx)
                {
                    _modeIdx = mi;
                    // the first sync is a snap: the app may start in any mode
                    setIndicatorTarget(!_modeSynced);
                    rebuildHints();
                    paintMode();
                    var heli:Boolean = (mi == 3);
                    if (heli != _altVis)
                    {
                        _altVis = heli;
                        _tfAltL.visible = heli;
                        _tfAlt.visible = heli;
                        _tfAltU.visible = heli;
                        _altSeen = -1;
                        if (heli) updateAlt(_entY);
                    }
                }
                _modeSynced = true;
            }
            // ---- the active entity (gauge label + its y for the altitude)
            var ent:PlayerEntity = (ctl != null) ? ctl.getActiveEntity() : null;
            if (ent != null)
            {
                _entY = ent.y;
                if (ent.label != _entSeen)
                {
                    _entSeen = ent.label;
                    setFieldText(_tfEnt, ent.label.toUpperCase());
                }
            }
            // ---- the active camera preset (name + which popover row is lit)
            var pid:String = (cam != null) ? cam.activePreset : "";
            if (pid != _camSeen)
            {
                _camSeen = pid;
                var pn:String = (cam != null) ? cam.presetName(pid) : "";
                setFieldText(_tfCam, pn);
                _camIdx = presetIndex(pid);
                paintCluster();
                paintPopovers();
            }
            // ---- the 0.25 s block (main.js:821-842): fps, speed, altitude, location
            var step:Number = dt > 0 ? dt : (1.0 / 60.0);
            _acc += step;
            _frames++;
            if (_acc >= 0.25)
            {
                var fpsNow:int = _fps;
                if (dt > 0) fpsNow = Math.round(_frames / _acc);
                else if (minutesFps > 0) fpsNow = Math.round(1000 / minutesFps);
                _acc = 0;
                _frames = 0;
                if (fpsNow != _fps)
                {
                    _fps = fpsNow;
                    setFieldText(_tfFps, String(fpsNow));
                    var cls:int = fpsNow >= 50 ? 0 : (fpsNow >= 30 ? 1 : 2);
                    if (cls != _fpsCls)
                    {
                        _fpsCls = cls;
                        _tfFps.textColor = cls == 0 ? C_OK : (cls == 1 ? C_WARN : C_BAD);
                    }
                }
                if (ent != null)
                {
                    var mph:int = Math.round(Math.abs(ent.speed) * 2.237);
                    if (mph != _speedSeen)
                    {
                        _speedSeen = mph;
                        setFieldText(_tfSpeed, String(mph));
                        // the unit rides the number's right edge (.gauge-speed gap 6)
                        posField(_tfUnit, _spdX + _tfSpeed.textWidth + 6, speedUnitY());
                    }
                    if (_modeIdx == 3) updateAlt(ent.y);
                }
                locationTick(ent, cam);
            }
            // ---- camera move (this is the mode the indicator glides in)
            if (_indT < IND_DUR) updateIndicator(step);
            // ---- speed meter (style.css:940: scaleX 0.25 s linear)
            var top:Number = Number(TOP_SPEED[_modeIdx]);
            var target:Number = _speedSeen < 0 ? 0 : _speedSeen / top;
            if (target > 1) target = 1;
            if (target < 0) target = 0;
            var k:Number = step / 0.25;
            if (k > 1) k = 1;
            _fill += (target - _fill) * k;
            var fw:Number = _mtrW * _fill;
            if (_fillDrawn < 0 || fw > _fillDrawn + 0.4 || fw < _fillDrawn - 0.4)
            {
                _fillDrawn = fw;
                paintBar();
            }
        }

        // The location badge (main.js:840-842): a follow camera reads the active
        // entity's corner, a scenic camera reads its own.
        private function locationTick(ent:PlayerEntity, cam:Cameras):void
        {
            if (_places == null) return;
            var lx:Number = 0;
            var lz:Number = 0;
            var follow:Boolean = cam != null && cam.presetCategory(cam.activePreset) == "follow";
            if (follow && ent != null)
            {
                lx = ent.x;
                lz = ent.z;
            }
            else if (cam != null)
            {
                lx = cam.currentX;
                lz = cam.currentZ;
            }
            else if (ent != null)
            {
                lx = ent.x;
                lz = ent.z;
            }
            renderLocation(_places.label(lx, lz));
        }

        // "Alt <ft> ft" -- right aligned in the gauge's top row.
        private function updateAlt(y:Number):void
        {
            var ft:int = Math.round(y * 3.281);
            if (ft < 0) ft = 0;
            if (ft == _altSeen) return;
            _altSeen = ft;
            setFieldText(_tfAlt, String(ft));
            var wL:Number = _tfAltL.textWidth;
            var wV:Number = _tfAlt.textWidth;
            var wU:Number = _tfAltU.textWidth;
            var x:Number = _altR - (wL + 4 + wV + 3 + wU);
            posField(_tfAltL, x, _altY + 2);
            posField(_tfAlt, x + wL + 4, _altY);
            posField(_tfAltU, x + wL + 4 + wV + 3, _altY);
        }

        // Baseline-align the 12 px unit to the 42 px number without an ascent
        // accessor: textHeight is ascent+descent for both, and the ascent gap
        // between two Segoe UI sizes is ~0.82 of their height gap.
        private function speedUnitY():Number
        {
            var y:Number = _spdY + (_tfSpeed.textHeight - _tfUnit.textHeight) * 0.82;
            if (y < _spdY) y = _spdY;
            return y;
        }

        // ====================================================================
        // Layout
        // ====================================================================

        private function layoutAll():void
        {
            layoutBrand();
            layoutToolbar();
            layoutTpPop();
            layoutLocationBadge();
            rebuildHints();
            layoutMode();
            layoutCluster();      // before layoutCamPop: the camera list anchors on it
            layoutCamPop();
            paintToolbar();
            paintPopovers();
            paintMode();
            paintCluster();
            paintBar();
        }

        // ---- group A --------------------------------------------------------

        private function buildBrand():void
        {
            _gTL = new Sprite();
            _brandBg = new Shape();
            _gTL.addChild(_brandBg);
            _tfNY = makeField("NY", 12.5, C_INK, true);
            _tfTitle = makeField("Slop New York", 14.5, C_TXT, true);
            _tfSubPre = makeField("asaot3d \u00b7 native \u00b7 ", 11.5, C_TXT3, false);
            // 888 reserves the width so the panel does not breathe as the fps
            // counter crosses 99 -> 100 (tabular digits are close but not equal).
            _tfFps = makeField("888", 11.5, C_OK, true);
            _fpsW = _tfFps.textWidth;
            setFieldText(_tfFps, String(_fps));
            _tfSubPost = makeField(" fps", 11.5, C_TXT3, false);
            _gTL.addChild(_tfNY);
            _gTL.addChild(_tfTitle);
            _gTL.addChild(_tfSubPre);
            _gTL.addChild(_tfFps);
            _gTL.addChild(_tfSubPost);
            mount(_gTL);
        }

        private function layoutBrand():void
        {
            var x0:Number = EDGE;
            var y0:Number = EDGE;
            var bullet:Number = 30;
            var tx:Number = x0 + 9 + bullet + 11;
            var titleW:Number = _tfTitle.textWidth;
            var preW:Number = _tfSubPre.textWidth;
            var postW:Number = _tfSubPost.textWidth;
            var subW:Number = preW + _fpsW + postW;
            var innerW:Number = titleW > subW ? titleW : subW;
            var w:Number = 9 + bullet + 11 + innerW + 18;
            var th:Number = _tfTitle.textHeight;
            var sh:Number = _tfSubPre.textHeight;
            var blockH:Number = th + 3 + sh;
            var by:Number = y0 + (BAR_H - blockH) * 0.5;
            var cy:Number = y0 + BAR_H * 0.5;
            posFieldC(_tfNY, x0 + 9 + bullet * 0.5, cy);
            posField(_tfTitle, tx, by);
            posField(_tfSubPre, tx, by + th + 3);
            posField(_tfFps, tx + preW, by + th + 3);
            posField(_tfSubPost, tx + preW + _fpsW, by + th + 3);

            var g:Graphics = _brandBg.graphics;
            g.clear();
            drawPanel(g, x0, y0, w, BAR_H, R_PANEL);
            // .mta-bullet: 30x30 #ffc21a disc with #17140a "NY"
            g.beginFill(C_TAXI, 1);
            g.drawCircle(x0 + 9 + bullet * 0.5, cy, bullet * 0.5);
            g.endFill();
            _rBrand = [x0, y0, x0 + w, y0 + BAR_H];
        }

        // ---- group B --------------------------------------------------------

        private function buildToolbar():void
        {
            var i:int;
            _gTR = new Sprite();
            _tbRest = new Sprite();
            _tbBase = new Shape();
            _tbHover = new Shape();
            _tbIcon = new Shape();
            _tbRest.addChild(_tbBase);
            _tbRest.addChild(_tbHover);
            _tbRest.addChild(_tbIcon);
            _gTR.addChild(_tbRest);

            _tfTime = [];
            for (i = 0; i < 4; i++)
            {
                var t:TextField = makeField(String(TIME_LABELS[i]), 13, C_TXT2, true);
                _tfTime.push(t);
                _tbRest.addChild(t);
            }
            _tfTp = makeField("Teleport", 13, C_TXT, true);
            _tfMap = makeField("Map", 13, C_TXT, true);
            _tfMapK = makeField("M", 10.5, C_TXT2, true);
            _tbRest.addChild(_tfTp);
            _tbRest.addChild(_tfMap);
            _tbRest.addChild(_tfMapK);

            // the eye lives in its own always-visible sprite: hudShown=false keeps
            // it (and its own shrunk panel) on screen (style.css:491-501).
            _tbEye = new Sprite();
            _eyeShape = new Shape();
            _tbEye.addChild(_eyeShape);
            _gTR.addChild(_tbEye);
            mount(_gTR);
        }

        private function layoutToolbar():void
        {
            var i:int;
            var y0:Number = EDGE;
            var cy:Number = y0 + BAR_H * 0.5;
            _tbCy = cy;
            // every button is sized to its ACTIVE/expanded layout so the bar width
            // is a constant (a preset change never reflows the toolbar).
            var timeW:Array = [];
            var total:Number = 0;
            for (i = 0; i < 4; i++)
            {
                var ttf:TextField = _tfTime[i] as TextField;
                var tw:Number = 10 + 18 + 7 + ttf.textWidth + 12;
                timeW.push(tw);
                total += tw;
            }
            var tpW:Number = 11 + 18 + 7 + _tfTp.textWidth + 7 + 14 + 11;
            _mapKW = kbdW(_tfMapK);
            var mapW:Number = 11 + 18 + 7 + _tfMap.textWidth + 7 + _mapKW + 11;
            // children: 4 time, divider (1 + 5 + 5), teleport, map, divider, sound, eye
            var barW:Number = 5 + total + 11 + tpW + mapW + 11 + 36 + 36 + 2 * 9 + 5;
            var x:Number = _stageW - EDGE - barW;
            _barX = x;
            _barY = y0;
            _barW = barW;
            _rBar = [x, y0, x + barW, y0 + BAR_H];
            var by:Number = y0 + (BAR_H - BTN_H) * 0.5;
            x += 5;

            _rTime = [];
            _icTime = [];
            for (i = 0; i < 4; i++)
            {
                var bw:Number = Number(timeW[i]);
                _rTime.push([x, by, x + bw, by + BTN_H]);
                _icTime.push(x + 10);
                var ttf2:TextField = _tfTime[i] as TextField;
                posField(ttf2, x + 10 + 18 + 7, cy - ttf2.textHeight * 0.5);
                x += bw + 2;
            }
            _div1X = x + 5;
            x += 11 + 2;

            _rTp = [x, by, x + tpW, by + BTN_H];
            _icTpX = x + 11;
            _icChevX = x + 11 + 18 + 7 + _tfTp.textWidth + 7;
            posField(_tfTp, x + 11 + 18 + 7, cy - _tfTp.textHeight * 0.5);
            x += tpW + 2;

            _rMap = [x, by, x + mapW, by + BTN_H];
            _icMapX = x + 11;
            posField(_tfMap, x + 11 + 18 + 7, cy - _tfMap.textHeight * 0.5);
            _mapKX = x + mapW - 11 - _mapKW;
            _mapKY = cy - KBD_H * 0.5;
            posFieldC(_tfMapK, _mapKX + _mapKW * 0.5, cy);
            x += mapW + 2;

            _div2X = x + 5;
            x += 11 + 2;

            _rSound = [x, by, x + 36, by + BTN_H];
            _icSoundX = x + 9;
            x += 36 + 2;

            _rEye = [x, by, x + 36, by + BTN_H];
            x += 36;

            var g:Graphics = _tbBase.graphics;
            g.clear();
            drawPanel(g, _barX, _barY, barW, BAR_H, R_PANEL);
            // .toolbar-divider: 1 x 20, rgba(255,255,255,0.1)
            g.beginFill(0xffffff, A_DIVIDER);
            g.drawRect(_div1X, cy - 10, 1, 20);
            g.endFill();
            g.beginFill(0xffffff, A_DIVIDER);
            g.drawRect(_div2X, cy - 10, 1, 20);
            g.endFill();
            // the "M" kbd of the Map button
            drawKbd(g, _mapKX, _mapKY, _mapKW, KBD_H, 0xffffff, 0.08, true);
        }

        private function paintToolbar():void
        {
            if (_tbHover == null) return;
            var i:int;
            var cy:Number = _tbCy;
            // ---- hover / active pill layer ------------------------------------
            var g:Graphics = _tbHover.graphics;
            g.clear();
            for (i = 0; i < 4; i++)
            {
                if (i == _timeIdx) fillRectRR(g, _rTime[i], 10, C_TXT, 1);
                else if (_hover == String(_idTime[i])) fillHover(g, _rTime[i], 10);
            }
            if (_hover == "tp" || _tpOpen) fillHover(g, _rTp, 10);
            if (_hover == "map") fillHover(g, _rMap, 10);
            if (_hover == "sound") fillHover(g, _rSound, 10);
            // ---- glyph layer --------------------------------------------------
            var ig:Graphics = _tbIcon.graphics;
            ig.clear();
            for (i = 0; i < 4; i++)
            {
                var c:uint = (i == _timeIdx) ? C_DARK : C_TXT2;
                drawIcon(ig, String(TIME_ICONS[i]), Number(_icTime[i]), cy - 9, 18, c, 1.75);
            }
            drawIcon(ig, "pin", _icTpX, cy - 9, 18, C_TXT, 1.75);
            drawIcon(ig, _tpOpen ? "chevUp" : "chevDown", _icChevX, cy - 7, 14, C_TXT, 1.75);
            drawIcon(ig, "map", _icMapX, cy - 9, 18, C_TXT, 1.75);
            drawIcon(ig, _soundOn ? "sound" : "soundOff", _icSoundX, cy - 9, 18,
                     _hover == "sound" ? C_TXT : C_TXT2, 1.75);
            // ---- label colours (only when the preset actually moved) ----------
            if (_timeIdx != _tbColIdx)
            {
                _tbColIdx = _timeIdx;
                for (i = 0; i < 4; i++)
                {
                    var tcol:TextField = _tfTime[i] as TextField;
                    tcol.textColor = (i == _timeIdx) ? C_DARK : C_TXT2;
                }
            }
            paintEye();
        }

        // The eye (clean view) button: .icon-btn with the eye / eye-off sprite, and
        // the toolbar's whole panel when the rest of the toolbar is hidden.
        private function paintEye():void
        {
            if (_eyeShape == null) return;
            var g:Graphics = _eyeShape.graphics;
            g.clear();
            if (!hudShown)
            {
                drawPanel(g, Number(_rEye[0]) - 5, _barY, 46, BAR_H, R_PANEL);
            }
            var hot:Boolean = (_hover == "eye");
            if (hot) fillHover(g, _rEye, 10);
            drawIcon(g, hudShown ? "eye" : "eyeOff", Number(_rEye[0]) + 9, Number(_rEye[1]) + 9,
                     18, hot ? C_TXT : C_TXT2, 1.75);
        }

        // ---- popovers -------------------------------------------------------

        private function buildPopovers():void
        {
            var i:int;
            // ---- teleport (index.html:174-185) ---------------------------------
            _tpPop = new Sprite();
            _tpPopBg = new Shape();
            _tpPopHover = new Shape();
            _tpPop.addChild(_tpPopBg);
            _tpPop.addChild(_tpPopHover);
            _tfTpTitle = makeField("TELEPORT TO", 10.5, C_TXT3, true, 1.05);
            _tpPop.addChild(_tfTpTitle);
            _tfTpName = [];
            _tfTpSub = [];
            for (i = 0; i < 9; i++)
            {
                var nm:TextField = makeField(String(NycPlaces.LM_NAMES[i]), 13, C_TXT, true);
                var sb:TextField = makeField(String(NycPlaces.LM_SUBS[i]), 11.5, C_TXT3, false);
                _tfTpName.push(nm);
                _tfTpSub.push(sb);
                _tpPop.addChild(nm);
                _tpPop.addChild(sb);
            }
            _tpPop.visible = false;

            // ---- cameras (index.html:263-277) ---------------------------------
            _camPop = new Sprite();
            _camPopBg = new Shape();
            _camPopHover = new Shape();
            _camPop.addChild(_camPopBg);
            _camPop.addChild(_camPopHover);
            _tfCamT1 = makeField("FOLLOW", 10.5, C_TXT3, true, 1.05);
            _tfCamT2 = makeField("SCENIC", 10.5, C_TXT3, true, 1.05);
            _camPop.addChild(_tfCamT1);
            _camPop.addChild(_tfCamT2);
            _tfCamName = [];
            _tfCamKbd = [];
            _camKbdX = [];
            _camKbdW = [];
            for (i = 0; i < Cameras.COUNT; i++)
            {
                var pr:Object = Cameras.PRESETS[i] as Object;
                var cf:TextField = makeField(String(pr["name"]), 13, C_TXT, true);
                _tfCamName.push(cf);
                _camPop.addChild(cf);
                var ks:String = String(CAM_KEYS[i]);
                var kf:TextField = makeField(ks, 10.5, C_TXT2, true);
                _tfCamKbd.push(kf);
                _camPop.addChild(kf);
                _camKbdX.push(0);
                _camKbdW.push(kbdW(kf));
                if (ks.length == 0) kf.visible = false;
            }
            _camPop.visible = false;
            mount(_tpPop);
            mount(_camPop);
        }

        private function layoutTpPop():void
        {
            var i:int;
            var x0:Number = _stageW - EDGE - POP_W;
            var y0:Number = EDGE + BAR_H + 8;          // main.js:452: bottom + 8
            var th:Number = _tfTpTitle.textHeight;
            var titleH:Number = 9 + th + 6;            // .pop-title padding
            var itemsY:Number = y0 + 6 + titleH;
            var h:Number = 6 + titleH + 9 * TP_ROW + 6;
            _rTpPop = [x0, y0, x0 + POP_W, y0 + h];
            posField(_tfTpTitle, x0 + 6 + 10, y0 + 6 + 9);
            _rTpItem = [];
            for (i = 0; i < 9; i++)
            {
                var ry:Number = itemsY + i * TP_ROW;
                _rTpItem.push([x0 + 6, ry, x0 + POP_W - 6, ry + TP_ROW]);
                var ntf:TextField = _tfTpName[i] as TextField;
                var stf:TextField = _tfTpSub[i] as TextField;
                var nh:Number = ntf.textHeight;
                var sh:Number = stf.textHeight;
                var gy:Number = ry + (TP_ROW - (nh + 1 + sh)) * 0.5;
                posField(ntf, x0 + 6 + 10, gy);
                posField(stf, x0 + 6 + 10, gy + nh + 1);
            }
            var g:Graphics = _tpPopBg.graphics;
            g.clear();
            drawPopPanel(g, x0, y0, POP_W, h, 14);
        }

        private function layoutCamPop():void
        {
            var i:int;
            var n:int = Cameras.COUNT;
            var x0:Number = _stageW - EDGE - POP_W;
            var th:Number = _tfCamT1.textHeight;
            var blockH:Number = 9 + th + 6;
            var block2H:Number = 5 + 1 + 12 + th + 6;   // margin + border + padding
            var h:Number = 6 + blockH + 3 * CAM_ROW + block2H + (n - 3) * CAM_ROW + 6;
            var y1:Number = _clY - 8;                   // main.js:456: r.top + 8 above
            if (_clX <= 0) y1 = _stageH - EDGE - 8;
            var y0:Number = y1 - h;
            _rCamPop = [x0, y0, x0 + POP_W, y0 + h];
            posField(_tfCamT1, x0 + 6 + 10, y0 + 6 + 9);
            var y:Number = y0 + 6 + blockH;
            _rCamItem = [];
            for (i = 0; i < n; i++)
            {
                if (i == 3) y += block2H;
                _rCamItem.push([x0 + 6, y, x0 + POP_W - 6, y + CAM_ROW]);
                var ntf:TextField = _tfCamName[i] as TextField;
                var nh:Number = ntf.textHeight;
                posField(ntf, x0 + 6 + 10, y + (CAM_ROW - nh) * 0.5);
                var kw:Number = Number(_camKbdW[i]);
                var kx:Number = x0 + POP_W - 6 - 10 - kw;
                _camKbdX[i] = kx;
                posFieldC(_tfCamKbd[i] as TextField, kx + kw * 0.5, y + CAM_ROW * 0.5);
                y += CAM_ROW;
            }
            posField(_tfCamT2, x0 + 6 + 10, y0 + 6 + blockH + 3 * CAM_ROW + 5 + 1 + 12);

            var g:Graphics = _camPopBg.graphics;
            g.clear();
            drawPopPanel(g, x0, y0, POP_W, h, 14);
            // .pop-title:not(:first-child) border-top
            var dy:Number = y0 + 6 + blockH + 3 * CAM_ROW + 5;
            g.beginFill(0xffffff, A_DIVIDER);
            g.drawRect(x0 + 6, dy, POP_W - 12, 1);
            g.endFill();
        }

        private function paintPopovers():void
        {
            if (_tpPop == null) return;
            var i:int;
            var show:Boolean = hudShown && !_fullMapOpen;
            _tpPop.visible = _tpOpen && show;
            _camPop.visible = _camOpen && show;
            // ---- teleport hover ------------------------------------------------
            var g:Graphics = _tpPopHover.graphics;
            g.clear();
            if (_tpOpen)
            {
                for (i = 0; i < 9; i++)
                {
                    if (_hover == String(_idTpItem[i])) fillHover(g, _rTpItem[i], 9);
                }
            }
            // ---- camera rows: the active preset is a white pill ------------------
            var cg:Graphics = _camPopHover.graphics;
            cg.clear();
            if (_camOpen)
            {
                for (i = 0; i < Cameras.COUNT; i++)
                {
                    if (i == _camIdx) fillRectRR(cg, _rCamItem[i], 9, C_TXT, 1);
                    else if (_hover == String(_idCamItem[i])) fillHover(cg, _rCamItem[i], 9);
                }
                for (i = 0; i < Cameras.COUNT; i++)
                {
                    if (String(CAM_KEYS[i]).length == 0) continue;
                    var kw:Number = Number(_camKbdW[i]);
                    if (i == _camIdx) drawKbdPlain(cg, Number(_camKbdX[i]), Number(_rCamItem[i][1]) + (CAM_ROW - KBD_H) * 0.5,
                                                  kw, KBD_H, 0x000000, 0.08);
                    else drawKbd(cg, Number(_camKbdX[i]), Number(_rCamItem[i][1]) + (CAM_ROW - KBD_H) * 0.5,
                                 kw, KBD_H, 0xffffff, 0.08, true);
                }
            }
            if (_camIdx != _camColIdx)
            {
                _camColIdx = _camIdx;
                for (i = 0; i < Cameras.COUNT; i++)
                {
                    var lit:Boolean = (i == _camIdx);
                    var ctf:TextField = _tfCamName[i] as TextField;
                    ctf.textColor = lit ? C_DARK : C_TXT;
                    if (String(CAM_KEYS[i]).length > 0)
                    {
                        var ktf:TextField = _tfCamKbd[i] as TextField;
                        ktf.textColor = lit ? 0x737373 : C_TXT2;
                    }
                }
            }
        }

        private function tpItemAt(x:Number, y:Number):int
        {
            for (var i:int = 0; i < 9; i++)
            {
                if (inRect(_rTpItem[i], x, y)) return i;
            }
            return -1;
        }

        private function camItemAt(x:Number, y:Number):int
        {
            for (var i:int = 0; i < Cameras.COUNT; i++)
            {
                if (inRect(_rCamItem[i], x, y)) return i;
            }
            return -1;
        }

        // ---- group C: the street-sign location badge ------------------------

        private function buildLocation():void
        {
            var i:int;
            _gBL = new Sprite();
            _locShape = new Shape();
            _gBL.addChild(_locShape);
            _tfPlace = makeField("", 11, C_PLACE_TXT, true, 1.1);     // 0.1em tracking
            _tfNear = makeField("NEAR", 11, C_NEAR_TXT, true, 0.66);
            _tfPlace.visible = false;
            _tfNear.visible = false;
            _gBL.addChild(_tfPlace);
            _gBL.addChild(_tfNear);
            _locSigns = [];
            for (i = 0; i < 3; i++)
            {
                var s:TextField = makeField("", 15, 0xffffff, true);
                s.visible = false;
                _locSigns.push(s);
                _gBL.addChild(s);
            }
            mount(_gBL);
        }

        // main.js:493-533, branch for branch.
        private function renderLocation(label:String):void
        {
            if (label == null) label = "";
            if (_locText != null && label == _locText) return;
            _locText = label;
            var place:String = "";
            var streets:String = label;
            var cut:int = label.indexOf(" \u00b7 ");
            if (cut >= 0)
            {
                place = label.substring(0, cut);
                streets = label.substring(cut + 3);
            }
            else if (_placeNames[label] || (label.indexOf(" & ") < 0 && !_roadNames[label]))
            {
                place = label;
                streets = "";
            }
            _locPlaceStr = place;
            _locNearOn = false;
            _locNames = [];
            if (streets.length > 0)
            {
                if (streets.substring(0, 5) == "near ")
                {
                    _locNearOn = true;
                    streets = streets.substring(5);
                }
                _locNames = streets.split(" & ");
            }
            layoutLocationBadge();
        }

        private function layoutLocationBadge():void
        {
            var i:int;
            var g:Graphics = _locShape.graphics;
            g.clear();
            // the badge is the column above NycMap's radar card (288x184 at
            // x 20, bottom 20): its own bottom edge sits LOC_GAP above it.
            var bottomY:Number = _stageH - EDGE - RADAR_H - LOC_GAP;
            var hasPlace:Boolean = _locPlaceStr.length > 0;
            var nNames:int = _locNames.length;
            if (nNames > _locSigns.length) nNames = _locSigns.length;

            var placeH:Number = 0;
            if (hasPlace)
            {
                setFieldText(_tfPlace, _locPlaceStr.toUpperCase());
                placeH = _tfPlace.textHeight;
            }
            _tfPlace.visible = hasPlace;

            var rowH:Number = 0;
            var pillW:Array = [];
            if (nNames > 0)
            {
                for (i = 0; i < _locSigns.length; i++)
                {
                    var sg:TextField = _locSigns[i] as TextField;
                    if (i < nNames)
                    {
                        setFieldText(sg, String(_locNames[i]));
                        sg.visible = true;
                        // .street-sign padding 9px 13px 7px
                        pillW.push(13 + sg.textWidth + 13);
                    }
                    else
                    {
                        sg.visible = false;
                        pillW.push(0);
                    }
                }
                rowH = 9 + (_locSigns[0] as TextField).textHeight + 7;
                _tfNear.visible = _locNearOn;
            }
            else
            {
                for (i = 0; i < _locSigns.length; i++)
                {
                    var hsg:TextField = _locSigns[i] as TextField;
                    hsg.visible = false;
                }
                _tfNear.visible = false;
            }

            var blockH:Number = (hasPlace ? placeH + 7 : 0) + rowH;
            if (blockH <= 0) return;
            var topY:Number = bottomY - blockH;
            if (hasPlace) posField(_tfPlace, EDGE, topY);
            if (nNames > 0)
            {
                var rowY:Number = hasPlace ? topY + placeH + 7 : topY;
                var x:Number = EDGE;
                if (_locNearOn)
                {
                    var nw:Number = _tfNear.textWidth;
                    posField(_tfNear, x, rowY + (rowH - _tfNear.textHeight) * 0.5);
                    x += nw + 6;
                }
                for (i = 0; i < nNames; i++)
                {
                    var pw:Number = Number(pillW[i]);
                    // sign face: #0b6a46 with the reference's 1.5 px inner outline
                    // 4 px in (outline-offset: -4px), radius 6
                    g.beginFill(C_SIGN, 1);
                    g.drawRoundRect(x, rowY, pw, rowH, 12, 12);
                    g.endFill();
                    g.lineStyle(1.5, 0xffffff, 0.92);
                    g.drawRoundRect(x + 4.75, rowY + 4.75, pw - 9.5, rowH - 9.5, 4, 4);
                    g.lineStyle(0);
                    posFieldC(_locSigns[i] as TextField, x + pw * 0.5, rowY + rowH * 0.5);
                    x += pw + 6;
                }
            }
        }

        // ---- group D: key hints + mode switcher -----------------------------

        private function buildBottomCentre():void
        {
            var i:int;
            _gBC = new Sprite();
            _hintShape = new Shape();
            _gBC.addChild(_hintShape);
            _hintK1 = [];
            _hintK2 = [];
            _hintLbl = [];
            for (i = 0; i < 4; i++)
            {
                var k1:TextField = makeField("W", 10.5, 0xffffff, true);
                var k2:TextField = makeField("S", 10.5, 0xffffff, true);
                var lb:TextField = makeField("Walk", 12, C_HINT_TXT, false);
                _hintK1.push(k1);
                _hintK2.push(k2);
                _hintLbl.push(lb);
                _gBC.addChild(k1);
                _gBC.addChild(k2);
                _gBC.addChild(lb);
            }
            _modeBg = new Shape();
            _modeInd = new Shape();
            _modeIcon = new Shape();
            _gBC.addChild(_modeBg);
            _gBC.addChild(_modeInd);
            _gBC.addChild(_modeIcon);
            _tfModeL = [];
            _tfModeK = [];
            _modeIconX = [];
            _modeKbdX = [];
            for (i = 0; i < 4; i++)
            {
                var ml:TextField = makeField(String(MODE_LABELS[i]), 13.5, C_TXT2, true);
                var mk:TextField = makeField(String(MODE_KEYS[i]), 10.5, C_TXT2, true);
                _tfModeL.push(ml);
                _tfModeK.push(mk);
                _modeIconX.push(0);
                _modeKbdX.push(0);
                _gBC.addChild(ml);
                _gBC.addChild(mk);
            }
            mount(_gBC);
        }

        private function rebuildHints():void
        {
            var i:int;
            var labels:Array = HINT_LABELS[_modeIdx] as Array;
            var k1:Array = HINT_K1[_modeIdx] as Array;
            var k2:Array = HINT_K2[_modeIdx] as Array;
            var y0:Number = _stageH - EDGE - MODE_PANEL_H - 10 - HINT_H;
            var p1:Array = [];
            var p2:Array = [];
            var lw:Array = [];
            var total:Number = 0;
            for (i = 0; i < 4; i++)
            {
                var t1:TextField = _hintK1[i] as TextField;
                var t2:TextField = _hintK2[i] as TextField;
                var tl:TextField = _hintLbl[i] as TextField;
                setFieldText(t1, String(k1[i]));
                setFieldText(t2, String(k2[i]));
                setFieldText(tl, String(labels[i]));
                var w1:Number = kbdW(t1);
                var w2:Number = (String(k2[i]).length > 0) ? kbdW(t2) : 0;
                p1.push(w1);
                p2.push(w2);
                lw.push(tl.textWidth);
                var hw:Number = w1;
                if (w2 > 0) hw += 3 + w2;
                hw += 4 + tl.textWidth;
                if (i > 0) total += 16;       // column-gap
                total += hw;
                t2.visible = w2 > 0;
            }
            var x:Number = Math.round(_stageW * 0.5 - total * 0.5);
            var g:Graphics = _hintShape.graphics;
            g.clear();
            for (i = 0; i < 4; i++)
            {
                var a:Number = Number(p1[i]);
                var b:Number = Number(p2[i]);
                drawKbd(g, x, y0, a, KBD_H, C_HINT_KBD, A_HINT_KBD, true);
                posFieldC(_hintK1[i] as TextField, x + a * 0.5, y0 + KBD_H * 0.5);
                x += a;
                if (b > 0)
                {
                    x += 3;
                    drawKbd(g, x, y0, b, KBD_H, C_HINT_KBD, A_HINT_KBD, true);
                    posFieldC(_hintK2[i] as TextField, x + b * 0.5, y0 + KBD_H * 0.5);
                    x += b;
                }
                x += 4;
                var lb:TextField = _hintLbl[i] as TextField;
                posField(lb, x, y0 + (KBD_H - lb.textHeight) * 0.5);
                x += Number(lw[i]) + 16;
            }
        }

        private function layoutMode():void
        {
            var i:int;
            var bw:Array = [];
            var sum:Number = 0;
            for (i = 0; i < 4; i++)
            {
                var kf:TextField = _tfModeK[i] as TextField;
                var lf:TextField = _tfModeL[i] as TextField;
                var kw:Number = kbdW(kf);
                // .mode-btn: padding 0 12 0 11, gap 8, .icon 20x20, kbd margin-left 2
                var w:Number = 11 + 20 + 8 + lf.textWidth + 8 + 2 + kw + 12;
                bw.push(w);
                sum += w;
            }
            var panelW:Number = 5 + sum + 2 * 3 + 5;
            var panelX:Number = Math.round((_stageW - panelW) * 0.5);
            var panelY:Number = _stageH - EDGE - MODE_PANEL_H;
            _rModePanel = [panelX, panelY, panelX + panelW, panelY + MODE_PANEL_H];
            var x:Number = panelX + 5;
            _rMode = [];
            for (i = 0; i < 4; i++)
            {
                var w2:Number = Number(bw[i]);
                var btnY:Number = panelY + 5;
                _rMode.push([x, btnY, x + w2, btnY + MODE_BTN_H]);
                _modeIconX[i] = x + 11;
                var kw2:Number = kbdW(_tfModeK[i] as TextField);
                _modeKbdX[i] = x + w2 - 12 - kw2;
                var lb:TextField = _tfModeL[i] as TextField;
                posField(lb, x + 11 + 20 + 8, btnY + MODE_BTN_H * 0.5 - lb.textHeight * 0.5);
                posFieldC(_tfModeK[i] as TextField, x + w2 - 12 - kw2 * 0.5, btnY + MODE_BTN_H * 0.5);
                x += w2 + 2;
            }
            _indY = panelY + 5;
            setIndicatorTarget(true);
            paintMode();
        }

        // Point the taxi-yellow pill at the active mode button. `snap` is the
        // resize path (placeModeIndicator's re-measure in main.js:641) and the
        // first layout; a mode CHANGE tweens from wherever the pill currently is.
        private function setIndicatorTarget(snap:Boolean):void
        {
            var r:Array = _rMode[_modeIdx];
            if (r == null) return;
            _indTX = Number(r[0]);
            _indTW = Number(r[2]) - Number(r[0]);
            if (snap)
            {
                _indX = _indTX;
                _indW = _indTW;
                _indFX = _indTX;
                _indFW = _indTW;
                _indT = IND_DUR;
            }
            else
            {
                _indFX = _indX;
                _indFW = _indW;
                _indT = 0;
            }
            paintIndicator();
        }

        // style.css:801 -- transform/width 0.45s cubic-bezier(0.22, 1, 0.36, 1).
        private function updateIndicator(dt:Number):void
        {
            _indT += dt;
            var p:Number = _indT / IND_DUR;
            if (p > 1) p = 1;
            var e:Number = easeGlide(p);
            _indX = _indFX + (_indTX - _indFX) * e;
            _indW = _indFW + (_indTW - _indFW) * e;
            paintIndicator();
            if (p >= 1)
            {
                _indT = IND_DUR;
                _indX = _indTX;
                _indW = _indTW;
                paintIndicator();
            }
        }

        private function paintIndicator():void
        {
            if (_modeInd == null || _indW <= 0) return;
            var g:Graphics = _modeInd.graphics;
            g.clear();
            g.beginFill(C_TAXI, 1);
            g.drawRoundRect(_indX, _indY, _indW, MODE_BTN_H, 24, 24);
            g.endFill();
        }

        private function paintMode():void
        {
            if (_modeBg == null) return;
            var i:int;
            var g:Graphics = _modeBg.graphics;
            g.clear();
            drawPanel(g, Number(_rModePanel[0]), Number(_rModePanel[1]), Number(_rModePanel[2]) - Number(_rModePanel[0]),
                      Number(_rModePanel[3]) - Number(_rModePanel[1]), R_PANEL);
            for (i = 0; i < 4; i++)
            {
                if (i != _modeIdx && _hover == String(_idMode[i])) fillHover(g, _rMode[i], 12);
            }
            // the kbd pills: the active button's is a dark tint on the taxi pill
            for (i = 0; i < 4; i++)
            {
                var kw:Number = kbdW(_tfModeK[i] as TextField);
                var act:Boolean = (i == _modeIdx);
                var ky:Number = Number(_rMode[i][1]) + MODE_BTN_H * 0.5 - KBD_H * 0.5;
                if (act) drawKbdPlain(g, Number(_modeKbdX[i]), ky, kw, KBD_H, C_INK, 0.10);
                else drawKbd(g, Number(_modeKbdX[i]), ky, kw, KBD_H, 0xffffff, 0.08, true);
            }
            var ig:Graphics = _modeIcon.graphics;
            ig.clear();
            for (i = 0; i < 4; i++)
            {
                drawIcon(ig, String(MODE_ICONS[i]), Number(_modeIconX[i]),
                         Number(_rMode[i][1]) + MODE_BTN_H * 0.5 - 10, 20,
                         (i == _modeIdx) ? C_INK : C_TXT2, 1.7);
            }
            if (_modeIdx != _moColIdx)
            {
                _moColIdx = _modeIdx;
                for (i = 0; i < 4; i++)
                {
                    var on:Boolean = (i == _modeIdx);
                    var mlf:TextField = _tfModeL[i] as TextField;
                    var mkf:TextField = _tfModeK[i] as TextField;
                    mlf.textColor = on ? C_INK : C_TXT2;
                    mkf.textColor = on ? C_INK62 : C_TXT2;
                }
            }
        }

        // ---- group E: gauge + camera switcher -------------------------------

        private function buildCluster():void
        {
            _gBR = new Sprite();
            _gbBg = new Shape();
            _gbHover = new Shape();
            _gbBar = new Shape();
            _gBR.addChild(_gbBg);
            _gBR.addChild(_gbHover);
            _gBR.addChild(_gbBar);
            _tfEnt = makeField("", 10.5, C_TXT3, true, 1.05);
            _tfAltL = makeField("ALT", 10.5, C_TXT3, true, 1.05);
            _tfAlt = makeField("0", 12, C_TXT2, true);
            _tfAltU = makeField("ft", 12, C_TXT2, true);
            _tfSpeed = makeField("0", 42, C_TXT, true);
            _tfUnit = makeField("MPH", 12, C_TXT3, true, 1.2);
            _tfCam = makeField("3rd-Person Chase", 13, C_TXT, true);
            _tfCamK = makeField("V", 10.5, C_TXT2, true);
            _tfAltL.visible = false;
            _tfAlt.visible = false;
            _tfAltU.visible = false;
            _gBR.addChild(_tfEnt);
            _gBR.addChild(_tfAltL);
            _gBR.addChild(_tfAlt);
            _gBR.addChild(_tfAltU);
            _gBR.addChild(_tfSpeed);
            _gBR.addChild(_tfUnit);
            _gBR.addChild(_tfCam);
            _gBR.addChild(_tfCamK);
            mount(_gBR);
        }

        private function layoutCluster():void
        {
            var lblH:Number = _tfEnt.textHeight;
            var spdH:Number = _tfSpeed.textHeight;
            // .gauge padding 13px 16px 15px; speed row margin-top 5; meter margin-top 12
            var gaugeH:Number = 13 + lblH + 5 + spdH + 12 + 4 + 15;
            // .camera-switch: border-top 1, padding 4, 36 px buttons
            var camH:Number = 1 + 4 + 36 + 4;
            var ch:Number = gaugeH + camH;
            var x0:Number = _stageW - EDGE - CLUSTER_W;
            var y0:Number = _stageH - EDGE - ch;
            _clX = x0;
            _clY = y0;
            _rCluster = [x0, y0, x0 + CLUSTER_W, y0 + ch];
            posField(_tfEnt, x0 + 16, y0 + 13);
            _spdX = x0 + 16;
            _spdY = y0 + 13 + lblH + 5;
            posField(_tfSpeed, _spdX, _spdY);
            posField(_tfUnit, _spdX + _tfSpeed.textWidth + 6, speedUnitY());
            _mtrX = x0 + 16;
            _mtrY = _spdY + spdH + 12;
            _mtrW = CLUSTER_W - 32;
            _altR = x0 + CLUSTER_W - 16;
            _altY = y0 + 13;
            _camRowY = y0 + gaugeH + 1 + 4;
            _rCamPrev = [x0 + 4, _camRowY, x0 + 4 + 36, _camRowY + 36];
            _rCamNext = [x0 + CLUSTER_W - 4 - 36, _camRowY, x0 + CLUSTER_W - 4, _camRowY + 36];
            _rCamCur = [x0 + 4 + 36 + 2, _camRowY, x0 + CLUSTER_W - 4 - 36 - 2, _camRowY + 36];

            var g:Graphics = _gbBg.graphics;
            g.clear();
            drawPanel(g, x0, y0, CLUSTER_W, ch, R_PANEL);
            g.beginFill(0xffffff, A_DIVIDER);
            g.drawRect(x0, y0 + gaugeH, CLUSTER_W, 1);
            g.endFill();
            drawIcon(g, "chevLeft", Number(_rCamPrev[0]) + 9, _camRowY + 9, 18, C_TXT2, 1.75);
            drawIcon(g, "chevRight", Number(_rCamNext[0]) + 9, _camRowY + 9, 18, C_TXT2, 1.75);
            // the speed meter's track (its fill is repainted per change)
            g.beginFill(0xffffff, 0.10);
            g.drawRoundRect(_mtrX, _mtrY, _mtrW, 4, 8, 8);
            g.endFill();
            _fillDrawn = -1;
        }

        // The camera switcher's centre button is a centred [icon name kbd] row,
        // so it is repainted whenever the name or the hover/open state moves.
        private function paintCluster():void
        {
            if (_gbHover == null) return;
            var g:Graphics = _gbHover.graphics;
            g.clear();
            if (_hover == "cp") fillHover(g, _rCamPrev, 10);
            if (_hover == "cn") fillHover(g, _rCamNext, 10);
            if (_hover == "cc" || _camOpen) fillHover(g, _rCamCur, 10);
            var nw:Number = _tfCam.textWidth;
            _camKW = kbdW(_tfCamK);
            var total:Number = 18 + 8 + nw + 8 + _camKW;
            var curX:Number = Number(_rCamCur[0]);
            var curW:Number = Number(_rCamCur[2]) - curX;
            _camIconX = curX + (curW - total) * 0.5;
            var iy:Number = _camRowY + 18 - 9;
            drawIcon(g, "camera", _camIconX, iy, 18, C_TXT3, 1.75);
            posField(_tfCam, _camIconX + 18 + 8, _camRowY + 18 - _tfCam.textHeight * 0.5);
            var kx:Number = _camIconX + 18 + 8 + nw + 8;
            drawKbd(g, kx, _camRowY + 18 - KBD_H * 0.5, _camKW, KBD_H, 0xffffff, 0.08, true);
            posFieldC(_tfCamK, kx + _camKW * 0.5, _camRowY + 18);
        }

        private function paintBar():void
        {
            if (_gbBar == null) return;
            var g:Graphics = _gbBar.graphics;
            g.clear();
            var fw:Number = _mtrW * _fill;
            if (fw <= 0.5) return;
            if (fw > _mtrW) fw = _mtrW;
            g.beginFill(C_TXT, 1);
            g.drawRoundRect(_mtrX, _mtrY, fw, 4, 8, 8);
            g.endFill();
        }

        // ====================================================================
        // Input
        // ====================================================================

        private function installInput():void
        {
            if (_evt == null) return;
            var self:NycHud = this;
            _evt.addEventListener(MouseEvent.MOUSE_DOWN, function (e:MouseEvent):void { self.onDown(e); });
            _evt.addEventListener(MouseEvent.MOUSE_MOVE, function (e:MouseEvent):void { self.onMove(e); });
            _evt.addEventListener(MouseEvent.MOUSE_UP, function (e:MouseEvent):void { self.onUp(e); });
        }

        private function onDown(e:MouseEvent):void
        {
            if (_fullMapOpen) return;
            var mx:Number = e.stageX;
            var my:Number = e.stageY;
            // 1. an open popover owns the press: inside it acts (or is swallowed
            //    on its padding/title), outside it closes and is consumed.
            if (_tpOpen)
            {
                if (inRect(_rTpPop, mx, my))
                {
                    var ti:int = tpItemAt(mx, my);
                    if (ti >= 0) _pressed = String(_idTpItem[ti]);
                    return;
                }
                _tpOpen = false;
                _pressed = "";
                _hover = "";
                paintToolbar();
                paintPopovers();
                return;
            }
            if (_camOpen)
            {
                if (inRect(_rCamPop, mx, my))
                {
                    var ci:int = camItemAt(mx, my);
                    if (ci >= 0) _pressed = String(_idCamItem[ci]);
                    return;
                }
                _camOpen = false;
                _pressed = "";
                _hover = "";
                paintToolbar();
                paintPopovers();
                paintCluster();
                return;
            }
            // 2. buttons (the eye only, once the HUD is hidden)
            var id:String = hitId(mx, my);
            _pressed = id;
            if (id.length > 0 && _hover != id)
            {
                _hover = id;
                paintHovers();
            }
        }

        private function onMove(e:MouseEvent):void
        {
            var h:String = hoverAt(e.stageX, e.stageY);
            if (h != _hover)
            {
                _hover = h;
                paintHovers();
            }
        }

        private function onUp(e:MouseEvent):void
        {
            var id:String = _pressed;
            _pressed = "";
            if (id == null || id.length == 0) return;
            // release-outside cancels (the pointer must still be over the control)
            if (hoverAt(e.stageX, e.stageY) != id) return;
            act(id);
        }

        private function act(id:String):void
        {
            var i:int;
            if (id == "eye")
            {
                if (onHudToggle != null) onHudToggle();
                return;
            }
            if (!hudShown) return;
            for (i = 0; i < 4; i++)
            {
                if (id == String(_idTime[i]))
                {
                    _timeIdx = i;
                    paintToolbar();
                    if (onTime != null) onTime(i);
                    return;
                }
            }
            if (id == "tp")
            {
                _tpOpen = !_tpOpen;
                _camOpen = false;
                _hover = "";
                paintToolbar();
                paintPopovers();
                return;
            }
            if (id == "map")
            {
                if (onOpenMap != null) onOpenMap();
                return;
            }
            if (id == "sound")
            {
                if (onSound != null) onSound();
                return;
            }
            for (i = 0; i < 4; i++)
            {
                if (id == String(_idMode[i]))
                {
                    if (onMode != null) onMode(String(MODES[i]));
                    return;
                }
            }
            if (id == "cp")
            {
                if (onCamera != null) onCamera(-1);
                return;
            }
            if (id == "cn")
            {
                if (onCamera != null) onCamera(1);
                return;
            }
            if (id == "cc")
            {
                _camOpen = !_camOpen;
                _tpOpen = false;
                _hover = "";
                paintPopovers();
                paintCluster();
                return;
            }
            for (i = 0; i < 9; i++)
            {
                if (id == String(_idTpItem[i]))
                {
                    _tpOpen = false;
                    _hover = "";
                    paintToolbar();
                    paintPopovers();
                    if (onTeleport != null) onTeleport(i);
                    return;
                }
            }
            for (i = 0; i < Cameras.COUNT; i++)
            {
                if (id == String(_idCamItem[i]))
                {
                    _camOpen = false;
                    _hover = "";
                    paintPopovers();
                    paintCluster();
                    if (onCameraPick != null)
                    {
                        var pr:Object = Cameras.PRESETS[i] as Object;
                        onCameraPick(String(pr["id"]));
                    }
                    return;
                }
            }
        }

        // The buttons a press may land on (no popover items).
        private function hitId(x:Number, y:Number):String
        {
            var i:int;
            if (inRect(_rEye, x, y)) return "eye";
            if (!hudShown) return "";
            for (i = 0; i < 4; i++)
            {
                if (inRect(_rTime[i], x, y)) return String(_idTime[i]);
            }
            if (inRect(_rTp, x, y)) return "tp";
            if (inRect(_rMap, x, y)) return "map";
            if (inRect(_rSound, x, y)) return "sound";
            for (i = 0; i < 4; i++)
            {
                if (inRect(_rMode[i], x, y)) return String(_idMode[i]);
            }
            if (inRect(_rCamPrev, x, y)) return "cp";
            if (inRect(_rCamCur, x, y)) return "cc";
            if (inRect(_rCamNext, x, y)) return "cn";
            return "";
        }

        // Everything the pointer can be over, popover rows included.
        private function hoverAt(x:Number, y:Number):String
        {
            if (_fullMapOpen) return "";
            if (_tpOpen)
            {
                if (!inRect(_rTpPop, x, y)) return "";
                var ti:int = tpItemAt(x, y);
                return ti >= 0 ? String(_idTpItem[ti]) : "";
            }
            if (_camOpen)
            {
                if (!inRect(_rCamPop, x, y)) return "";
                var ci:int = camItemAt(x, y);
                return ci >= 0 ? String(_idCamItem[ci]) : "";
            }
            return hitId(x, y);
        }

        private function paintHovers():void
        {
            paintToolbar();
            paintPopovers();
            paintMode();
            paintCluster();
        }

        private function inRect(r:Array, x:Number, y:Number):Boolean
        {
            if (r == null) return false;
            return x >= Number(r[0]) && x <= Number(r[2]) && y >= Number(r[1]) && y <= Number(r[3]);
        }

        // ====================================================================
        // Text helpers
        // ====================================================================

        // Every field is sized to its own text: a TextField clips to its box, so
        // the AIR default 100x100 would cut any wider label in half.
        private function makeField(t:String, size:Number, color:uint, bold:Boolean, ls:Number = 0):TextField
        {
            var tf:TextField = new TextField();
            var f:TextFormat = new TextFormat(FONT, size, color, bold);
            if (ls != 0) f.letterSpacing = ls;
            tf.defaultTextFormat = f;
            tf.selectable = false;
            tf.mouseEnabled = false;
            tf.multiline = false;
            tf.wordWrap = false;
            tf.autoSize = "none";
            tf.text = t;
            tf.width = tf.textWidth + 8;
            tf.height = tf.textHeight + 8;
            return tf;
        }

        private function setFieldText(tf:TextField, s:String):void
        {
            if (tf == null) return;
            if (tf.text == s) return;
            tf.text = s;
            tf.width = tf.textWidth + 8;
            tf.height = tf.textHeight + 8;
        }

        // The engine draws a field's glyph box 2 px in from its own origin (AIR's
        // default left/right margin), so every placement here is expressed in
        // GLYPH-BOX coordinates and converted once.
        private function posField(tf:TextField, gx:Number, gy:Number):void
        {
            if (tf == null) return;
            tf.x = gx - 2;
            tf.y = gy - 2;
        }

        private function posFieldC(tf:TextField, cx:Number, cy:Number):void
        {
            if (tf == null) return;
            tf.x = cx - tf.textWidth * 0.5 - 2;
            tf.y = cy - tf.textHeight * 0.5 - 2;
        }

        // kbd: min-width 19, padding 0 5, height 19, radius 5
        private function kbdW(tf:TextField):Number
        {
            if (tf == null) return 19;
            var w:Number = tf.textWidth + 10;
            return w < 19 ? 19 : w;
        }

        private function modeIndex(id:String):int
        {
            for (var i:int = 0; i < 4; i++)
            {
                if (String(MODES[i]) == id) return i;
            }
            return 1;
        }

        private function presetIndex(id:String):int
        {
            for (var i:int = 0; i < Cameras.COUNT; i++)
            {
                var pr:Object = Cameras.PRESETS[i] as Object;
                if (String(pr["id"]) == id) return i;
            }
            return 0;
        }

        // ====================================================================
        // Graphics helpers
        // ====================================================================

        // One panel: the flat --glass fill + 1 px --glass-border (no blur, no
        // grain, no inset highlight -- see the header's deviations).
        private function drawPanel(g:Graphics, x:Number, y:Number, w:Number, h:Number, r:Number):void
        {
            g.lineStyle(1, 0xffffff, A_BORDER);
            g.beginFill(C_GLASS, A_GLASS);
            g.drawRoundRect(x + 0.5, y + 0.5, w - 1, h - 1, (r - 0.5) * 2, (r - 0.5) * 2);
            g.endFill();
            g.lineStyle(0);
        }

        private function drawPopPanel(g:Graphics, x:Number, y:Number, w:Number, h:Number, r:Number):void
        {
            g.lineStyle(1, 0xffffff, A_BORDER);
            g.beginFill(C_GLASS_STRONG, A_GLASS_STRONG);
            g.drawRoundRect(x + 0.5, y + 0.5, w - 1, h - 1, (r - 0.5) * 2, (r - 0.5) * 2);
            g.endFill();
            g.lineStyle(0);
        }

        private function fillHover(g:Graphics, r:Array, rad:Number):void
        {
            g.beginFill(0xffffff, A_HOVER);
            g.drawRoundRect(Number(r[0]), Number(r[1]),
                            Number(r[2]) - Number(r[0]), Number(r[3]) - Number(r[1]),
                            rad * 2, rad * 2);
            g.endFill();
        }

        private function fillRectRR(g:Graphics, r:Array, rad:Number, c:uint, a:Number):void
        {
            g.beginFill(c, a);
            g.drawRoundRect(Number(r[0]), Number(r[1]),
                            Number(r[2]) - Number(r[0]), Number(r[3]) - Number(r[1]),
                            rad * 2, rad * 2);
            g.endFill();
        }

        // `.hint kbd` / `.tool-btn kbd`: radius 5, 1 px inset outline.
        private function drawKbd(g:Graphics, x:Number, y:Number, w:Number, h:Number,
                                 c:uint, a:Number, outline:Boolean):void
        {
            if (outline)
            {
                g.lineStyle(1, 0xffffff, 0.16);
                g.beginFill(c, a);
                g.drawRoundRect(x + 0.5, y + 0.5, w - 1, h - 1, 10, 10);
                g.endFill();
                g.lineStyle(0);
            }
            else
            {
                drawKbdPlain(g, x, y, w, h, c, a);
            }
        }

        private function drawKbdPlain(g:Graphics, x:Number, y:Number, w:Number, h:Number,
                                      c:uint, a:Number):void
        {
            g.beginFill(c, a);
            g.drawRoundRect(x, y, w, h, 10, 10);
            g.endFill();
        }

        // One 24-unit glyph grid scaled into an `s` px box around (x, y). Every
        // vertex below is the icon's own 24x24 viewBox from index.html's sprite,
        // re-drawn with Graphics primitives (no SVG here).
        private function drawIcon(g:Graphics, id:String, x:Number, y:Number, s:Number,
                                  color:uint, thick:Number):void
        {
            var k:Number = s / 24;
            var i:int;
            g.lineStyle(thick, color, 1, false, "normal", "round", "round");
            if (id == "walk")
            {
                g.drawCircle(x + 12 * k, y + 5.5 * k, 2.6 * k);
                g.moveTo(x + 12 * k, y + 8.6 * k);
                g.lineTo(x + 12 * k, y + 14.6 * k);
                g.moveTo(x + 8.6 * k, y + 10.6 * k);
                g.lineTo(x + 15.4 * k, y + 10.6 * k);
                g.moveTo(x + 12 * k, y + 14.6 * k);
                g.lineTo(x + 9 * k, y + 20.4 * k);
                g.moveTo(x + 12 * k, y + 14.6 * k);
                g.lineTo(x + 15 * k, y + 20.4 * k);
            }
            else if (id == "car")
            {
                g.moveTo(x + 7 * k, y + 11.5 * k);
                g.lineTo(x + 9 * k, y + 7 * k);
                g.lineTo(x + 15 * k, y + 7 * k);
                g.lineTo(x + 17 * k, y + 11.5 * k);
                g.drawRoundRect(x + 3.5 * k, y + 11.5 * k, 17 * k, 6 * k, 3 * k, 3 * k);
                g.drawCircle(x + 8 * k, y + 18.6 * k, 1.8 * k);
                g.drawCircle(x + 16 * k, y + 18.6 * k, 1.8 * k);
            }
            else if (id == "bike")
            {
                g.drawCircle(x + 6.5 * k, y + 16 * k, 3.7 * k);
                g.drawCircle(x + 17.5 * k, y + 16 * k, 3.7 * k);
                g.moveTo(x + 6.5 * k, y + 16 * k);
                g.lineTo(x + 11.5 * k, y + 9.5 * k);
                g.lineTo(x + 17.5 * k, y + 16 * k);
                g.moveTo(x + 9.5 * k, y + 9.5 * k);
                g.lineTo(x + 15.5 * k, y + 9.5 * k);
            }
            else if (id == "heli")
            {
                g.moveTo(x + 3 * k, y + 6.5 * k);
                g.lineTo(x + 21 * k, y + 6.5 * k);
                g.moveTo(x + 12 * k, y + 6.5 * k);
                g.lineTo(x + 12 * k, y + 10 * k);
                g.drawRoundRect(x + 6 * k, y + 10 * k, 11 * k, 6.5 * k, 6 * k, 6 * k);
                g.moveTo(x + 17 * k, y + 13.2 * k);
                g.lineTo(x + 22 * k, y + 13.2 * k);
                g.moveTo(x + 22 * k, y + 10.4 * k);
                g.lineTo(x + 22 * k, y + 15.6 * k);
                g.moveTo(x + 8 * k, y + 19.6 * k);
                g.lineTo(x + 15 * k, y + 19.6 * k);
                g.moveTo(x + 9.6 * k, y + 16.5 * k);
                g.lineTo(x + 9 * k, y + 19.6 * k);
                g.moveTo(x + 13.6 * k, y + 16.5 * k);
                g.lineTo(x + 14.2 * k, y + 19.6 * k);
            }
            else if (id == "golden")
            {
                // sun sitting on the horizon + three rays
                g.moveTo(x + 3 * k, y + 17 * k);
                g.lineTo(x + 21 * k, y + 17 * k);
                g.drawCircle(x + 12 * k, y + 13 * k, 4 * k);
                g.moveTo(x + 12 * k, y + 3.5 * k);
                g.lineTo(x + 12 * k, y + 6 * k);
                g.moveTo(x + 5 * k, y + 6 * k);
                g.lineTo(x + 6.8 * k, y + 7.8 * k);
                g.moveTo(x + 19 * k, y + 6 * k);
                g.lineTo(x + 17.2 * k, y + 7.8 * k);
            }
            else if (id == "sun")
            {
                g.drawCircle(x + 12 * k, y + 12 * k, 4.4 * k);
                for (i = 0; i < 8; i++)
                {
                    var an:Number = i * 0.7853981634;
                    var ux:Number = Math.cos(an);
                    var uy:Number = Math.sin(an);
                    g.moveTo(x + (12 + ux * 6.8) * k, y + (12 + uy * 6.8) * k);
                    g.lineTo(x + (12 + ux * 9.4) * k, y + (12 + uy * 9.4) * k);
                }
            }
            else if (id == "twilight")
            {
                // the sun below the horizon: a quadratic arch over the line
                g.moveTo(x + 3 * k, y + 16 * k);
                g.lineTo(x + 21 * k, y + 16 * k);
                g.moveTo(x + 7.2 * k, y + 16 * k);
                g.curveTo(x + 12 * k, y + 4 * k, x + 16.8 * k, y + 16 * k);
                g.moveTo(x + 12 * k, y + 3 * k);
                g.lineTo(x + 12 * k, y + 5 * k);
            }
            else if (id == "moon")
            {
                g.moveTo(x + 15 * k, y + 6 * k);
                g.curveTo(x + 8 * k, y + 7.5 * k, x + 8 * k, y + 12.5 * k);
                g.curveTo(x + 8 * k, y + 17.5 * k, x + 15 * k, y + 19 * k);
                g.curveTo(x + 11.5 * k, y + 16.5 * k, x + 11.5 * k, y + 12.5 * k);
                g.curveTo(x + 11.5 * k, y + 8.5 * k, x + 15 * k, y + 6 * k);
            }
            else if (id == "pin")
            {
                g.drawCircle(x + 12 * k, y + 9 * k, 3.8 * k);
                g.moveTo(x + 9.3 * k, y + 11.4 * k);
                g.lineTo(x + 12 * k, y + 20 * k);
                g.lineTo(x + 14.7 * k, y + 11.4 * k);
            }
            else if (id == "map")
            {
                g.moveTo(x + 3.5 * k, y + 7 * k);
                g.lineTo(x + 9 * k, y + 4.5 * k);
                g.lineTo(x + 15 * k, y + 7.5 * k);
                g.lineTo(x + 20.5 * k, y + 5 * k);
                g.lineTo(x + 20.5 * k, y + 17 * k);
                g.lineTo(x + 15 * k, y + 19.5 * k);
                g.lineTo(x + 9 * k, y + 16.5 * k);
                g.lineTo(x + 3.5 * k, y + 19 * k);
                g.lineTo(x + 3.5 * k, y + 7 * k);
                g.moveTo(x + 9 * k, y + 4.5 * k);
                g.lineTo(x + 9 * k, y + 16.5 * k);
                g.moveTo(x + 15 * k, y + 7.5 * k);
                g.lineTo(x + 15 * k, y + 19.5 * k);
            }
            else if (id == "eye" || id == "eyeOff")
            {
                g.moveTo(x + 2.5 * k, y + 12 * k);
                g.curveTo(x + 12 * k, y + 3.5 * k, x + 21.5 * k, y + 12 * k);
                g.curveTo(x + 12 * k, y + 20.5 * k, x + 2.5 * k, y + 12 * k);
                g.drawCircle(x + 12 * k, y + 12 * k, 2.9 * k);
                if (id == "eyeOff")
                {
                    g.moveTo(x + 4.5 * k, y + 4.5 * k);
                    g.lineTo(x + 19.5 * k, y + 19.5 * k);
                }
            }
            else if (id == "sound" || id == "soundOff")
            {
                g.moveTo(x + 3.5 * k, y + 9.5 * k);
                g.lineTo(x + 7.5 * k, y + 9.5 * k);
                g.lineTo(x + 12.5 * k, y + 5 * k);
                g.lineTo(x + 12.5 * k, y + 19 * k);
                g.lineTo(x + 7.5 * k, y + 14.5 * k);
                g.lineTo(x + 3.5 * k, y + 14.5 * k);
                g.lineTo(x + 3.5 * k, y + 9.5 * k);
                if (id == "sound")
                {
                    g.moveTo(x + 15.5 * k, y + 9 * k);
                    g.curveTo(x + 18 * k, y + 12 * k, x + 15.5 * k, y + 15 * k);
                    g.moveTo(x + 18 * k, y + 6.4 * k);
                    g.curveTo(x + 22 * k, y + 12 * k, x + 18 * k, y + 17.6 * k);
                }
                else
                {
                    g.moveTo(x + 15.5 * k, y + 9 * k);
                    g.lineTo(x + 20.5 * k, y + 15 * k);
                    g.moveTo(x + 20.5 * k, y + 9 * k);
                    g.lineTo(x + 15.5 * k, y + 15 * k);
                }
            }
            else if (id == "chevDown")
            {
                g.moveTo(x + 6 * k, y + 9 * k);
                g.lineTo(x + 12 * k, y + 15 * k);
                g.lineTo(x + 18 * k, y + 9 * k);
            }
            else if (id == "chevUp")
            {
                g.moveTo(x + 6 * k, y + 15 * k);
                g.lineTo(x + 12 * k, y + 9 * k);
                g.lineTo(x + 18 * k, y + 15 * k);
            }
            else if (id == "chevLeft")
            {
                g.moveTo(x + 15 * k, y + 5 * k);
                g.lineTo(x + 9 * k, y + 12 * k);
                g.lineTo(x + 15 * k, y + 19 * k);
            }
            else if (id == "chevRight")
            {
                g.moveTo(x + 9 * k, y + 5 * k);
                g.lineTo(x + 15 * k, y + 12 * k);
                g.lineTo(x + 9 * k, y + 19 * k);
            }
            else if (id == "camera")
            {
                g.drawRoundRect(x + 3 * k, y + 8 * k, 18 * k, 10 * k, 4 * k, 4 * k);
                g.drawCircle(x + 12 * k, y + 13 * k, 3.2 * k);
                g.moveTo(x + 9 * k, y + 8 * k);
                g.lineTo(x + 10.5 * k, y + 5 * k);
                g.lineTo(x + 13.5 * k, y + 5 * k);
                g.lineTo(x + 15 * k, y + 8 * k);
            }
            g.lineStyle(0);
        }

        // CSS cubic-bezier(0.22, 1, 0.36, 1) evaluated the way the browser does:
        // solve x(s) = t for the parameter, then return y(s). Both x and y are
        // monotonic over these control points, so a bisection finds s.
        private static function easeGlide(t:Number):Number
        {
            if (t <= 0) return 0;
            if (t >= 1) return 1;
            var lo:Number = 0;
            var hi:Number = 1;
            var s:Number = t;
            for (var i:int = 0; i < 18; i++)
            {
                s = (lo + hi) * 0.5;
                if (bezX(s) < t) lo = s;
                else hi = s;
            }
            return bezY(s);
        }

        private static function bezX(s:Number):Number
        {
            var u:Number = 1 - s;
            return 3 * u * u * s * 0.22 + 3 * u * s * s * 0.36 + s * s * s;
        }

        private static function bezY(s:Number):Number
        {
            var u:Number = 1 - s;
            return 3 * u * u * s + 3 * u * s * s + s * s * s;
        }
    }
}
