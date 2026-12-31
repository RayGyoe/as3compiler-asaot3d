// ShMinimap.as -- bottom-left live radar minimap baked from ShData (water, parks, roads, landmarks).
//
// Static city base is baked ONCE into a BitmapData; per frame only an overlay Shape is redrawn
// with camera position/heading arrow, boat positions (cyan) and player marker. Clicking the map
// jumps the free camera to that world location. `visible` is toggled with M or the UI panel.

package shcity
{
    import flash.display.Bitmap;
    import flash.display.BitmapData;
    import flash.display.Shape;
    import flash.display.Sprite;
    import flash.display.Stage;
    import flash.geom.Rectangle;
    import flash.events.MouseEvent;

    public class ShMinimap
    {
        public var container:Sprite = new Sprite();

        // World window of the radar (core both banks + Yuyuan + Nanpu + North Bund + Waibaidu)
        public static const WX0:Number = -1350, WX1:Number = 1850;
        public static const WZ0:Number = -2100, WZ1:Number = 3700;
        private static const PW:Number = 180;

        private var _bmp:Bitmap = null;
        private var _base:BitmapData = null;
        private var _overlay:Shape = null;
        private var _scale:Number = 0.05625;
        private var _ph:Number = 326;
        private var _d:ShData;
        private var _boats:ShBoats;
        private var _onJump:Function;
        private var _jumping:Boolean = false;

        public function ShMinimap(d:ShData, boats:ShBoats, onJump:Function)
        {
            _d = d;
            _boats = boats;
            _onJump = onJump;
            _ph = Math.round((WZ1 - WZ0) * PW / (WX1 - WX0));
            _scale = PW / (WX1 - WX0);
            _base = bakeBase();

            _bmp = new Bitmap(_base);
            _bmp.smoothing = true;
            container.addChild(_bmp);
            _overlay = new Shape();
            container.addChild(_overlay);
            container.visible = true;
        }

        public function get isVisible():Boolean { return container.visible; }
        public function setVisible(v:Boolean):void { container.visible = v; }

        public function layout(stageW:Number, stageH:Number):void
        {
            container.x = 12;
            container.y = Math.max(90, Math.round(stageH - _ph - 12));
        }

        public function blocksPointer(x:Number, y:Number):Boolean
        {
            if (!container.visible) return false;
            return x >= container.x - 4 && x <= container.x + PW + 4 &&
                   y >= container.y - 4 && y <= container.y + _ph + 4;
        }

        private function mx(x:Number):Number { return (x - WX0) * _scale; }
        private function my(z:Number):Number { return (z - WZ0) * _scale; }

        private function bakeBase():BitmapData
        {
            var bmp:BitmapData = new BitmapData(int(PW), int(_ph), false, 0x0b1320);
            var i:int;

            // Parks (pre-triangulated triples, stride 6)
            var gParks:Shape = new Shape();
            gParks.graphics.beginFill(0x173326);
            for (i = 0; i + 5 < _d.parkT.length; i += 6) {
                gParks.graphics.moveTo(mx(_d.parkT[i]), my(_d.parkT[i + 1]));
                gParks.graphics.lineTo(mx(_d.parkT[i + 2]), my(_d.parkT[i + 3]));
                gParks.graphics.lineTo(mx(_d.parkT[i + 4]), my(_d.parkT[i + 5]));
            }
            gParks.graphics.endFill();
            bmp.draw(gParks);

            // Water (quads -> 2 triangles each, stride 8)
            var gWater:Shape = new Shape();
            gWater.graphics.beginFill(0x1b4a72);
            for (i = 0; i + 7 < _d.waterQ.length; i += 8) {
                var x0:Number = mx(_d.waterQ[i]), y0:Number = my(_d.waterQ[i + 1]);
                var x1:Number = mx(_d.waterQ[i + 2]), y1:Number = my(_d.waterQ[i + 3]);
                var x2:Number = mx(_d.waterQ[i + 4]), y2:Number = my(_d.waterQ[i + 5]);
                var x3:Number = mx(_d.waterQ[i + 6]), y3:Number = my(_d.waterQ[i + 7]);
                gWater.graphics.moveTo(x0, y0);
                gWater.graphics.lineTo(x1, y1);
                gWater.graphics.lineTo(x2, y2);
                gWater.graphics.moveTo(x0, y0);
                gWater.graphics.lineTo(x2, y2);
                gWater.graphics.lineTo(x3, y3);
            }
            gWater.graphics.endFill();
            bmp.draw(gWater);

            // Roads: minor thin dark-slate, major arterials brighter
            var gRoads:Shape = new Shape();
            for (var pass:int = 0; pass < 2; pass++) {
                gRoads.graphics.lineStyle(pass == 0 ? 1 : 1.5, pass == 0 ? 0x2a3648 : 0x4c627e, pass == 0 ? 0.75 : 0.95);
                for (var r:int = 0; r < _d.nR; r++) {
                    var hc:Number = _d.rHC[r];
                    var isMajor:Boolean = hc <= 3 || (hc <= 5 && (r % 2 == 0));
                    if ((pass == 0 && isMajor) || (pass == 1 && !isMajor)) continue;
                    var st:int = _d.rStart[r], cnt:int = _d.rCnt[r];
                    if (cnt < 2) continue;
                    gRoads.graphics.moveTo(mx(_d.rXYZ[st * 3]), my(_d.rXYZ[st * 3 + 2]));
                    for (var k:int = 1; k < cnt; k++) {
                        gRoads.graphics.lineTo(mx(_d.rXYZ[(st + k) * 3]), my(_d.rXYZ[(st + k) * 3 + 2]));
                    }
                }
            }
            bmp.draw(gRoads);

            // Landmark anchors as small warm gold blocks
            var lmX:Number, lmY:Number;
            var rc:Rectangle = new Rectangle(0, 0, 3, 3);
            for (i = 0; i < _d.nLM; i++) {
                lmX = mx(_d.lmX[i]); lmY = my(_d.lmZ[i]);
                if (lmX >= 2 && lmX < PW - 2 && lmY >= 2 && lmY < _ph - 2) {
                    rc.x = lmX - 1.5; rc.y = lmY - 1.5; bmp.fillRect(rc, 0xffc857);
                }
            }
            // Border frame
            var border:Shape = new Shape();
            border.graphics.lineStyle(1.5, 0x4a6b8c, 1);
            border.graphics.drawRect(0, 0, PW - 1, _ph - 1);
            bmp.draw(border);
            return bmp;
        }

        public function update(camX:Number, camZ:Number, lookX:Number, lookZ:Number,
                               playerX:Number, playerZ:Number, playerMode:int,
                               droneOn:Boolean, droneCX:Number, droneCZ:Number):void
        {
            if (!container.visible || _overlay == null) return;
            var g:flash.display.Graphics = _overlay.graphics;
            g.clear();

            // Drone formation anchor ring
            if (droneOn) {
                g.lineStyle(1, 0xff6ad5, 0.85);
                g.drawCircle(mx(droneCX), my(droneCZ), 7.0);
            }

            // Boats in cyan
            for (var i:int = 0; i < _boats.shipCount; i++) {
                var bx:Number = _boats.shipXAt(i), bz:Number = _boats.shipZAt(i);
                var px:Number = mx(bx), py:Number = my(bz);
                if (px < 1 || px > PW - 1 || py < 1 || py > _ph - 1) continue;
                g.beginFill(0x5fe3ff, 0.95);
                g.drawRect(px - 1.5, py - 1.5, 3, 3);
                g.endFill();
            }

            // Camera / player arrow
            var ax:Number = (playerMode > 0) ? playerX : camX;
            var az:Number = (playerMode > 0) ? playerZ : camZ;
            var dx:Number = lookX - ax, dz:Number = lookZ - az;
            var len:Number = Math.sqrt(dx * dx + dz * dz);
            if (len < 1e-3) { dx = 0; dz = 1; len = 1; }
            dx /= len; dz /= len;
            var cxp:Number = mx(ax), cyp:Number = my(az);
            if (cxp >= 0 && cxp <= PW && cyp >= 0 && cyp <= _ph) {
                // View cone rays
                g.lineStyle(1, 0xffd166, 0.7);
                g.moveTo(cxp, cyp);
                g.lineTo(cxp + (dx - dz * 0.32) * 18, cyp + (dz + dx * 0.32) * 18);
                g.moveTo(cxp, cyp);
                g.lineTo(cxp + (dx + dz * 0.32) * 18, cyp + (dz - dx * 0.32) * 18);
                g.beginFill(0xffd166, 1.0);
                g.drawCircle(cxp, cyp, 3.2);
                g.endFill();
            }
        }

        public function installClick(stage:Stage):void
        {
            var self:ShMinimap = this;
            _bmp.addEventListener(MouseEvent.CLICK, function (e:MouseEvent):void {
                var localX:Number = e.localX, localY:Number = e.localY;
                var wx:Number = WX0 + localX / _scale;
                var wz:Number = WZ0 + localY / _scale;
                if (_onJump != null) _onJump(wx, wz);
            });
        }
    }
}
