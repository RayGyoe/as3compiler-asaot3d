// PedNav -- the sidewalk / block field the batch-24 pedestrian system queries.
//
// The reference (slop-newyork) asks the city three questions while planning
// pedestrian routes and ragdoll contacts:
//
//   blockAt(x, z)        which curb island (block) a point is on -- pedestrians
//                        only plan within one block, and a sidewalk track is
//                        laid along the block it borders
//   onSidewalk(x, z)     inside a block ring, not inside a building, not a park
//   walkable(x0,z0,x1,z1)  a rectangle that does not touch any building footprint
//
// In the reference these go through city-config's polygon tables and the
// collider grid. Our CityData carries the same data in a simpler shape: 354
// curb-island rings (blocks[]), 3384 building world boxes (minX..maxZ) and 5
// park rings. This class rasterises the two point queries into 2 m grids once
// at startup and answers in O(1); a 2 m cell is far finer than the 1.7 m
// sidewalk inset the routes use.
//
// Heights: the reference's SIDEWALK_Y 0.22 / CROSSWALK_Y 0.012 are its own
// kerb heights. Our sidewalk slabs are at City.SIDEWALK_Y (0.15), parks 0.04
// above that and the road at 0; the fields below are set by the crowd so the
// ragdoll's ground query matches the geometry actually drawn.
package city
{
    public class PedNav
    {
        public static const CELL:Number = 2;

        public var navX0:Number = 0;
        public var navZ0:Number = 0;
        public var navNx:int = 0;
        public var navNz:int = 0;

        public var sidewalkY:Number = 0.15;
        public var parkY:Number = 0.19;
        public var roadY:Number = 0.012;

        private var _data:CityData;
        private var _bld:Vector.<int>;      // 1 = inside a building footprint box
        private var _blk:Vector.<int>;      // block index + 1, or 0 (none)
        private var _parkX0:Vector.<Number>;
        private var _parkZ0:Vector.<Number>;
        private var _parkX1:Vector.<Number>;
        private var _parkZ1:Vector.<Number>;
        private var _parkRing:Vector.<Array>;

        public function PedNav(data:CityData)
        {
            _data = data;
            navX0 = data.windowX0;
            navZ0 = data.windowZ0;
            navNx = int(Math.ceil((data.windowX1 - navX0) / CELL)) + 1;
            navNz = int(Math.ceil((data.windowZ1 - navZ0) / CELL)) + 1;
            var n:int = navNx * navNz;
            _bld = new Vector.<int>(n, true);
            _blk = new Vector.<int>(n, true);
            buildBuildings();
            buildBlocks();
            buildParks();
        }

        private function col(x:Number):int
        {
            var c:int = int(Math.floor((x - navX0) / CELL));
            if (c < 0) c = 0;
            else if (c >= navNx) c = navNx - 1;
            return c;
        }

        private function row(z:Number):int
        {
            var r:int = int(Math.floor((z - navZ0) / CELL));
            if (r < 0) r = 0;
            else if (r >= navNz) r = navNz - 1;
            return r;
        }

        private function insideGrid(x:Number, z:Number):Boolean
        {
            return x >= navX0 && x <= navX0 + navNx * CELL && z >= navZ0 && z <= navZ0 + navNz * CELL;
        }

        private function buildBuildings():void
        {
            var nb:int = _data.buildingCount;
            var i:int;
            for (i = 0; i < nb; i++)
            {
                var x0:Number = _data.minX[i];
                var x1:Number = _data.maxX[i];
                var z0:Number = _data.minZ[i];
                var z1:Number = _data.maxZ[i];
                if (x1 < navX0 || z1 < navZ0 || x0 > navX0 + navNx * CELL || z0 > navZ0 + navNz * CELL) continue;
                var c0:int = int(Math.floor((x0 - navX0) / CELL));
                var c1:int = int(Math.floor((x1 - navX0) / CELL));
                var r0:int = int(Math.floor((z0 - navZ0) / CELL));
                var r1:int = int(Math.floor((z1 - navZ0) / CELL));
                if (c0 < 0) c0 = 0;
                if (r0 < 0) r0 = 0;
                if (c1 >= navNx) c1 = navNx - 1;
                if (r1 >= navNz) r1 = navNz - 1;
                var r:int;
                var c:int;
                for (r = r0; r <= r1; r++)
                {
                    var base:int = r * navNx;
                    for (c = c0; c <= c1; c++) _bld[base + c] = 1;
                }
            }
        }

        private static function pointInRing(ring:Array, x:Number, z:Number):Boolean
        {
            var n:int = ring.length / 2;
            var inside:Boolean = false;
            var k:int;
            var j:int;
            j = n - 1;
            for (k = 0; k < n; k++)
            {
                var xi:Number = Number(ring[k * 2]);
                var zi:Number = Number(ring[k * 2 + 1]);
                var xj:Number = Number(ring[j * 2]);
                var zj:Number = Number(ring[j * 2 + 1]);
                if (((zi > z) != (zj > z)) && (x < (xj - xi) * (z - zi) / (zj - zi) + xi)) inside = !inside;
                j = k;
            }
            return inside;
        }

        private function buildBlocks():void
        {
            var blocks:Array = _data.blocks;
            var b:int;
            for (b = 0; b < blocks.length; b++)
            {
                var ring:Array = blocks[b] as Array;
                var n:int = ring.length / 2;
                var minx:Number = 1e9;
                var maxx:Number = -1e9;
                var minz:Number = 1e9;
                var maxz:Number = -1e9;
                var k:int;
                for (k = 0; k < n; k++)
                {
                    var x:Number = Number(ring[k * 2]);
                    var z:Number = Number(ring[k * 2 + 1]);
                    if (x < minx) minx = x;
                    if (x > maxx) maxx = x;
                    if (z < minz) minz = z;
                    if (z > maxz) maxz = z;
                }
                if (maxx < navX0 || maxz < navZ0 || minx > navX0 + navNx * CELL || minz > navZ0 + navNz * CELL) continue;
                var c0:int = int(Math.floor((minx - navX0) / CELL));
                var c1:int = int(Math.floor((maxx - navX0) / CELL));
                var r0:int = int(Math.floor((minz - navZ0) / CELL));
                var r1:int = int(Math.floor((maxz - navZ0) / CELL));
                if (c0 < 0) c0 = 0;
                if (r0 < 0) r0 = 0;
                if (c1 >= navNx) c1 = navNx - 1;
                if (r1 >= navNz) r1 = navNz - 1;
                var r:int;
                var c:int;
                for (r = r0; r <= r1; r++)
                {
                    var cz:Number = navZ0 + (r + 0.5) * CELL;
                    if (cz < minz || cz > maxz) continue;
                    var base:int = r * navNx;
                    for (c = c0; c <= c1; c++)
                    {
                        var cx:Number = navX0 + (c + 0.5) * CELL;
                        if (cx < minx || cx > maxx) continue;
                        if (_blk[base + c] != 0) continue;
                        if (pointInRing(ring, cx, cz)) _blk[base + c] = b + 1;
                    }
                }
            }
        }

        private function buildParks():void
        {
            _parkX0 = new Vector.<Number>();
            _parkZ0 = new Vector.<Number>();
            _parkX1 = new Vector.<Number>();
            _parkZ1 = new Vector.<Number>();
            _parkRing = new Vector.<Array>();
            var parks:Array = _data.parks;
            var i:int;
            for (i = 0; i < parks.length; i++)
            {
                var ring:Array = (parks[i] as Object)["ring"] as Array;
                if (ring == null || ring.length < 6) continue;
                var n:int = ring.length / 2;
                var minx:Number = 1e9;
                var maxx:Number = -1e9;
                var minz:Number = 1e9;
                var maxz:Number = -1e9;
                var k:int;
                for (k = 0; k < n; k++)
                {
                    var x:Number = Number(ring[k * 2]);
                    var z:Number = Number(ring[k * 2 + 1]);
                    if (x < minx) minx = x;
                    if (x > maxx) maxx = x;
                    if (z < minz) minz = z;
                    if (z > maxz) maxz = z;
                }
                _parkX0.push(minx);
                _parkZ0.push(minz);
                _parkX1.push(maxx);
                _parkZ1.push(maxz);
                _parkRing.push(ring);
            }
        }

        public function cellBlock(x:Number, z:Number):int
        {
            if (!insideGrid(x, z)) return 0;
            return _blk[row(z) * navNx + col(x)];
        }

        // Index of the curb island (block ring) holding (x, z), or -1.
        public function blockAt(x:Number, z:Number):int
        {
            return cellBlock(x, z) - 1;
        }

        // True when a building footprint box covers (x, z).
        public function blockedAt(x:Number, z:Number):Boolean
        {
            if (!insideGrid(x, z)) return false;
            return _bld[row(z) * navNx + col(x)] != 0;
        }

        public function parkAt(x:Number, z:Number):Boolean
        {
            var i:int;
            for (i = 0; i < _parkRing.length; i++)
            {
                if (x < _parkX0[i] || x > _parkX1[i] || z < _parkZ0[i] || z > _parkZ1[i]) continue;
                if (pointInRing(_parkRing[i] as Array, x, z)) return true;
            }
            return false;
        }

        public function onSidewalk(x:Number, z:Number):Boolean
        {
            if (blockAt(x, z) < 0) return false;
            if (blockedAt(x, z)) return false;
            return !parkAt(x, z);
        }

        // The whole rectangle touches no building footprint box.
        public function walkable(x0:Number, z0:Number, x1:Number, z1:Number):Boolean
        {
            var c0:int = int(Math.floor((x0 - navX0) / CELL));
            var c1:int = int(Math.floor((x1 - navX0) / CELL));
            var r0:int = int(Math.floor((z0 - navZ0) / CELL));
            var r1:int = int(Math.floor((z1 - navZ0) / CELL));
            if (c0 < 0) c0 = 0;
            if (r0 < 0) r0 = 0;
            if (c1 >= navNx) c1 = navNx - 1;
            if (r1 >= navNz) r1 = navNz - 1;
            var r:int;
            var c:int;
            for (r = r0; r <= r1; r++)
            {
                var base:int = r * navNx;
                for (c = c0; c <= c1; c++)
                {
                    if (_bld[base + c] != 0) return false;
                }
            }
            return true;
        }

        // Height of the walking surface at (x, z): sidewalk slab, park lawn or road.
        public function groundAt(x:Number, z:Number):Number
        {
            if (parkAt(x, z)) return parkY;
            if (blockAt(x, z) >= 0 && !blockedAt(x, z)) return sidewalkY;
            return roadY;
        }

        // The curb-island polygon of block b (flat x,z pairs), for cornerClear().
        public function blockRing(b:int):Array
        {
            if (b < 0 || b >= _data.blocks.length) return null;
            return _data.blocks[b] as Array;
        }
    }
}
