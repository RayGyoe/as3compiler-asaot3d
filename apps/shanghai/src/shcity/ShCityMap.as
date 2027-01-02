// Full-screen Shanghai city map modal (Tab): pre-baked high-resolution base (parks, buildings,
// water, 3-tier roads), wheel zoom around cursor, drag pan, landmark list and click-to-teleport.
// Zoom/pan transforms the cached Bitmap and label positions only — the base is never redrawn.
package shcity
{
    import flash.display.Bitmap;
    import flash.display.BitmapData;
    import flash.display.Shape;
    import flash.display.Sprite;
    import flash.events.MouseEvent;
    import flash.geom.Rectangle;
    import flash.text.TextField;
    import flash.text.TextFormat;

    public class ShCityMap
    {
        private static const FONT:String = "Arial";
        private static const WX0:Number = -6400, WZ0:Number = -4000, SPAN:Number = 10400;
        private static const BMP_PX:int = 2048;
        private static const K:Number = BMP_PX / SPAN;

        private static const PLACES:Array = [
            { name: "陆家嘴三件套", x: 980, z: 120 },
            { name: "东方明珠·陆家嘴滨江", x: 180, z: 30 },
            { name: "外滩万国建筑", x: -420, z: -60 },
            { name: "海关钟楼", x: -434, z: -46 },
            { name: "外白渡桥·苏州河口", x: -350, z: -742 },
            { name: "北外滩", x: -80, z: -820 },
            { name: "豫园湖心亭", x: -245, z: 1055 },
            { name: "南京路步行街", x: -520, z: -395 },
            { name: "人民广场", x: -820, z: 210 },
            { name: "静安寺金顶", x: -4704, z: 1409 },
            { name: "武康大楼", x: -5362, z: 3530 },
            { name: "徐家汇", x: -4100, z: 3350 },
            { name: "南浦大桥", x: 1040, z: 3400 },
            { name: "前滩", x: 1350, z: 3050 },
            { name: "世纪公园", x: 2550, z: 1250 },
            { name: "杨浦大桥", x: 1350, z: -1450 },
            { name: "五角场", x: 2650, z: -2650 },
            { name: "长风商务区", x: -4850, z: -950 }
        ];

        private var _d:ShData = null;
        private var _stage:Object = null;
        private var _onTeleport:Function = null;
        private var _onCloseLog:Function = null;

        private var _root:Sprite = new Sprite();
        private var _backdrop:Shape = new Shape();
        private var _sideBg:Shape = new Shape();
        private var _vpFrame:Shape = new Shape();
        private var _vpMask:Shape = new Shape();
        private var _viewport:Sprite = new Sprite();
        private var _bmpHolder:Sprite = new Sprite();
        private var _labelsLayer:Sprite = new Sprite();
        private var _overlay:Shape = new Shape();
        private var _side:Sprite = new Sprite();

        private var _sideTitle:TextField;
        private var _sideSub:TextField;
        private var _closeTf:TextField;
        private var _closeBtn:Sprite = new Sprite();
        private var _closeBg:Shape = new Shape();
        private var _rowSprites:Array = [];

        private var _base:BitmapData = null;
        private var _bmp:Bitmap = null;
        private var _labelTfs:Array = [];
        private var _dotPos:Array = [];
        private var _baked:Boolean = false;
        private var _open:Boolean = false;

        private var _stageW:Number = 1280;
        private var _stageH:Number = 720;
        private var _vx:Number = 282, _vy:Number = 16, _vw:Number = 900, _vh:Number = 680;

        private var _centerWX:Number = 0, _centerWZ:Number = 0;
        private var _scale:Number = 0.09;
        private var _minScale:Number = 0.05;
        private var _maxScale:Number = 0.9;

        private var _panning:Boolean = false;
        private var _panMoved:Number = 0;
        private var _lastPX:Number = 0, _lastPY:Number = 0;

        private var _camX:Number = 0, _camZ:Number = 0, _lookX:Number = 0, _lookZ:Number = 0;
        private var _playerX:Number = 0, _playerZ:Number = 0, _playerMode:int = 0;

        public function ShCityMap(d:ShData, onTeleport:Function, onCloseLog:Function)
        {
            _d = d;
            _onTeleport = onTeleport;
            _onCloseLog = onCloseLog;
            _root.visible = false;
            _root.mouseEnabled = true;
            _root.mouseChildren = true;

            _root.addChild(_backdrop);
            _root.addChild(_vpFrame);
            _root.addChild(_vpMask);

            _viewport.mouseEnabled = false;
            _viewport.mouseChildren = false;
            _viewport.addChild(_bmpHolder);
            _viewport.addChild(_labelsLayer);
            _viewport.addChild(_overlay);
            _viewport.mask = _vpMask;
            _root.addChild(_viewport);

            buildSidebar();
            _root.addChild(_side);

            for (var i:int = 0; i < PLACES.length; i++) {
                var tf:TextField = makeField(PLACES[i].name, 12, 0xffd27d, true);
                _labelsLayer.addChild(tf);
                _labelTfs.push(tf);
            }
        }

        public function get container():Sprite { return _root; }
        public function get isOpen():Boolean { return _open; }
        public function blocksPointer(x:Number, y:Number):Boolean { return _open; }

        private function makeField(t:String, size:Number, color:uint, bold:Boolean):TextField
        {
            var tf:TextField = new TextField();
            var f:TextFormat = new TextFormat(FONT, size, color, bold);
            tf.defaultTextFormat = f;
            tf.selectable = false;
            tf.mouseEnabled = false;
            tf.multiline = false;
            tf.wordWrap = false;
            tf.autoSize = "none";
            tf.text = t;
            tf.width = tf.textWidth + 12;
            tf.height = tf.textHeight + 8;
            return tf;
        }

        private function buildSidebar():void
        {
            _side.mouseEnabled = true;
            _side.mouseChildren = true;
            _side.addChild(_sideBg);
            _sideTitle = makeField("上海城市地图", 18, 0xf2f6fc, true);
            _sideSub = makeField("滚轮缩放 · 拖拽平移 · 点击传送", 11, 0x9db2ce, false);
            _side.addChild(_sideTitle);
            _side.addChild(_sideSub);

            var rowGap:int = 0;
            for (var i:int = 0; i < PLACES.length; i++) {
                var row:Sprite = new Sprite();
                row.buttonMode = true;
                row.useHandCursor = true;
                row.mouseEnabled = true;
                var bg:Shape = new Shape();
                row.addChild(bg);
                var tf:TextField = makeField(PLACES[i].name, 12, 0xe8f0fa, false);
                tf.x = 8; tf.y = 3;
                row.addChild(tf);
                var idx:int = i;
                row.addEventListener(MouseEvent.MOUSE_DOWN, function (e:MouseEvent):void { e.stopPropagation(); });
                row.addEventListener(MouseEvent.CLICK, makeRowClick(idx));
                row.addEventListener(MouseEvent.MOUSE_OVER, makeRowHover(idx, true));
                row.addEventListener(MouseEvent.MOUSE_OUT, makeRowHover(idx, false));
                _side.addChild(row);
                _rowSprites.push(row);
            }

            _closeBtn.buttonMode = true;
            _closeBtn.useHandCursor = true;
            _closeBtn.mouseEnabled = true;
            _closeBtn.addChild(_closeBg);
            _closeTf = makeField("关闭 (Esc / Tab)", 12, 0xdce8f8, true);
            _closeTf.y = 5;
            _closeBtn.addChild(_closeTf);
            _closeBtn.addEventListener(MouseEvent.MOUSE_DOWN, function (e:MouseEvent):void { e.stopPropagation(); });
            _closeBtn.addEventListener(MouseEvent.CLICK, function (e:MouseEvent):void {
                e.stopPropagation();
                close();
            });
            _side.addChild(_closeBtn);
        }

        private function makeRowClick(idx:int):Function
        {
            return function (e:MouseEvent):void {
                e.stopPropagation();
                var p:Object = PLACES[idx];
                if (_onTeleport != null) _onTeleport(Number(p.x), Number(p.z), String(p.name));
                close();
            };
        }

        private function makeRowHover(idx:int, on:Boolean):Function
        {
            return function (e:MouseEvent):void {
                drawRow(idx, on);
            };
        }

        private function drawRow(idx:int, hover:Boolean):void
        {
            var row:Sprite = _rowSprites[idx] as Sprite;
            var bg:Shape = row.getChildAt(0) as Shape;
            bg.graphics.clear();
            bg.graphics.beginFill(hover ? 0x235382 : 0x132234, hover ? 0.95 : 0.9);
            bg.graphics.lineStyle(1, hover ? 0x64b5f6 : 0x253b54, 0.85);
            bg.graphics.drawRoundRect(0, 0, 218, 26, 8, 8);
            bg.graphics.endFill();
        }

        public function layout(stageW:Number, stageH:Number):void
        {
            _stageW = stageW;
            _stageH = stageH;
            _backdrop.graphics.clear();
            _backdrop.graphics.beginFill(0x050b14, 0.9);
            _backdrop.graphics.drawRect(0, 0, stageW, stageH);
            _backdrop.graphics.endFill();

            _sideBg.graphics.clear();
            _sideBg.graphics.beginFill(0x0b1624, 0.96);
            _sideBg.graphics.lineStyle(1, 0x2c435e, 0.9);
            _sideBg.graphics.drawRoundRect(0, 0, 250, stageH - 32, 14, 14);
            _sideBg.graphics.endFill();
            _side.x = 16; _side.y = 16;
            _sideTitle.x = 12; _sideTitle.y = 8;
            _sideSub.x = 12; _sideSub.y = 36;

            var rowPitch:Number = Math.min(28, (stageH - 200) / PLACES.length);
            for (var i:int = 0; i < PLACES.length; i++) {
                var row:Sprite = _rowSprites[i] as Sprite;
                row.x = 12;
                row.y = 64 + i * rowPitch;
                drawRow(i, false);
            }
            _closeBg.graphics.clear();
            _closeBg.graphics.beginFill(0x1a2f48, 1);
            _closeBg.graphics.lineStyle(1, 0x4a7bb0, 1);
            _closeBg.graphics.drawRoundRect(0, 0, 218, 30, 8, 8);
            _closeBg.graphics.endFill();
            _closeBtn.x = 12;
            _closeBtn.y = stageH - 32 - 44;
            _closeTf.x = (218 - _closeTf.textWidth) * 0.5 - 2;

            _vx = 282; _vy = 16;
            _vw = Math.max(320, stageW - _vx - 16);
            _vh = Math.max(320, stageH - 32);

            _vpMask.graphics.clear();
            _vpMask.graphics.beginFill(0xffffff, 1);
            _vpMask.graphics.drawRect(0, 0, _vw, _vh);
            _vpMask.graphics.endFill();
            _vpMask.x = _vx; _vpMask.y = _vy;
            _viewport.x = _vx; _viewport.y = _vy;
            _viewport.scrollRect = new Rectangle(0, 0, _vw, _vh);

            _vpFrame.graphics.clear();
            _vpFrame.graphics.lineStyle(1.5, 0x3b5b7e, 1);
            _vpFrame.graphics.drawRect(_vx, _vy, _vw, _vh);

            _minScale = Math.min(_vw, _vh) / SPAN * 0.65;
            applyView();
        }

        public function open(camX:Number, camZ:Number, lookX:Number, lookZ:Number, stg:Object):void
        {
            if (_open) return;
            _open = true;
            if (_stage == null) _stage = stg;
            ensureBakedImpl();
            _centerWX = lookX; _centerWZ = lookZ;
            if (_scale < _minScale || _scale > _maxScale) _scale = Math.min(_vw, _vh) / SPAN * 1.15;
            _minScale = Math.min(_vw, _vh) / SPAN * 0.65;
            _root.visible = true;
            layout(_stageW, _stageH);
            addStageListeners();
        }

        public function close():void
        {
            if (!_open) return;
            _open = false;
            _panning = false;
            _root.visible = false;
            removeStageListeners();
            if (_onCloseLog != null) _onCloseLog();
        }

        private function addStageListeners():void
        {
            if (_stage == null) return;
            _stage.addEventListener(MouseEvent.MOUSE_DOWN, onMapDown);
            _stage.addEventListener(MouseEvent.MOUSE_MOVE, onMapMove);
            _stage.addEventListener(MouseEvent.MOUSE_UP, onMapUp);
            _stage.addEventListener(MouseEvent.MOUSE_WHEEL, onMapWheel);
        }

        private function removeStageListeners():void
        {
            if (_stage == null) return;
            _stage.removeEventListener(MouseEvent.MOUSE_DOWN, onMapDown);
            _stage.removeEventListener(MouseEvent.MOUSE_MOVE, onMapMove);
            _stage.removeEventListener(MouseEvent.MOUSE_UP, onMapUp);
            _stage.removeEventListener(MouseEvent.MOUSE_WHEEL, onMapWheel);
        }


        private function insideViewport(sx:Number, sy:Number):Boolean
        {
            return sx >= _vx && sx <= _vx + _vw && sy >= _vy && sy <= _vy + _vh;
        }

        private function onMapDown(e:MouseEvent):void
        {
            if (!_open) return;
            e.stopPropagation();
            if (insideViewport(e.stageX, e.stageY)) {
                _panning = true;
                _panMoved = 0;
                _lastPX = e.stageX; _lastPY = e.stageY;
            }
        }

        private function onMapMove(e:MouseEvent):void
        {
            if (!_open || !_panning) return;
            e.stopPropagation();
            var dx:Number = e.stageX - _lastPX;
            var dy:Number = e.stageY - _lastPY;
            _lastPX = e.stageX; _lastPY = e.stageY;
            _panMoved += Math.sqrt(dx * dx + dy * dy);
            _centerWX -= dx / _scale;
            _centerWZ -= dy / _scale;
            clampCenter();
            applyView();
        }

        private function onMapUp(e:MouseEvent):void
        {
            if (!_open) return;
            if (!_panning) return;
            e.stopPropagation();
            var clickLike:Boolean = _panMoved < 7;
            _panning = false;
            if (clickLike && insideViewport(e.stageX, e.stageY)) {
                var lx:Number = e.stageX - _vx - _vw * 0.5;
                var ly:Number = e.stageY - _vy - _vh * 0.5;
                var wx:Number = _centerWX + lx / _scale;
                var wz:Number = _centerWZ + ly / _scale;
                if (_onTeleport != null) _onTeleport(wx, wz, "");
                close();
            }
        }

        private function onMapWheel(e:MouseEvent):void
        {
            if (!_open) return;
            e.stopPropagation();
            if (!insideViewport(e.stageX, e.stageY)) return;
            var lx:Number = e.stageX - _vx - _vw * 0.5;
            var ly:Number = e.stageY - _vy - _vh * 0.5;
            var wxUnder:Number = _centerWX + lx / _scale;
            var wzUnder:Number = _centerWZ + ly / _scale;
            var factor:Number = e.delta > 0 ? 1.2 : (1 / 1.2);
            var ns:Number = Math.max(_minScale, Math.min(_maxScale, _scale * factor));
            if (ns == _scale) return;
            _scale = ns;
            _centerWX = wxUnder - lx / _scale;
            _centerWZ = wzUnder - ly / _scale;
            clampCenter();
            applyView();
        }

        private function clampCenter():void
        {
            var padX:Number = _vw / (2 * _scale);
            var padZ:Number = _vh / (2 * _scale);
            var loX:Number = WX0 - padX * 0.4, hiX:Number = WX0 + SPAN + padX * 0.4;
            var loZ:Number = WZ0 - padZ * 0.4, hiZ:Number = WZ0 + SPAN + padZ * 0.4;
            if (_centerWX < loX) _centerWX = loX;
            if (_centerWX > hiX) _centerWX = hiX;
            if (_centerWZ < loZ) _centerWZ = loZ;
            if (_centerWZ > hiZ) _centerWZ = hiZ;
        }

        public function update(camX:Number, camZ:Number, lookX:Number, lookZ:Number, px:Number, pz:Number, mode:int):void
        {
            _camX = camX; _camZ = camZ; _lookX = lookX; _lookZ = lookZ;
            _playerX = px; _playerZ = pz; _playerMode = mode;
            if (_open) drawOverlay();
        }

        private function applyView():void
        {
            var leftWX:Number = _centerWX - (_vw * 0.5) / _scale;
            var topWZ:Number = _centerWZ - (_vh * 0.5) / _scale;
            if (_bmp != null) {
                var sc:Number = SPAN * _scale / BMP_PX;
                _bmp.scaleX = sc; _bmp.scaleY = sc;
                _bmp.x = (WX0 - leftWX) * _scale;
                _bmp.y = (WZ0 - topWZ) * _scale;
            }
            var placed:Array = [];
            _dotPos = [];
            for (var i:int = 0; i < PLACES.length; i++) {
                var p:Object = PLACES[i];
                var sx:Number = (Number(p.x) - leftWX) * _scale;
                var sy:Number = (Number(p.z) - topWZ) * _scale;
                var tf:TextField = _labelTfs[i] as TextField;
                var inView:Boolean = sx > 16 && sx < _vw - 24 && sy > 16 && sy < _vh - 24;
                var tw:Number = tf.textWidth + 8, th:Number = 21;
                var cand:Array = [[sx + 8, sy - 8], [sx + 8, sy + 8], [sx - tw - 8, sy - 8], [sx - tw - 8, sy + 8]];
                var chosen:Boolean = false, tx:Number = 0, ty:Number = 0;
                for (var c:int = 0; c < cand.length; c++) {
                    var cx0:Number = Number(cand[c][0]), cy0:Number = Number(cand[c][1]);
                    var hit:Boolean = false;
                    for (var q:int = 0; q < placed.length; q++) {
                        var b:Array = placed[q] as Array;
                        if (cx0 < Number(b[2]) + 3 && cx0 + tw > Number(b[0]) - 3 &&
                            cy0 < Number(b[3]) + 3 && cy0 + th > Number(b[1]) - 3) { hit = true; break; }
                    }
                    if (!hit) { tx = cx0; ty = cy0; chosen = true; break; }
                }
                tf.visible = inView && chosen;
                if (tf.visible) {
                    tf.x = tx; tf.y = ty;
                    placed.push([tx, ty, tx + tw, ty + th]);
                    _dotPos.push(sx, sy);
                }
            }
            drawOverlay();
        }

        private function drawOverlay():void
        {
            var leftWX:Number = _centerWX - (_vw * 0.5) / _scale;
            var topWZ:Number = _centerWZ - (_vh * 0.5) / _scale;
            _overlay.graphics.clear();
            for (var di:int = 0; di + 1 < _dotPos.length; di += 2) {
                _overlay.graphics.beginFill(0xffc857, 1);
                _overlay.graphics.drawCircle(Number(_dotPos[di]), Number(_dotPos[di + 1]), 3.2);
                _overlay.graphics.endFill();
            }
            // Camera view cone
            var cx:Number = (_camX - leftWX) * _scale;
            var cz:Number = (_camZ - topWZ) * _scale;
            var lx:Number = (_lookX - leftWX) * _scale;
            var lz:Number = (_lookZ - topWZ) * _scale;
            var ang:Number = Math.atan2(lz - cz, lx - cx);
            var r:Number = 38;
            _overlay.graphics.beginFill(0xffd166, 0.22);
            _overlay.graphics.moveTo(cx, cz);
            _overlay.graphics.lineTo(cx + Math.cos(ang - 0.42) * r, cz + Math.sin(ang - 0.42) * r);
            _overlay.graphics.lineTo(cx + Math.cos(ang + 0.42) * r, cz + Math.sin(ang + 0.42) * r);
            _overlay.graphics.lineTo(cx, cz);
            _overlay.graphics.endFill();
            _overlay.graphics.lineStyle(2, 0xffd166, 1);
            _overlay.graphics.drawCircle(cx, cz, 4.5);
            // Player dot
            if (_playerMode > 0) {
                var px:Number = (_playerX - leftWX) * _scale;
                var pz:Number = (_playerZ - topWZ) * _scale;
                _overlay.graphics.beginFill(0x5ff2a0, 1);
                _overlay.graphics.drawCircle(px, pz, 4);
                _overlay.graphics.endFill();
            }
            // Scale bar (rounded to 1/2/5 meter step)
            var targetPx:Number = 110;
            var rawM:Number = targetPx / _scale;
            var mag:Number = Math.pow(10, Math.floor(Math.log(rawM) / Math.LN10));
            var mn:Number = rawM / mag;
            var niceM:Number = (mn < 1.5 ? 1 : (mn < 3.5 ? 2 : (mn < 7.5 ? 5 : 10))) * mag;
            var barW:Number = niceM * _scale;
            var bx:Number = 16, by:Number = _vh - 20;
            _overlay.graphics.lineStyle(2, 0xdce8f8, 0.95);
            _overlay.graphics.moveTo(bx, by - 4); _overlay.graphics.lineTo(bx, by);
            _overlay.graphics.lineTo(bx + barW, by); _overlay.graphics.lineTo(bx + barW, by - 4);
        }

        private function ensureBakedImpl():void
        {
            if (_baked) return;
            _baked = true;
            var bmp:BitmapData = new BitmapData(BMP_PX, BMP_PX, false, 0x0b1320);
            var i:int, r:int, k:int;

            var gParks:Shape = new Shape();
            gParks.graphics.beginFill(0x17382a);
            for (i = 0; i + 5 < _d.parkT.length; i += 6) {
                gParks.graphics.moveTo(mx(_d.parkT[i]), mz(_d.parkT[i + 1]));
                gParks.graphics.lineTo(mx(_d.parkT[i + 2]), mz(_d.parkT[i + 3]));
                gParks.graphics.lineTo(mx(_d.parkT[i + 4]), mz(_d.parkT[i + 5]));
            }
            gParks.graphics.endFill();
            bmp.draw(gParks);

            // Building blocks >= 18 m height in chunks to keep Shape path counts modest.
            var gB:Shape = new Shape();
            gB.graphics.beginFill(0x1c283b, 0.95);
            var chunk:int = 0;
            for (i = 0; i < _d.nB; i++) {
                if (_d.bH[i] < 18) continue;
                var st:int = _d.bStart[i];
                var en:int = (i + 1 < _d.nB) ? _d.bStart[i + 1] : int(_d.bXZ.length * 0.5);
                if (en - st < 3) continue;
                var cx:Number = mx(_d.bCX[i]), cz:Number = mz(_d.bCZ[i]);
                if (cx < 0 || cx > BMP_PX || cz < 0 || cz > BMP_PX) continue;
                gB.graphics.moveTo(mx(_d.bXZ[st * 2]), mz(_d.bXZ[st * 2 + 1]));
                for (k = st + 1; k < en; k++) gB.graphics.lineTo(mx(_d.bXZ[k * 2]), mz(_d.bXZ[k * 2 + 1]));
                if (++chunk >= 2500) {
                    gB.graphics.endFill();
                    bmp.draw(gB);
                    gB = new Shape();
                    gB.graphics.beginFill(0x1c283b, 0.95);
                    chunk = 0;
                }
            }
            if (chunk > 0) { gB.graphics.endFill(); bmp.draw(gB); }

            var gWater:Shape = new Shape();
            gWater.graphics.beginFill(0x1b4f78);
            for (i = 0; i + 7 < _d.waterQ.length; i += 8) {
                var x0:Number = mx(_d.waterQ[i]), y0:Number = mz(_d.waterQ[i + 1]);
                var x1:Number = mx(_d.waterQ[i + 2]), y1:Number = mz(_d.waterQ[i + 3]);
                var x2:Number = mx(_d.waterQ[i + 4]), y2:Number = mz(_d.waterQ[i + 5]);
                var x3:Number = mx(_d.waterQ[i + 6]), y3:Number = mz(_d.waterQ[i + 7]);
                gWater.graphics.moveTo(x0, y0); gWater.graphics.lineTo(x1, y1);
                gWater.graphics.lineTo(x2, y2); gWater.graphics.lineTo(x3, y3);
            }
            gWater.graphics.endFill();
            bmp.draw(gWater);

            for (var pass:int = 0; pass < 3; pass++) {
                var gr:Shape = new Shape();
                var lw:Number = pass == 2 ? 3.2 : (pass == 1 ? 2.0 : 1.1);
                var col:uint = pass == 2 ? 0x7494bf : (pass == 1 ? 0x48627f : 0x2b3a4e);
                gr.graphics.lineStyle(lw, col, pass == 0 ? 0.85 : 0.96);
                for (r = 0; r < _d.nR; r++) {
                    var hc:int = _d.rHC[r];
                    var tier:int = hc <= 2 ? 2 : (hc <= 4 ? 1 : 0);
                    if (tier != pass) continue;
                    var rst:int = _d.rStart[r], cnt:int = _d.rCnt[r];
                    if (cnt < 2) continue;
                    var sx0:Number = mx(_d.rXYZ[rst * 3]), sz0:Number = mz(_d.rXYZ[rst * 3 + 2]);
                    if (sx0 < -200 || sx0 > BMP_PX + 200 || sz0 < -200 || sz0 > BMP_PX + 200) {
                        // still draw long roads that pass through the map bounds
                    }
                    gr.graphics.moveTo(sx0, sz0);
                    for (k = 1; k < cnt; k++) {
                        gr.graphics.lineTo(mx(_d.rXYZ[(rst + k) * 3]), mz(_d.rXYZ[(rst + k) * 3 + 2]));
                    }
                }
                bmp.draw(gr);
            }

            _base = bmp;
            _bmp = new Bitmap(bmp, "auto", true);
            _bmpHolder.addChild(_bmp);
        }

        private function mx(wx:Number):Number { return (wx - WX0) * K; }
        private function mz(wz:Number):Number { return (wz - WZ0) * K; }
    }
}
