// NycPlaces -- place names, road lookup and teleport clamping for the m36 map pair.
//
// The m36 port of the parts of the reference's js/city-config.js that the maps need,
// over what the midtown fixture (assets/nyc/city.json) actually carries:
//
//   * the 9 teleport anchors -- NycM36.TELEPORT_* resolved to this window, i.e. the
//     reference's TELEPORT_LOCATIONS (city-config.js:568-583) -- with the reference
//     teleport popover's own names and sub labels (index.html:176-184);
//   * the 15 avenues and 32 streets flattened into parallel arrays, so the nearest
//     search is an O(15 + 32) scan with no per-segment projection;
//   * getLocationLabel(x, z) (city-config.js:642-666) branch for branch, minus the
//     shoreline branch (the fixture carries no coastline table, so "Hudson River
//     Waterfront" cannot be derived) and with the 9 anchors standing in for the
//     15-entry NYC_LANDMARKS table.
//
// label() is called from the HUD on its 0.25 s tick and from the full map's hover
// handler on every mouse move, so every branch walks flat arrays and allocates
// nothing but the string it returns.
package city
{
    public class NycPlaces
    {
        public static const LM_NAMES:Array = [
            "Empire State Building", "Times Square", "Chrysler Building", "Grand Central Terminal",
            "Bryant Park", "Flatiron Building", "Central Park", "Manhattanhenge", "One World Trade Center"
        ];
        public static const LM_SUBS:Array = [
            "5th Ave \u00b7 Midtown",
            "7th Ave \u00b7 Theater District",
            "Lexington Ave \u00b7 Midtown East",
            "Park Ave \u00b7 Midtown East",
            "6th Ave \u00b7 Midtown",
            "5th Ave \u00b7 Flatiron District",
            "6th Ave \u00b7 Central Park South",
            "34th St \u00b7 best at Golden Hour",
            "Vesey St \u00b7 Financial District"
        ];
        public static const LM_X:Array = [4, -581.2, 470.8, 303, -306.7, 4, -306.7, 233.1, -305.7];
        public static const LM_Z:Array = [477, -324.1, 163.4, 163.4, 84.5, 1352.7, -1204.3, 636.9, 5210];

        // The fixture window (city.json meta.window), copied out of CityData.
        public var windowX0:Number = -900;
        public var windowZ0:Number = -1500;
        public var windowX1:Number = 900;
        public var windowZ1:Number = 950;

        // Avenues: fixed axis x, the z extent its segments cover, the widest segment
        // width (metres) and the display name (the part before " / ").
        // Streets: the same with the axes swapped (fixed z, x extent).
        private var _aveX:Vector.<Number>;
        private var _aveName:Array;
        private var _stZ:Vector.<Number>;
        private var _stName:Array;
        // The road descriptors roads() hands out (built once, never copied) and their
        // lower-cased FULL names, which are the search keys: the display name is a
        // prefix of the full one, so "6th ave" and "lenox" both match the reference's
        // raw-name search (city-config.js:671).
        private var _roads:Array;
        private var _roadKey:Array;
        // Central Park's rings inside this window -- the fixture clips the park into
        // three slices, so "inside Central Park" is a union of rings.
        private var _cpRings:Array;

        public function NycPlaces(data:CityData)
        {
            _roads = [];
            _roadKey = [];
            _cpRings = [];
            var na:int = 0;
            var ns:int = 0;
            if (data != null)
            {
                windowX0 = data.windowX0;
                windowZ0 = data.windowZ0;
                windowX1 = data.windowX1;
                windowZ1 = data.windowZ1;
                if (data.avenues != null) na = data.avenues.length;
                if (data.streets != null) ns = data.streets.length;
            }
            _aveX = new Vector.<Number>(na, true);
            _aveName = new Array(na);
            _stZ = new Vector.<Number>(ns, true);
            _stName = new Array(ns);

            var i:int;
            var j:int;
            for (i = 0; i < na; i++)
            {
                var av:Object = data.avenues[i] as Object;
                var full:String = String(av["name"]);
                var cut:int = full.indexOf(" / ");
                var disp:String = cut > 0 ? full.substring(0, cut) : full;
                var ax:Number = Number(av["x"]);
                var segs:Array = av["segs"] as Array;
                var z0:Number = Number.MAX_VALUE;
                var z1:Number = -Number.MAX_VALUE;
                var wmax:Number = 0;
                if (segs != null)
                {
                    for (j = 0; j < segs.length; j++)
                    {
                        var sg:Array = segs[j] as Array;
                        var sz0:Number = Number(sg[0]);
                        var sz1:Number = Number(sg[1]);
                        var sw:Number = Number(sg[2]);
                        if (sz1 < sz0) { var tz:Number = sz0; sz0 = sz1; sz1 = tz; }
                        if (sz0 < z0) z0 = sz0;
                        if (sz1 > z1) z1 = sz1;
                        if (sw > wmax) wmax = sw;
                    }
                }
                if (z0 > z1) { z0 = 0; z1 = 0; }
                _aveX[i] = ax;
                _aveName[i] = disp;
                _roads.push({ name: disp, kind: "ave", a: ax, b: wmax,
                              minX: ax - wmax * 0.5, maxX: ax + wmax * 0.5,
                              minZ: z0, maxZ: z1 });
                _roadKey.push(full.toLowerCase());
            }
            for (i = 0; i < ns; i++)
            {
                var st:Object = data.streets[i] as Object;
                var sn:int = int(st["n"]);
                var sname:String = streetLabel(sn);
                var sz:Number = Number(st["z"]);
                var ssegs:Array = st["segs"] as Array;
                var x0:Number = Number.MAX_VALUE;
                var x1:Number = -Number.MAX_VALUE;
                var sw2:Number = 0;
                if (ssegs != null)
                {
                    for (j = 0; j < ssegs.length; j++)
                    {
                        var g2:Array = ssegs[j] as Array;
                        var gx0:Number = Number(g2[0]);
                        var gx1:Number = Number(g2[1]);
                        var gw:Number = Number(g2[3]);
                        if (gx1 < gx0) { var tx:Number = gx0; gx0 = gx1; gx1 = tx; }
                        if (gx0 < x0) x0 = gx0;
                        if (gx1 > x1) x1 = gx1;
                        if (gw > sw2) sw2 = gw;
                    }
                }
                if (x0 > x1) { x0 = 0; x1 = 0; }
                _stZ[i] = sz;
                _stName[i] = sname;
                _roads.push({ name: sname, kind: "st", a: sz, b: sw2,
                              minX: x0, maxX: x1,
                              minZ: sz - sw2 * 0.5, maxZ: sz + sw2 * 0.5 });
                _roadKey.push(sname.toLowerCase());
            }
            if (data != null && data.parks != null)
            {
                for (i = 0; i < data.parks.length; i++)
                {
                    var pk:Object = data.parks[i] as Object;
                    if (String(pk["name"]) != "Central Park") continue;
                    var ring:Array = pk["ring"] as Array;
                    if (ring != null && ring.length >= 6) _cpRings.push(ring);
                }
            }
        }

        // "42nd St" -- the reference's street short names are the CSCL's own; this
        // fixture only carries the street number, so the English ordinal is built here.
        public static function streetLabel(n:int):String
        {
            var suf:String = "th";
            var m:int = n % 100;
            if (m < 11 || m > 13)
            {
                var d:int = n % 10;
                if (d == 1) suf = "st";
                else if (d == 2) suf = "nd";
                else if (d == 3) suf = "rd";
            }
            return String(n) + suf + " St";
        }

        // Every road of the fixture: avenues first, then streets (the order the
        // fixture lists them). The objects are shared -- callers must not mutate them.
        //   { name, kind: "ave" | "st", a (x for an avenue, z for a street),
        //     b (the widest segment's width in metres), minX, maxX, minZ, maxZ }
        public function roads():Array
        {
            return _roads;
        }

        // Roads whose name contains q. `q` is already trimmed and lower-cased.
        public function matchRoads(q:String):Array
        {
            var out:Array = [];
            if (q == null || q.length == 0) return out;
            var n:int = _roads.length;
            for (var i:int = 0; i < n; i++)
            {
                if (String(_roadKey[i]).indexOf(q) >= 0) out.push(_roads[i]);
            }
            return out;
        }

        // Index 0..8 of the first landmark whose name contains q, else -1.
        public function matchLandmark(q:String):int
        {
            if (q == null || q.length == 0) return -1;
            var n:int = LM_NAMES.length;
            for (var i:int = 0; i < n; i++)
            {
                if (String(LM_NAMES[i]).toLowerCase().indexOf(q) >= 0) return i;
            }
            return -1;
        }

        // Clamp a teleport point into the fixture window, 12 m inside its edge -- the
        // reference's clampToManhattan (nyc-map.js:731) uses the interpolated
        // shoreline; our window IS the land, so the window edge is the bulkhead.
        public function clampToMap(x:Number, z:Number):Object
        {
            var m:Number = 12;
            var cx:Number = x;
            var cz:Number = z;
            if (cx < windowX0 + m) cx = windowX0 + m;
            else if (cx > windowX1 - m) cx = windowX1 - m;
            if (cz < windowZ0 + m) cz = windowZ0 + m;
            else if (cz > windowZ1 - m) cz = windowZ1 - m;
            return { x: cx, z: cz };
        }

        // True when (x, z) is inside any of the fixture's Central Park rings.
        public function inCentralPark(x:Number, z:Number):Boolean
        {
            var n:int = _cpRings.length;
            for (var i:int = 0; i < n; i++)
            {
                if (pointInRing(x, z, _cpRings[i] as Array)) return true;
            }
            return false;
        }

        // Portrait of the reference's getLocationLabel (city-config.js:642-666):
        //   1. within 80 m of a landmark -> "<name>" + " mid-dot <ave> & <st>" when a road
        //      is within 120 m on BOTH axes,
        //   2. inside Central Park -> "Central Park mid-dot near <st>",
        //   3. otherwise "mid-dot <ave> & <st>" within 160 m, else the nearest single road,
        //      else "New York Harbor".
        // Branch 3 of the reference (Hudson / East River Waterfront) is not ported: the
        // fixture has no shoreline table to decide which river, and no water inside
        // the midtown window.
        public function label(x:Number, z:Number):String
        {
            var i:int;
            var n:int = LM_X.length;
            for (i = 0; i < n; i++)
            {
                var dx:Number = x - Number(LM_X[i]);
                var dz:Number = z - Number(LM_Z[i]);
                if (dx * dx + dz * dz < 6400)
                {
                    var ai:int = nearestAvenue(x, 120);
                    var si:int = nearestStreet(z, 120);
                    if (ai >= 0 && si >= 0)
                    {
                        return String(LM_NAMES[i]) + " \u00b7 " + String(_aveName[ai])
                            + " & " + String(_stName[si]);
                    }
                    return String(LM_NAMES[i]);
                }
            }
            if (inCentralPark(x, z))
            {
                var cs:int = nearestStreet(z, 1000000);
                if (cs >= 0) return "Central Park \u00b7 near " + String(_stName[cs]);
                return "Central Park";
            }
            var a2:int = nearestAvenue(x, 160);
            var s2:int = nearestStreet(z, 160);
            if (a2 >= 0 && s2 >= 0)
            {
                return String(_aveName[a2]) + " & " + String(_stName[s2]);
            }
            if (a2 >= 0) return String(_aveName[a2]);
            if (s2 >= 0) return String(_stName[s2]);
            return "New York Harbor";
        }

        // Nearest avenue by |x - ave.x| within `limit` metres, else -1.
        public function nearestAvenue(x:Number, limit:Number):int
        {
            var best:int = -1;
            var bd:Number = limit;
            var n:int = _aveX.length;
            for (var i:int = 0; i < n; i++)
            {
                var d:Number = x - _aveX[i];
                if (d < 0) d = -d;
                if (d <= bd) { bd = d; best = i; }
            }
            return best;
        }

        // Nearest street by |z - st.z| within `limit` metres, else -1.
        public function nearestStreet(z:Number, limit:Number):int
        {
            var best:int = -1;
            var bd:Number = limit;
            var n:int = _stZ.length;
            for (var i:int = 0; i < n; i++)
            {
                var d:Number = z - _stZ[i];
                if (d < 0) d = -d;
                if (d <= bd) { bd = d; best = i; }
            }
            return best;
        }

        // Even-odd point-in-polygon over a flat [x0, z0, x1, z1, ...] ring.
        public static function pointInRing(x:Number, z:Number, ring:Array):Boolean
        {
            var inside:Boolean = false;
            var n:int = ring.length / 2;
            var j:int = n - 1;
            for (var i:int = 0; i < n; i++)
            {
                var xi:Number = Number(ring[i * 2]);
                var zi:Number = Number(ring[i * 2 + 1]);
                var xj:Number = Number(ring[j * 2]);
                var zj:Number = Number(ring[j * 2 + 1]);
                if ((zi > z) != (zj > z))
                {
                    var cross:Number = (xj - xi) * (z - zi) / (zj - zi) + xi;
                    if (x < cross) inside = !inside;
                }
                j = i;
            }
            return inside;
        }
    }
}
