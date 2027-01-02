// NycRoofDetails -- batch 41 roof detail & 3-part water tower base, porting
// slop-newyork@3c90d3d building-details.js addBuildingDetails() roof placement
// and buildings.js L505-610 geometry/materials:
//   * Per-building mulberry32(seed) stream (seed = round(cx*31 + cz*17)), first
//     draw = facade tone (consumed by facadeStyle), then water tower roll,
//     HVAC roll/draws/spot, then shop shed draws in exact short-circuit order.
//   * 128 m spatial hash reserve grid: every non-landmark-reserved building
//     contributes {x0,x1,z0,z1,h=height+0.22,ownerIdx}; street reserves are
//     appended to the grid after each building (same as addReserve).
//   * Roof spots (roofSpot): longest-edge local (cs,sn) frame on the largest-area
//     polygon, 8 random candidate positions per call, validated by
//     containsBox(inflated by 0.6 m), neighbour blocked(roof=true) and
//     occupied boxes inflated by 0.3 m.
//   * 3-part 12-sided cedar water tower (trestle of 4 tilted 0.24x2.75 posts,
//     1.88x0.22 deck ring, 4 cross braces, 8-side riser pipe; barrel rTop 1.65 /
//     rBot 1.75 h 3.6 12 sides with continuous circumference UV; cone r 1.9
//     h 1.5 12 sides) drawn in 3 instanced G-buffer draws (legs, barrel, cap),
//     plus 1 instanced draw each for weathered stone cornices and HVAC chillers.
//
// Scope note: reference caps MAX_WATER_TOWERS 1400 / MAX_HVAC 1600 are per
// 560 m streaming pool, not island-wide counts. Batch 41 builds static
// island-wide instance pools with 5 G-buffer instanced draws (+1 forward sheds
// draw); batch 52 adds distance streaming/LOD. Fire-escape reserve
// cross-coupling stays with batch 44's FireEscapes redo (threejs-gap batch 44).
package city
{
    import flash.utils.Dictionary;
    import flash.utils.getTimer;
    import asaot.three.core.BufferAttribute;
    import asaot.three.core.BufferGeometry;
    import asaot.three.materials.Material;
    import asaot.three.materials.MeshStandardMaterial;
    import asaot.three.objects.Group;
    import asaot.three.objects.Mesh;

    public class NycRoofDetails
    {
        private static const SAFETY_CORNICES:int = 60000;
        private static const SAFETY_WATER_TOWERS:int = 8000;
        private static const SAFETY_HVAC:int = 20000;
        private static const SAFETY_SHEDS:int = 4000;
        private static const SAFETY_AWNING_PLACEMENT:int = 90000;
        // Batch 43: exact reference awnings/blade signs emitted by the same rand stream.
        public static var lastAwnings:Array = [];
        public static var lastAwningShops:Object = {};

        private var _reserves:Array = [];
        private var _cells:Object = {};
        private var _nextReserveId:int = 1;
        private var _polyCacheByOwner:Object = {};
        private var _allBuildings:Array = [];

        public static function buildAndAdd(data:CityData, root:Group):Object
        {
            var eng:NycRoofDetails = new NycRoofDetails();
            return eng.run(data, root);
        }

        private var _rngA:int = 0;

        private function run(data:CityData, root:Group):Object
        {
            var runT0:int = getTimer();
            _allBuildings = data.buildings;
            lastAwnings = [];
            lastAwningShops = {};
            var n:int = data.buildingCount;
            for (var pi:int = 0; pi < n; pi++) {
                if (CityLandmarks.isReserved(data.minX[pi], data.minZ[pi], data.maxX[pi], data.maxZ[pi])) continue;
                addReserve({ x0: data.minX[pi], x1: data.maxX[pi], z0: data.minZ[pi], z1: data.maxZ[pi],
                    h: Number(data.buildings[pi]["h"]) + 0.22, ownerIdx: pi });
            }

            var cornXf:Vector.<Number> = new Vector.<Number>();
            var cornSz:Vector.<Number> = new Vector.<Number>();
            var hvXf:Vector.<Number> = new Vector.<Number>();
            var hvSz:Vector.<Number> = new Vector.<Number>();
            var shedXf:Vector.<Number> = new Vector.<Number>();
            var shedSz:Vector.<Number> = new Vector.<Number>();
            var legXf:Vector.<Number> = new Vector.<Number>();
            var legSz:Vector.<Number> = new Vector.<Number>();
            var barXf:Vector.<Number> = new Vector.<Number>();
            var barSz:Vector.<Number> = new Vector.<Number>();
            var coneXf:Vector.<Number> = new Vector.<Number>();
            var coneSz:Vector.<Number> = new Vector.<Number>();
            var wtCount:int = 0;

            for (var bi:int = 0; bi < n; bi++) {
                var bb:Object = data.buildings[bi];
                if (CityLandmarks.isReserved(data.minX[bi], data.minZ[bi], data.maxX[bi], data.maxZ[bi])) continue;
                var height:Number = Number(bb["h"]);
                if (height < 6) continue;
                var shells:Array = bb["s"] as Array;
                if (shells == null || shells.length == 0) continue;
                var ring0:Array = CityBuilder.ccw((shells[0] as Array)[0] as Array, true);
                var rn:int = ring0.length / 2;
                if (rn < 3) continue;

                var bminX:Number = Number.MAX_VALUE, bmaxX:Number = -Number.MAX_VALUE;
                var bminZ:Number = Number.MAX_VALUE, bmaxZ:Number = -Number.MAX_VALUE;
                for (var ri:int = 0; ri < rn; ri++) {
                    var px:Number = Number(ring0[ri * 2]), pz:Number = Number(ring0[ri * 2 + 1]);
                    if (px < bminX) bminX = px;
                    if (px > bmaxX) bmaxX = px;
                    if (pz < bminZ) bminZ = pz;
                    if (pz > bmaxZ) bmaxZ = pz;
                }
                var cx:Number = (bminX + bmaxX) * 0.5, cz:Number = (bminZ + bmaxZ) * 0.5;
                var style:int = CityBuilder.facadeStyle(cx, cz, int(bb["y"]));
                var masonry:Boolean = style < 2;
                var seed:int = Math.round(cx * 31 + cz * 17);
                _rngA = seed | 0;
                var toneDraw:Number = nextRand(); // facadeStyle's tone draw

                var polys:Array = buildPolys(bb, shells);
                if (polys.length == 0) continue;
                var edges:Array = buildEdges(polys);
                var neighbours:Array = nearbyReserves(data.minX[bi], data.maxX[bi], data.minZ[bi], data.maxZ[bi], 6);
                var roofTopRef:Number = height + 0.22;
                var physRoofY:Number = City.SIDEWALK_Y + height;
                var detail:Array = [];

                // 1. Stone cornices on masonry (edges.slice(0,16), 0.55x0.65 hung at -0.6*h).
                if (masonry) {
                    var cLim:int = Math.min(16, edges.length);
                    for (var ci:int = 0; ci < cLim; ci++) {
                        if ((cornXf.length >> 2) >= SAFETY_CORNICES) break;
                        var ce:Object = edges[ci];
                        var clen:Number = Number(ce["length"]);
                        var cnx:Number = Number(ce["nx"]), cnz:Number = Number(ce["nz"]);
                        var ccs:Number = -cnz, csn:Number = -cnx;
                        var cry:Number = Math.atan2(csn, ccs);
                        _inst(cornXf, cornSz, Number(ce["x"]) - cnx * 0.1, physRoofY - 0.55 * 0.6,
                              Number(ce["z"]) - cnz * 0.1, cry, clen - 0.1, 0.55, 0.65);
                    }
                }

                // 2. Water tower & HVAC roof spots (exact rand consumption order).
                if (edges.length > 0) {
                    var largestIdx:int = largestPolyIndex(polys);
                    var polygon:Object = polys[largestIdx];
                    var ledge:Object = null;
                    for (var ei:int = 0; ei < edges.length; ei++) {
                        if (int((edges[ei] as Object)["polyIdx"]) == largestIdx) { ledge = edges[ei] as Object; break; }
                    }
                    if (ledge != null) {
                        var occupied:Array = [];
                        if (masonry && height >= 14 && nextRand() < 0.25) {
                            var wspot:Object = findRoofSpot(polygon, ledge, cx, cz, roofTopRef, 4.0, 4.0,
                                                           occupied, neighbours, bi);
                            if (wspot != null && wtCount < SAFETY_WATER_TOWERS) {
                                var wx:Number = Number(wspot["x"]), wz:Number = Number(wspot["z"]), wry:Number = Number(wspot["ry"]);
                                _inst(legXf, legSz, wx, physRoofY + 1.3, wz, wry, 1, 1, 1);
                                _inst(barXf, barSz, wx, physRoofY + 4.2, wz, wry, 1, 1, 1);
                                _inst(coneXf, coneSz, wx, physRoofY + 6.7, wz, wry, 1, 1, 1);
                                wtCount++;
                            }
                        }
                        if (nextRand() < 0.35) {
                            var hw:Number = 2.4 + nextRand() * 2.6;
                            var hd:Number = 2.4 + nextRand() * 2.6;
                            var hspot:Object = findRoofSpot(polygon, ledge, cx, cz, roofTopRef, hw, hd,
                                                           occupied, neighbours, bi);
                            if (hspot != null && (hvXf.length >> 2) < SAFETY_HVAC) {
                                var hh:Number = masonry ? 2.4 : 3.4;
                                _inst(hvXf, hvSz, Number(hspot["x"]), physRoofY + hh * 0.5, Number(hspot["z"]),
                                      Number(hspot["ry"]), hw, hh, hd);
                            }
                        }
                    }
                }

                // 3. Shop awnings + construction sheds (building-details.js shop-unit loop).
                //    Exact rand() consumption order: >0.3 gate, then shed roll when
                //    !shedPlacedB, then for storefronts the shop colour/stripe/backlit/blade
                //    draws (shopAt uses its own integer hash and draws NO rand()).
                var hasSfB:Boolean = bb["storefronts"] != null ? Boolean(bb["storefronts"]) : (height >= 6 && CityBuilder.mulberry((seed ^ 0x53544f52) | 0) < 0.55);
                var groundFloorB:Number = CityBuilder.storeyFloorHeight(style);
                var shedCountB:int = 0;
                var shedPlacedB:Boolean = false;
                for (var se:int = 0; se < edges.length && shedCountB < 4; se++) {
                    var ee:Object = edges[se];
                    var elen:Number = Number(ee["length"]);
                    var units:int = Math.max(Math.round(elen / 7.5), 1);
                    var unitLen:Number = elen / units;
                    var enx:Number = Number(ee["nx"]), enz:Number = Number(ee["nz"]);
                    for (var ui:int = 0; ui < units && shedCountB < 4; ui++) {
                        if (nextRand() > 0.3) continue;
                        var uu:Number = (ui + 0.5) * unitLen - elen * 0.5;
                        var dd:Number = Math.min(8.5, unitLen - 0.5);
                        var sx:Number = Number(ee["x"]) - enz * uu, sz:Number = Number(ee["z"]) + enx * uu;
                        var scs:Number = enx, ssn:Number = -enz;
                        if (blocked(sx + enx * 2.65, sz + enz * 2.65, 5.2, dd + 0.4, scs, ssn, false, bi, neighbours, roofTopRef)) continue;
                        var sry:Number = Math.atan2(ssn, scs);
                        var item:Object = null;
                        if (!shedPlacedB && nextRand() < 0.06) {
                            if ((shedXf.length >> 2) < SAFETY_SHEDS) {
                                _inst(shedXf, shedSz, sx + enx * 2, 3.82, sz + enz * 2, sry, 3.8, 0.85, dd);
                            }
                            shedPlacedB = true;
                            item = { x: sx + enx * 2, z: sz + enz * 2, w: 3.8, d: dd };
                        } else {
                            if (!hasSfB) continue;
                            var sShop:Object = CityBuilder.shopAt(sx, sz);
                            var colorIdx:int = int(Math.floor(nextRand() * 8.0));
                            var stripes:Boolean = nextRand() < 0.25;
                            var backlit:Boolean = nextRand() < 0.35;
                            var bladeSide:int = 0;
                            if (nextRand() < 0.5) bladeSide = nextRand() < 0.5 ? -1 : 1;
                            if (lastAwnings.length < SAFETY_AWNING_PLACEMENT) {
                                lastAwnings.push({
                                    x: sx, z: sz, y: groundFloorB - 0.05, ry: sry, d: dd,
                                    colorIdx: colorIdx, stripes: stripes, backlit: backlit,
                                    lit: Boolean(sShop["lit"]), namePick: Number(sShop["namePick"]),
                                    blade: bladeSide, shop: String(sShop["shop"])
                                });
                                lastAwningShops[String(sShop["shop"])] = true;
                            }
                            item = { x: sx + enx * 0.7, z: sz + enz * 0.7, w: 1.4, d: dd };
                        }
                        if (item != null) {
                            var corners:Array = boxCornersFlat(Number(item["x"]), Number(item["z"]), Number(item["w"]), Number(item["d"]), scs, ssn);
                            var xsMin:Number = Number.MAX_VALUE, xsMax:Number = -Number.MAX_VALUE;
                            var zsMin:Number = Number.MAX_VALUE, zsMax:Number = -Number.MAX_VALUE;
                            for (var ck:int = 0; ck < 4; ck++) {
                                var kx:Number = Number(corners[ck * 2]), kz:Number = Number(corners[ck * 2 + 1]);
                                if (kx < xsMin) xsMin = kx;
                                if (kx > xsMax) xsMax = kx;
                                if (kz < zsMin) zsMin = kz;
                                if (kz > zsMax) zsMax = kz;
                            }
                            detail.push({ x0: xsMin, x1: xsMax, z0: zsMin, z1: zsMax, h: 0, ownerIdx: -1,
                                poly: { outer: corners, holes: [] } });
                            shedCountB++;
                        }
                    }
                    if (shedCountB === 4) break;
                }
                for (var di:int = 0; di < detail.length; di++) addReserve(detail[di]);
            }

            var drawCalls:int = 0;
            if (!CityB44.replacesLegacy) {
                drawCalls += addInstanced(root, unitBoxGeo(), NycFacadeMaterials.corniceStoneMaterial(), "cornices-b41", cornXf, cornSz);
                drawCalls += addInstanced(root, buildTrestleGeo(), NycFacadeMaterials.waterTowerLegMaterial(), "water-tower-legs-b41", legXf, legSz);
                drawCalls += addInstanced(root, buildBarrelGeo(), NycFacadeMaterials.waterTowerBarrelMaterial(), "water-tower-barrels-b41", barXf, barSz);
                drawCalls += addInstanced(root, buildCapGeo(), NycFacadeMaterials.waterTowerCapMaterial(), "water-tower-caps-b41", coneXf, coneSz);
                drawCalls += addInstanced(root, unitBoxGeo(), NycFacadeMaterials.hvacDetailMaterial(), "hvac-units-b41", hvXf, hvSz);
                if ((shedXf.length >> 2) > 0) {
                    var shedMat:MeshStandardMaterial = new MeshStandardMaterial();
                    shedMat.color.setHex(0x214f37);
                    shedMat.roughness = 0.6;
                    shedMat.metalness = 0.25;
                    drawCalls += addInstanced(root, unitBoxGeo(), shedMat, "scaffold-sheds-b41", shedXf, shedSz);
                }
            }

            var res:Object = {
                cornices: cornXf.length >> 2,
                waterTowers: wtCount,
                hvac: hvXf.length >> 2,
                sheds: shedXf.length >> 2,
                drawCalls: drawCalls,
                buildMs: getTimer() - runT0
            };
            trace("[CityBuilder] b41 roof details: " + res.cornices + " cornices, " + res.waterTowers
                  + " 3-part water towers, " + res.hvac + " HVAC, " + res.sheds + " sheds, "
                  + drawCalls + " inst draws, buildMs=" + res.buildMs);
            return res;
        }

        private function nextRand():Number
        {
            _rngA = (_rngA + 0x6d2b79f5) | 0;
            var t:int = imul32(_rngA ^ (_rngA >>> 15), 1 | _rngA);
            t = (t + imul32(t ^ (t >>> 7), 61 | t)) ^ t;
            return ((t ^ (t >>> 14)) >>> 0) / 4294967296.0;
        }

        private static function imul32(a:int, b:int):int
        {
            var ah:int = (a >> 16) & 0xffff, al:int = a & 0xffff;
            var bh:int = (b >> 16) & 0xffff, bl:int = b & 0xffff;
            return (al * bl + (((ah * bl + al * bh) << 16) >>> 0)) | 0;
        }

        private function buildPolys(bb:Object, shells:Array):Array
        {
            if (bb["_b41Polys"] != null) return bb["_b41Polys"] as Array;
            var out:Array = [];
            for (var s:int = 0; s < shells.length; s++) {
                var rings:Array = shells[s] as Array;
                if (rings == null || rings.length == 0) continue;
                var outer:Array = CityBuilder.ccw(rings[0] as Array, true);
                if (outer.length < 6) continue;
                var holes:Array = [];
                for (var h:int = 1; h < rings.length; h++) {
                    var hr:Array = rings[h] as Array;
                    if (hr != null && hr.length >= 6) holes.push(hr);
                }
                out.push({ outer: outer, holes: holes });
            }
            bb["_b41Polys"] = out;
            return out;
        }

        private function buildEdges(polys:Array):Array
        {
            var edges:Array = [];
            for (var p:int = 0; p < polys.length; p++) {
                var ring:Array = (polys[p] as Object)["outer"] as Array;
                var n:int = ring.length / 2;
                for (var i:int = 0; i < n; i++) {
                    var j:int = (i + 1) % n;
                    var ax:Number = Number(ring[i * 2]), az:Number = Number(ring[i * 2 + 1]);
                    var bx:Number = Number(ring[j * 2]), bz:Number = Number(ring[j * 2 + 1]);
                    var dx:Number = bx - ax, dz:Number = bz - az;
                    var len:Number = Math.sqrt(dx * dx + dz * dz);
                    if (len < 4.0) continue;
                    edges.push({ x: (ax + bx) * 0.5, z: (az + bz) * 0.5, nx: dz / len, nz: -dx / len,
                        length: len, polyIdx: p });
                }
            }
            for (var a:int = 1; a < edges.length; a++) {
                var keyE:Object = edges[a];
                var kl:Number = Number(keyE["length"]);
                var b:int = a - 1;
                while (b >= 0 && Number((edges[b] as Object)["length"]) < kl) {
                    edges[b + 1] = edges[b];
                    b--;
                }
                edges[b + 1] = keyE;
            }
            return edges;
        }

        private static function largestPolyIndex(polys:Array):int
        {
            var best:int = 0, bestA:Number = -1;
            for (var i:int = 0; i < polys.length; i++) {
                var a:Number = polyArea(polys[i]);
                if (a > bestA) { bestA = a; best = i; }
            }
            return best;
        }

        private static function ringRawArea(r:Array):Number
        {
            var s:Number = 0;
            var n:int = r.length / 2;
            for (var i:int = 0; i < n; i++) {
                var j:int = (i + 1) % n;
                s += Number(r[i * 2]) * Number(r[j * 2 + 1]) - Number(r[j * 2]) * Number(r[i * 2 + 1]);
            }
            return Math.abs(s);
        }

        private static function polyArea(poly:Object):Number
        {
            var outer:Array = poly["outer"] as Array;
            var holes:Array = poly["holes"] as Array;
            var s:Number = ringRawArea(outer);
            for (var i:int = 0; i < holes.length; i++) s -= ringRawArea(holes[i] as Array);
            return Math.max(s, 0);
        }

        public static function polygonContains(poly:Object, x:Number, z:Number):Boolean
        {
            var inside:Boolean = false;
            var outer:Array = poly["outer"] as Array;
            var holes:Array = poly["holes"] as Array;
            for (var r:int = -1; r < holes.length; r++) {
                var ring:Array = r < 0 ? outer : (holes[r] as Array);
                var n:int = ring.length / 2;
                for (var i:int = 0; i < n; i++) {
                    var j:int = i == 0 ? n - 1 : i - 1;
                    var ax:Number = Number(ring[i * 2]), az:Number = Number(ring[i * 2 + 1]);
                    var bx:Number = Number(ring[j * 2]), bz:Number = Number(ring[j * 2 + 1]);
                    if ((az > z) != (bz > z) && x < ax + (bx - ax) * (z - az) / (bz - az)) inside = !inside;
                }
            }
            return inside;
        }

        public static function polygonBoxOverlaps(poly:Object, x:Number, z:Number, hx:Number, hz:Number, cs:Number, sn:Number):Boolean
        {
            if (polygonContains(poly, x, z)) return true;
            var outer:Array = poly["outer"] as Array;
            var holes:Array = poly["holes"] as Array;
            for (var r:int = -1; r < holes.length; r++) {
                var ring:Array = r < 0 ? outer : (holes[r] as Array);
                var n:int = ring.length / 2;
                for (var i:int = 0; i < n; i++) {
                    var j:int = i == 0 ? n - 1 : i - 1;
                    var ax:Number = (Number(ring[j * 2]) - x) * cs - (Number(ring[j * 2 + 1]) - z) * sn;
                    var az:Number = (Number(ring[j * 2]) - x) * sn + (Number(ring[j * 2 + 1]) - z) * cs;
                    var dx:Number = (Number(ring[i * 2]) - Number(ring[j * 2])) * cs - (Number(ring[i * 2 + 1]) - Number(ring[j * 2 + 1])) * sn;
                    var dz:Number = (Number(ring[i * 2]) - Number(ring[j * 2])) * sn + (Number(ring[i * 2 + 1]) - Number(ring[j * 2 + 1])) * cs;
                    var lo:Number = 0.0, hi:Number = 1.0;
                    if (Math.abs(dx) < 1e-10) {
                        if (Math.abs(ax) >= hx) continue;
                    } else {
                        var t0:Number = (-hx - ax) / dx, t1:Number = (hx - ax) / dx;
                        lo = Math.max(lo, Math.min(t0, t1));
                        hi = Math.min(hi, Math.max(t0, t1));
                    }
                    if (Math.abs(dz) < 1e-10) {
                        if (Math.abs(az) >= hz) continue;
                    } else {
                        var u0:Number = (-hz - az) / dz, u1:Number = (hz - az) / dz;
                        lo = Math.max(lo, Math.min(u0, u1));
                        hi = Math.min(hi, Math.max(u0, u1));
                    }
                    if (hi - lo > 1e-10) return true;
                }
            }
            return false;
        }

        private static function boxCornersFlat(x:Number, z:Number, w:Number, d:Number, cs:Number, sn:Number):Array
        {
            var uvs:Array = [-w * 0.5, -d * 0.5, w * 0.5, -d * 0.5, w * 0.5, d * 0.5, -w * 0.5, d * 0.5];
            var out:Array = [];
            for (var i:int = 0; i < 4; i++) {
                var u:Number = Number(uvs[i * 2]), v:Number = Number(uvs[i * 2 + 1]);
                out.push(x + u * cs + v * sn, z - u * sn + v * cs);
            }
            return out;
        }

        public static function containsBox(poly:Object, x:Number, z:Number, w:Number, d:Number, cs:Number, sn:Number):Boolean
        {
            var corners:Array = boxCornersFlat(x, z, w, d, cs, sn);
            for (var k:int = 0; k < 4; k++) {
                if (!polygonContains(poly, Number(corners[k * 2]), Number(corners[k * 2 + 1]))) return false;
            }
            var outer:Array = poly["outer"] as Array;
            var holes:Array = poly["holes"] as Array;
            var hx:Number = w * 0.5, hz:Number = d * 0.5;
            for (var r:int = -1; r < holes.length; r++) {
                var ring:Array = r < 0 ? outer : (holes[r] as Array);
                var n:int = ring.length / 2;
                for (var i:int = 0; i < n; i++) {
                    var j:int = (i + 1) % n;
                    var ax:Number = (Number(ring[i * 2]) - x) * cs - (Number(ring[i * 2 + 1]) - z) * sn;
                    var az:Number = (Number(ring[i * 2]) - x) * sn + (Number(ring[i * 2 + 1]) - z) * cs;
                    var bx:Number = (Number(ring[j * 2]) - x) * cs - (Number(ring[j * 2 + 1]) - z) * sn;
                    var bz:Number = (Number(ring[j * 2]) - x) * sn + (Number(ring[j * 2 + 1]) - z) * cs;
                    if (Math.abs(ax) < hx && Math.abs(az) < hz) return false;
                    for (var uPass:int = 0; uPass < 2; uPass++) {
                        var u:Number = uPass == 0 ? -hx : hx;
                        var t:Number = (u - ax) / (bx - ax);
                        if (t >= 0.0 && t <= 1.0 && Math.abs(az + (bz - az) * t) < hz) return false;
                    }
                    for (var vPass:int = 0; vPass < 2; vPass++) {
                        var v:Number = vPass == 0 ? -hz : hz;
                        var tv:Number = (v - az) / (bz - az);
                        if (tv >= 0.0 && tv <= 1.0 && Math.abs(ax + (bx - ax) * tv) < hx) return false;
                    }
                }
            }
            return true;
        }

        private function addReserve(r:Object):void
        {
            var rid:int = _nextReserveId++;
            _reserves.push(r);
            var ix0:int = Math.floor(Number(r["x0"]) / 128.0), ix1:int = Math.floor(Number(r["x1"]) / 128.0);
            var iz0:int = Math.floor(Number(r["z0"]) / 128.0), iz1:int = Math.floor(Number(r["z1"]) / 128.0);
            for (var ix:int = ix0; ix <= ix1; ix++) {
                for (var iz:int = iz0; iz <= iz1; iz++) {
                    var key:String = ix + "," + iz;
                    var cell:Array = _cells[key] as Array;
                    if (cell == null) { cell = []; _cells[key] = cell; }
                    cell.push(rid);
                }
            }
        }

        private function nearbyReserves(bMinX:Number, bMaxX:Number, bMinZ:Number, bMaxZ:Number,
                                        padding:Number):Array
        {
            var minX:Number = bMinX - padding, maxX:Number = bMaxX + padding;
            var minZ:Number = bMinZ - padding, maxZ:Number = bMaxZ + padding;
            var found:Dictionary = new Dictionary();
            var out:Array = [];
            var ix0:int = Math.floor(minX / 128.0), ix1:int = Math.floor(maxX / 128.0);
            var iz0:int = Math.floor(minZ / 128.0), iz1:int = Math.floor(maxZ / 128.0);
            for (var ix:int = ix0; ix <= ix1; ix++) {
                for (var iz:int = iz0; iz <= iz1; iz++) {
                    var cell:Array = _cells[ix + "," + iz] as Array;
                    if (cell == null) continue;
                    for (var ci:int = 0; ci < cell.length; ci++) {
                        var rid:int = int(cell[ci]);
                        var r:Object = _reserves[rid - 1];
                        if (r == null || found[rid]) continue;
                        if (Number(r["x0"]) < maxX && Number(r["x1"]) > minX
                            && Number(r["z0"]) < maxZ && Number(r["z1"]) > minZ) {
                            found[rid] = true;
                            out.push(r);
                        }
                    }
                }
            }
            return out;
        }

        private function blocked(x:Number, z:Number, w:Number, d:Number, cs:Number, sn:Number,
                                 roof:Boolean, selfIdx:int, neighbours:Array, roofTopRef:Number):Boolean
        {
            var hx:Number = (w * Math.abs(cs) + d * Math.abs(sn)) * 0.5 + 0.01;
            var hz:Number = (w * Math.abs(sn) + d * Math.abs(cs)) * 0.5 + 0.01;
            for (var i:int = 0; i < neighbours.length; i++) {
                var r:Object = neighbours[i];
                if (Number(r["x0"]) < x + hx && Number(r["x1"]) > x - hx
                    && Number(r["z0"]) < z + hz && Number(r["z1"]) > z - hz) {
                    if (roof && !(int(r["ownerIdx"]) != selfIdx && Number(r["h"]) > roofTopRef - 0.1)) continue;
                    var polys:Array = rPolys(r);
                    for (var pi:int = 0; pi < polys.length; pi++) {
                        if (polygonBoxOverlaps(polys[pi], x, z, w * 0.5, d * 0.5, cs, sn)) return true;
                    }
                }
            }
            return false;
        }

        private function rPolys(r:Object):Array
        {
            var inlineP:Object = r["poly"] as Object;
            if (inlineP != null) return [inlineP];
            var owner:int = int(r["ownerIdx"]);
            var cached:Array = _polyCacheByOwner[owner] as Array;
            if (cached != null) return cached;
            var bb:Object = _allBuildings[owner];
            cached = buildPolys(bb, bb["s"] as Array);
            _polyCacheByOwner[owner] = cached;
            return cached;
        }

        private function findRoofSpot(polygon:Object, edge:Object, cx:Number, cz:Number, roofTopRef:Number,
                                      w:Number, d:Number, occupied:Array, neighbours:Array, selfIdx:int):Object
        {
            var cs:Number = -Number(edge["nz"]), sn:Number = -Number(edge["nx"]);
            var ry:Number = Math.atan2(sn, cs);
            var ring:Array = polygon["outer"] as Array;
            var n:int = ring.length / 2;
            var minU:Number = Number.MAX_VALUE, maxU:Number = -Number.MAX_VALUE;
            var minV:Number = Number.MAX_VALUE, maxV:Number = -Number.MAX_VALUE;
            for (var i:int = 0; i < n; i++) {
                var px:Number = Number(ring[i * 2]), pz:Number = Number(ring[i * 2 + 1]);
                var u:Number = (px - cx) * cs - (pz - cz) * sn;
                var v:Number = (px - cx) * sn + (pz - cz) * cs;
                if (u < minU) minU = u;
                if (u > maxU) maxU = u;
                if (v < minV) minV = v;
                if (v > maxV) maxV = v;
            }
            if (maxU - minU < w + 1.0 || maxV - minV < d + 1.0) return null;
            for (var attempt:int = 0; attempt < 8; attempt++) {
                var ru:Number = minU + w * 0.5 + 0.5 + nextRand() * (maxU - minU - w - 1.0);
                var rv:Number = minV + d * 0.5 + 0.5 + nextRand() * (maxV - minV - d - 1.0);
                var x:Number = cx + ru * cs + rv * sn;
                var z:Number = cz - ru * sn + rv * cs;
                if (!containsBox(polygon, x, z, w + 0.6, d + 0.6, cs, sn)) continue;
                if (blocked(x, z, w, d, cs, sn, true, selfIdx, neighbours, roofTopRef)) continue;
                var hitOcc:Boolean = false;
                for (var oi:int = 0; oi < occupied.length; oi++) {
                    if (polygonBoxOverlaps(occupied[oi], x, z, w * 0.5 + 0.3, d * 0.5 + 0.3, cs, sn)) {
                        hitOcc = true;
                        break;
                    }
                }
                if (hitOcc) continue;
                occupied.push({ outer: boxCornersFlat(x, z, w, d, cs, sn), holes: [] });
                return { x: x, z: z, ry: ry };
            }
            return null;
        }

        // ---- instancing & geometry -----------------------------------------

        private static function addInstanced(root:Group, unit:CityGeo, material:Material, name:String,
                                             xf:Vector.<Number>, sz:Vector.<Number>):int
        {
            var nInst:int = sz.length >> 2;
            if (nInst == 0) return 0;
            var chunks:Vector.<BufferGeometry> = unit.takeGeometries();
            var geo:BufferGeometry = chunks[0];
            var xa:BufferAttribute = new BufferAttribute(xf, 4);
            xa.divisor = 1;
            geo.setAttribute("iXform", xa);
            var sa:BufferAttribute = new BufferAttribute(sz, 4);
            sa.divisor = 1;
            geo.setAttribute("iSize", sa);
            var col:Vector.<Number> = new Vector.<Number>(nInst * 4, false);
            for (var i:int = 0; i < col.length; i++) col[i] = 1.0;
            var ca:BufferAttribute = new BufferAttribute(col, 4);
            ca.divisor = 1;
            geo.setAttribute("iColor", ca);
            var mesh:Mesh = new Mesh(geo, material);
            mesh.name = name;
            mesh.castShadow = true;
            mesh.receiveShadow = true;
            mesh.frustumCulled = false;
            root.add(mesh);
            return 1;
        }

        private static function _inst(xf:Vector.<Number>, sz:Vector.<Number>,
                                      x:Number, y:Number, z:Number, yaw:Number,
                                      w:Number, h:Number, d:Number):void
        {
            xf.push(x, y, z, yaw);
            sz.push(w, h, d, 0.0);
        }

        private static function unitBoxGeo():CityGeo
        {
            var g:CityGeo = new CityGeo(64);
            g.addBox(0, 0, 0, 1, 1, 1, 0);
            return g;
        }

        // Tapered closed cylinder part with continuous circumference UV
        // (u = i/sides .. (i+1)/sides, v = 0 at bottom .. 1 at top). Outward
        // winding verified by cross product against midpoint outward normal.
        private static function addTaperedPart(g:CityGeo, cx:Number, cz:Number, y0:Number, y1:Number,
                                              rBot:Number, rTop:Number, sides:int):void
        {
            var h:Number = y1 - y0;
            var slope:Number = (rBot - rTop) / h;
            var nl:Number = Math.sqrt(1.0 + slope * slope);
            for (var i:int = 0; i < sides; i++) {
                var a0:Number = i * Math.PI * 2.0 / sides;
                var a1:Number = (i + 1) * Math.PI * 2.0 / sides;
                var u0:Number = i / sides, u1:Number = (i + 1) / sides;
                var c0:Number = Math.cos(a0), s0:Number = Math.sin(a0);
                var c1:Number = Math.cos(a1), s1:Number = Math.sin(a1);
                var p0:Vector.<Number> = vec3v(cx + c0 * rBot, y0, cz + s0 * rBot);
                var p1:Vector.<Number> = vec3v(cx + c0 * rTop, y1, cz + s0 * rTop);
                var p2:Vector.<Number> = vec3v(cx + c1 * rTop, y1, cz + s1 * rTop);
                var p3:Vector.<Number> = vec3v(cx + c1 * rBot, y0, cz + s1 * rBot);
                var ux:Number = p1[0] - p0[0], uy:Number = p1[1] - p0[1], uz:Number = p1[2] - p0[2];
                var vx:Number = p2[0] - p0[0], vy:Number = p2[1] - p0[1], vz:Number = p2[2] - p0[2];
                var crx:Number = uy * vz - uz * vy, cry:Number = uz * vx - ux * vz, crz:Number = ux * vy - uy * vx;
                var mx:Number = Math.cos((a0 + a1) * 0.5), mz:Number = Math.sin((a0 + a1) * 0.5);
                var nx:Number = mx / nl, ny:Number = slope / nl, nz:Number = mz / nl;
                if (crx * nx + cry * ny + crz * nz >= 0.0) {
                    g.addQuadUV(p0, p1, p2, p3, nx, ny, nz, u0, 0.0, u0, 1.0, u1, 1.0, u1, 0.0);
                } else {
                    g.addQuadUV(p0, p3, p2, p1, nx, ny, nz, u0, 0.0, u1, 0.0, u1, 1.0, u0, 1.0);
                }
            }
            for (var t:int = 0; t < sides; t++) {
                var ta0:Number = t * Math.PI * 2.0 / sides;
                var ta1:Number = (t + 1) * Math.PI * 2.0 / sides;
                if (rTop > 0.001) {
                    g.addTri(cx, y1, cz,
                             cx + Math.cos(ta1) * rTop, y1, cz + Math.sin(ta1) * rTop,
                             cx + Math.cos(ta0) * rTop, y1, cz + Math.sin(ta0) * rTop);
                }
                if (rBot > 0.001) {
                    g.addTri(cx, y0, cz,
                             cx + Math.cos(ta0) * rBot, y0, cz + Math.sin(ta0) * rBot,
                             cx + Math.cos(ta1) * rBot, y0, cz + Math.sin(ta1) * rBot);
                }
            }
        }

        private static function vec3v(x:Number, y:Number, z:Number):Vector.<Number>
        {
            var v:Vector.<Number> = new Vector.<Number>(3, false);
            v[0] = x; v[1] = y; v[2] = z;
            return v;
        }

        public static function buildTrestleGeo():CityGeo
        {
            var g:CityGeo = new CityGeo(8192);
            for (var sx:int = -1; sx <= 1; sx += 2) {
                for (var sz:int = -1; sz <= 1; sz += 2) {
                    var lx:Number = sx * 1.05, lz:Number = sz * 1.05;
                    var thZ:Number = lx > 0 ? 0.08 : -0.08;
                    var thX:Number = lz > 0 ? -0.08 : 0.08;
                    var bot:Array = rotZThenX(lx, lz, -1.375, thZ, thX);
                    var top:Array = rotZThenX(lx, lz, 1.375, thZ, thX);
                    g.addBeam(Number(bot[0]), Number(bot[1]), Number(bot[2]),
                              Number(top[0]), Number(top[1]), Number(top[2]), 0.24, 0.24);
                }
            }
            addTaperedPart(g, 0, 0, 1.22 - 0.11, 1.22 + 0.11, 1.88, 1.88, 12);
            g.addBox(0, 0.2, -1.02, 2.15, 0.14, 0.14, 0);
            g.addBox(0, 0.2, 1.02, 2.15, 0.14, 0.14, 0);
            g.addBox(-1.02, -0.45, 0, 0.14, 0.14, 2.15, 0);
            g.addBox(1.02, -0.45, 0, 0.14, 0.14, 2.15, 0);
            addTaperedPart(g, 0, 0, -1.3, 1.3, 0.24, 0.24, 8);
            return g;
        }

        private static function rotZThenX(lx:Number, lz:Number, py:Number, thZ:Number, thX:Number):Array
        {
            var x1:Number = -Math.sin(thZ) * py;
            var y1:Number = Math.cos(thZ) * py;
            var y2:Number = Math.cos(thX) * y1;
            var z2:Number = Math.sin(thX) * y1;
            return [lx + x1, y2, lz + z2];
        }

        public static function buildBarrelGeo():CityGeo
        {
            var g:CityGeo = new CityGeo(2048);
            addTaperedPart(g, 0, 0, -1.8, 1.8, 1.75, 1.65, 12);
            return g;
        }

        public static function buildCapGeo():CityGeo
        {
            var g:CityGeo = new CityGeo(1024);
            addTaperedPart(g, 0, 0, -0.75, 0.75, 1.9, 0.0, 12);
            return g;
        }
    }
}
