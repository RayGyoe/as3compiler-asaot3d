// FireEscapes -- batch 44: verbatim port of slop-newyork fire-escapes.js streaming
// buckets (NEAR detail per-landing 3D geometry within 70 m, MID whole-plane within
// 115 m, and 4x4 = 16 FAR spatial buckets across the +-560 m focus box) plus the
// reference's exact 18 m movement threshold (buildings.js update()).
//
// Instance stream attributes (escapeSize, escapePlace) are packed on CPU; per-instance
// transform (rotation by facing + translation) is applied inside the G-buffer vertex
// shader from feOrigin (x, y, z, facing) so all three buckets share ONE ShaderMaterial.
package city
{
    import asaot.three.core.BufferAttribute;
    import asaot.three.core.BufferGeometry;
    import asaot.three.materials.ShaderMaterial;
    import asaot.three.objects.Group;
    import asaot.three.objects.Mesh;

    public class FireEscapes
    {
        private static const MAX_ESCAPES:int = 2400;
        private static const DETAIL_DIST:Number = 70.0;
        private static const NEAR_SHADOW_DIST:Number = 115.0;
        private static const FAR_GRID:int = 4;
        private static const FAR_SPAN:Number = 560.0;
        private static const FAR_CELL:Number = 280.0; // (FAR_SPAN*2)/FAR_GRID
        private static const NEAR_CAPACITY:int = 1600;
        private static const FAR_CAPACITY:int = 1088;
        private static const STREAM_RADIUS:Number = 560.0;

        private var _placements:Vector.<Number>;
        private var _count:int = 0;
        private var _meshes:Vector.<Mesh> = new Vector.<Mesh>();
        private var _sizeArr:Array = [];
        private var _placeArr:Array = [];
        private var _originArr:Array = [];
        private var _minX:Array = [];
        private var _minY:Array = [];
        private var _minZ:Array = [];
        private var _maxX:Array = [];
        private var _maxY:Array = [];
        private var _maxZ:Array = [];
        private var _bucketCount:Vector.<int> = new Vector.<int>(18, true);

        private var _rings:Array = [];
        private var _ringCount:Vector.<int> = new Vector.<int>(36, true);
        private var _lastFocusX:Number = NaN;
        private var _lastFocusZ:Number = NaN;
        public var lastVisibleBuckets:int = 0;
        public var lastTotalInstances:int = 0;
        public var updateCalls:int = 0;

        public function FireEscapes(parent:Group, feLand:Object, feWhole:Object, placements:Vector.<Number>)
        {
            _placements = placements;
            _count = int(placements.length / 9);
            var mat:ShaderMaterial = NycB44Shaders.feMat();
            var landGeo:BufferGeometry = makeBaseGeo(feLand);
            var wholeGeo:BufferGeometry = makeBaseGeo(feWhole);
            for (var i:int = 0; i < 18; i++) {
                var base:BufferGeometry = i == 0 ? landGeo : wholeGeo;
                // Each bucket gets its own geometry view over shared CPU arrays + own instance buffers.
                var g:BufferGeometry = new BufferGeometry();
                g.setAttribute("position", base.getAttribute("position"));
                g.setAttribute("normal", base.getAttribute("normal"));
                g.setAttribute("aPart", base.getAttribute("aPart"));
                g.setAttribute("aBars", base.getAttribute("aBars"));
                g.setIndex(base.getIndex());
                var cap:int = i == 0 ? NEAR_CAPACITY : FAR_CAPACITY;
                var sz:Vector.<Number> = new Vector.<Number>(cap * 4, true);
                var pl:Vector.<Number> = new Vector.<Number>(cap * 4, true);
                var og:Vector.<Number> = new Vector.<Number>(cap * 4, true);
                _sizeArr[i] = sz; _placeArr[i] = pl; _originArr[i] = og;
                // Initial 0-length placeholders; replaced by sliced arrays on flush.
                var sa:BufferAttribute = new BufferAttribute(new Vector.<Number>(), 4); sa.divisor = 1;
                var pa:BufferAttribute = new BufferAttribute(new Vector.<Number>(), 4); pa.divisor = 1;
                var oa:BufferAttribute = new BufferAttribute(new Vector.<Number>(), 4); oa.divisor = 1;
                g.setAttribute("escapeSize", sa);
                g.setAttribute("escapePlace", pa);
                g.setAttribute("feOrigin", oa);
                var m:Mesh = new Mesh(g, mat);
                m.name = i == 0 ? "FireEscapesNear" : (i == 1 ? "FireEscapesMid" : ("FireEscapesFar#" + (i - 2)));
                m.castShadow = false;
                m.receiveShadow = true;
                m.frustumCulled = false;
                m.visible = false;
                parent.add(m);
                _meshes.push(m);
            }
            // Pre-allocate 36 distance rings (16 m each up to 576 m) with fixed capacity 8000 to avoid GC churn.
            for (var r:int = 0; r < 36; r++) {
                _rings[r] = new Vector.<int>(8000, true);
            }
        }

        private static function makeBaseGeo(src:Object):BufferGeometry
        {
            var g:BufferGeometry = new BufferGeometry();
            var p:Vector.<Number> = src.p as Vector.<Number>;
            var nv:int = int(p.length / 3);
            g.setAttribute("position", new BufferAttribute(p, 3));
            g.setAttribute("normal", new BufferAttribute(src.n as Vector.<Number>, 3));
            g.setAttribute("aPart", new BufferAttribute(src.part as Vector.<Number>, 4));
            var bars:Vector.<Number> = src.bars as Vector.<Number>;
            g.setAttribute("aBars", new BufferAttribute(bars, int(bars.length / nv)));
            g.setIndex(new BufferAttribute(src.i as Vector.<Number>, 1));
            return g;
        }

        public function update(focusX:Number, focusZ:Number, cam = null, forwardX:Number = 0, forwardZ:Number = 1):void
        {
            if (!isNaN(_lastFocusX)) {
                var fdx:Number = focusX - _lastFocusX, fdz:Number = focusZ - _lastFocusZ;
                if (fdx * fdx + fdz * fdz < 324.0) {
                    if (cam != null) applyVisibility(cam);
                    return;
                }
            }
            _lastFocusX = focusX; _lastFocusZ = focusZ;
            updateCalls++;
            for (var i:int = 0; i < 18; i++) {
                _bucketCount[i] = 0;
                _minX[i] = 1e20; _minY[i] = 1e20; _minZ[i] = 1e20;
                _maxX[i] = -1e20; _maxY[i] = -1e20; _maxZ[i] = -1e20;
            }
            for (var r:int = 0; r < 36; r++) _ringCount[r] = 0;
            var r2:Number = STREAM_RADIUS * STREAM_RADIUS;
            for (var k:int = 0; k < _count; k++) {
                var o:int = k * 9;
                var dx:Number = _placements[o] - focusX, dz:Number = _placements[o + 2] - focusZ;
                var d2:Number = dx * dx + dz * dz;
                if (d2 > r2) continue;
                var ri:int = int(Math.sqrt(d2) / 16.0);
                if (ri < 0) ri = 0; else if (ri > 35) ri = 35;
                var cnt:int = _ringCount[ri];
                if (cnt < 8000) {
                    (_rings[ri] as Vector.<int>)[cnt] = k;
                    _ringCount[ri] = cnt + 1;
                }
            }
            var total:int = 0;
            for (var ring:int = 0; ring < 36 && total < MAX_ESCAPES; ring++) {
                var rc:int = _ringCount[ring];
                var rArr:Vector.<int> = _rings[ring] as Vector.<int>;
                for (var j:int = 0; j < rc && total < MAX_ESCAPES; j++) {
                    var idx:int = rArr[j], po:int = idx * 9;
                    var px:Number = _placements[po], py:Number = _placements[po + 1], pz:Number = _placements[po + 2];
                    var ddx:Number = px - focusX, ddz:Number = pz - focusZ;
                    var dist:Number = Math.sqrt(ddx * ddx + ddz * ddz);
                    var b:int = -1;
                    if (dist <= DETAIL_DIST && _bucketCount[0] + _placements[po + 4] <= NEAR_CAPACITY) b = 0;
                    else if (dist <= NEAR_SHADOW_DIST && _bucketCount[1] < FAR_CAPACITY) b = 1;
                    else {
                        var gx:int = int(Math.floor((ddx + FAR_SPAN) / FAR_CELL));
                        var gz:int = int(Math.floor((ddz + FAR_SPAN) / FAR_CELL));
                        if (gx < 0) gx = 0; else if (gx > 3) gx = 3;
                        if (gz < 0) gz = 0; else if (gz > 3) gz = 3;
                        var fb:int = 2 + gz * FAR_GRID + gx;
                        if (_bucketCount[fb] < FAR_CAPACITY) b = fb;
                    }
                    if (b < 0) continue;
                    total++;
                    var storey:Number = _placements[po + 3], landings:Number = _placements[po + 4];
                    var climb:Number = _placements[po + 5], width:Number = _placements[po + 6];
                    var seed:Number = _placements[po + 7], facing:Number = _placements[po + 8];
                    var sz:Vector.<Number> = _sizeArr[b] as Vector.<Number>;
                    var pl:Vector.<Number> = _placeArr[b] as Vector.<Number>;
                    var og:Vector.<Number> = _originArr[b] as Vector.<Number>;
                    var cs:Number = Math.cos(facing), sn:Number = Math.sin(facing);
                    var loopN:int = b == 0 ? int(landings) : 1;
                    for (var lv:int = 0; lv < loopN; lv++) {
                        var bc:int = _bucketCount[b];
                        if (bc >= (b == 0 ? NEAR_CAPACITY : FAR_CAPACITY)) break;
                        var w:int = bc * 4;
                        sz[w] = storey; sz[w + 1] = landings; sz[w + 2] = climb; sz[w + 3] = width;
                        pl[w] = cs; pl[w + 1] = sn; pl[w + 2] = lv; pl[w + 3] = seed;
                        og[w] = px; og[w + 1] = py; og[w + 2] = pz; og[w + 3] = facing;
                        _bucketCount[b] = bc + 1;
                    }
                    var baseY:Number = py - 1.1, topY:Number = py + (landings - 1.0) * storey + Math.max(2.2, climb + 1.2);
                    if (px - 3 < _minX[b]) _minX[b] = px - 3;
                    if (px + 3 > _maxX[b]) _maxX[b] = px + 3;
                    if (baseY < _minY[b]) _minY[b] = baseY;
                    if (topY > _maxY[b]) _maxY[b] = topY;
                    if (pz - 3 < _minZ[b]) _minZ[b] = pz - 3;
                    if (pz + 3 > _maxZ[b]) _maxZ[b] = pz + 3;
                }
            }
            flushBuckets();
            if (cam != null) applyVisibility(cam);
        }

        private function flushBuckets():void
        {
            lastVisibleBuckets = 0;
            lastTotalInstances = 0;
            for (var b:int = 0; b < 18; b++) {
                var cnt:int = _bucketCount[b];
                if (cnt > 0) {
                    var g:BufferGeometry = _meshes[b].geometry as BufferGeometry;
                    var sa:BufferAttribute = new BufferAttribute((_sizeArr[b] as Vector.<Number>).slice(0, cnt * 4), 4); sa.divisor = 1; sa.needsUpdate = true;
                    var pa:BufferAttribute = new BufferAttribute((_placeArr[b] as Vector.<Number>).slice(0, cnt * 4), 4); pa.divisor = 1; pa.needsUpdate = true;
                    var oa:BufferAttribute = new BufferAttribute((_originArr[b] as Vector.<Number>).slice(0, cnt * 4), 4); oa.divisor = 1; oa.needsUpdate = true;
                    g.setAttribute("escapeSize", sa);
                    g.setAttribute("escapePlace", pa);
                    g.setAttribute("feOrigin", oa);
                    _meshes[b].visible = true;
                    lastTotalInstances += cnt;
                } else {
                    _meshes[b].visible = false;
                }
            }
        }

        // CPU frustum cull per bucket (GbCustom meshes are never culled by NycDeferred).
        public function applyVisibility(cam):void
        {
            if (cam == null) return;
            var pls:Array = CameraPlanes.compute(cam, CameraPlanes.scratch);
            for (var b:int = 0; b < 18; b++) {
                if (_bucketCount[b] == 0) { _meshes[b].visible = false; continue; }
                var vis:Boolean = CameraPlanes.boxIn(pls, Number(_minX[b]), Number(_minY[b]), Number(_minZ[b]),
                    Number(_maxX[b]), Number(_maxY[b]), Number(_maxZ[b]));
                _meshes[b].visible = vis;
            }
            lastVisibleBuckets = 0;
            for (var v:int = 0; v < 18; v++) if (_meshes[v].visible) lastVisibleBuckets++;
        }
    }
}
