// Lightweight cinematic HUD for Shanghai: FPS badge, clickable top toolbar, speedometer,
// contextual key hints, nearby landmark chip and fading toast. Pure Flash display list;
// passive layers never intercept mouse input, only toolbar pills do.
package shcity
{
    import flash.display.Sprite;
    import flash.display.Shape;
    import flash.events.MouseEvent;
    import flash.text.TextField;
    import flash.text.TextFormat;

    public class ShHud
    {
        private static const FONT:String = "Arial";

        public var container:Sprite = new Sprite();
        private var _passive:Sprite = new Sprite();
        private var _toolbar:Sprite = new Sprite();

        private var _brandRoot:Sprite = new Sprite();
        private var _brandBg:Shape = new Shape();
        private var _brandTitle:TextField;
        private var _brandSub:TextField;
        private var _fpsColor:uint = 0x5ff2a0;

        private var _pills:Array = [];
        private var _pillStates:Array = [false, false, false, true, true];

        private var _speedCard:Sprite;
        private var _speedBg:Shape = new Shape();
        private var _speedBarBg:Shape = new Shape();
        private var _speedBar:Shape = new Shape();
        private var _speedVal:TextField;
        private var _speedUnit:TextField;
        private var _speedInfo:TextField;
        private var _speedMode:TextField;

        private var _hintRoot:Sprite = new Sprite();
        private var _hintBg:Shape = new Shape();
        private var _hintTf:TextField;

        private var _locRoot:Sprite = new Sprite();
        private var _locBg:Shape = new Shape();
        private var _locTf:TextField;

        private var _toastRoot:Sprite = new Sprite();
        private var _toastBg:Shape = new Shape();
        private var _toastTf:TextField;
        private var _toastAlpha:Number = 0;
        private var _toastHold:Number = 0;

        private var _stageW:Number = 1280;
        private var _stageH:Number = 720;
        private var _panelOn:Boolean = true;
        private var _minimapOn:Boolean = true;
        private var _hudOn:Boolean = true;

        private var _slowAcc:Number = 0;
        private var _fps:Number = 60;
        private var _lastHint:String = "";

        public function ShHud(cbCamStyle:Function, cbAerial:Function, cbMap:Function, cbAo:Function, cbHdr:Function)
        {
            container.mouseEnabled = false;
            _passive.mouseEnabled = false;
            _passive.mouseChildren = false;
            _toolbar.mouseEnabled = false;
            _toolbar.mouseChildren = true;
            container.addChild(_passive);
            container.addChild(_toolbar);

            _brandRoot.mouseEnabled = false;
            _brandRoot.mouseChildren = false;
            _brandRoot.addChild(_brandBg);
            _brandTitle = makeField("上海 · 一江两岸", 14, 0xf2f6fc, true);
            _brandSub = makeField("电影 HDR · 60 FPS", 11, _fpsColor, false);
            _brandTitle.x = 8; _brandTitle.y = 2;
            _brandSub.x = 8; _brandSub.y = 22;
            _brandRoot.addChild(_brandTitle);
            _brandRoot.addChild(_brandSub);
            _brandRoot.x = 132; _brandRoot.y = 10;
            _passive.addChild(_brandRoot);
            drawBrandBg();

            addPill("镜头 Z", 86, cbCamStyle, "cam");
            addPill("航拍 U", 86, cbAerial, "aerial");
            addPill("地图 Tab", 96, cbMap, "map");
            addPill("环境光 O", 96, cbAo, "ao");
            addPill("HDR F8", 90, cbHdr, "hdr");

            _speedCard = new Sprite();
            _speedCard.mouseEnabled = false;
            _speedCard.mouseChildren = false;
            _speedCard.addChild(_speedBg);
            _speedCard.addChild(_speedBarBg);
            _speedCard.addChild(_speedBar);
            _speedVal = makeField("0", 32, 0xffffff, true);
            _speedUnit = makeField("km/h", 12, 0x9db2ce, false);
            _speedMode = makeField("自由观景", 12, 0x6fb8ff, true);
            _speedInfo = makeField("", 11, 0xbdd0e8, false);
            _speedVal.x = 12; _speedVal.y = 2;
            _speedUnit.y = 28;
            _speedMode.x = 12; _speedMode.y = 76;
            _speedInfo.x = 100; _speedInfo.y = 78;
            _speedCard.addChild(_speedVal);
            _speedCard.addChild(_speedUnit);
            _speedCard.addChild(_speedMode);
            _speedCard.addChild(_speedInfo);
            redrawSpeedBg();
            _passive.addChild(_speedCard);

            _hintRoot.mouseEnabled = false;
            _hintRoot.mouseChildren = false;
            _hintRoot.addChild(_hintBg);
            _hintTf = makeField("", 11, 0xdce8f8, false);
            _hintRoot.addChild(_hintTf);
            _passive.addChild(_hintRoot);

            _locRoot.mouseEnabled = false;
            _locRoot.mouseChildren = false;
            _locRoot.addChild(_locBg);
            _locTf = makeField("陆家嘴核心", 11, 0xffd27d, false);
            _locTf.x = 8; _locTf.y = 5;
            _locRoot.addChild(_locTf);
            _passive.addChild(_locRoot);

            _toastRoot.mouseEnabled = false;
            _toastRoot.mouseChildren = false;
            _toastRoot.addChild(_toastBg);
            _toastTf = makeField("", 13, 0xf4f8ff, true);
            _toastRoot.addChild(_toastTf);
            _toastRoot.alpha = 0;
            _toastRoot.visible = false;
            container.addChild(_toastRoot);

            _lastHint = "WASD 移动 · 拖拽环视 · 滚轮缩放 · V 机位 · Z 镜头 · Tab 大地图";
            drawHintBox(_lastHint);
            layout(1280, 720);
        }

        private function makeClickCb(key:String):Function
        {
            return function (e:MouseEvent):void {
                e.stopPropagation();
                for (var i:int = 0; i < _pills.length; i++) {
                    if (_pills[i].key == key) {
                        (_pills[i].cb as Function)();
                        break;
                    }
                }
            };
        }

        private function addPill(label:String, w:Number, cb:Function, key:String):void
        {
            var sp:Sprite = new Sprite();
            sp.buttonMode = true;
            sp.useHandCursor = true;
            sp.mouseEnabled = true;
            var bg:Shape = new Shape();
            sp.addChild(bg);
            var tf:TextField = makeField(label, 12, 0xe8f0fa, false);
            tf.y = 5;
            sp.addChild(tf);
            sp.addEventListener(MouseEvent.MOUSE_DOWN, function (e:MouseEvent):void { e.stopPropagation(); });
            sp.addEventListener(MouseEvent.CLICK, makeClickCb(key));
            _toolbar.addChild(sp);
            var entry:Object = { root: sp, bg: bg, tf: tf, w: w, cb: cb, key: key };
            _pills.push(entry);
            drawPill(entry, _pillStates[_pills.length - 1]);
        }

        private function drawPill(p:Object, active:Boolean):void
        {
            var bg:Shape = p.bg as Shape;
            var w:Number = Number(p.w);
            bg.graphics.clear();
            bg.graphics.beginFill(active ? 0x1f5f9e : 0x101c2b, active ? 0.88 : 0.76);
            bg.graphics.lineStyle(1, active ? 0x69b8ff : 0x2c425c, 0.9);
            bg.graphics.drawRoundRect(0, 0, w, 28, 12, 12);
            bg.graphics.endFill();
            var tf:TextField = p.tf as TextField;
            tf.textColor = active ? 0xffffff : 0xd8e4f2;
            tf.x = (w - tf.textWidth) * 0.5 - 2;
        }

        public function setPillActive(index:int, active:Boolean):void
        {
            if (index < 0 || index >= _pills.length) return;
            if (_pillStates[index] == active) return;
            _pillStates[index] = active;
            drawPill(_pills[index], active);
        }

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

        private function updateField(tf:TextField, s:String):void
        {
            if (tf == null || tf.text == s) return;
            tf.text = s;
            tf.width = tf.textWidth + 12;
            tf.height = tf.textHeight + 8;
        }

        private function drawBrandBg():void
        {
            _brandBg.graphics.clear();
            _brandBg.graphics.beginFill(0x0b1522, 0.76);
            _brandBg.graphics.lineStyle(1, 0x2c435e, 0.85);
            _brandBg.graphics.drawRoundRect(0, 0, 186, 46, 12, 12);
            _brandBg.graphics.endFill();
        }

        private function redrawSpeedBg():void
        {
            _speedBg.graphics.clear();
            _speedBg.graphics.beginFill(0x0b1522, 0.78);
            _speedBg.graphics.lineStyle(1, 0x2c435e, 0.85);
            _speedBg.graphics.drawRoundRect(0, 0, 190, 104, 14, 14);
            _speedBg.graphics.endFill();
            _speedBarBg.graphics.clear();
            _speedBarBg.graphics.beginFill(0x1d2d40, 1);
            _speedBarBg.graphics.drawRoundRect(14, 58, 162, 6, 3, 3);
            _speedBarBg.graphics.endFill();
        }

        private function drawHintBox(s:String):void
        {
            _hintTf.text = s;
            _hintTf.width = _hintTf.textWidth + 12;
            _hintTf.height = _hintTf.textHeight + 8;
            var hw:Number = _hintTf.textWidth + 28;
            _hintBg.graphics.clear();
            _hintBg.graphics.beginFill(0x0b1522, 0.76);
            _hintBg.graphics.lineStyle(1, 0x253a54, 0.85);
            _hintBg.graphics.drawRoundRect(-hw * 0.5, 0, hw, 26, 13, 13);
            _hintBg.graphics.endFill();
            _hintTf.x = -hw * 0.5 + 11;
            _hintTf.y = 3;
        }

        public function layout(stageW:Number, stageH:Number):void
        {
            _stageW = stageW;
            _stageH = stageH;

            var totalW:Number = 0;
            for (var i:int = 0; i < _pills.length; i++) totalW += Number(_pills[i].w) + (i > 0 ? 8 : 0);
            var minX:Number = 328;
            var maxX:Number = (_panelOn ? stageW - 246 : stageW - 20);
            var startX:Number = Math.max(minX, Math.min(maxX - totalW, (stageW - totalW) * 0.5));
            var px:Number = startX;
            for (i = 0; i < _pills.length; i++) {
                var sp:Sprite = _pills[i].root as Sprite;
                sp.x = px; sp.y = 12;
                px += Number(_pills[i].w) + 8;
            }

            var sx:Number = _panelOn ? (stageW - 244 - 202) : (stageW - 206);
            _speedCard.x = Math.max(220, sx);
            _speedCard.y = stageH - 118;

            var leftSafe:Number = _minimapOn ? 216 : 24;
            var rightSafe:Number = _speedCard.x - 14;
            var hintCenter:Number = (leftSafe + rightSafe) * 0.5;
            _hintRoot.x = hintCenter;
            _hintRoot.y = stageH - 40;

            _locRoot.x = 14;
            _locRoot.y = stageH - (_minimapOn ? 340 : 96);
        }

        public function setPanelState(panelOn:Boolean, minimapOn:Boolean):void
        {
            if (_panelOn == panelOn && _minimapOn == minimapOn) return;
            _panelOn = panelOn;
            _minimapOn = minimapOn;
            layout(_stageW, _stageH);
        }

        public function setVisible(v:Boolean):void
        {
            _hudOn = v;
            _passive.visible = v;
            _toolbar.visible = v;
            if (!v) { _toastRoot.visible = false; _toastAlpha = 0; }
        }

        public function get isVisible():Boolean { return _hudOn; }

        public function blocksPointer(x:Number, y:Number):Boolean
        {
            if (!_hudOn) return false;
            for (var i:int = 0; i < _pills.length; i++) {
                var sp:Sprite = _pills[i].root as Sprite;
                if (x >= sp.x && x <= sp.x + Number(_pills[i].w) && y >= sp.y && y <= sp.y + 28) return true;
            }
            return false;
        }

        public function showToast(msg:String):void
        {
            if (msg == null || msg.length == 0) return;
            updateField(_toastTf, msg);
            var w:Number = Math.max(160, _toastTf.textWidth + 32);
            _toastBg.graphics.clear();
            _toastBg.graphics.beginFill(0x0d1c2f, 0.9);
            _toastBg.graphics.lineStyle(1.2, 0x64b5f6, 0.95);
            _toastBg.graphics.drawRoundRect(0, 0, w, 34, 17, 17);
            _toastBg.graphics.endFill();
            _toastTf.x = 14; _toastTf.y = 7;
            _toastRoot.x = (_stageW - w) * 0.5;
            _toastRoot.y = 54;
            _toastAlpha = 1;
            _toastHold = 1.8;
            _toastRoot.visible = _hudOn;
        }

        public function update(dt:Number, msAvg:Number, mode:int, speedMS:Number, altM:Number, camY:Number, locationName:String):void
        {
            if (_toastHold > 0) {
                _toastHold -= dt;
            } else if (_toastAlpha > 0) {
                _toastAlpha = Math.max(0, _toastAlpha - dt * 1.4);
                if (_toastAlpha <= 0.01) _toastRoot.visible = false;
            }
            _toastRoot.alpha = _toastAlpha * (_hudOn ? 1 : 0);

            _slowAcc += dt;
            if (_slowAcc < 0.1) return;
            _slowAcc = 0;

            if (msAvg > 1) _fps = 1000 / msAvg;
            var newCol:uint = _fps >= 48 ? 0x5ff2a0 : (_fps >= 30 ? 0xffd166 : 0xff6b6b);
            if (newCol != _fpsColor) {
                _fpsColor = newCol;
                _brandSub.textColor = newCol;
            }
            updateField(_brandSub, "电影 HDR · " + Math.round(_fps).toString() + " FPS");

            var kmh:Number = Math.abs(speedMS) * 3.6;
            var modeName:String = "自由观景";
            if (mode == 1) modeName = "行人漫步";
            else if (mode == 2) modeName = "外滩驾车";
            else if (mode == 3) modeName = "武康单车";
            else if (mode == 4) modeName = "低空直升机";
            else if (mode == 5) modeName = "浦江游船";
            updateField(_speedMode, modeName);
            updateField(_speedVal, Math.round(kmh).toString());
            _speedUnit.x = _speedVal.x + _speedVal.textWidth + 2;
            _speedInfo.text = (mode == 4 ? "海拔 " : "高度 ") + Math.round(camY).toString() + " m";
            _speedInfo.width = _speedInfo.textWidth + 12;
            var fracMax:Number = (mode == 4 ? 180 : (mode == 2 ? 120 : 40));
            var frac:Number = Math.min(1, kmh / fracMax);
            _speedBar.graphics.clear();
            if (frac > 0.005) {
                _speedBar.graphics.beginFill(0x56b6ff, 1);
                _speedBar.graphics.drawRoundRect(14, 58, Math.max(4, 162 * frac), 6, 3, 3);
                _speedBar.graphics.endFill();
            }

            if (locationName != _locTf.text) {
                updateField(_locTf, locationName);
                _locBg.graphics.clear();
                _locBg.graphics.beginFill(0x0b1522, 0.78);
                _locBg.graphics.lineStyle(1, 0x2c435e, 0.8);
                _locBg.graphics.drawRoundRect(0, 0, _locTf.textWidth + 24, 28, 10, 10);
                _locBg.graphics.endFill();
            }

            var hint:String = "WASD 移动 · 拖拽环视 · 滚轮缩放 · V 机位 · Z 镜头 · Tab 大地图";
            if (mode == 1) hint = "W/S 前进后退 · A/D 平移 · Shift 奔跑 · Z 第一人称 · Tab 地图 · 0 机位";
            else if (mode == 2) hint = "W/S 油门刹车 · A/D 转向 · Z 驾驶舱视角 · Tab 地图 · 0 机位";
            else if (mode == 3) hint = "W/S 骑行 · A/D 转向 · Shift 冲刺 · Z 第一人称 · Tab 地图 · 0 机位";
            else if (mode == 4) hint = "WASD 飞行 · Space/E 上升 · Q/C 下降 · Z 机头视角 · U 航拍 · Tab 地图";
            else if (mode == 5) hint = "W/S 航速 · A/D 转向 · B 船笛 · R 江面反射 · Tab 地图 · 0 机位";
            if (hint != _lastHint) {
                _lastHint = hint;
                drawHintBox(hint);
                layout(_stageW, _stageH);
            }
        }
    }
}
