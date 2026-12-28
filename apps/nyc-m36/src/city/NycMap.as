// NycMap -- the minimap radar card and the full-screen map modal: the port of
// slop-newyork's js/nyc-map.js (renderMinimap / renderFullMap / renderFullMapStatic
// / drawWorld / drawRoute / drawWaypoint / drawPlayerArrow / drawScaleBar) over the
// m36 midtown fixture.
//
// WHAT IS DRAWN, AND FROM WHAT. The reference's world layers come from
// js/nyc-geodata.js + city-config.js: the Manhattan coastline, 25 piers, six outer
// island polygons, shore highways, six bridges, Central Park's lawns/drives/ponds,
// 13 landmark lots, 2691 blocks, ~37k footprints, and an anchor table of 2846 road
// label runs. The midtown fixture carries none of those place-based layers, so the
// map is drawn from what it DOES carry: land, 5 park rings, the 354 curb blocks, the
// 15 avenues and 32 streets, the 3384 building footprints in the reference's three
// height tones, the 9 teleport anchors as blips, the GPS route, the waypoint and the
// player. drawRoadLabels (names along their courses) is not ported -- the fixture
// has no anchor table, and that layer IS the table.
//
// PROJECTION. Both maps face grid north: +x right, +z down, no rotation, exactly the
// reference's MapView (nyc-map.js:340-375). drawWorld() runs in the target's pixel
// space through one scalar transform (px = _wX0 + x * _wS, py = _wY0 + z * _wS) --
// the AS3 stand-in for the reference's single canvas setTransform -- and every
// stroke width is computed in those same pixels, so the world layer and the
// screen-space overlays cannot drift apart.
//
// ANGLES. camAngle = atan2(look.x - eye.x, look.z - eye.z) (from +z toward +x) and
// heading 0 = +z, PI = -z, the reference's own convention. The cone and the arrow
// art is drawn pointing UP and rotated by (-angle + PI), which is the same mapping
// canvas rotate() performs; Flash's DisplayObject.rotation takes degrees, so the
// conversion happens once, at the assignment.
//
// COST. refresh() runs every frame. The radar's world layer lives in a BitmapData
// cache covering twice the card's world extent (so the player can move without a
// repaint) at 2x resolution and is rebuilt only past the reference's hysteresis
// (12 % scale drift or within 8 px of the cached edge). The card Sprite carries a
// scrollRect clip, so the oversized cache can be moved by two float writes per frame
// with no per-frame pixel copy. The full map keeps the same split as the reference:
// a stage-sized BitmapData for the static layer, rebuilt only when the view, the
// size or the search changes, plus a per-frame overlay Shape for the route, the
// waypoint, the pulsing blip and the arrow.
package city
{
    import flash.display.Bitmap;
    import flash.display.BitmapData;
    import flash.display.Graphics;
    import flash.display.Shape;
    import flash.display.Sprite;
    import flash.events.EventDispatcher;
    import flash.events.MouseEvent;
    import flash.geom.Rectangle;
    import flash.text.TextField;
    import flash.text.TextFormat;

    public class NycMap
    {
        // ---- reference constants (nyc-map.js:36-39) ---------------------------
        public static const RADAR_SCALE:Number = 0.32;    // radar px per metre on the ground
        public static const MIN_ZOOM:Number = 0.015;      // full map px per metre floor
        public static const MAX_ZOOM:Number = 3.0;        // full map px per metre ceiling
        public static const GRID_BEARING:Number = 29.02;  // Manhattan grid north, deg east of true north

        // ---- minimap card geometry (css/style.css .radar) --------------------
        public static const RADAR_W:Number = 288;
        public static const RADAR_H:Number = 184;
        public static const EDGE:Number = 20;

        // The reference's MAP palette (nyc-map.js:44-72).
        private static const C_WATER:uint = 0x0a1118;
        private static const C_LAND:uint = 0x151a20;
        private static const C_STREET:uint = 0x363f4b;
        private static const C_BLOCK:uint = 0x1c2128;
        private static const C_BLOCK_EDGE:uint = 0x272e37;
        private static const C_PARK:uint = 0x19301f;
        private static const C_BLD0:uint = 0x242a32;
        private static const C_BLD1:uint = 0x2b323c;
        private static const C_BLD2:uint = 0x343c48;
        private static const C_BLD_EDGE:uint = 0x171b21;
        private static const C_HALO:uint = 0x080b0f;      // rgba(8, 11, 15, 0.9)
        private static const C_ROUTE:uint = 0xffc21a;      // taxi yellow
        private static const C_SEARCH:uint = 0x5fd0ff;     // cyan
        private static const C_PANEL:uint = 0x12161c;
        private static const C_TEXT:uint = 0xf6f5f2;
        private static const C_TEXT2:uint = 0xc9d2e0;
        private static const C_TEXT3:uint = 0x8a93a3;
        private static const C_NEEDLE_N:uint = 0xf05a4f;
        private static const C_NEEDLE_S:uint = 0xb8bec8;

        // ---- tunables ---------------------------------------------------------
        // Cache resolution of the radar's world layer (the card itself is 1x stage
        // pixels; the cache is CACHE_DPR x and covers CACHE_DPR x the card's world
        // extent, the reference's bw*2 / w*2 split at nyc-map.js:1005-1008).
        private static const CACHE_DPR:Number = 2;
        // Footprints are polygons at or above this zoom and bounding rectangles
        // below it: at 0.35 px/m a 30 m building is 10 px, where the difference
        // between a ring and its box is invisible and the box is one fillRect.
        private static const POLY_SCALE:Number = 0.35;
        // Full map chrome geometry.
        private static const BTN_S:Number = 36;
        private static const BTN_GAP:Number = 8;
        private static const BTN_X0:Number = 56;    // from the right edge
        private static const BTN_Y0:Number = 104;
        private static const COMPASS_Y:Number = 70;
        private static const COMPASS_R:Number = 20;
        private static const SEARCH_X:Number = 20;
        private static const SEARCH_Y:Number = 56;
        private static const SEARCH_W:Number = 320;
        private static const SEARCH_H:Number = 34;
        // Tap/click threshold: a release within 5 px of the press is a click, not a
        // pan (nyc-map.js:592).
        private static const CLICK_SLOP:Number = 5;
        // FOV cone (nyc-map.js:1062-1071): radius 58 px from radius 2, wedge from
        // -0.72 PI to -0.28 PI in art space.
        private static const CONE_PX:int = 128;
        private static const CONE_R:Number = 58;
        // Characters accepted by keyChar().
        private static const LETTERS:String = "abcdefghijklmnopqrstuvwxyz";
        private static const DIGITS:String = "0123456789";

        // ---- public state -----------------------------------------------------
        public var isOpen:Boolean = false;            // full-screen map modal open
        public var waypoint:Object = null;            // { x, z, name } GPS route target
        public var onTeleport:Function = null;        // function(x:Number, z:Number):void
        public var onOpenChange:Function = null;      // function(open:Boolean):void
        public var hudVisible:Boolean = true;         // false = clean view: hide the card

        // ---- shared -----------------------------------------------------------
        private var _data:CityData;
        private var _places:NycPlaces;
        private var _root:Sprite;
        private var _evt:EventDispatcher;
        private var _stageW:Number = 1280;
        private var _stageH:Number = 720;
        private var _time:Number = 0;

        // The active entity + camera of the last refresh(); open() and the modal's
        // header read these, so neither needs a Controllers/Cameras reference.
        private var _px:Number = 0;
        private var _pz:Number = 0;
        private var _py:Number = 0;
        private var _heading:Number = 0;
        private var _camAngle:Number = 0;

        // Per-block world bounds (parallel to CityData.blocks) and the per-building
        // height tone, computed once: both caches cull against them every bake.
        private var _blkMinX:Vector.<Number>;
        private var _blkMaxX:Vector.<Number>;
        private var _blkMinZ:Vector.<Number>;
        private var _blkMaxZ:Vector.<Number>;
        private var _bldTone:Vector.<Number>;

        // World -> target pixel transform of the bake in progress.
        private var _wS:Number = 1;
        private var _wX0:Number = 0;
        private var _wY0:Number = 0;

        // Scratch rectangles (no per-frame allocation).
        private var _rect:Rectangle = null;
        private var _rectFull:Rectangle = null;
        private var _rectCache:Rectangle = null;

        // ---- radar card -------------------------------------------------------
        private var _card:Sprite = null;
        private var _cardBg:Shape = null;
        private var _cacheShape:Shape = null;
        private var _cacheBD:BitmapData = null;
        private var _cacheBmp:Bitmap = null;
        private var _radarOverlay:Shape = null;
        private var _radarCone:Sprite = null;
        private var _coneBD:BitmapData = null;
        private var _radarArrow:Sprite = null;
        private var _radarFrame:Shape = null;
        private var _tfN:TextField = null;
        private var _tfM:TextField = null;
        private var _cacheW:int = 0;
        private var _cacheH:int = 0;
        private var _miniScale:Number = RADAR_SCALE;
        private var _hasCache:Boolean = false;
        private var _cCx:Number = 0;                  // cache view centre / scale
        private var _cCz:Number = 0;
        private var _cS:Number = RADAR_SCALE;
        // Last-drawn radar state: the reference skips a frame whose motion is below
        // 0.05 px / 1e-4 scale / 0.002 rad (nyc-map.js:1016-1018).
        private var _drawn:Boolean = false;
        private var _dPx:Number = 0;
        private var _dPz:Number = 0;
        private var _dScale:Number = 0;
        private var _dCam:Number = 0;
        private var _dHead:Number = 0;
        private var _dWpX:Number = 0;
        private var _dWpZ:Number = 0;
        private var _dHasWp:Boolean = false;

        // ---- full map modal ---------------------------------------------------
        private var _modal:Sprite = null;
        private var _modalBg:Shape = null;
        private var _mapBmp:Bitmap = null;
        private var _mapBD:BitmapData = null;
        private var _flShape:Shape = null;
        private var _flOverlay:Shape = null;
        private var _flArrow:Sprite = null;
        private var _chrome:Shape = null;
        private var _tfTitle:TextField = null;
        private var _tfSearch:TextField = null;
        private var _tfPlayer:TextField = null;
        private var _tfHover:TextField = null;
        private var _tfCounts:TextField = null;
        private var _tfScale:TextField = null;
        private var _btnTf:Array = null;
        private var _mapW:int = 0;
        private var _mapH:int = 0;
        // View state: world centre + px per metre (the reference opens at 0.22).
        private var _vCx:Number = 0;
        private var _vCz:Number = 0;
        private var _zoom:Number = 0.22;
        // Static-cache key, compared numerically (no per-frame string).
        private var _stCx:Number = 1000000000;
        private var _stCz:Number = 1000000000;
        private var _stZoom:Number = -1;
        private var _stW:Number = -1;
        private var _stH:Number = -1;
        private var _stQuery:String = null;
        // Pan / click state.
        private var _panning:Boolean = false;
        private var _dragMoved:Boolean = false;
        private var _panX:Number = 0;
        private var _panY:Number = 0;
        private var _panCx:Number = 0;
        private var _panCz:Number = 0;
        private var _pressedBtn:int = -1;
        private var _chromeZoom:Number = -1;
        // Search state.
        private var _query:String = "";
        private var _hlKey:String = "";
        private var _hlRoads:Array = null;
        private var _hlLm:int = -1;
        private var _hoverLm:int = -1;
        private var _placeholder:String = "Search streets & landmarks\u2026";
        private var _hintIdle:String = "Click anywhere to teleport & set your GPS route \u00b7 Drag to pan \u00b7 Scroll to zoom \u00b7 M / Esc to close";
        private var _playerText:String = null;
        private var _hoverText:String = null;

        public function NycMap(data:CityData, places:NycPlaces, stage:Sprite)
        {
            _data = data;
            _places = places;
            _root = stage;
            _rect = new Rectangle(0, 0, 1, 1);
            _rectFull = new Rectangle(0, 0, 1280, 720);
            _rectCache = new Rectangle(0, 0, 1, 1);      // sized in buildRadar
            resolveDispatcher();
            precompute();
            _placeholder = "Search " + (_places != null ? _places.roads().length : 0)
                + " streets & landmarks\u2026";
            buildRadar();
            buildModal();
            layoutCard();
            installInput();
        }

        // The listeners go on the Stage, like every other pointer consumer in this
        // kit (UiApp.mount, NycM36.installCameraInput): a MOUSE_DOWN over empty space
        // is dispatched to the Stage itself and never reaches the app's own Sprite.
        private function resolveDispatcher():void
        {
            var st:Object = _root != null ? _root.stage : null;
            if (st != null) _evt = st as EventDispatcher;
            if (_evt == null) _evt = _root as EventDispatcher;
        }

        // Block bounds + building height tones, once.
        private function precompute():void
        {
            var i:int;
            var j:int;
            var nb:int = (_data != null && _data.blocks != null) ? _data.blocks.length : 0;
            _blkMinX = new Vector.<Number>(nb, true);
            _blkMaxX = new Vector.<Number>(nb, true);
            _blkMinZ = new Vector.<Number>(nb, true);
            _blkMaxZ = new Vector.<Number>(nb, true);
            for (i = 0; i < nb; i++)
            {
                var ring:Array = _data.blocks[i] as Array;
                var x0:Number = Number.MAX_VALUE;
                var x1:Number = -Number.MAX_VALUE;
                var z0:Number = Number.MAX_VALUE;
                var z1:Number = -Number.MAX_VALUE;
                for (j = 0; j + 1 < ring.length; j += 2)
                {
                    var x:Number = Number(ring[j]);
                    var z:Number = Number(ring[j + 1]);
                    if (x < x0) x0 = x;
                    if (x > x1) x1 = x;
                    if (z < z0) z0 = z;
                    if (z > z1) z1 = z;
                }
                _blkMinX[i] = x0;
                _blkMaxX[i] = x1;
                _blkMinZ[i] = z0;
                _blkMaxZ[i] = z1;
            }
            var n:int = (_data != null) ? _data.buildingCount : 0;
            _bldTone = new Vector.<Number>(n, true);
            for (i = 0; i < n; i++)
            {
                var b:Object = _data.buildings[i] as Object;
                var hh:Number = Number(b["h"]);
                // The reference's three tones: h <= 45, 45 < h <= 95, h > 95.
                _bldTone[i] = hh <= 45 ? 0 : (hh <= 95 ? 1 : 2);
            }
        }

        // ------------------------------------------------------------ lifecycle

        public function setStageSize(w:Number, h:Number):void
        {
            _stageW = w;
            _stageH = h;
            layoutCard();
            if (_modal != null)
            {
                layoutModal();
                forceStatic();
            }
        }

        public function open():void
        {
            if (isOpen) return;
            isOpen = true;
            // The reference centres the view on the active entity at zoom 0.22
            // (nyc-map.js:686-704); _px/_pz are the last refresh()'s values.
            _vCx = _px;
            _vCz = _pz;
            _zoom = 0.22;
            _panning = false;
            _dragMoved = false;
            _pressedBtn = -1;
            _hoverLm = -1;
            _hoverText = _hintIdle;
            if (_tfHover != null) _tfHover.text = _hintIdle;
            if (_modal != null) _modal.visible = true;
            layoutModal();
            forceStatic();
            if (onOpenChange != null) onOpenChange(true);
        }

        public function close():void
        {
            if (!isOpen) return;
            isOpen = false;
            _panning = false;
            _dragMoved = false;
            _pressedBtn = -1;
            if (_modal != null) _modal.visible = false;
            if (onOpenChange != null) onOpenChange(false);
        }

        public function toggle():void
        {
            if (isOpen) close();
            else open();
        }

        // True when the point is over the minimap card (and the HUD is shown) or the
        // full map is open, which covers and takes the whole stage. Read by the orbit
        // camera (it must not start a drag under the card) and by the HUD (whose own
        // hit tests must ignore it).
        public function blocksPointer(x:Number, y:Number):Boolean
        {
            if (isOpen) return true;
            if (hudVisible)
            {
                var x0:Number = EDGE;
                var y0:Number = _stageH - EDGE - RADAR_H;
                if (x >= x0 && x <= x0 + RADAR_W && y >= y0 && y <= y0 + RADAR_H) return true;
            }
            return false;
        }

        // ------------------------------------------------------------ per frame

        // Called every frame after the controllers and the camera have updated.
        public function refresh(dt:Number, ctl:Controllers, cam:Cameras):void
        {
            _time += dt;
            if (ctl != null)
            {
                var ent:PlayerEntity = ctl.getActiveEntity();
                if (ent != null)
                {
                    _px = ent.x;
                    _pz = ent.z;
                    _py = ent.y;
                    _heading = ent.heading;
                }
            }
            if (cam != null)
            {
                // The reference's camAngle: bearing from +z toward +x (nyc-map.js:988).
                _camAngle = Math.atan2(cam.lookX - cam.currentX, cam.lookZ - cam.currentZ);
            }
            if (isOpen) renderFullMap();
            else renderMinimap();
        }

        // 'You are at ' + the reference's getLocationLabel for the active entity.
        public function playerLabel(ctl:Controllers, cam:Cameras):String
        {
            var px:Number = _px;
            var pz:Number = _pz;
            if (ctl != null)
            {
                var ent:PlayerEntity = ctl.getActiveEntity();
                if (ent != null)
                {
                    px = ent.x;
                    pz = ent.z;
                }
            }
            var lbl:String = _places != null ? _places.label(px, pz) : "New York City";
            return "You are at " + lbl;
        }

        // -------------------------------------------------------- keyboard: search

        // A flash.ui.Keyboard key code: A-Z (65..90), 0-9 (48..57), SPACE (32),
        // BACKSPACE (8). Returns true when the modal swallowed the keystroke.
        // Batch 26: the host closes the modal on M only while the search box is
        // empty (reference nyc-map.js:545 "KeyM && !isTypingInField"); with a
        // query present M is a typed letter, as in a focused field.
        public function hasQuery():Boolean
        {
            return _query.length > 0;
        }

        public function keyChar(code:int):Boolean
        {
            if (!isOpen) return false;
            if (code == 8)
            {
                if (_query.length > 0) _query = _query.substring(0, _query.length - 1);
                applySearch();
                return true;
            }
            if (code == 32)
            {
                if (_query.length < 32) _query += " ";
                applySearch();
                return true;
            }
            if (code >= 65 && code <= 90)
            {
                if (_query.length < 32) _query += LETTERS.charAt(code - 65);
                applySearch();
                return true;
            }
            if (code >= 48 && code <= 57)
            {
                if (_query.length < 32) _query += DIGITS.charAt(code - 48);
                applySearch();
                return true;
            }
            return false;
        }

        // ------------------------------------------------------------- input

        private function installInput():void
        {
            if (_evt == null) return;
            var self:NycMap = this;
            _evt.addEventListener(MouseEvent.MOUSE_DOWN, function (e:MouseEvent):void { self.onDown(e); });
            _evt.addEventListener(MouseEvent.MOUSE_MOVE, function (e:MouseEvent):void { self.onMove(e); });
            _evt.addEventListener(MouseEvent.MOUSE_UP, function (e:MouseEvent):void { self.onUp(e); });
            _evt.addEventListener(MouseEvent.MOUSE_WHEEL, function (e:MouseEvent):void { self.onWheel(e); });
        }

        private function onDown(e:MouseEvent):void
        {
            var mx:Number = e.stageX;
            var my:Number = e.stageY;
            _panX = mx;
            _panY = my;
            if (!isOpen)
            {
                // A press on the card opens the modal (the reference's
                // #minimap-card click -> toggleFullMap(true), nyc-map.js:491).
                if (hudVisible && inCard(mx, my)) open();
                return;
            }
            var bi:int = buttonAt(mx, my);
            if (bi >= 0)
            {
                _pressedBtn = bi;
                return;
            }
            if (!e.buttonDown) return;
            _panning = true;
            _dragMoved = false;
            _panCx = _vCx;
            _panCz = _vCz;
        }

        private function onMove(e:MouseEvent):void
        {
            if (!isOpen) return;
            var mx:Number = e.stageX;
            var my:Number = e.stageY;
            if (_panning)
            {
                var dx:Number = mx - _panX;
                var dy:Number = my - _panY;
                if (!_dragMoved && dx * dx + dy * dy > CLICK_SLOP * CLICK_SLOP) _dragMoved = true;
                if (_dragMoved)
                {
                    _vCx = _panCx - dx / _zoom;
                    _vCz = _panCz - dy / _zoom;
                    clampView();
                }
                return;
            }
            // Hover read-out: the reference's #fullmap-hover-info (nyc-map.js:571-582).
            var wx:Number = _vCx + (mx - _stageW * 0.5) / _zoom;
            var wz:Number = _vCz + (my - _stageH * 0.5) / _zoom;
            setHover(wx, wz);
        }

        private function onUp(e:MouseEvent):void
        {
            if (!isOpen) return;
            if (_pressedBtn >= 0)
            {
                var bi:int = _pressedBtn;
                _pressedBtn = -1;
                if (buttonAt(e.stageX, e.stageY) == bi) pressButton(bi);
                return;
            }
            if (!_panning) return;
            _panning = false;
            var dx:Number = e.stageX - _panX;
            var dy:Number = e.stageY - _panY;
            if (_dragMoved || dx * dx + dy * dy > CLICK_SLOP * CLICK_SLOP) return;
            // A click (not a drag): teleport there and set the GPS waypoint
            // (nyc-map.js:585-606).
            var wx:Number = _vCx + (e.stageX - _stageW * 0.5) / _zoom;
            var wz:Number = _vCz + (e.stageY - _stageH * 0.5) / _zoom;
            teleportTo(wx, wz);
        }

        private function onWheel(e:MouseEvent):void
        {
            if (!isOpen) return;
            // reference: deltaY < 0 (scroll up) zooms in by 1.18. AIR's wheel delta is
            // positive scrolling UP, hence the sign flip (same convention as
            // NycM36's camera wheel handler).
            var f:Number = e.delta > 0 ? 1.18 : 1.0 / 1.18;
            // Anchored on the cursor: the world point under the pointer must not move
            // (nyc-map.js:624-638).
            var mx:Number = e.stageX;
            var my:Number = e.stageY;
            var wx:Number = _vCx + (mx - _stageW * 0.5) / _zoom;
            var wz:Number = _vCz + (my - _stageH * 0.5) / _zoom;
            var nz:Number = _zoom * f;
            if (nz < MIN_ZOOM) nz = MIN_ZOOM;
            else if (nz > MAX_ZOOM) nz = MAX_ZOOM;
            _zoom = nz;
            _vCx = wx - (mx - _stageW * 0.5) / nz;
            _vCz = wz - (my - _stageH * 0.5) / nz;
            clampView();
        }

        private function inCard(x:Number, y:Number):Boolean
        {
            var y0:Number = _stageH - EDGE - RADAR_H;
            return x >= EDGE && x <= EDGE + RADAR_W && y >= y0 && y <= y0 + RADAR_H;
        }

        // Button rects, in the order drawn: zoom in, zoom out, centre, fit all.
        private function buttonAt(x:Number, y:Number):int
        {
            var bx:Number = _stageW - BTN_X0;
            if (x < bx || x > bx + BTN_S) return -1;
            for (var i:int = 0; i < 4; i++)
            {
                var by:Number = BTN_Y0 + i * (BTN_S + BTN_GAP);
                if (y >= by && y <= by + BTN_S) return i;
            }
            return -1;
        }

        private function pressButton(i:int):void
        {
            if (i == 0)
            {
                _zoom *= 1.45;
                if (_zoom > MAX_ZOOM) _zoom = MAX_ZOOM;
            }
            else if (i == 1)
            {
                _zoom /= 1.45;
                if (_zoom < MIN_ZOOM) _zoom = MIN_ZOOM;
            }
            else if (i == 2)
            {
                _vCx = _px;
                _vCz = _pz;
                _zoom = 0.9;
            }
            else if (i == 3)
            {
                // Fit the whole fixture window with the reference's 1.15 / 1.06
                // margins (nyc-map.js:516-521, over ISLAND_BOUNDS there).
                var x0:Number = _places != null ? _places.windowX0 : -900;
                var x1:Number = _places != null ? _places.windowX1 : 900;
                var z0:Number = _places != null ? _places.windowZ0 : -1500;
                var z1:Number = _places != null ? _places.windowZ1 : 950;
                _vCx = (x0 + x1) * 0.5;
                _vCz = (z0 + z1) * 0.5;
                var zx:Number = _stageW / ((x1 - x0) * 1.15);
                var zz:Number = _stageH / ((z1 - z0) * 1.06);
                var fit:Number = zx < zz ? zx : zz;
                if (fit < MIN_ZOOM) fit = MIN_ZOOM;
                else if (fit > MAX_ZOOM) fit = MAX_ZOOM;
                _zoom = fit;
            }
            clampView();
        }

        // Keep the fixture window in reach: the reference's panning is free, but a
        // map that can be dragged out of the window forever reads as a bug.
        private function clampView():void
        {
            var x0:Number = _places != null ? _places.windowX0 : -900;
            var x1:Number = _places != null ? _places.windowX1 : 900;
            var z0:Number = _places != null ? _places.windowZ0 : -1500;
            var z1:Number = _places != null ? _places.windowZ1 : 950;
            var cx0:Number = (x0 + x1) * 0.5;
            var cz0:Number = (z0 + z1) * 0.5;
            var hw:Number = (x1 - x0) * 0.5;
            var hh:Number = (z1 - z0) * 0.5;
            if (_vCx < cx0 - hw) _vCx = cx0 - hw;
            else if (_vCx > cx0 + hw) _vCx = cx0 + hw;
            if (_vCz < cz0 - hh) _vCz = cz0 - hh;
            else if (_vCz > cz0 + hh) _vCz = cz0 + hh;
        }

        private function teleportTo(wx:Number, wz:Number):void
        {
            if (_places != null)
            {
                var p:Object = _places.clampToMap(wx, wz);
                wx = Number(p["x"]);
                wz = Number(p["z"]);
            }
            waypoint = { x: wx, z: wz, name: _places != null ? _places.label(wx, wz) : "" };
            if (onTeleport != null) onTeleport(wx, wz);
        }

        // ------------------------------------------------------------- search

        private function applySearch():void
        {
            var q:String = _query;
            while (q.length > 0 && q.charAt(0) == " ") q = q.substring(1);
            while (q.length > 0 && q.charAt(q.length - 1) == " ") q = q.substring(0, q.length - 1);
            _hlKey = q.toLowerCase();
            _hlRoads = null;
            _hlLm = -1;
            if (_hlKey.length > 0 && _places != null)
            {
                var li:int = _places.matchLandmark(_hlKey);
                if (li >= 0)
                {
                    // A landmark wins: centre on it and zoom to at least 0.9
                    // (nyc-map.js:660-662).
                    _hlLm = li;
                    _vCx = Number(NycPlaces.LM_X[li]);
                    _vCz = Number(NycPlaces.LM_Z[li]);
                    if (_zoom < 0.9) _zoom = 0.9;
                }
                else
                {
                    var m:Array = _places.matchRoads(_hlKey);
                    if (m != null && m.length > 0)
                    {
                        _hlRoads = m;
                        var x0:Number = Number.MAX_VALUE;
                        var x1:Number = -Number.MAX_VALUE;
                        var z0:Number = Number.MAX_VALUE;
                        var z1:Number = -Number.MAX_VALUE;
                        for (var i:int = 0; i < m.length; i++)
                        {
                            var r:Object = m[i] as Object;
                            var rx0:Number = Number(r["minX"]);
                            var rx1:Number = Number(r["maxX"]);
                            var rz0:Number = Number(r["minZ"]);
                            var rz1:Number = Number(r["maxZ"]);
                            if (rx0 < x0) x0 = rx0;
                            if (rx1 > x1) x1 = rx1;
                            if (rz0 < z0) z0 = rz0;
                            if (rz1 > z1) z1 = rz1;
                        }
                        _vCx = (x0 + x1) * 0.5;
                        _vCz = (z0 + z1) * 0.5;
                        var dx:Number = x1 - x0;
                        var dz:Number = z1 - z0;
                        var zx:Number = _stageW / (dx * 1.3 + 1);
                        var zz:Number = _stageH / (dz * 1.3 + 1);
                        var fit:Number = zx < zz ? zx : zz;
                        if (fit < 0.05) fit = 0.05;
                        else if (fit > 1.2) fit = 1.2;
                        _zoom = fit;
                    }
                }
                clampView();
            }
            updateSearchField();
        }

        private function updateSearchField():void
        {
            if (_tfSearch == null) return;
            var t:String = _query.length == 0 ? _placeholder : (_query + "|");
            if (_tfSearch.text != t) _tfSearch.text = t;
            _tfSearch.textColor = _query.length == 0 ? C_TEXT3 : C_TEXT;
        }

        private function setHover(wx:Number, wz:Number):void
        {
            var lbl:String = _places != null ? _places.label(wx, wz) : "New York City";
            var t:String = lbl + " \u00b7 Click to teleport here";
            if (t != _hoverText)
            {
                _hoverText = t;
                if (_tfHover != null) _tfHover.text = t;
            }
            // Ring the nearest landmark under the pointer, if any is within 80 m --
            // the reference's landmark label highlight (nyc-map.js:876-935).
            var hl:int = -1;
            var bestD:Number = 6400;
            for (var i:int = 0; i < 9; i++)
            {
                var dx:Number = wx - Number(NycPlaces.LM_X[i]);
                var dz:Number = wz - Number(NycPlaces.LM_Z[i]);
                var d:Number = dx * dx + dz * dz;
                if (d < bestD) { bestD = d; hl = i; }
            }
            _hoverLm = hl;
        }

        private function forceStatic():void
        {
            _stCx = 1000000000;
            _stCz = 1000000000;
            _stZoom = -1;
            _stW = -1;
            _stH = -1;
            _stQuery = null;
        }

        // =====================================================================
        // 1. THE MINIMAP CARD
        // =====================================================================

        private function buildRadar():void
        {
            _card = new Sprite();
            _cardBg = new Shape();
            _cacheShape = new Shape();
            _cacheW = int(2 * RADAR_W * CACHE_DPR);
            _cacheH = int(2 * RADAR_H * CACHE_DPR);
            _cacheBD = new BitmapData(_cacheW, _cacheH, false, C_WATER);
            _rectCache.width = _cacheW;
            _rectCache.height = _cacheH;
            _cacheBmp = new Bitmap(_cacheBD);
            // The cache is drawn at CACHE_DPR x the card's pixel density and displayed
            // at 1/CACHE_DPR, so the sampled blit has to interpolate.
            _cacheBmp.smoothing = true;
            _radarOverlay = new Shape();
            _radarCone = new Sprite();
            _radarArrow = new Sprite();
            _radarFrame = new Shape();

            bakeCone();
            var cb:Bitmap = new Bitmap(_coneBD);
            cb.smoothing = true;
            cb.x = -CONE_PX * 0.5;
            cb.y = -CONE_PX * 0.5;
            _radarCone.addChild(cb);
            _radarCone.x = RADAR_W * 0.5;
            _radarCone.y = RADAR_H * 0.5;

            drawArrowShape(_radarArrow, -9, 6.5, 7, 3);
            _radarArrow.x = RADAR_W * 0.5;
            _radarArrow.y = RADAR_H * 0.5;

            _tfN = makeField("N", 9, C_TEXT, true);
            _tfM = makeField("M", 10.5, C_TEXT2, true);

            _card.addChild(_cardBg);
            _card.addChild(_cacheBmp);
            _card.addChild(_radarOverlay);
            _card.addChild(_radarCone);
            _card.addChild(_radarArrow);
            _card.addChild(_radarFrame);
            _card.addChild(_tfN);
            _card.addChild(_tfM);
            // The card clips its own content the way the reference's canvas does
            // (.radar { overflow: hidden }): the cache bitmap is 2x the card's world
            // extent and overhangs it on all four sides. The clip is a RECT -- the
            // 18 px corner radius is painted back on top by drawCardChrome's four
            // corner covers, since a rounded clip would need a mask object.
            _card.scrollRect = new Rectangle(0, 0, RADAR_W, RADAR_H);
            if (_root != null) _root.addChild(_card);
            drawCardChrome();
        }

        private function layoutCard():void
        {
            if (_card == null) return;
            _card.x = EDGE;
            _card.y = _stageH - EDGE - RADAR_H;
        }

        // Card chrome, drawn once: the rounded frame, the four corner covers that
        // stand in for border-radius, and the two pills (.radar-north / .radar-key).
        private function drawCardChrome():void
        {
            var g:Graphics = _cardBg.graphics;
            g.clear();
            g.beginFill(C_WATER);
            g.drawRoundRect(0, 0, RADAR_W, RADAR_H, 36, 36);
            g.endFill();

            var f:Graphics = _radarFrame.graphics;
            f.clear();
            // Corner covers: the square corner outside a radius-18 arc, filled with
            // the card colour so the bitmap's own square corners disappear.
            var r:Number = 18;
            coverCorner(f, 0, 0, r, 1, 1);
            coverCorner(f, RADAR_W, 0, r, -1, 1);
            coverCorner(f, RADAR_W, RADAR_H, r, -1, -1);
            coverCorner(f, 0, RADAR_H, r, 1, -1);
            // Inner 1 px border: rgba(255, 255, 255, 0.06) (style.css .radar::after).
            f.lineStyle(1.5, 0xffffff, 0.06);
            f.drawRoundRect(0.75, 0.75, RADAR_W - 1.5, RADAR_H - 1.5, 35, 35);
            // "N" pill: 17x17 at top centre, 7 px down (style.css:712-729).
            f.lineStyle(0);
            f.beginFill(0x0a0c0f, 0.72);
            f.drawCircle(RADAR_W * 0.5, 7 + 8.5, 8.5);
            f.endFill();
            // "M" kbd pill: 19x19 at top right, 9 px in (style.css:731-746).
            f.beginFill(0x0a0c0f, 0.6);
            f.drawRoundRect(RADAR_W - 9 - 19, 9, 19, 19, 10, 10);
            f.endFill();

            // The pill labels are 9 px / 10.5 px bold, centred on their own measured
            // width inside the 17 px / 19 px pills.
            _tfN.width = 60;
            _tfN.height = 14;
            centerField(_tfN, RADAR_W * 0.5, 9);
            _tfM.width = 60;
            _tfM.height = 14;
            centerField(_tfM, RADAR_W - 9 - 9.5, 11);
        }

        // One rounded corner cover: the region between the corner and the arc of
        // radius r tangent to both edges. (sx, sy) is the corner, (dx, dy) points
        // into the card.
        private function coverCorner(g:Graphics, sx:Number, sy:Number, r:Number, dx:Number, dy:Number):void
        {
            // The two tangents of a quarter circle meet exactly AT the corner, so a
            // single quadratic curve through it is the arc.
            g.beginFill(C_WATER);
            g.moveTo(sx, sy);
            g.lineTo(sx + dx * r, sy);
            g.curveTo(sx, sy, sx, sy + dy * r);
            g.lineTo(sx, sy);
            g.endFill();
        }

        // The FOV wedge, baked once: a 128 px square whose alpha falls from 0.3 at
        // radius 2 to 0 at radius 58, clipped to the reference's angular wedge
        // (nyc-map.js:1062-1071). A baked bitmap because this build's
        // beginGradientFill draws 2-stop LINEAR gradients only -- no radial.
        private function bakeCone():void
        {
            var n:int = CONE_PX;
            var c:Number = (n - 1) * 0.5;
            var bd:BitmapData = new BitmapData(n, n, true, 0);
            var lo:Number = -Math.PI * 0.72;
            var hi:Number = -Math.PI * 0.28;
            var i:int;
            var j:int;
            for (j = 0; j < n; j++)
            {
                for (i = 0; i < n; i++)
                {
                    var dx:Number = i - c;
                    var dy:Number = j - c;
                    var rr:Number = Math.sqrt(dx * dx + dy * dy);
                    if (rr < 2 || rr > CONE_R) continue;
                    var th:Number = Math.atan2(dy, dx);
                    if (th < lo || th > hi) continue;
                    var al:Number = 0.3 * (1 - (rr - 2) / (CONE_R - 2));
                    if (al <= 0) continue;
                    var ai:int = int(al * 255 + 0.5);
                    if (ai > 255) ai = 255;
                    var col:uint = (uint(ai) << 24) | 0x00ffffff;
                    bd.setPixel32(i, j, col);
                }
            }
            _coneBD = bd;
        }

        private function renderMinimap():void
        {
            if (_card == null) return;
            if (!hudVisible)
            {
                if (_card.visible) _card.visible = false;
                return;
            }
            if (!_card.visible) _card.visible = true;

            // Ground-level radar shows ~900 m across; it zooms out as the camera
            // climbs (helicopter), smoothed 8 % per frame (nyc-map.js:970-972).
            var target:Number = RADAR_SCALE / (1 + Math.max(0, _py - 25) / 180);
            if (target < 0.05) target = 0.05;
            _miniScale += (target - _miniScale) * 0.08;
            var scale:Number = _miniScale;

            // Repaint the world cache only past the reference's hysteresis.
            if (!_hasCache
                || Math.abs(scale / _cS - 1) > 0.12
                || Math.abs(_px - _cCx) > RADAR_W / _cS - RADAR_W / (2 * scale) - 8 / scale
                || Math.abs(_pz - _cCz) > RADAR_H / _cS - RADAR_H / (2 * scale) - 8 / scale)
            {
                rebuildRadarCache(scale);
            }

            // Slide the oversized cache so the player stays at the card's centre.
            var k:Number = scale / (_cS * CACHE_DPR);
            _cacheBmp.scaleX = k;
            _cacheBmp.scaleY = k;
            _cacheBmp.x = RADAR_W * 0.5 + (_cCx - RADAR_W / _cS - _px) * scale;
            _cacheBmp.y = RADAR_H * 0.5 + (_cCz - RADAR_H / _cS - _pz) * scale;

            // The reference skips a frame whose motion is below a visible amount.
            var hasWp:Boolean = waypoint != null;
            var wpx:Number = hasWp ? Number(waypoint["x"]) : 0;
            var wpz:Number = hasWp ? Number(waypoint["z"]) : 0;
            if (_drawn && _dHasWp == hasWp && (!hasWp || (_dWpX == wpx && _dWpZ == wpz))
                && Math.abs(_px - _dPx) * scale < 0.05
                && Math.abs(_pz - _dPz) * scale < 0.05
                && Math.abs(scale / _dScale - 1) < 0.0001
                && Math.abs(_camAngle - _dCam) < 0.002
                && Math.abs(_heading - _dHead) < 0.002)
            {
                return;
            }
            _drawn = true;
            _dPx = _px;
            _dPz = _pz;
            _dScale = scale;
            _dCam = _camAngle;
            _dHead = _heading;
            _dHasWp = hasWp;
            _dWpX = wpx;
            _dWpZ = wpz;

            drawRadarOverlay(scale);
            var deg:Number = 180 / Math.PI;
            _radarCone.rotation = (-_camAngle + Math.PI) * deg;
            _radarArrow.rotation = (-_heading + Math.PI) * deg;
        }

        // World layers into the cache BitmapData: the cache view is the world rect
        // centred on (px, pz) with half extents RADAR_W/cs x RADAR_H/cs -- twice the
        // card's world extent -- rasterised at cs * CACHE_DPR px per metre.
        private function rebuildRadarCache(scale:Number):void
        {
            _cCx = _px;
            _cCz = _pz;
            _cS = scale;
            _hasCache = true;
            var g:Graphics = _cacheShape.graphics;
            g.clear();
            var cs:Number = scale * CACHE_DPR;
            drawWorld(g, _cCx, _cCz, cs, _cacheW * 0.5, _cacheH * 0.5, _cacheW, _cacheH, true);
            _cacheBD.fillRect(_rectCache, C_WATER);
            // 1:1 blit of the Shape's raster into the cache bitmap (rs = 1, identity
            // matrix: the Shape's geometry is already in cache pixels).
            _cacheBD.draw(_cacheShape);
        }

        private function drawRadarOverlay(scale:Number):void
        {
            var g:Graphics = _radarOverlay.graphics;
            g.clear();
            var cx:Number = RADAR_W * 0.5;
            var cy:Number = RADAR_H * 0.5;
            var i:int;

            // GPS route (x first, then z) + waypoint target, both clipped by the
            // card's scrollRect rather than by the numbers.
            if (waypoint != null)
            {
                var wx:Number = cx + (Number(waypoint["x"]) - _px) * scale;
                var wy:Number = cy + (Number(waypoint["z"]) - _pz) * scale;
                drawRoute(g, cx, cy, wx, wy, 3);
                drawWaypoint(g, wx, wy, 4.5);
            }

            // Landmark blips (nyc-map.js:1043-1056): halo 4.5, white 2.8, no labels,
            // skipped outside 48 % of the half size.
            for (i = 0; i < 9; i++)
            {
                var lx:Number = cx + (Number(NycPlaces.LM_X[i]) - _px) * scale;
                var ly:Number = cy + (Number(NycPlaces.LM_Z[i]) - _pz) * scale;
                if (Math.abs(lx - cx) >= RADAR_W * 0.48) continue;
                if (Math.abs(ly - cy) >= RADAR_H * 0.48) continue;
                g.beginFill(C_HALO, 0.9);
                g.drawCircle(lx, ly, 4.5);
                g.endFill();
                g.beginFill(0xffffff);
                g.drawCircle(lx, ly, 2.8);
                g.endFill();
            }
        }

        // =====================================================================
        // 2. THE FULL-SCREEN MAP MODAL
        // =====================================================================

        private function buildModal():void
        {
            _modal = new Sprite();
            _modalBg = new Shape();
            _flShape = new Shape();
            _flOverlay = new Shape();
            _flArrow = new Sprite();
            _chrome = new Shape();
            _mapBD = new BitmapData(int(_stageW), int(_stageH), false, C_WATER);
            _mapW = _mapBD.width;
            _mapH = _mapBD.height;
            _mapBmp = new Bitmap(_mapBD);

            _tfTitle = makeField("New York City", 20, C_TEXT, true);
            _tfSearch = makeField(_placeholder, 12.5, C_TEXT3, false);
            _tfPlayer = makeField("", 12, C_TEXT2, false);
            _tfHover = makeField(_hintIdle, 12, C_TEXT2, false);
            // The reference's #fullmap-counts: "<n> streets mid-dot <n> blocks"
            // (nyc-map.js:442-443, with ROAD_NAME_COUNT / BLOCKS.length there).
            var nStreets:int = _places != null ? _places.roads().length : 0;
            var nBlocks:int = (_data != null && _data.blocks != null) ? _data.blocks.length : 0;
            _tfCounts = makeField(String(nStreets) + " streets \u00b7 " + String(nBlocks) + " blocks", 11, C_TEXT3, false);
            _tfScale = makeField("", 11, C_TEXT, false);
            _btnTf = [];
            var labels:Array = ["+", "-", "C", "F"];
            var i:int;
            for (i = 0; i < 4; i++)
            {
                var t:TextField = makeField(String(labels[i]), 13, C_TEXT, true);
                _btnTf.push(t);
            }

            drawArrowShape(_flArrow, -11, 7.5, 8, 3);

            _modal.addChild(_modalBg);
            _modal.addChild(_mapBmp);
            _modal.addChild(_flOverlay);
            _modal.addChild(_flArrow);
            _modal.addChild(_chrome);
            _modal.addChild(_tfTitle);
            _modal.addChild(_tfSearch);
            _modal.addChild(_tfPlayer);
            _modal.addChild(_tfHover);
            _modal.addChild(_tfCounts);
            _modal.addChild(_tfScale);
            for (i = 0; i < 4; i++) _modal.addChild(_btnTf[i] as TextField);
            _modal.visible = false;
            if (_root != null) _root.addChild(_modal);
            layoutModal();
        }

        // Positions every modal child for the current stage size and rebuilds the
        // static cache's BitmapData when the size actually changed.
        private function layoutModal():void
        {
            if (_modal == null) return;
            var w:Number = _stageW;
            var h:Number = _stageH;
            var mw:int = int(Math.ceil(w));
            var mh:int = int(Math.ceil(h));
            if (mw < 1) mw = 1;
            if (mh < 1) mh = 1;
            if (_mapBD == null || mw != _mapW || mh != _mapH)
            {
                _mapBD = new BitmapData(mw, mh, false, C_WATER);
                _mapW = mw;
                _mapH = mh;
                _mapBmp.bitmapData = _mapBD;
            }
            _rectFull.x = 0;
            _rectFull.y = 0;
            _rectFull.width = _mapW;
            _rectFull.height = _mapH;

            var bg:Graphics = _modalBg.graphics;
            bg.clear();
            bg.beginFill(C_WATER);
            bg.drawRect(0, 0, w, h);
            bg.endFill();

            // Header (index.html:283-295): title top-left, player info top-right.
            _tfTitle.x = 18;
            _tfTitle.y = 14;
            _tfTitle.width = 320;
            _tfTitle.height = 28;
            _tfPlayer.y = 16;
            _tfPlayer.width = 520;
            _tfPlayer.height = 18;
            // Search box + field.
            _tfSearch.x = SEARCH_X + 12;
            _tfSearch.y = SEARCH_Y + 9;
            _tfSearch.width = SEARCH_W - 24;
            _tfSearch.height = 18;
            // Footer: counts above the hint, the scale bar under both.
            _tfCounts.x = 18;
            _tfCounts.y = h - 92;
            _tfCounts.width = 480;
            _tfCounts.height = 16;
            _tfHover.x = 18;
            _tfHover.y = h - 72;
            _tfHover.width = 760;
            _tfHover.height = 18;
            _tfScale.y = h - 46;
            _tfScale.width = 120;
            _tfScale.height = 16;
            // Buttons: the glyph is centred on its own measured width, 10 px down
            // inside the 36 px box.
            var bx:Number = w - BTN_X0;
            var i:int;
            for (i = 0; i < 4; i++)
            {
                var btf:TextField = _btnTf[i] as TextField;
                btf.width = 60;
                btf.height = 18;
                centerField(btf, bx + BTN_S * 0.5, BTN_Y0 + i * (BTN_S + BTN_GAP) + 10);
            }
            _chromeZoom = -1;
            drawModalChrome();
        }

        // Header/footer chrome: search box, the four map buttons, the compass rose
        // and the true-metre scale bar. The scale bar follows the zoom, so this is
        // redrawn whenever the zoom moved.
        private function drawModalChrome():void
        {
            if (_chrome == null) return;
            var g:Graphics = _chrome.graphics;
            g.clear();
            var w:Number = _stageW;
            var h:Number = _stageH;

            g.lineStyle(1, 0xffffff, 0.10);
            g.beginFill(C_PANEL, 0.92);
            g.drawRoundRect(SEARCH_X, SEARCH_Y, SEARCH_W, SEARCH_H, 20, 20);
            g.endFill();

            var bx:Number = w - BTN_X0;
            var i:int;
            for (i = 0; i < 4; i++)
            {
                var by:Number = BTN_Y0 + i * (BTN_S + BTN_GAP);
                g.lineStyle(1, 0xffffff, 0.10);
                g.beginFill(C_PANEL, 0.92);
                g.drawRoundRect(bx, by, BTN_S, BTN_S, 20, 20);
                g.endFill();
            }

            // Compass rose: the reference's #map-compass-needle is the SVG rotated
            // -29.02 deg about its centre (index.html:305) -- grid north is 29.02 deg
            // east of true north, so true north sits 29.02 deg anticlockwise of up.
            var ccx:Number = bx + BTN_S * 0.5;
            var ccy:Number = COMPASS_Y;
            g.lineStyle(1, 0xffffff, 0.10);
            g.beginFill(C_PANEL, 0.92);
            g.drawCircle(ccx, ccy, COMPASS_R);
            g.endFill();
            var a:Number = -GRID_BEARING * Math.PI / 180;
            var ca:Number = Math.cos(a);
            var sa:Number = Math.sin(a);
            // up = (0,-1) rotated by a -> (sa, -ca); the perpendicular is (ca, sa).
            var ux:Number = sa;
            var uy:Number = -ca;
            var nx:Number = ccx + ux * 14;
            var ny:Number = ccy + uy * 14;
            var sx2:Number = ccx - ux * 12;
            var sy2:Number = ccy - uy * 12;
            var px1:Number = ccx + ca * 3.4;
            var py1:Number = ccy + sa * 3.4;
            var px2:Number = ccx - ca * 3.4;
            var py2:Number = ccy - sa * 3.4;
            g.lineStyle(0);
            g.beginFill(C_NEEDLE_N);
            g.moveTo(nx, ny);
            g.lineTo(px1, py1);
            g.lineTo(px2, py2);
            g.lineTo(nx, ny);
            g.endFill();
            g.beginFill(C_NEEDLE_S, 0.72);
            g.moveTo(sx2, sy2);
            g.lineTo(px1, py1);
            g.lineTo(px2, py2);
            g.lineTo(sx2, sy2);
            g.endFill();

            drawScaleBar(g);
            _chromeZoom = _zoom;
        }

        // True-metre scale bar (nyc-map.js:1245-1273): a 1/2/5/10 x 10^n step for
        // ~120 px, bottom-left, dark casing under a light stroke plus a label.
        private function drawScaleBar(g:Graphics):void
        {
            var target:Number = 120 / _zoom;    // metres in ~120 px
            if (!(target > 0)) return;
            var pow:Number = 1;
            while (pow * 10 <= target) pow = pow * 10;
            while (pow > target) pow = pow * 0.1;
            var step:Number = pow;
            if (2 * pow <= target) step = 2 * pow;
            if (5 * pow <= target) step = 5 * pow;
            if (10 * pow <= target) step = 10 * pow;
            var len:Number = step * _zoom;
            var x0:Number = 24;
            var y0:Number = _stageH - 30;
            g.lineStyle(5, C_HALO, 0.9, false, "normal", "round", "round");
            scaleBarPath(g, x0, y0, len);
            g.lineStyle(2, 0xeceff4, 0.92, false, "normal", "round", "round");
            scaleBarPath(g, x0, y0, len);
            g.lineStyle(0);
            var label:String = step >= 1000
                ? (String(step / 1000) + " km")
                : (String(step) + " m");
            if (_tfScale != null)
            {
                if (_tfScale.text != label) _tfScale.text = label;
                _tfScale.x = x0 + len + 6;
            }
        }

        private function scaleBarPath(g:Graphics, x0:Number, y0:Number, len:Number):void
        {
            g.moveTo(x0, y0 - 6);
            g.lineTo(x0, y0);
            g.lineTo(x0 + len, y0);
            g.lineTo(x0 + len, y0 - 6);
        }

        private function renderFullMap():void
        {
            if (_modal == null || _mapBD == null) return;
            // Static layer (ground, blocks, footprints, search highlight): re-rendered
            // only when the view, the stage size or the search moved -- the reference's
            // fullStaticKey (nyc-map.js:1104).
            if (_stCx != _vCx || _stCz != _vCz || _stZoom != _zoom
                || _stW != _stageW || _stH != _stageH || _stQuery != _hlKey)
            {
                rebuildStatic();
            }
            if (_chromeZoom != _zoom) drawModalChrome();
            drawFullOverlay();

            // Player info: the reference rewrites it only when the label changed
            // (nyc-map.js:1094-1100), because every write re-shapes the run.
            var t:String = "You are at " + (_places != null ? _places.label(_px, _pz) : "New York City");
            if (t != _playerText)
            {
                _playerText = t;
                if (_tfPlayer != null)
                {
                    _tfPlayer.text = t;
                    // Right-anchored to the stage edge by the measured text width, so
                    // the line does not depend on TextFormat.align being honoured.
                    _tfPlayer.x = _stageW - 22 - _tfPlayer.textWidth;
                }
            }
        }

        // The stage-sized static layer: water, the world at (cx, cz, zoom), the
        // search highlight, then the footprint rectangles of the low-zoom fast path.
        private function rebuildStatic():void
        {
            _stCx = _vCx;
            _stCz = _vCz;
            _stZoom = _zoom;
            _stW = _stageW;
            _stH = _stageH;
            _stQuery = _hlKey;
            _mapBD.fillRect(_rectFull, C_WATER);
            var g:Graphics = _flShape.graphics;
            g.clear();
            drawWorld(g, _vCx, _vCz, _zoom, _stageW * 0.5, _stageH * 0.5, _stageW, _stageH, false);
            _mapBD.draw(_flShape);
            drawFootprintRects();
        }

        // Building footprints as bounding rectangles (CityData's own minX/maxX/
        // minZ/maxZ), the sub-POLY_SCALE stand-in for the ring outlines. Painted
        // straight into the cache BitmapData: no path, one fillRect per building,
        // ~0.5 ms for all 3384 at the default 0.22 px/m.
        private function drawFootprintRects():void
        {
            if (_zoom >= POLY_SCALE || _data == null) return;
            var n:int = _data.buildingCount;
            var s:Number = _zoom;
            var ox:Number = _stageW * 0.5 - _vCx * s;
            var oy:Number = _stageH * 0.5 - _vCz * s;
            var vx0:Number = _vCx - (_stageW * 0.5 + 32) / s;
            var vx1:Number = _vCx + (_stageW * 0.5 + 32) / s;
            var vz0:Number = _vCz - (_stageH * 0.5 + 32) / s;
            var vz1:Number = _vCz + (_stageH * 0.5 + 32) / s;
            var i:int;
            for (i = 0; i < n; i++)
            {
                var x0:Number = _data.minX[i];
                var x1:Number = _data.maxX[i];
                var z0:Number = _data.minZ[i];
                var z1:Number = _data.maxZ[i];
                if (x1 < vx0 || x0 > vx1 || z1 < vz0 || z0 > vz1) continue;
                var p0:Number = Math.floor(ox + x0 * s);
                var p1:Number = Math.floor(oy + z0 * s);
                var pw:Number = Math.ceil(ox + x1 * s) - p0;
                var ph:Number = Math.ceil(oy + z1 * s) - p1;
                if (pw < 1) pw = 1;
                if (ph < 1) ph = 1;
                _rect.x = p0;
                _rect.y = p1;
                _rect.width = pw;
                _rect.height = ph;
                var t:int = int(_bldTone[i]);
                _mapBD.fillRect(_rect, t == 0 ? C_BLD0 : (t == 1 ? C_BLD1 : C_BLD2));
            }
        }

        // Per-frame overlay: GPS route, waypoint, pulsing player blip, landmark pins
        // and the search/hover highlight ring. Screen-space: stage pixels.
        private function drawFullOverlay():void
        {
            var g:Graphics = _flOverlay.graphics;
            g.clear();
            var s:Number = _zoom;
            var cx:Number = _stageW * 0.5;
            var cy:Number = _stageH * 0.5;
            var px:Number = cx + (_px - _vCx) * s;
            var py:Number = cy + (_pz - _vCz) * s;

            // Landmark pins first (under the route): halo 6.5, white 4.2, the
            // reference's pin discs (nyc-map.js:1225-1230).
            var i:int;
            for (i = 0; i < 9; i++)
            {
                var lx:Number = cx + (Number(NycPlaces.LM_X[i]) - _vCx) * s;
                var ly:Number = cy + (Number(NycPlaces.LM_Z[i]) - _vCz) * s;
                if (Math.abs(lx - cx) > _stageW * 0.48) continue;
                if (Math.abs(ly - cy) > _stageH * 0.48) continue;
                g.beginFill(C_HALO, 0.9);
                g.drawCircle(lx, ly, 6.5);
                g.endFill();
                g.beginFill(0xffffff);
                g.drawCircle(lx, ly, 4.2);
                g.endFill();
            }

            // Search / hover landmark ring.
            var hl:int = _hlLm >= 0 ? _hlLm : _hoverLm;
            if (hl >= 0)
            {
                var hx:Number = cx + (Number(NycPlaces.LM_X[hl]) - _vCx) * s;
                var hy:Number = cy + (Number(NycPlaces.LM_Z[hl]) - _vCz) * s;
                g.lineStyle(2, C_SEARCH, 0.95);
                g.drawCircle(hx, hy, 12);
                g.lineStyle(0);
            }

            // GPS route from the player to the waypoint, then the waypoint target.
            if (waypoint != null)
            {
                var wx:Number = cx + (Number(waypoint["x"]) - _vCx) * s;
                var wy:Number = cy + (Number(waypoint["z"]) - _vCz) * s;
                drawRoute(g, px, py, wx, wy, 4);
                drawWaypoint(g, wx, wy, 7);
            }

            // Live player blip: a 1.8 s pulse plus a 13 px halo (nyc-map.js:1137-1145).
            var pulse:Number = (_time - Math.floor(_time / 1.8) * 1.8) / 1.8;
            g.beginFill(0xffffff, 0.24 * (1 - pulse));
            g.drawCircle(px, py, 10 + pulse * 20);
            g.endFill();
            g.beginFill(0xffffff, 0.12);
            g.drawCircle(px, py, 13);
            g.endFill();

            _flArrow.x = px;
            _flArrow.y = py;
            _flArrow.rotation = (-_heading + Math.PI) * 180 / Math.PI;
        }

        // =====================================================================
        // World layers (shared by the radar cache and the full map)
        // =====================================================================

        // Draw the fixture's world into `g`, for the view centred on (cx, cz) at `s`
        // target pixels per metre, whose centre lands at target pixel (ox, oy) in a
        // `pw` x `ph` target. Layer order follows the reference's drawWorld
        // (nyc-map.js:751-871) as far as the fixture has the data for it:
        //   land -> parks -> avenue/street decks -> curb blocks -> footprints
        //   -> search highlight (full map only).
        private function drawWorld(g:Graphics, cx:Number, cz:Number, s:Number,
                                   ox:Number, oy:Number, pw:Number, ph:Number, isMini:Boolean):void
        {
            if (_data == null) return;
            _wS = s;
            _wX0 = ox - cx * s;
            _wY0 = oy - cz * s;
            var pad:Number = 32;
            var vx0:Number = cx - (pw * 0.5 + pad) / s;
            var vx1:Number = cx + (pw * 0.5 + pad) / s;
            var vz0:Number = cz - (ph * 0.5 + pad) / s;
            var vz1:Number = cz + (ph * 0.5 + pad) / s;
            var i:int;
            var j:int;

            // 0. Land: the fixture's whole window is Manhattan's deck (the reference's
            //    MAP.land), so this is one rect rather than a coastline fill.
            g.beginFill(C_LAND);
            g.drawRect(0, 0, pw, ph);
            g.endFill();

            // 1. Parks (MAP.park): the fixture's five rings.
            var parks:Array = _data.parks;
            if (parks != null)
            {
                for (i = 0; i < parks.length; i++)
                {
                    var pr:Array = (parks[i] as Object)["ring"] as Array;
                    if (pr == null || pr.length < 6) continue;
                    g.lineStyle(0);
                    g.beginFill(C_PARK);
                    ringPath(g, pr);
                    g.endFill();
                }
            }

            // 2. Avenues and streets as the roadway deck (MAP.streets) at the widths
            //    the fixture records. The blocks painted next leave the roadways
            //    visible as the gaps between them, which is how the reference reads
            //    too: its Manhattan fill IS the street deck.
            var avenues:Array = _data.avenues;
            if (avenues != null)
            {
                for (i = 0; i < avenues.length; i++)
                {
                    var av:Object = avenues[i] as Object;
                    var ax:Number = Number(av["x"]);
                    if (ax < vx0 || ax > vx1) continue;
                    var aseg:Array = av["segs"] as Array;
                    if (aseg == null) continue;
                    for (j = 0; j < aseg.length; j++)
                    {
                        var asg:Array = aseg[j] as Array;
                        var az0:Number = Number(asg[0]);
                        var az1:Number = Number(asg[1]);
                        if (az1 < vz0 || az0 > vz1) continue;
                        var aw:Number = Number(asg[2]) * s;
                        if (aw < 1) aw = 1;
                        g.lineStyle(aw, C_STREET, 1);
                        g.moveTo(_wX0 + ax * s, _wY0 + az0 * s);
                        g.lineTo(_wX0 + ax * s, _wY0 + az1 * s);
                    }
                }
            }
            var streets:Array = _data.streets;
            if (streets != null)
            {
                for (i = 0; i < streets.length; i++)
                {
                    var st:Object = streets[i] as Object;
                    var sz:Number = Number(st["z"]);
                    if (sz < vz0 || sz > vz1) continue;
                    var sseg:Array = st["segs"] as Array;
                    if (sseg == null) continue;
                    for (j = 0; j < sseg.length; j++)
                    {
                        var ssg:Array = sseg[j] as Array;
                        var sx0:Number = Number(ssg[0]);
                        var sx1:Number = Number(ssg[1]);
                        if (sx1 < vx0 || sx0 > vx1) continue;
                        var sw:Number = Number(ssg[3]) * s;
                        if (sw < 1) sw = 1;
                        g.lineStyle(sw, C_STREET, 1);
                        g.moveTo(_wX0 + sx0 * s, _wY0 + sz * s);
                        g.lineTo(_wX0 + sx1 * s, _wY0 + sz * s);
                    }
                }
            }

            // 3. Curb blocks (MAP.block), with the reference's curb outline from
            //    s >= 0.22 outwards (width min(1.2, 0.5 + s)).
            var nb:int = (_data.blocks != null) ? _data.blocks.length : 0;
            var edgeOn:Boolean = s >= 0.22;
            var edgeW:Number = 0.5 + s;
            if (edgeW > 1.2) edgeW = 1.2;
            if (!edgeOn) g.lineStyle(0);
            for (i = 0; i < nb; i++)
            {
                if (_blkMaxX[i] < vx0 || _blkMinX[i] > vx1) continue;
                if (_blkMaxZ[i] < vz0 || _blkMinZ[i] > vz1) continue;
                if (edgeOn) g.lineStyle(edgeW, C_BLOCK_EDGE, 1);
                g.beginFill(C_BLOCK);
                ringPath(g, _data.blocks[i] as Array);
                g.endFill();
            }

            // 4. Building footprints in the three height tones, lowest first.
            //    Polygons from POLY_SCALE (the radar cache always is: it is drawn at
            //    2x); below that the full map's static layer paints bounding
            //    rectangles instead -- see drawFootprintRects.
            var polyGate:Boolean = isMini ? (s >= 0.18) : (s >= POLY_SCALE);
            if (polyGate)
            {
                var n:int = _data.buildingCount;
                var outline:Boolean = s >= 0.6;
                var ow:Number = 0.8;
                var t:int;
                var k:int;
                for (t = 0; t < 3; t++)
                {
                    if (!outline) g.lineStyle(0);
                    for (i = 0; i < n; i++)
                    {
                        if (_bldTone[i] != t) continue;
                        if (_data.maxX[i] < vx0 || _data.minX[i] > vx1) continue;
                        if (_data.maxZ[i] < vz0 || _data.minZ[i] > vz1) continue;
                        var shells:Array = (_data.buildings[i] as Object)["s"] as Array;
                        if (shells == null) continue;
                        for (k = 0; k < shells.length; k++)
                        {
                            var sh:Array = shells[k] as Array;
                            var outer:Array = sh[0] as Array;
                            if (outer == null || outer.length < 6) continue;
                            if (outline) g.lineStyle(ow, C_BLD_EDGE, 1);
                            g.beginFill(t == 0 ? C_BLD0 : (t == 1 ? C_BLD1 : C_BLD2));
                            // Even-odd fill (AIR's Graphics default) cuts the
                            // courtyard rings out without a winding rule, which is
                            // the reference's addRing() trick (nyc-map.js:133-147).
                            ringPath(g, outer);
                            var holes:Array = sh[1] as Array;
                            if (holes != null)
                            {
                                for (j = 0; j < holes.length; j++)
                                {
                                    var hr:Array = holes[j] as Array;
                                    if (hr != null && hr.length >= 6) ringPath(g, hr);
                                }
                            }
                            g.endFill();
                        }
                    }
                }
            }

            // 5. Search highlight: the matching roads as thick cyan centre lines
            //    (the reference's drawWorld step 10, full map only).
            if (!isMini && _hlRoads != null)
            {
                var hw:Number = 9 * s;
                if (hw < 3) hw = 3;
                g.lineStyle(hw, C_SEARCH, 0.9, false, "normal", "round", "round");
                for (i = 0; i < _hlRoads.length; i++)
                {
                    var r:Object = _hlRoads[i] as Object;
                    var ra:Number = Number(r["a"]);
                    if (String(r["kind"]) == "ave")
                    {
                        var rz0:Number = Number(r["minZ"]);
                        var rz1:Number = Number(r["maxZ"]);
                        if (rz1 < vz0 || rz0 > vz1) continue;
                        if (ra < vx0 || ra > vx1) continue;
                        g.moveTo(_wX0 + ra * s, _wY0 + rz0 * s);
                        g.lineTo(_wX0 + ra * s, _wY0 + rz1 * s);
                    }
                    else
                    {
                        var rx0:Number = Number(r["minX"]);
                        var rx1:Number = Number(r["maxX"]);
                        if (rx1 < vx0 || rx0 > vx1) continue;
                        if (ra < vz0 || ra > vz1) continue;
                        g.moveTo(_wX0 + rx0 * s, _wY0 + ra * s);
                        g.lineTo(_wX0 + rx1 * s, _wY0 + ra * s);
                    }
                }
                g.lineStyle(0);
            }
        }

        // One flat [x0, z0, ...] ring as a closed subpath in target pixels.
        private function ringPath(g:Graphics, ring:Array):void
        {
            var n:int = ring.length;
            if (n < 6) return;
            var s:Number = _wS;
            var ox:Number = _wX0;
            var oy:Number = _wY0;
            var fx:Number = ox + Number(ring[0]) * s;
            var fy:Number = oy + Number(ring[1]) * s;
            g.moveTo(fx, fy);
            var i:int;
            for (i = 2; i + 1 < n; i += 2)
            {
                g.lineTo(ox + Number(ring[i]) * s, oy + Number(ring[i + 1]) * s);
            }
            // Strokes need the ring closed explicitly; a fill closes it anyway.
            g.lineTo(fx, fy);
        }

        // =====================================================================
        // Overlay primitives (nyc-map.js:379-424)
        // =====================================================================

        // GPS route: the grid-following L (x first, then z) in taxi yellow on a dark
        // casing, round caps and joins.
        private function drawRoute(g:Graphics, x0:Number, y0:Number, x1:Number, y1:Number, w:Number):void
        {
            g.lineStyle(w + 3, C_HALO, 0.9, false, "normal", "round", "round");
            routePath(g, x0, y0, x1, y1);
            g.lineStyle(w, C_ROUTE, 1, false, "normal", "round", "round");
            routePath(g, x0, y0, x1, y1);
        }

        private function routePath(g:Graphics, x0:Number, y0:Number, x1:Number, y1:Number):void
        {
            g.moveTo(x0, y0);
            g.lineTo(x1, y0);
            g.lineTo(x1, y1);
        }

        // Waypoint: halo disc r + 2, taxi-yellow disc r, halo disc 0.38 r.
        private function drawWaypoint(g:Graphics, x:Number, y:Number, r:Number):void
        {
            g.lineStyle(0);
            g.beginFill(C_HALO, 0.9);
            g.drawCircle(x, y, r + 2);
            g.endFill();
            g.beginFill(C_ROUTE);
            g.drawCircle(x, y, r);
            g.endFill();
            g.beginFill(C_HALO, 0.9);
            g.drawCircle(x, y, r * 0.38);
            g.endFill();
        }

        // Player arrow art around the origin, pointing up: tip, two tails and the
        // notch at 0.45 of the tail length. Drawn as a stroke pass (halo) then a fill
        // pass (white) so the casing sits OUTSIDE the white, as in canvas.
        private function drawArrowShape(holder:Sprite, tip:Number, halfW:Number, tail:Number, haloW:Number):void
        {
            var sh:Shape = new Shape();
            var g:Graphics = sh.graphics;
            g.lineStyle(haloW, C_HALO, 0.9, false, "normal", "round", "round");
            arrowPath(g, tip, halfW, tail);
            g.lineStyle(0);
            g.beginFill(0xffffff);
            arrowPath(g, tip, halfW, tail);
            g.endFill();
            holder.addChild(sh);
        }

        private function arrowPath(g:Graphics, tip:Number, halfW:Number, tail:Number):void
        {
            g.moveTo(0, tip);
            g.lineTo(halfW, tail);
            g.lineTo(0, tail * 0.45);
            g.lineTo(-halfW, tail);
            g.lineTo(0, tip);
        }

        // =====================================================================
        // Text helper
        // =====================================================================

        private function makeField(text:String, size:Number, color:uint, bold:Boolean):TextField
        {
            var tf:TextField = new TextField();
            var f:TextFormat = new TextFormat("Segoe UI", size, color, bold);
            tf.defaultTextFormat = f;
            tf.selectable = false;
            tf.mouseEnabled = false;
            tf.multiline = false;
            tf.wordWrap = false;
            tf.autoSize = "none";
            tf.text = text;
            // No background/border: the chrome Shape draws the box behind the field.
            return tf;
        }

        // Centre a field on its OWN measured text instead of on TextFormat.align, so
        // the pills and the map buttons do not depend on the text engine's paragraph
        // alignment. The engine draws at (2, 2) inside the field, hence the -2.
        private function centerField(tf:TextField, cx:Number, y:Number):void
        {
            if (tf == null) return;
            tf.x = cx - tf.textWidth * 0.5 - 2;
            tf.y = y;
        }
    }
}
