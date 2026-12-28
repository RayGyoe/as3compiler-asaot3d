// RoadNetwork -- the lane graph the batch-23 traffic simulation drives on.
//
// Port of the reference's road-network.js (routing half): a node per avenue x
// street crossing, a directed edge per lane group between consecutive nodes,
// stop lines back from each intersection box by `other road half + CROSSWALK`,
// lane offsets from `laneOffsets(half)` (avenue) / the street lane pairs, one
// movement per (edge, outgoing edge) with the reference's lane mapping rule
// (left: lane 0 -> 0, right: last -> last, straight: the shift k that uses the
// most lanes with the least sideways shift), and a cached cubic-Bezier
// connector per (edge, lane, edge, lane) with the reference's 17-point
// arc-length table and its `curv` (max curvature) for the bend speed limit.
//
// WHAT THE FIXTURE CHANGES. road-network.js builds its edges from curb
// polygons, free-space runs and the centreline (general) network, then trims
// them against every arm at a node (`stopBack`, measured on the polygon hash)
// and drops edges whose curve would clip an obstacle (`pathClear`). Our
// fixture (city.json) is already a clipped midtown grid: avenues carry
// [z0, z1, width, lanes, dir] stretches, streets [x0, x1, dir, width] runs, and
// there are no other obstacles on the carriageway. So:
//   * nodes are avenue x street crossings (same enumeration as CityBuilder's
//     signal placement: the avenue has a seg covering the street's z and the
//     street has a seg covering the avenue's x);
//   * a node is SIGNALIZED when CityBuilder placed a mast at it -- the exact
//     218 of the city's signal furniture (City.signalNodes). Every other
//     crossing is an unsignalised right-of-way node like the reference's;
//   * grid trimming is the reference's grid formula `otherHalf + CROSSWALK`
//     (CROSSWALK 2.5), with no `stopBack` / `squeezed` cases (no centreline
//     junctions, no forks);
//   * `pathClear` / `inOrder` are not run: the grid has no obstacles to clip
//     and its moves are the three cardinal turns, so `link` accepts every
//     mapping; lanes left without a move take the nearest lane of the move's
//     road (`serveEveryLane`).
//
// LANE SIGN CONVENTION. `lanes` are lateral offsets in METRES TO THE RIGHT of
// the edge's centreline (reference rx = -dz, rz = dx is the right-hand axis),
// sorted ascending. Two-way roads split the symmetric lane list: each
// direction takes its own right half (offsets > 0.5), so a southbound core
// edge drives on the west half and a northbound one on the east half.
// One-way roads use the whole list. Streets follow the reference's own rule:
// a one-way street has two lanes at [-1.8, 1.8]; a two-way street has a pair
// at [1.8] (or [1.8, 5.4] when 17 m or wider) -- offsets to the right of the
// centre, mirrored per direction.
package city
{
    public class RoadNetwork
    {
        public static const CROSSWALK:Number = 2.5;

        public var nodes:Array = new Array();
        public var edges:Array = new Array();

        private var _data:CityData;
        private var _signals:Vector.<Number>;
        private var _nextId:int = 0;

        public function RoadNetwork(data:CityData, signalNodes:Vector.<Number> = null)
        {
            _data = data;
            _signals = signalNodes;
            build();
        }

        // road-network.js:113
        public static function laneOffsets(half:Number):Array
        {
            if (half >= 10.0) return [-7.2, -3.6, 0, 3.6, 7.2];
            if (half >= 8.5) return [-5.4, -1.8, 1.8, 5.4];
            if (half >= 6.8) return [-3.6, 0, 3.6];
            if (half >= 4.4) return [-1.8, 1.8];
            return null;
        }

        // Compass side of a unit direction: 0 east, 1 west, 2 south, 3 north.
        private static function sideOf(dx:Number, dz:Number):int
        {
            if (dx > 0.5) return 0;
            if (dx < -0.5) return 1;
            if (dz > 0.5) return 2;
            return 3;
        }

        private function isSignalised(x:Number, z:Number):Boolean
        {
            if (_signals == null) return false;
            var n:int = _signals.length;
            var i:int;
            for (i = 0; i + 1 < n; i += 2)
            {
                if (Math.abs(_signals[i] - x) < 0.01 && Math.abs(_signals[i + 1] - z) < 0.01) return true;
            }
            return false;
        }

        // ------------------------------------------------------------ build

        private function build():void
        {
            var i:int;
            var j:int;
            var k:int;

            // --- 1. Nodes: avenue x street crossings.
            // Per avenue index, the avenue's normalised stretches; per street
            // index, its runs. nodeMap[ai] is an array indexed by street index.
            var aveNodes:Array = new Array();      // per avenue: Array of {node, z}
            var stNodes:Array = new Array();       // per street: Array of {node, x}
            for (i = 0; i < _data.avenues.length; i++)
            {
                aveNodes.push(new Array());
                var av:Object = _data.avenues[i];
                var ax:Number = Number(av["x"]);
                // The fixture carries avenues 1.7 km outside the window (11th,
                // 10th, ...): no street reaches them, the crossing loop drops them.
                var aSegs:Array = av["segs"] as Array;
                var aRanges:Array = segRangesZ(aSegs);
                for (j = 0; j < _data.streets.length; j++)
                {
                    var st:Object = _data.streets[j];
                    var stZ:Number = Number(st["z"]);
                    var aW:Number = widthAtZ(aRanges, stZ);
                    if (aW <= 0) continue;
                    var sSegs:Array = st["segs"] as Array;
                    var sW:Number = widthAtX(sSegs, ax);
                    if (sW <= 0) continue;
                    var node:TRoadNode = new TRoadNode();
                    node.id = _nextId++;
                    node.x = ax;
                    node.z = stZ;
                    node.hx = aW * 0.5;
                    node.hz = sW * 0.5;
                    node.signal = isSignalised(ax, stZ);
                    node.box = [0, 0];
                    node.crossing = [0, 0, 0, 0];
                    node.approach = [null, null, null, null];
                    node.groupCount = 2;
                    node.inEdges = new Array();
                    node.outEdges = new Array();
                    nodes.push(node);
                    aveNodes[i].push({ node: node, z: stZ, aveW: aW, stW: sW });
                    if (stNodes[j] == null) stNodes[j] = new Array();
                    stNodes[j].push({ node: node, x: ax, aveW: aW, stW: sW });
                }
            }

            // --- 2. Avenue edges, per stretch.
            for (i = 0; i < _data.avenues.length; i++)
            {
                var list:Array = aveNodes[i] as Array;
                if (list.length < 2) continue;
                sortBy(list, "z");
                var segs:Array = _data.avenues[i]["segs"] as Array;
                var q:int;
                for (q = 0; q < segs.length; q++)
                {
                    var seg:Array = segs[q] as Array;
                    var z0:Number = Math.min(Number(seg[0]), Number(seg[1]));
                    var z1:Number = Math.max(Number(seg[0]), Number(seg[1]));
                    var width:Number = Number(seg[2]);
                    var dir:int = int(seg[4]);
                    var half:Number = width * 0.5;
                    var lanesAll:Array = laneOffsets(half);
                    if (lanesAll == null) continue;
                    // lane offsets to one side of the centre, right of the direction of travel
                    var rightHalf:Array = new Array();
                    var t:int;
                    for (t = 0; t < lanesAll.length; t++)
                    {
                        if (Number(lanesAll[t]) > 0.5) rightHalf.push(Number(lanesAll[t]));
                    }
                    // consecutive crossings inside this stretch
                    var m:int;
                    for (m = 0; m + 1 < list.length; m++)
                    {
                        var za:Number = Number(list[m]["z"]);
                        var zb:Number = Number(list[m + 1]["z"]);
                        if (za < z0 - 0.01 || zb > z1 + 0.01) continue;
                        var na:TRoadNode = list[m]["node"] as TRoadNode;
                        var nb:TRoadNode = list[m + 1]["node"] as TRoadNode;
                        // southbound (+z): allowed when dir is south or two-way
                        if (dir >= 0)
                        {
                            var sLanes:Array = (dir == 0) ? rightHalf : lanesAll;
                            if (sLanes.length > 0)
                            {
                                addEdge(na, nb, "ave", Number(_data.avenues[i]["x"]), za, 0, 1,
                                        zb - za, na.hz + CROSSWALK, nb.hz + CROSSWALK, half, sLanes, width, na, nb);
                            }
                        }
                        // northbound (-z): allowed when dir is north or two-way
                        if (dir <= 0)
                        {
                            var nLanes:Array = (dir == 0) ? rightHalf : lanesAll;
                            if (nLanes.length > 0)
                            {
                                addEdge(nb, na, "ave", Number(_data.avenues[i]["x"]), zb, 0, -1,
                                        zb - za, nb.hz + CROSSWALK, na.hz + CROSSWALK, half, nLanes, width, na, nb);
                            }
                        }
                    }
                }
            }

            // --- 3. Street edges, per run.
            for (j = 0; j < _data.streets.length; j++)
            {
                var slist:Array = stNodes[j] as Array;
                if (slist == null || slist.length < 2) continue;
                sortBy(slist, "x");
                var ssegs:Array = _data.streets[j]["segs"] as Array;
                var r:int;
                for (r = 0; r < ssegs.length; r++)
                {
                    var run:Array = ssegs[r] as Array;
                    var x0:Number = Math.min(Number(run[0]), Number(run[1]));
                    var x1:Number = Math.max(Number(run[0]), Number(run[1]));
                    var sdir:int = int(run[2]);
                    var sw:Number = Number(run[3]);
                    // reference: pair = gap >= 17 ? [1.8, 5.4] : [1.8]
                    var pair:Array = (sw >= 17) ? [1.8, 5.4] : [1.8];
                    var oneWay:Array = [-1.8, 1.8];
                    var mm:int;
                    for (mm = 0; mm + 1 < slist.length; mm++)
                    {
                        var xa:Number = Number(slist[mm]["x"]);
                        var xb:Number = Number(slist[mm + 1]["x"]);
                        if (xa < x0 - 0.01 || xb > x1 + 0.01) continue;
                        var sa:TRoadNode = slist[mm]["node"] as TRoadNode;
                        var sb:TRoadNode = slist[mm + 1]["node"] as TRoadNode;
                        var stZc:Number = Number(_data.streets[j]["z"]);
                        // eastbound (+x): dir 1 one-way east, 0 two-way
                        if (sdir >= 0)
                        {
                            var eLanes:Array = (sdir == 0) ? pair : oneWay;
                            addEdge(sa, sb, "st", xa, stZc, 1, 0,
                                    xb - xa, sa.hx + CROSSWALK, sb.hx + CROSSWALK, sw * 0.5, eLanes, sw, sa, sb);
                        }
                        // westbound (-x): dir -1 one-way west, 0 two-way
                        if (sdir <= 0)
                        {
                            var wLanes:Array = (sdir == 0) ? pair : oneWay;
                            addEdge(sb, sa, "st", xb, stZc, -1, 0,
                                    xb - xa, sb.hx + CROSSWALK, sa.hx + CROSSWALK, sw * 0.5, wLanes, sw, sa, sb);
                        }
                    }
                }
            }

            // --- 4. Node edge lists, sides, right-of-way groups, opposites.
            var e:int;
            for (e = 0; e < edges.length; e++)
            {
                var edge:TRoadEdge = edges[e] as TRoadEdge;
                edge.outSide = sideOf(edge.dx, edge.dz);
                edge.inSide = sideOf(-edge.dx, -edge.dz);
                edge.from.outEdges.push(edge);
                edge.to.inEdges.push(edge);
                if (edge.to.approach[edge.inSide] == null) edge.to.approach[edge.inSide] = edge;
            }
            for (e = 0; e < edges.length; e++)
            {
                var ed:TRoadEdge = edges[e] as TRoadEdge;
                var nd:TRoadNode = ed.to;
                // group 0 = the wider of the two roads meeting at `nd`
                var mainIsAve:Boolean = nd.hx >= nd.hz;
                ed.axisIndex = (ed.axis == "ave") == mainIsAve ? 0 : 1;
            }
            for (e = 0; e < edges.length; e++)
            {
                var ed2:TRoadEdge = edges[e] as TRoadEdge;
                var ins:Array = ed2.to.inEdges;
                ed2.opposite = null;
                for (k = 0; k < ins.length; k++)
                {
                    var o:TRoadEdge = ins[k] as TRoadEdge;
                    if (o != ed2 && o.axisIndex == ed2.axisIndex && o.dx * ed2.dx + o.dz * ed2.dz < -0.7)
                    {
                        ed2.opposite = o;
                        break;
                    }
                }
            }

            // --- 5. Movements and lane mapping (reference 6.).
            for (e = 0; e < edges.length; e++)
            {
                var me:TRoadEdge = edges[e] as TRoadEdge;
                var nL:int = me.lanes.length;
                var outs:Array = me.to.outEdges;
                var f:int;
                for (f = 0; f < outs.length; f++)
                {
                    var fe:TRoadEdge = outs[f] as TRoadEdge;
                    if (fe.to == me.from) continue;
                    if (me.dx * fe.dx + me.dz * fe.dz < -0.5) continue;
                    var cross:Number = me.dx * fe.dz - me.dz * fe.dx;
                    var mv:TRoadMove = new TRoadMove();
                    mv.to = fe;
                    mv.cross = cross;
                    mv.turn = cross > 0.5 ? "R" : (cross < -0.5 ? "L" : "S");
                    var outArr:Array = new Array();
                    var ii:int;
                    for (ii = 0; ii < nL; ii++) outArr.push(-1);
                    mv.out = outArr;
                    me.moves.push(mv);
                }
                // straightest first: where a road forks, the straighter branch keeps its lanes
                sortMoves(me.moves);
                var mi:int;
                for (mi = 0; mi < me.moves.length; mi++)
                {
                    var m2:TRoadMove = me.moves[mi] as TRoadMove;
                    var fl:Array = m2.to.lanes;
                    var fn:int = fl.length;
                    if (m2.turn == "L")
                    {
                        linkLane(me, m2, 0, 0);
                    }
                    else if (m2.turn == "R")
                    {
                        linkLane(me, m2, nL - 1, fn - 1);
                    }
                    else
                    {
                        var best:int = 0;
                        var bestScore:Number = -1e9;
                        var kk:int;
                        for (kk = 1 - nL; kk < fn; kk++)
                        {
                            var used:Array = new Array();
                            var score:Number = 0;
                            var i3:int;
                            for (i3 = 0; i3 < nL; i3++)
                            {
                                var j3:int = i3 + kk;
                                if (j3 < 0) j3 = 0;
                                else if (j3 > fn - 1) j3 = fn - 1;
                                var seen:Boolean = false;
                                var u:int;
                                for (u = 0; u < used.length; u++) if (used[u] == j3) seen = true;
                                if (!seen) used.push(j3);
                                var dlat:Number = lateral(m2.to, j3) - lateral(me, i3);
                                if (dlat < 0) dlat = -dlat;
                                score -= dlat;
                            }
                            score += 100 * used.length;
                            if (score > bestScore)
                            {
                                bestScore = score;
                                best = kk;
                            }
                        }
                        var i4:int;
                        for (i4 = 0; i4 < nL; i4++) linkLane(me, m2, i4, i4 + best);
                    }
                }
                // serveEveryLane (simplified): every lane without a move takes the
                // nearest lane of the move's road
                var li:int;
                for (li = 0; li < nL; li++)
                {
                    var mj:int;
                    for (mj = 0; mj < me.moves.length; mj++)
                    {
                        var m3:TRoadMove = me.moves[mj] as TRoadMove;
                        if (m3.out[li] < 0) m3.out[li] = nearestLaneOfEdge(m3.to, lateral(me, li));
                    }
                }
            }
        }

        private function addEdge(from:TRoadNode, to:TRoadNode, axis:String, x0:Number, z0:Number,
                                 dx:Number, dz:Number, span:Number, b0:Number, b1:Number,
                                 half:Number, lanes:Array, roadWidth:Number,
                                 na:TRoadNode, nb:TRoadNode):void
        {
            var len:Number = span - b0 - b1;
            if (len <= 6) return;
            var e:TRoadEdge = new TRoadEdge();
            e.id = _nextId++;
            e.from = from;
            e.to = to;
            e.axis = axis;
            e.x0 = x0;
            e.z0 = z0;
            e.dx = dx;
            e.dz = dz;
            e.rx = -dz;
            e.rz = dx;
            e.span = span;
            e.sx = x0 + dx * b0;
            e.sz = z0 + dz * b0;
            e.len = len;
            e.half = half;
            e.lanes = lanes.concat();
            e.moves = new Array();
            e.occ = new Array();
            e.occCount = new Array();
            var i:int;
            for (i = 0; i < e.lanes.length; i++)
            {
                e.occ.push(new Array());
                e.occCount.push(0);
            }
            e.conns = {};
            e.roadWidth = roadWidth;
            edges.push(e);
        }

        // lateral position of lane i of edge e, in the road's own lateral coordinate
        private static function lateral(e:TRoadEdge, i:int):Number
        {
            return e.x0 * e.rx + e.z0 * e.rz + Number(e.lanes[i]);
        }

        private static function nearestLaneOfEdge(f:TRoadEdge, lat:Number):int
        {
            var j:int = 0;
            var k:int;
            for (k = 1; k < f.lanes.length; k++)
            {
                var d1:Number = lateral(f, k) - lat;
                if (d1 < 0) d1 = -d1;
                var d0:Number = lateral(f, j) - lat;
                if (d0 < 0) d0 = -d0;
                if (d1 < d0) j = k;
            }
            return j;
        }

        private function linkLane(e:TRoadEdge, m:TRoadMove, i:int, j:int):void
        {
            var fn:int = m.to.lanes.length;
            if (j < 0) j = 0;
            else if (j > fn - 1) j = fn - 1;
            if (m.out[i] < 0) m.out[i] = j;
        }

        // Insertion sorts (no Array.sort callbacks: the compiler takes no method
        // references as values). Lists hold a handful of crossings / moves.
        private static function sortBy(list:Array, key:String):void
        {
            var i:int;
            var j:int;
            for (i = 1; i < list.length; i++)
            {
                var cur:Object = list[i] as Object;
                var cv:Number = Number(cur[key]);
                j = i - 1;
                while (j >= 0 && Number((list[j] as Object)[key]) > cv)
                {
                    list[j + 1] = list[j];
                    j--;
                }
                list[j + 1] = cur;
            }
        }

        // Moves: straightest first (|cross| ascending; S is 0).
        private static function sortMoves(moves:Array):void
        {
            var i:int;
            var j:int;
            for (i = 1; i < moves.length; i++)
            {
                var cur:TRoadMove = moves[i] as TRoadMove;
                var cv:Number = Math.abs(cur.cross);
                j = i - 1;
                while (j >= 0 && Math.abs((moves[j] as TRoadMove).cross) > cv)
                {
                    moves[j + 1] = moves[j];
                    j--;
                }
                moves[j + 1] = cur;
            }
        }

        private static function segRangesZ(segs:Array):Array
        {
            var out:Array = new Array();
            var i:int;
            for (i = 0; i < segs.length; i++)
            {
                var s:Array = segs[i] as Array;
                var a:Number = Number(s[0]);
                var b:Number = Number(s[1]);
                if (a > b) { var t:Number = a; a = b; b = t; }
                out.push([a, b, Number(s[2]), Number(s[3]), Number(s[4])]);
            }
            return out;
        }

        private static function widthAtZ(ranges:Array, z:Number):Number
        {
            var i:int;
            for (i = 0; i < ranges.length; i++)
            {
                var r:Array = ranges[i] as Array;
                if (z >= Number(r[0]) && z <= Number(r[1])) return Number(r[2]);
            }
            return 0;
        }

        private static function widthAtX(segs:Array, x:Number):Number
        {
            var i:int;
            for (i = 0; i < segs.length; i++)
            {
                var s:Array = segs[i] as Array;
                var a:Number = Math.min(Number(s[0]), Number(s[1]));
                var b:Number = Math.max(Number(s[0]), Number(s[1]));
                if (x >= a && x <= b) return Number(s[3]);
            }
            return 0;
        }

        // ------------------------------------------------------------ connectors

        // Cached connector (reference connector()): cubic Bezier from the end of
        // lane i on e to the start of lane j on f.
        public function connector(e:TRoadEdge, i:int, f:TRoadEdge, j:int):TRoadCurve
        {
            var key:int = f.id * 16 + j;
            var c:TRoadCurve = e.conns[key] as TRoadCurve;
            if (c == null)
            {
                c = makeCurve(e, i, f, j);
                e.conns[key] = c;
            }
            return c;
        }

        public static function makeCurve(e:TRoadEdge, i:int, f:TRoadEdge, j:int):TRoadCurve
        {
            var x0:Number = e.sx + e.dx * e.len + e.rx * Number(e.lanes[i]);
            var z0:Number = e.sz + e.dz * e.len + e.rz * Number(e.lanes[i]);
            var x3:Number = f.sx + f.rx * Number(f.lanes[j]);
            var z3:Number = f.sz + f.rz * Number(f.lanes[j]);
            var cross:Number = e.dx * f.dz - e.dz * f.dx;
            var k0:Number;
            var k3:Number;
            var ddx:Number = x3 - x0;
            var ddz:Number = z3 - z0;
            if (Math.abs(cross) < 0.5)
            {
                k0 = Math.sqrt(ddx * ddx + ddz * ddz) / 3;
                k3 = k0;
            }
            else
            {
                var t:Number = (ddx * f.dz - ddz * f.dx) / cross;
                k0 = 0.552 * Math.abs(t);
                var ex:Number = x3 - (x0 + e.dx * t);
                var ez:Number = z3 - (z0 + e.dz * t);
                k3 = 0.552 * Math.sqrt(ex * ex + ez * ez);
            }
            var c:TRoadCurve = new TRoadCurve();
            c.x0 = x0; c.z0 = z0; c.x3 = x3; c.z3 = z3;
            c.x1 = x0 + e.dx * k0; c.z1 = z0 + e.dz * k0;
            c.x2 = x3 - f.dx * k3; c.z2 = z3 - f.dz * k3;
            c.lut = new Vector.<Number>(17, false);
            var px:Number = x0;
            var pz:Number = z0;
            c.len = 0;
            c.curv = 0;
            var k:int;
            for (k = 0; k <= 16; k++)
            {
                var tt:Number = k / 16;
                var u:Number = 1 - tt;
                var x:Number = u * u * u * x0 + 3 * u * u * tt * c.x1 + 3 * u * tt * tt * c.x2 + tt * tt * tt * x3;
                var z:Number = u * u * u * z0 + 3 * u * u * tt * c.z1 + 3 * u * tt * tt * c.z2 + tt * tt * tt * z3;
                var ex2:Number = x - px;
                var ez2:Number = z - pz;
                c.len += Math.sqrt(ex2 * ex2 + ez2 * ez2);
                c.lut[k] = c.len;
                px = x;
                pz = z;
                var bx:Number = 3 * u * u * (c.x1 - x0) + 6 * u * tt * (c.x2 - c.x1) + 3 * tt * tt * (x3 - c.x2);
                var bz:Number = 3 * u * u * (c.z1 - z0) + 6 * u * tt * (c.z2 - c.z1) + 3 * tt * tt * (z3 - c.z2);
                var ax2:Number = 6 * u * (c.x2 - 2 * c.x1 + x0) + 6 * tt * (x3 - 2 * c.x2 + c.x1);
                var az2:Number = 6 * u * (c.z2 - 2 * c.z1 + z0) + 6 * tt * (z3 - 2 * c.z2 + c.z1);
                var mag:Number = Math.sqrt(bx * bx + bz * bz);
                if (mag < 1e-3) mag = 1e-3;
                var curv:Number = Math.abs(bx * az2 - bz * ax2) / (mag * mag * mag);
                if (curv > c.curv) c.curv = curv;
            }
            return c;
        }

        // Position and unit tangent at arc length s along a curve (reference curvePoint).
        public static function curvePoint(c:TRoadCurve, s:Number, out:TPoint):TPoint
        {
            var k:int = 1;
            while (k < 16 && c.lut[k] < s) k++;
            var s0:Number = c.lut[k - 1];
            var s1:Number = c.lut[k];
            var f:Number = (s - s0) / ((s1 - s0 != 0) ? (s1 - s0) : 1);
            if (f < 0) f = 0;
            else if (f > 1) f = 1;
            var t:Number = (k - 1 + f) / 16;
            var u:Number = 1 - t;
            out.x = u * u * u * c.x0 + 3 * u * u * t * c.x1 + 3 * u * t * t * c.x2 + t * t * t * c.x3;
            out.z = u * u * u * c.z0 + 3 * u * u * t * c.z1 + 3 * u * t * t * c.z2 + t * t * t * c.z3;
            var dx:Number = 3 * u * u * (c.x1 - c.x0) + 6 * u * t * (c.x2 - c.x1) + 3 * t * t * (c.x3 - c.x2);
            var dz:Number = 3 * u * u * (c.z1 - c.z0) + 6 * u * t * (c.z2 - c.z1) + 3 * t * t * (c.z3 - c.z2);
            var l:Number = Math.sqrt(dx * dx + dz * dz);
            if (l < 1e-6) l = 1;
            out.dx = dx / l;
            out.dz = dz / l;
            return out;
        }

        // The reference's road-clear test (road-network.js:1059): the carriageway
        // minus obstacles. Our fixture has none on the carriageway (no medians,
        // no construction), so this is the building-footprint test -- enough for
        // a car shoved sideways to stop at the kerb line of a block.
        public function isRoadClear(x:Number, z:Number, clear:Number = 0.15):Boolean
        {
            return !_data.blocked(x, z, clear);
        }
    }
}
