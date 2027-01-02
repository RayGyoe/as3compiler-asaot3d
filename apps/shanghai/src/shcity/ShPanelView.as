// ShPanelView.as -- compact Chinese control panel for Shanghai on asaotui (linked in place).
//
// Explicit fixed-height buttons (24 px, fontSize 11) and pure-CJK active marker U+FF1E "＞" so
// every button label stays in the same CJK font run (ASCII ">" switched fallback font and jumped
// SkParagraph line height, making selected rows taller and pushing bottom rows off-screen).
// Non-scrolling total height ~600 px -> fits without ScrollViewWidget (no aboveContent chrome).
//
// Visibility is driven through `panelVisible` in render() rather than rootDisplay().visible,
// because UiApp internals may re-show the root on reflow/invalidate.

package shcity
{
    import asaot.ui.Dirty;
    import asaot.ui.Node;
    import asaot.ui.View;
    import asaot.ui.button;
    import asaot.ui.column;
    import asaot.ui.divider;
    import asaot.ui.row;
    import asaot.ui.slider;
    import asaot.ui.text;
    import asaot.ui.style.Length;

    public class ShPanelView extends View
    {
        public static const PANEL_W:Number = 248;
        private static const PAD:Number = 8;
        private static const GAP:Number = 2;

        public var panelVisible:Boolean = true;
        public var presetIdx:int = 1;
        public var viewIdx:int = 0;
        public var playerMode:int = 0;
        public var hour:Number = 20.4;
        public var uplight:Boolean = true;
        public var lightShow:Boolean = true;
        public var dronesOn:Boolean = true;
        public var fogOn:Boolean = false;
        public var reflectOn:Boolean = true;
        public var shadowOn:Boolean = true;
        public var soundOn:Boolean = false;
        public var mapOn:Boolean = true;

        public var actions:Object = null;
        private var _w:Number = 1280, _h:Number = 800;
        private var _cb:Function;

        private static const PRESET_SHORT:Array = ["晴好黄昏", "璀璨灯秀", "平流雾穿云", "黄梅雨夜", "正午晴空"];
        private static const MODE_NAMES:Array = ["自由观景", "1 行人漫步", "2 外滩驾车", "3 武康单车", "4 低空直升机", "5 浦江游船"];
        private static const VIEW_SHORT:Array = ["陆家嘴全景", "隔江万国楼", "高空俯瞰", "外白渡桥", "海关钟楼",
                                                "豫园湖心亭", "南京路", "静安寺金顶", "武康大楼", "南浦大桥"];

        public function ShPanelView(actions:Object, onInvalidate:Function)
        {
            super();
            this.actions = actions;
            _cb = onInvalidate;
        }

        public function setStageSize(w:Number, h:Number):void { _w = w; _h = h; }

        public function blocksPointer(x:Number, y:Number):Boolean
        {
            return panelVisible && x >= _w - PANEL_W;
        }

        private function hourText(h:Number):String
        {
            var hh:int = int(h) % 24;
            var mm:int = int((h - int(h)) * 60);
            return (hh < 10 ? "0" : "") + hh + ":" + (mm < 10 ? "0" : "") + mm;
        }

        private function hdr(label:String):Node
        {
            return text(label, { text: { fontSize: 10, fontWeight: "bold", color: 0x7E91AD } });
        }

        private function btn(k:String, label:String, w:Number, onTap:Function):Node
        {
            return button({ key: k, label: label, width: Length.px(w), height: Length.px(23),
                            text: { fontSize: 11, color: 0xE8F0FA }, onClick: onTap });
        }

        public override function render():Node
        {
            if (!panelVisible) {
                return row({ key: "shHidden", size: [Length.px(0), Length.px(0)] }, []);
            }

            var w:Number = PANEL_W - PAD * 2;
            var halfW:Number = (w - 6) / 2;
            var kids:Array = [];
            kids.push(text("上海 · 一江两岸", { text: { fontSize: 14, fontWeight: "bold", color: 0xF2F6FC } }));
            kids.push(text("魔都电影感 · Blender 建模 · 原生渲染", { text: { fontSize: 10, color: 0x8EA3C2 } }));
            kids.push(divider({ size: [Length.pct(1), Length.px(1)], background: 0x25334A }));

            kids.push(slider("时刻 " + hourText(hour), { key: "hour", value: hour / 24.0,
                onChange: function (v:Number):void {
                    hour = v * 24.0;
                    if (actions.onHour != null) actions.onHour(hour);
                    if (_cb != null) _cb(Dirty.ALL);
                } }));

            kids.push(hdr("招牌预设（P）"));
            for (var p:int = 0; p < 5; p += 2) kids.push(makePresetRow(p, halfW));
            kids.push(makeToggleRow("tA", "uplight", "暖金泛光", uplight, halfW, "lightShow", "灯光秀", lightShow));
            kids.push(makeToggleRow("tB", "drones", "无人机编队", dronesOn, halfW, "fog", "平流雾层", fogOn));
            kids.push(makeToggleRow("tC", "reflect", "江面反射", reflectOn, halfW, "shadow", "阳光阴影", shadowOn));
            kids.push(makeToggleRow("tD", "sound", "船笛声音", soundOn, halfW, "map", "小地图", mapOn));

            kids.push(hdr("玩家模式（0 自由相机）"));
            kids.push(makeModeRow(0, -1, w, halfW));
            kids.push(makeModeRow(1, 2, w, halfW));
            kids.push(makeModeRow(3, 4, w, halfW));
            kids.push(makeModeRow(5, -1, w, halfW));

            kids.push(hdr("十大机位（V / Shift+0..9）"));
            for (var v:int = 0; v < 10; v += 2) kids.push(makeViewRow(v, halfW));

            kids.push(divider({ size: [Length.pct(1), Length.px(1)], background: 0x25334A }));
            kids.push(text("Tab 全屏地图 · Z 镜头 · U 航拍 · O 环境光", { text: { fontSize: 10, color: 0x9DB2CE } }));

            return row({ flexDirection: "row", justifyContent: "flex-end",
                         size: [Length.pct(1), Length.pct(1)] }, [
                column({ key: "shPanel", width: Length.px(PANEL_W), background: 0x0E1521,
                         padding: PAD, gap: GAP,
                         borderWidths: [0, 0, 0, 1], borderColor: 0x25334A,
                         text: { color: 0xDCE6F5 } }, kids)
            ]);
        }

        private function makePresetRow(startIdx:int, halfW:Number):Node
        {
            var r:Array = [];
            for (var k:int = 0; k < 2; k++) {
                var idx:int = startIdx + k;
                if (idx >= 5) {
                    r.push(btn("hornBtn", "鸣笛(B)", halfW, function ():void {
                        if (actions.onHorn != null) actions.onHorn();
                    }));
                    continue;
                }
                var iCopy:int = idx;
                var lbl:String = (presetIdx == iCopy ? "＞" : "") + PRESET_SHORT[iCopy];
                r.push(btn("pre" + iCopy, lbl, halfW, function ():void {
                    if (actions.onPreset != null) actions.onPreset(iCopy);
                    if (_cb != null) _cb(Dirty.ALL);
                }));
            }
            return row({ key: "pr" + startIdx, gap: 6 }, r);
        }

        private function makeToggleRow(rowKey:String, k1:String, l1:String, b1:Boolean, halfW:Number,
                                       k2:String, l2:String, b2:Boolean):Node
        {
            var keyA:String = k1, labelA:String = l1, valA:Boolean = b1;
            var keyB:String = k2, labelB:String = l2, valB:Boolean = b2;
            return row({ key: rowKey, gap: 6 }, [
                btn("btn_" + keyA, labelA + (valA ? "：开" : "：关"), halfW, function ():void {
                    if (actions.onToggle != null) actions.onToggle(keyA);
                    if (_cb != null) _cb(Dirty.ALL);
                }),
                btn("btn_" + keyB, labelB + (valB ? "：开" : "：关"), halfW, function ():void {
                    if (actions.onToggle != null) actions.onToggle(keyB);
                    if (_cb != null) _cb(Dirty.ALL);
                })
            ]);
        }

        private function makeModeRow(a:int, b:int, fullW:Number, halfW:Number):Node
        {
            var arr:Array = [];
            var ia:int = a;
            arr.push(btn("mode" + ia, (playerMode == ia ? "＞" : "") + MODE_NAMES[ia],
                         b >= 0 ? halfW : fullW, function ():void {
                if (actions.onMode != null) actions.onMode(ia);
                if (_cb != null) _cb(Dirty.ALL);
            }));
            if (b >= 0) {
                var ib:int = b;
                arr.push(btn("mode" + ib, (playerMode == ib ? "＞" : "") + MODE_NAMES[ib], halfW, function ():void {
                    if (actions.onMode != null) actions.onMode(ib);
                    if (_cb != null) _cb(Dirty.ALL);
                }));
            }
            return row({ key: "mrow" + a, gap: 6 }, arr);
        }

        private function makeViewRow(a:int, halfW:Number):Node
        {
            var va:int = a, vb:int = a + 1;
            return row({ key: "vrow" + a, gap: 6 }, [
                btn("vw" + va, (viewIdx == va ? "＞" : "") + VIEW_SHORT[va], halfW, function ():void {
                    if (actions.onView != null) actions.onView(va);
                    if (_cb != null) _cb(Dirty.ALL);
                }),
                btn("vw" + vb, (viewIdx == vb ? "＞" : "") + VIEW_SHORT[vb], halfW, function ():void {
                    if (actions.onView != null) actions.onView(vb);
                    if (_cb != null) _cb(Dirty.ALL);
                })
            ]);
        }
    }
}
