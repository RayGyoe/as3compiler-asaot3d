// NycRoofEquip -- batch 44: roof cornices, cedar water towers (barrel + cap + 320-vert
// trestle legs), HVAC boxes and sidewalk construction sheds streamed around the focus
// point within STREAM_RADIUS=560 m with the reference's 18 m movement threshold and
// MAX_* capacities (buildings.js:507-737). Six shared G-buffer materials (one per part
// kind), each mesh one instanced draw.
package city
{
    import asaot.three.core.BufferAttribute;
    import asaot.three.core.BufferGeometry;
    import asaot.three.materials.ShaderMaterial;
    import asaot.three.objects.Group;
    import asaot.three.objects.Mesh;

    public class NycRoofEquip
    {
        private static const STREAM_RADIUS:Number = 560.0;
        private static const R2:Number = STREAM_RADIUS * STREAM_RADIUS;
        private static const MAX_CORNICES:int = 7000;
        private static const MAX_WATER_TOWERS:int = 1400;
        private static const MAX_HVAC:int = 1600;
        private static const MAX_SHEDS:int = 300;

        private var _wt:Vector.<Number>, _hv:Vector.<Number>, _cn:Vector.<Number>, _sh:Vector.<Number>;
        private var _poolMeshes:Vector.<Mesh> = new Vector.<Mesh>();
        private var _poolCap:Vector.<int> = new Vector.<int>();
        private var _minX:Array = [], _minZ:Array = [], _maxX:Array = [], _maxZ:Array = [], _minY:Array = [], _maxY:Array = [];
        private var _count:Vector.<int> = new Vector.<int>();
        private var _lastFX:Number = NaN, _lastFZ:Number = NaN;
        public var lastCounts:Vector.<int> = new Vector.<int>();
        public var lastDrawPools:int = 0;

        public function NycRoofEquip(parent:Group, bdf:Object)
        {
            _wt = bdf["wtAll"] as Vector.<Number>;
            _hv = bdf["hvacAll"] as Vector.<Number>;
            _cn = bdf["corniceAll"] as Vector.<Number>;
            _sh = bdf["shedAll"] as Vector.<Number>;
            var parts:Array = bdf["wtParts"] as Array;
            var unitGeo:BufferGeometry = rawPart(parts[0]);
            var barrelGeo:BufferGeometry = rawPart(parts[1]);
            var coneGeo:BufferGeometry = rawPart(parts[2]);
            var legsGeo:BufferGeometry = rawPart(parts[3]);

            // Pool layout: 0=cornice, 1=legs, 2=barrel, 3=cone, 4=hvac, 5=shed.
            var geos:Array = [unitGeo, legsGeo, barrelGeo, coneGeo, unitGeo, unitGeo];
            var caps:Array = [MAX_CORNICES, MAX_WATER_TOWERS, MAX_WATER_TOWERS, MAX_WATER_TOWERS, MAX_HVAC, MAX_SHEDS];
            var kinds:Array = [4, 3, 1, 2, 5, 6];
            for (var i:int = 0; i < 6; i++) {
                var g:BufferGeometry = new BufferGeometry();
                var src:BufferGeometry = geos[i] as BufferGeometry;
                g.setAttribute("position", src.getAttribute("position"));
                g.setAttribute("normal", src.getAttribute("normal"));
                g.setAttribute("uv", src.getAttribute("uv"));
                g.setIndex(src.getIndex());
                var ip:BufferAttribute = new BufferAttribute(new Vector.<Number>(), 4); ip.divisor = 1;
                var isz:BufferAttribute = new BufferAttribute(new Vector.<Number>(), 4); isz.divisor = 1;
                g.setAttribute("iPos", ip);
                g.setAttribute("iSize", isz);
                var mat:ShaderMaterial = NycB44Shaders.roofInstMat(int(kinds[i]), 0.8, 0.0);
                var m:Mesh = new Mesh(g, mat);
                m.name = ["b44-cornices", "b44-wt-legs", "b44-wt-barrels", "b44-wt-cones", "b44-hvac", "b44-sheds"][i];
                m.castShadow = false;
                m.frustumCulled = false;
                m.visible = false;
                parent.add(m);
                _poolMeshes.push(m);
                _poolCap.push(int(caps[i]));
                _count.push(0);
                _minX[i] = 1e20; _minZ[i] = 1e20; _maxX[i] = -1e20; _maxZ[i] = -1e20; _minY[i] = 1e20; _maxY[i] = -1e20;
            }
        }

        private static function rawPart(c:Object):BufferGeometry
        {
            var g:BufferGeometry = new BufferGeometry();
            g.setAttribute("position", new BufferAttribute(c.p as Vector.<Number>, 3));
            g.setAttribute("normal", new BufferAttribute(c.n as Vector.<Number>, 3));
            g.setAttribute("uv", new BufferAttribute(c.uv as Vector.<Number>, 2));
            g.setIndex(new BufferAttribute(c.i as Vector.<Number>, 1));
            return g;
        }

        public function update(fx:Number, fz:Number, cam = null):void
        {
            if (!isNaN(_lastFX)) {
                var dx:Number = fx - _lastFX, dz:Number = fz - _lastFZ;
                if (dx * dx + dz * dz < 324.0) return;
            }
            _lastFX = fx; _lastFZ = fz;
            for (var i:int = 0; i < 6; i++) {
                _count[i] = 0;
                _minX[i] = 1e20; _minZ[i] = 1e20; _maxX[i] = -1e20; _maxZ[i] = -1e20; _minY[i] = 1e20; _maxY[i] = -1e20;
            }
            var nWT:int = int(_wt.length / 4);
            for (var w:int = 0; w < nWT; w++) {
                if (_count[1] >= MAX_WATER_TOWERS) break;
                var wo:int = w * 4;
                var wx:Number = _wt[wo], wy:Number = _wt[wo + 1], wz:Number = _wt[wo + 2], wry:Number = _wt[wo + 3];
                if (!inRadius(wx, wz, fx, fz)) continue;
                pushInst(1, wx, wy + 1.3, wz, wry, 1, 1, 1);
                pushInst(2, wx, wy + 4.2, wz, wry, 1, 1, 1);
                pushInst(3, wx, wy + 6.7, wz, wry, 1, 1, 1);
            }
            var nHV:int = int(_hv.length / 7);
            for (var h:int = 0; h < nHV && _count[4] < MAX_HVAC; h++) {
                var ho:int = h * 7;
                var hx:Number = _hv[ho], hy:Number = _hv[ho + 1], hz:Number = _hv[ho + 2];
                if (!inRadius(hx, hz, fx, fz)) continue;
                var hw:Number = _hv[ho + 3], hh:Number = _hv[ho + 4], hd:Number = _hv[ho + 5], hry:Number = _hv[ho + 6];
                pushInst(4, hx, hy + hh * 0.5, hz, hry, hw, hh, hd);
            }
            var nCN:int = int(_cn.length / 7);
            for (var c:int = 0; c < nCN && _count[0] < MAX_CORNICES; c++) {
                var co:int = c * 7;
                var cx:Number = _cn[co], cy:Number = _cn[co + 1], cz:Number = _cn[co + 2];
                if (!inRadius(cx, cz, fx, fz)) continue;
                pushInst(0, cx, cy, cz, _cn[co + 6], _cn[co + 3], _cn[co + 4], _cn[co + 5]);
            }
            var nSH:int = int(_sh.length / 7);
            for (var s:int = 0; s < nSH && _count[5] < MAX_SHEDS; s++) {
                var so:int = s * 7;
                var sx:Number = _sh[so], sy:Number = _sh[so + 1], sz:Number = _sh[so + 2];
                if (!inRadius(sx, sz, fx, fz)) continue;
                pushInst(5, sx, sy, sz, _sh[so + 6], _sh[so + 3], _sh[so + 4], _sh[so + 5]);
            }
            flush();
            if (cam != null) applyVisibility(cam);
        }

        private function inRadius(x:Number, z:Number, fx:Number, fz:Number):Boolean
        {
            var dx:Number = x - fx, dz:Number = z - fz;
            return dx * dx + dz * dz <= R2;
        }

        private var _cpuPos:Array = [new Vector.<Number>(), new Vector.<Number>(), new Vector.<Number>(),
            new Vector.<Number>(), new Vector.<Number>(), new Vector.<Number>()];
        private var _cpuSz:Array = [new Vector.<Number>(), new Vector.<Number>(), new Vector.<Number>(),
            new Vector.<Number>(), new Vector.<Number>(), new Vector.<Number>()];

        private function pushInst(p:int, x:Number, y:Number, z:Number, ry:Number, sx:Number, sy:Number, sz:Number):void
        {
            var idx:int = _count[p];
            if (idx >= _poolCap[p]) return;
            var aP:Vector.<Number> = _cpuPos[p] as Vector.<Number>;
            var aS:Vector.<Number> = _cpuSz[p] as Vector.<Number>;
            if (aP.length < (idx + 1) * 4) { aP.length = (idx + 64) * 4; aS.length = (idx + 64) * 4; }
            var o:int = idx * 4;
            aP[o] = x; aP[o + 1] = y; aP[o + 2] = z; aP[o + 3] = ry;
            aS[o] = sx; aS[o + 1] = sy; aS[o + 2] = sz; aS[o + 3] = 1.0;
            _count[p] = idx + 1;
            if (x - 2 < Number(_minX[p])) _minX[p] = x - 2;
            if (x + 2 > Number(_maxX[p])) _maxX[p] = x + 2;
            if (z - 2 < Number(_minZ[p])) _minZ[p] = z - 2;
            if (z + 2 > Number(_maxZ[p])) _maxZ[p] = z + 2;
            if (y - sy * 0.5 < Number(_minY[p])) _minY[p] = y - sy * 0.5;
            if (y + sy * 0.5 > Number(_maxY[p])) _maxY[p] = y + sy * 0.5;
        }

        private function flush():void
        {
            for (var li:int = 0; li < 6; li++) lastCounts[li] = _count[li];
            for (var i:int = 0; i < 6; i++) {
                var cnt:int = _count[i];
                if (cnt <= 0) { _poolMeshes[i].visible = false; continue; }
                var aP:Vector.<Number> = _cpuPos[i] as Vector.<Number>;
                var aS:Vector.<Number> = _cpuSz[i] as Vector.<Number>;
                if (aP.length > cnt * 4) { aP.length = cnt * 4; aS.length = cnt * 4; }
                var ip:BufferAttribute = new BufferAttribute(aP.concat(), 4); ip.divisor = 1; ip.needsUpdate = true;
                var isz:BufferAttribute = new BufferAttribute(aS.concat(), 4); isz.divisor = 1; isz.needsUpdate = true;
                var g:BufferGeometry = _poolMeshes[i].geometry as BufferGeometry;
                g.setAttribute("iPos", ip);
                g.setAttribute("iSize", isz);
                _poolMeshes[i].visible = true;
            }
        }

        public function applyVisibility(cam):void
        {
            var pls:Array = CameraPlanes.compute(cam, CameraPlanes.scratch);
            lastDrawPools = 0;
            for (var i:int = 0; i < 6; i++) {
                if (_count[i] == 0) { _poolMeshes[i].visible = false; continue; }
                var v:Boolean = CameraPlanes.boxIn(pls, Number(_minX[i]), Number(_minY[i]), Number(_minZ[i]),
                    Number(_maxX[i]), Number(_maxY[i]), Number(_maxZ[i]));
                _poolMeshes[i].visible = v;
                if (v) lastDrawPools++;
            }
        }
    }
}
