// PedRoutes -- lazy sidewalk and crosswalk tracks on the batch-23 road graph.
//
// Verbatim port of temp/refnew/slop/js/pedestrian-routes.js (239 lines):
// sidewalk lines at +-(edge.half + 1.7 / 2.8) on both sides of every edge (two
// walking lines per side so people can pass or stop together), crosswalk lines
// at the four sides of every SIGNALISED crossing node, the junction "ports"
// that join them within one block (with the curb-rounding corner path and the
// block-change / distance rejections), the small DP detour strip when a usual
// walking line is blocked by a building, the goal-weighted random choice of
// the next leg (`next`), `canDodge` for the steering probe, and `share`.
//
// WHAT CHANGED FOR OUR GRAPH. The reference routes on road-network.js edges
// with `blockAt(x, z)` returning a block object with a `poly`; ours are the
// fixture's 354 curb-island rings held in PedNav (block index + ring polygon).
// There is no `general` (centreline) edge concept on our grid. Everything else
// -- offsets, insets, the 32 m link distance, the 0.2 cross threshold, the 20 m
// arc cap, the 0.6 m detour strip -- is the reference's own number.
package city
{
    public class PedRoutes
    {
        private var _net:RoadNetwork;
        private var _nav:PedNav;

        // caches keyed by edge id / node id / track id (all plain Objects)
        private var _sidewalks:Object = {};
        private var _twins:Object = {};
        private var _crossings:Object = {};
        private var _junctions:Object = {};
        private var _connections:Object = {};
        private var _trackId:int = 1;

        public function PedRoutes(net:RoadNetwork, nav:PedNav)
        {
            _net = net;
            _nav = nav;
        }

        // ------------------------------------------------------------ helpers

        private function newTrack(ax:Number, az:Number, ux:Number, uz:Number, len:Number):Object
        {
            var t:Object = {};
            t["id"] = _trackId++;
            t["ax"] = ax;
            t["az"] = az;
            t["ux"] = ux;
            t["uz"] = uz;
            t["len"] = len;
            t["node"] = null;
            t["side"] = 0;
            t["line"] = 0;
            t["edge"] = null;
            t["from"] = null;
            t["to"] = null;
            t["block"] = -1;
            t["before"] = null;
            t["after"] = null;
            return t;
        }

        private function segment(ax:Number, az:Number, bx:Number, bz:Number):Object
        {
            var dx:Number = bx - ax;
            var dz:Number = bz - az;
            var len:Number = Math.sqrt(dx * dx + dz * dz);
            if (len < 1e-9) len = 1e-9;
            return newTrack(ax, az, dx / len, dz / len, len);
        }

        private static function pointX(track:Object, end:Number):Number
        {
            return Number(track["ax"]) + Number(track["ux"]) * Number(track["len"]) * end;
        }

        private static function pointZ(track:Object, end:Number):Number
        {
            return Number(track["az"]) + Number(track["uz"]) * Number(track["len"]) * end;
        }

        // rect [x0..x1, z0..z1] touches no building and every sample stays in
        // block `block` (reference clear(a, b, block)).
        private function clear(ax:Number, az:Number, bx:Number, bz:Number, block:int):Boolean
        {
            var dx:Number = bx - ax;
            var dz:Number = bz - az;
            var steps:int = int(Math.ceil(Math.sqrt(dx * dx + dz * dz)));
            var n:Number = steps > 0 ? steps : 1;
            var x:Number = ax;
            var z:Number = az;
            var i:int;
            for (i = 0; i <= steps; i++)
            {
                var nx:Number = ax + dx * i / n;
                var nz:Number = az + dz * i / n;
                var minx:Number = x < nx ? x : nx;
                var maxx:Number = x > nx ? x : nx;
                var minz:Number = z < nz ? z : nz;
                var maxz:Number = z > nz ? z : nz;
                if (!_nav.walkable(minx - 0.4, minz - 0.4, maxx + 0.4, maxz + 0.4)) return false;
                if (block >= 0 && _nav.blockAt(nx, nz) != block) return false;
                x = nx;
                z = nz;
            }
            return true;
        }

        // Distance from (x, z) to the nearest edge of a ring polygon.
        private static function ringDist(ring:Array, x:Number, z:Number):Number
        {
            var n:int = ring.length / 2;
            var best:Number = 1e9;
            var k:int;
            for (k = 0; k < n; k++)
            {
                var j:int = (k + 1) % n;
                var ax:Number = Number(ring[k * 2]);
                var az:Number = Number(ring[k * 2 + 1]);
                var bx:Number = Number(ring[j * 2]);
                var bz:Number = Number(ring[j * 2 + 1]);
                var dx:Number = bx - ax;
                var dz:Number = bz - az;
                var len2:Number = dx * dx + dz * dz;
                var t:Number = 0;
                if (len2 > 1e-9) t = ((x - ax) * dx + (z - az) * dz) / len2;
                if (t < 0) t = 0;
                if (t > 1) t = 1;
                var qx:Number = ax + dx * t;
                var qz:Number = az + dz * t;
                var d:Number = Math.sqrt((x - qx) * (x - qx) + (z - qz) * (z - qz));
                if (d < best) best = d;
            }
            return best;
        }

        // Stay in the sidewalk band even where angled building colliders are
        // deliberately omitted from the road graph.
        private function cornerClear(ax:Number, az:Number, bx:Number, bz:Number, block:int, sidewalk:Boolean):Boolean
        {
            if (!clear(ax, az, bx, bz, block)) return false;
            var ring:Array = _nav.blockRing(block);
            if (ring == null) return false;
            var dx:Number = bx - ax;
            var dz:Number = bz - az;
            var steps:int = int(Math.ceil(Math.sqrt(dx * dx + dz * dz)));
            var n:Number = steps > 0 ? steps : 1;
            var i:int;
            for (i = 0; i <= steps; i++)
            {
                var x:Number = ax + dx * i / n;
                var z:Number = az + dz * i / n;
                if (sidewalk && !_nav.onSidewalk(x, z)) return false;
                if (ringDist(ring, x, z) > 4) return false;
            }
            return true;
        }

        // Search a small sidewalk strip only when its usual walking line is
        // blocked. Returns a flat [x0,z0,x1,z1,...] list (length 0 = no path).
        private function detour(ax:Number, az:Number, bx:Number, bz:Number, block:int):Vector.<Number>
        {
            var dx:Number = bx - ax;
            var dz:Number = bz - az;
            var len:Number = Math.sqrt(dx * dx + dz * dz);
            if (len < 1e-9) return new Vector.<Number>();
            var ux:Number = dx / len;
            var uz:Number = dz / len;
            var rows:int = int(Math.ceil(len / 2));
            if (rows < 2) rows = 2;
            var width:int = 9;
            var middle:int = 4;
            var step:Number = len / rows;
            if (!cornerClear(ax, az, ax, az, block, true) || !cornerClear(bx, bz, bx, bz, block, true)) return new Vector.<Number>();
            var lead:Number = len / 3;
            if (lead > 8) lead = 8;
            // straight-ish offsets first
            var offs:Array = [0.6, -0.6, 1.2, -1.2];
            var oi:int;
            for (oi = 0; oi < 4; oi++)
            {
                var off:Number = Number(offs[oi]);
                var cx:Number = ax + ux * lead - uz * off;
                var cz:Number = az + uz * lead + ux * off;
                var dx2:Number = bx - ux * lead - uz * off;
                var dz2:Number = bz - uz * lead + ux * off;
                if (cornerClear(cx, cz, dx2, dz2, block, true) && cornerClear(ax, az, cx, cz, block, true)
                    && cornerClear(dx2, dz2, bx, bz, block, true))
                {
                    var q:Vector.<Number> = new Vector.<Number>();
                    q.push(ax, az, cx, cz, dx2, dz2, bx, bz);
                    return q;
                }
            }
            // DP strip: [row][col] cost (1e9 = unreachable) and previous column
            var prevCost:Array = new Array();
            var prevCol:Array = new Array();
            var j:int;
            for (j = 0; j < width; j++)
            {
                if (j == middle) { prevCost.push(0); prevCol.push(-1); }
                else { prevCost.push(1e18); prevCol.push(-1); }
            }
            // store all rows for backtracking
            var costRows:Array = new Array();
            var colRows:Array = new Array();
            var i:int;
            for (i = 1; i <= rows; i++)
            {
                var rowCost:Array = new Array();
                var rowCol:Array = new Array();
                for (j = 0; j < width; j++)
                {
                    rowCost.push(1e18);
                    rowCol.push(-1);
                }
                for (j = 0; j < width; j++)
                {
                    if (i == rows && j != middle) continue;
                    var offset:Number = (j - middle) * 0.6;
                    var px:Number = ax + ux * step * i - uz * offset;
                    var pz:Number = az + uz * step * i + ux * offset;
                    if (!cornerClear(px, pz, px, pz, block, true)) continue;
                    var k0:int = j - 1 < 0 ? 0 : j - 1;
                    var k1:int = j + 1 > width - 1 ? width - 1 : j + 1;
                    var k:int;
                    var bestCost:Number = 1e18;
                    var bestCol:int = -1;
                    for (k = k0; k <= k1; k++)
                    {
                        var qc:Number = Number(prevCost[k]);
                        if (qc >= 1e17) continue;
                        var qoff:Number = (k - middle) * 0.6;
                        var qx:Number = ax + ux * step * (i - 1) - uz * qoff;
                        var qz:Number = az + uz * step * (i - 1) + ux * qoff;
                        var ddx:Number = px - qx;
                        var ddz:Number = pz - qz;
                        var c:Number = qc + Math.sqrt(ddx * ddx + ddz * ddz) + Math.abs(offset) * 0.02;
                        if (c >= bestCost) continue;
                        if (!cornerClear(qx, qz, px, pz, block, true)) continue;
                        bestCost = c;
                        bestCol = k;
                    }
                    rowCost[j] = bestCost;
                    rowCol[j] = bestCol;
                }
                var any:Boolean = false;
                for (j = 0; j < width; j++) if (Number(rowCost[j]) < 1e17) any = true;
                if (!any) return new Vector.<Number>();
                costRows.push(rowCost);
                colRows.push(rowCol);
                prevCost = rowCost;
                prevCol = rowCol;
            }
            if (Number((costRows[rows - 1] as Array)[middle]) >= 1e17) return new Vector.<Number>();
            // backtrack: columns from row `rows` back to row 1
            var cols:Array = new Array();
            var col:int = middle;
            var r:int;
            for (r = rows; r >= 1; r--)
            {
                cols.push(col);
                if (r > 1) col = int((colRows[r - 1] as Array)[col]);
            }
            // cols[r-1] is the column at row r
            var pts:Array = new Array(); // flat x, z pairs, row 1..rows
            for (r = 1; r <= rows; r++)
            {
                var cc:int = int(cols[rows - r]);
                var o:Number = (cc - middle) * 0.6;
                pts.push(ax + ux * step * r - uz * o, az + uz * step * r + ux * o);
            }
            // remove collinear samples
            var corners:Array = new Array();
            corners.push(Number(pts[0]));
            corners.push(Number(pts[1]));
            for (r = 1; r < rows - 1; r++)
            {
                var p0x:Number = Number(corners[corners.length - 2]);
                var p0z:Number = Number(corners[corners.length - 1]);
                var q2x:Number = Number(pts[r * 2]);
                var q2z:Number = Number(pts[r * 2 + 1]);
                var r2x:Number = Number(pts[(r + 1) * 2]);
                var r2z:Number = Number(pts[(r + 1) * 2 + 1]);
                if (Math.abs((q2x - p0x) * (r2z - q2z) - (q2z - p0z) * (r2x - q2x)) > 1e-6) corners.push(q2x, q2z);
            }
            corners.push(Number(pts[(rows - 1) * 2]), Number(pts[(rows - 1) * 2 + 1]));
            var nc:int = corners.length / 2;
            var res:Vector.<Number> = new Vector.<Number>();
            res.push(Number(corners[0]), Number(corners[1]));
            var lastx:Number = Number(corners[0]);
            var lastz:Number = Number(corners[1]);
            for (r = 2; r < nc; r++)
            {
                var tx:Number = Number(corners[r * 2]);
                var tz:Number = Number(corners[r * 2 + 1]);
                if (!cornerClear(lastx, lastz, tx, tz, block, true))
                {
                    lastx = Number(corners[(r - 1) * 2]);
                    lastz = Number(corners[(r - 1) * 2 + 1]);
                    res.push(lastx, lastz);
                }
            }
            res.push(Number(corners[(nc - 1) * 2]), Number(corners[(nc - 1) * 2 + 1]));
            return res;
        }

        // ------------------------------------------------------------ edges

        // A two-way road is a pair of directed edges along one centreline (one-way
        // roads have a single edge): both share one set of sidewalks, laid out
        // along the first of the pair asked for.
        public function twin(e:TRoadEdge):TRoadEdge
        {
            var key:String = String(e.id);
            if (_twins[key] != null)
            {
                var tv:Object = _twins[key];
                return tv == false ? null : tv as TRoadEdge;
            }
            var found:TRoadEdge = null;
            var list:Array = e.to.outEdges;
            var i:int;
            for (i = 0; i < list.length; i++)
            {
                var o:TRoadEdge = list[i] as TRoadEdge;
                if (o.to == e.from && o.dx * e.dx + o.dz * e.dz < -0.99) { found = o; break; }
            }
            _twins[key] = found == null ? Boolean(false) : found;
            return found;
        }

        public function share(e:TRoadEdge):Number
        {
            return twin(e) != null ? 0.5 : 1;
        }

        public function along(e:TRoadEdge):Array
        {
            var key:String = String(e.id);
            if (_sidewalks[key] != null) return _sidewalks[key] as Array;
            var other:TRoadEdge = twin(e);
            if (other != null && _sidewalks[String(other.id)] != null)
            {
                var shared:Array = _sidewalks[String(other.id)] as Array;
                _sidewalks[key] = shared;
                return shared;
            }
            var result:Array = new Array();
            _sidewalks[key] = result;
            if (other != null) _sidewalks[String(other.id)] = result;
            // Two walking lines on each side leave room for people to pass or stop together.
            var si:int;
            for (si = 0; si < 2; si++)
            {
                var sign:Number = si == 0 ? -1 : 1;
                var insets:Array = [1.7, 2.8];
                var ii:int;
                for (ii = 0; ii < 2; ii++)
                {
                    var inset:Number = Number(insets[ii]);
                    var off:Number = sign * (e.half + inset);
                    var ax:Number = e.sx + e.rx * off;
                    var az:Number = e.sz + e.rz * off;
                    var bx:Number = ax + e.dx * e.len;
                    var bz:Number = az + e.dz * e.len;
                    var block:int = _nav.blockAt(ax, az);
                    if (block < 0 || _nav.blockAt(bx, bz) != block) continue;
                    if (!_nav.onSidewalk(ax, az) || !_nav.onSidewalk(bx, bz)) continue;
                    var pts:Vector.<Number> = null;
                    if (clear(ax, az, bx, bz, block))
                    {
                        pts = new Vector.<Number>();
                        pts.push(ax, az, bx, bz);
                    }
                    else pts = detour(ax, az, bx, bz, block);
                    var np:int = pts.length / 2;
                    var pi:int;
                    var previous:Object = null;
                    for (pi = 1; pi < np; pi++)
                    {
                        var track:Object = segment(Number(pts[(pi - 1) * 2]), Number(pts[(pi - 1) * 2 + 1]),
                                                   Number(pts[pi * 2]), Number(pts[pi * 2 + 1]));
                        track["edge"] = e;
                        track["from"] = e.from;
                        track["to"] = e.to;
                        track["block"] = block;
                        if (previous != null)
                        {
                            previous["after"] = track;
                            track["before"] = previous;
                        }
                        result.push(track);
                        previous = track;
                    }
                }
            }
            return result;
        }

        // Node road helper: the road crossing at `side` (0 east, 1 west, 2 south,
        // 3 north). Returns null when the node has no arm on that side.
        private function roadOf(n:TRoadNode, side:int):Object
        {
            var r:Object = {};
            if (side >= 2) { r["x0"] = n.x; r["half"] = n.hx; }
            else { r["z0"] = n.z; r["half"] = n.hz; }
            r["half"] = side >= 2 ? n.hx : n.hz;
            return r;
        }

        public function across(n:TRoadNode):Array
        {
            var key:String = String(n.id);
            if (_crossings[key] != null) return _crossings[key] as Array;
            var result:Array = new Array();
            _crossings[key] = result;
            if (!n.signal) return result;
            var side:int;
            for (side = 0; side < 4; side++)
            {
                var avenue:Boolean = side >= 2;
                var sign:Number = side % 2 == 0 ? 1 : -1;
                var roadX0:Number = n.x;
                var roadZ0:Number = n.z;
                var half:Number = avenue ? n.hx : n.hz;
                var lines:Array = avenue ? [sign * 0.75] : [-0.75, 0.75];
                var li:int;
                for (li = 0; li < lines.length; li++)
                {
                    var line:Number = Number(lines[li]);
                    var ax:Number;
                    var az:Number;
                    if (avenue)
                    {
                        ax = roadX0 - half - 2;
                        az = n.z + sign * (n.hz + 1.25) + line;
                    }
                    else
                    {
                        ax = n.x + sign * (n.hx + 1.25) + line;
                        az = roadZ0 - half - 2;
                    }
                    var len:Number = half * 2 + 4;
                    var bx:Number = ax + (avenue ? len : 0);
                    var bz:Number = az + (avenue ? 0 : len);
                    if (!_nav.onSidewalk(ax, az) || !_nav.onSidewalk(bx, bz)) continue;
                    if (!clear(ax, az, bx, bz, -1)) continue;
                    var track:Object = segment(ax, az, bx, bz);
                    track["node"] = n;
                    track["side"] = side;
                    track["line"] = line;
                    track["from"] = n;
                    track["to"] = n;
                    result.push(track);
                }
            }
            return result;
        }

        private function ports(n:TRoadNode):Array
        {
            var key:String = String(n.id);
            if (_junctions[key] != null) return _junctions[key] as Array;
            var result:Array = new Array();
            _junctions[key] = result;
            var seenIds:Object = {};
            var edgesInOut:Array = new Array();
            var i:int;
            for (i = 0; i < n.inEdges.length; i++) edgesInOut.push(n.inEdges[i]);
            for (i = 0; i < n.outEdges.length; i++) edgesInOut.push(n.outEdges[i]);
            var ei:int;
            for (ei = 0; ei < edgesInOut.length; ei++)
            {
                var e:TRoadEdge = edgesInOut[ei] as TRoadEdge;
                var tracks:Array = along(e);
                var ti:int;
                for (ti = 0; ti < tracks.length; ti++)
                {
                    var track:Object = tracks[ti];
                    var tid:String = String(track["id"]);
                    if (seenIds[tid] != null) continue;
                    seenIds[tid] = 1;
                    var end:int = track["from"] == n ? 0 : 1;
                    if (!(end == 1 ? track["after"] != null : track["before"] != null))
                    {
                        var port:Object = {};
                        port["track"] = track;
                        port["end"] = end;
                        result.push(port);
                    }
                }
            }
            var xs:Array = across(n);
            var xi:int;
            for (xi = 0; xi < xs.length; xi++)
            {
                var ct:Object = xs[xi];
                var p0:Object = {};
                p0["track"] = ct;
                p0["end"] = 0;
                result.push(p0);
                var p1:Object = {};
                p1["track"] = ct;
                p1["end"] = 1;
                result.push(p1);
            }
            return result;
        }

        // ------------------------------------------------------------ links

        private function trailPush(path:Array, track:Object, dir:int, fromX:Number, fromZ:Number):void
        {
            var leg:Object = {};
            leg["track"] = track;
            leg["dir"] = dir;
            path.push(leg);
        }

        // Paths out of the end of `track` in `dir` (each path = array of {track, dir}).
        public function links(track:Object, dir:int):Array
        {
            var tid:String = String(track["id"]);
            var ends:Array = _connections[tid] as Array;
            if (ends == null)
            {
                ends = [null, null];
                _connections[tid] = ends;
            }
            var end:int = dir > 0 ? 1 : 0;
            if (ends[end] != null) return ends[end] as Array;
            var result:Array = new Array();
            ends[end] = result;
            var continuation:Object = end == 1 ? track["after"] as Object : track["before"] as Object;
            if (continuation != null)
            {
                var one:Array = new Array();
                trailPush(one, continuation, dir, 0, 0);
                result.push(one);
                return result;
            }
            var n:TRoadNode = (end == 1 ? track["to"] : track["from"]) as TRoadNode;
            if (n == null) return result;
            var ax:Number = pointX(track, end);
            var az:Number = pointZ(track, end);
            var block:int = _nav.blockAt(ax, az);
            if (block < 0) return result;
            var plist:Array = ports(n);
            var pi:int;
            for (pi = 0; pi < plist.length; pi++)
            {
                var port:Object = plist[pi];
                var next:Object = port["track"] as Object;
                var nextDir:int = int(port["end"]) != 0 ? -1 : 1;
                if (next == track) continue;
                var bx:Number = pointX(next, Number(port["end"]));
                var bz:Number = pointZ(next, Number(port["end"]));
                var ddx:Number = bx - ax;
                var ddz:Number = bz - az;
                var distance:Number = Math.sqrt(ddx * ddx + ddz * ddz);
                if (distance > 32 || _nav.blockAt(bx, bz) != block) continue;
                var path:Array = new Array();
                if (distance > 0.01)
                {
                    if (cornerClear(ax, az, bx, bz, block, false))
                    {
                        trailPush(path, segment(ax, az, bx, bz), 1, 0, 0);
                    }
                    else
                    {
                        // Meeting the two offset sidewalk lines rounds the curb instead
                        // of cutting diagonally through a lot.
                        var dax:Number = Number(track["ux"]) * dir;
                        var daz:Number = Number(track["uz"]) * dir;
                        var dbx:Number = Number(next["ux"]) * nextDir;
                        var dbz:Number = Number(next["uz"]) * nextDir;
                        var cross:Number = dax * dbz - daz * dbx;
                        if (cross < 0) cross = -cross;
                        if (cross < 0.2) continue;
                        cross = dax * dbz - daz * dbx;
                        var t:Number = ((bx - ax) * dbz - (bz - az) * dbx) / cross;
                        var cx:Number = ax + dax * t;
                        var cz:Number = az + daz * t;
                        if (t < 0 || t > 20 || (bx - cx) * dbx + (bz - cz) * dbz < 0) continue;
                        var cdx:Number = bx - cx;
                        var cdz:Number = bz - cz;
                        if (Math.sqrt(cdx * cdx + cdz * cdz) > 20) continue;
                        if (!cornerClear(ax, az, cx, cz, block, false) || !cornerClear(cx, cz, bx, bz, block, false)) continue;
                        if (t > 0.01) trailPush(path, segment(ax, az, cx, cz), 1, 0, 0);
                        if (Math.sqrt(cdx * cdx + cdz * cdz) > 0.01) trailPush(path, segment(cx, cz, bx, bz), 1, 0, 0);
                    }
                }
                trailPush(path, next, nextDir, 0, 0);
                result.push(path);
            }
            return result;
        }

        // Goal-weighted random choice of the next path (or null).
        public function next(track:Object, dir:int, goalX:Number, goalZ:Number):Array
        {
            var best:Array = null;
            var bestScore:Number = -1e18;
            var end:Number = dir > 0 ? 1 : 0;
            var ax:Number = pointX(track, end);
            var az:Number = pointZ(track, end);
            var gx:Number = goalX - ax;
            var gz:Number = goalZ - az;
            var distance:Number = Math.sqrt(gx * gx + gz * gz);
            if (distance < 1e-9) distance = 1;
            var plist:Array = links(track, dir);
            var i:int;
            for (i = 0; i < plist.length; i++)
            {
                var path:Array = plist[i] as Array;
                if (path.length == 0) continue;
                var last:Object = path[path.length - 1] as Object;
                var target:Object = last["track"] as Object;
                var ux:Number = Number(target["ux"]) * Number(last["dir"]);
                var uz:Number = Number(target["uz"]) * Number(last["dir"]);
                var back:Boolean = ux * Number(track["ux"]) * dir + uz * Number(track["uz"]) * dir < -0.8;
                var score:Number = (ux * gx + uz * gz) / distance + Math.random() * 0.7 - (back ? 2 : 0);
                if (score > bestScore)
                {
                    best = path;
                    bestScore = score;
                }
            }
            return best;
        }

        // Can a walker on the line through (ax, az) in (ux, uz), at `t`, step
        // `offset` metres sideways and still be on the sidewalk inside its block?
        public function canDodge(ax:Number, az:Number, ux:Number, uz:Number, t:Number, offset:Number):Boolean
        {
            var px:Number = ax + ux * t;
            var pz:Number = az + uz * t;
            var block:int = _nav.blockAt(px, pz);
            if (block < 0) return false;
            var tx:Number = ax + ux * t + uz * offset;
            var tz:Number = az + uz * t - ux * offset;
            if (!_nav.onSidewalk(tx, tz)) return false;
            return cornerClear(px, pz, tx, tz, block, true);
        }
    }
}
