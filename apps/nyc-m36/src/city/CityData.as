// CityData -- the parsed Manhattan fixture (assets/nyc/city.json).
//
// The JSON is produced by tools/gen-nyc.cjs from mrdoob/slop-newyork's NYC Open
// Data extracts, clipped to one midtown window. Shapes, in the fixture's own
// words:
//
//   buildings[i] = { h: roof height (m), y: year built (0 = unknown),
//                    s: [ [outerRing, [holeRing...]], ... ] }   rings flat [x,z,...]
//   blocks[i]    = [x,z,...]             raised sidewalk islands (curb outlines)
//   streets[i]   = { n: number, z, segs: [[x0,x1,dir,width], ...] }
//   avenues[i]   = { name, x, segs: [[z0,z1,width,lanes,dir], ...] }
//   parks[i]     = { name, ring }
//   trees        = [x,z,...]             street trees, 0.5 m grid upstream
//   subway       = [x,z,...]             MTA stair entrances
//
// Everything stays as plain AS3 Arrays. The demo walks each list exactly once at
// build time, so a typed object graph would only add a copying pass; what it
// does need is the per-building world box, which is computed here once because
// both the extruder and the walk-mode collision use it.
package city
{
    import asaot.three.loaders.FileLoader;

    public class CityData
    {
        public var buildings:Array;
        public var blocks:Array;
        public var streets:Array;
        public var avenues:Array;
        public var parks:Array;
        public var trees:Array;
        public var subway:Array;

        // Per-building world bounds (parallel to `buildings`), minY..maxY from the
        // roof height. Used by the extruder's roof cap and by walk-mode collision.
        public var minX:Vector.<Number>;
        public var maxX:Vector.<Number>;
        public var minZ:Vector.<Number>;
        public var maxZ:Vector.<Number>;

        public var windowX0:Number;
        public var windowZ0:Number;
        public var windowX1:Number;
        public var windowZ1:Number;

        public var loaded:Boolean = false;

        public function load(url:String, onReady:Function, onError:Function):void
        {
            var loader:FileLoader = new FileLoader();
            loader.setResponseType("json");
            var self:CityData = this;
            loader.load(url, function(data:Object):void
            {
                self._adopt(data);
                if (onReady != null) onReady(self);
            }, null, onError);
        }

        private function _adopt(data:Object):void
        {
            buildings = data["buildings"] as Array;
            blocks = data["blocks"] as Array;
            streets = data["streets"] as Array;
            avenues = data["avenues"] as Array;
            parks = data["parks"] as Array;
            trees = data["trees"] as Array;
            subway = data["subway"] as Array;

            var meta:Object = data["meta"];
            var win:Array = meta["window"] as Array;
            windowX0 = Number(win[0]);
            windowZ0 = Number(win[1]);
            windowX1 = Number(win[2]);
            windowZ1 = Number(win[3]);

            if (buildings == null) buildings = [];
            if (blocks == null) blocks = [];
            if (streets == null) streets = [];
            if (avenues == null) avenues = [];
            if (parks == null) parks = [];
            if (trees == null) trees = [];
            if (subway == null) subway = [];

            var n:int = buildings.length;
            minX = new Vector.<Number>(n);
            maxX = new Vector.<Number>(n);
            minZ = new Vector.<Number>(n);
            maxZ = new Vector.<Number>(n);
            var i:int;
            for (i = 0; i < n; i++)
            {
                var b:Object = buildings[i];
                var shells:Array = b["s"] as Array;
                var x0:Number = Number.MAX_VALUE;
                var x1:Number = -Number.MAX_VALUE;
                var z0:Number = Number.MAX_VALUE;
                var z1:Number = -Number.MAX_VALUE;
                var j:int;
                for (j = 0; j < shells.length; j++)
                {
                    var rings:Array = shells[j] as Array;
                    var ring:Array = rings[0] as Array;
                    var k:int;
                    for (k = 0; k < ring.length; k += 2)
                    {
                        var x:Number = Number(ring[k]);
                        var z:Number = Number(ring[k + 1]);
                        if (x < x0) x0 = x;
                        if (x > x1) x1 = x;
                        if (z < z0) z0 = z;
                        if (z > z1) z1 = z;
                    }
                }
                minX[i] = x0;
                maxX[i] = x1;
                minZ[i] = z0;
                maxZ[i] = z1;
            }
            loaded = true;
        }

        public function get buildingCount():int
        {
            return buildings != null ? buildings.length : 0;
        }

        // True when (x,z) is inside any building footprint's world box, grown by
        // `pad`. A box test, not a polygon test: at walking speed the difference is
        // invisible (a sliver of plaza in front of an L-shaped building) and it
        // keeps the per-frame collision cost at one float compare per box.
        public function blocked(x:Number, z:Number, pad:Number):Boolean
        {
            var n:int = minX.length;
            var i:int;
            for (i = 0; i < n; i++)
            {
                if (x > minX[i] - pad && x < maxX[i] + pad && z > minZ[i] - pad && z < maxZ[i] + pad)
                {
                    return true;
                }
            }
            return false;
        }
    }
}