// ShCityBuilder.as -- turns ShData (OSM SHC1 fixture) into native-channel meshes.
//
// Layout budget and draw discipline:
//   * Materials are SHARED across the whole city (5 facade buckets + roof + land +
//     river water + park + asphalt + foliage = ~11 lit materials, not one per mesh).
//     CityNative.mirror dedups on the source material so 49k buildings produce
//     11 native HLSL programs, not thousands.
//   * Geometry is welded into CityGeo (auto-chunked at 60k verts for 16-bit index
//     buffers) inside 1200 m spatial cells. Each frame updateCulling() toggles cell
//     Group visibility by distance and horizontal view cone so draw calls per pass
//     stay well below the D3D12 2048-draw constant budget.
//   * Heights & land cover come from ShData:
//       water surface y = 0.0 (exact mirror plane of CityReflection),
//       land surface   y = 0.04, road ribbon y = 0.068 (bridges: ys + 0.045),
//       parks          y = 0.085, building walls 0..h, roofs at h.
package shcity
{
    import asaot.three.core.BufferGeometry;
    import asaot.three.materials.Material;
    import asaot.three.materials.MeshStandardMaterial;
    import asaot.three.objects.Group;
    import asaot.three.objects.Mesh;
    import asaot.three.textures.Texture;

    public class ShCityBuilder
    {
        public static const CELL:Number = 1800.0;
        public static const Y_WATER:Number = 0.0;
        public static const Y_LAND:Number = 0.04;
        public static const Y_ROAD:Number = 0.068;
        public static const Y_PARK:Number = 0.085;

        public var root:Group = new Group();
        public var materials:Vector.<MeshStandardMaterial> = new Vector.<MeshStandardMaterial>();
        public var facadeMats:Vector.<MeshStandardMaterial> = new Vector.<MeshStandardMaterial>();
        public var drawMeshes:int = 0;

        private var _geoByKey:Object = {};
        private var _parkGlobal:CityGeo = new CityGeo(60000);
        private var _treeByKey:Object = {};
        private var _roadGlobal:CityGeo = new CityGeo(60000);
        private var _roofGlobal:CityGeo = new CityGeo(60000);
        private var _cellMaxHMap:Object = {};

        private var _cellGroups:Vector.<Group> = new Vector.<Group>();
        private var _cellTrees:Vector.<Group> = new Vector.<Group>();
        private var _cellCX:Vector.<Number> = new Vector.<Number>();
        private var _cellCZ:Vector.<Number> = new Vector.<Number>();
        private var _cellMaxH:Vector.<Number> = new Vector.<Number>();

        private var _landMat:MeshStandardMaterial;
        private var _waterMat:MeshStandardMaterial;
        private var _parkMat:MeshStandardMaterial;
        private var _asphaltMat:MeshStandardMaterial;
        private var _roofMat:MeshStandardMaterial;
        private var _leafMat:MeshStandardMaterial;

        public function ShCityBuilder()
        {
            root.name = "shanghai-city";
        }

        public function build(d:ShData):Group
        {
            initMaterials();
            buildGroundAndWater(d);
            buildBuildings(d);
            buildRoofs(d);
            buildRoads(d);
            buildTrees(d);
            flushCells(d);
            return root;
        }

        public function applyNightGlow(glow:Number, nightFactor:Number, lightShowK:Number = 0):void
        {
            var kBase:Number = nightFactor * glow * 1.55;
            for (var i:int = 0; i < facadeMats.length; i++) {
                // Glass curtain walls (style >= 2) dim window interiors while LED show runs
                // so the flowing light-show ribbons read cleanly instead of noisy window confetti.
                var k:Number = (i >= 2) ? kBase * (1.0 - 0.82 * lightShowK) : kBase;
                facadeMats[i].emissiveIntensity = k;
            }
        }

        public function applyWetness(rain:Number):void
        {
            // Rain darkens and smooths asphalt and land slightly.
            _asphaltMat.roughness = 0.58 - rain * 0.32;
            _landMat.roughness = 0.92 - rain * 0.18;
        }

        private function initMaterials():void
        {
            var names:Array = ["stone-city", "brick-city", "glass-city-teal", "glass-city-bronze", "glass-city-silver"];
            var rough:Array = [0.82, 0.85, 0.22, 0.26, 0.18];
            for (var s:int = 0; s < 5; s++) {
                var m:MeshStandardMaterial = new MeshStandardMaterial();
                m.name = names[s];
                m.color.setHex(0xffffff);
                m.map = CityTextures.facade(s, false);
                m.emissiveMap = CityTextures.facade(s, true);
                m.emissive.setHex(0xffffff);
                m.emissiveIntensity = 0.0;
                m.roughness = rough[s];
                m.metalness = 0.0;
                m.fog = true;
                facadeMats.push(m);
                materials.push(m);
            }

            _roofMat = new MeshStandardMaterial();
            _roofMat.name = "roof-city";
            _roofMat.color.setHex(0xffffff);
            _roofMat.map = CityTextures.roof();
            _roofMat.roughness = 0.92;
            materials.push(_roofMat);

            _landMat = new MeshStandardMaterial();
            _landMat.name = "land-ground";
            _landMat.color.setHex(0x4a4f55);
            _landMat.roughness = 0.92;
            materials.push(_landMat);

            _waterMat = new MeshStandardMaterial();
            _waterMat.name = "river-water";
            _waterMat.color.setHex(0x1b3a44);
            _waterMat.roughness = 0.12;
            _waterMat.metalness = 0.0;
            materials.push(_waterMat);

            _parkMat = new MeshStandardMaterial();
            _parkMat.name = "park-ground";
            var ptex:Texture = CityTextures.park();
            ptex.wrapS = Texture.RepeatWrapping;
            ptex.wrapT = Texture.RepeatWrapping;
            _parkMat.map = ptex;
            _parkMat.color.setHex(0xffffff);
            _parkMat.roughness = 0.95;
            materials.push(_parkMat);

            _asphaltMat = new MeshStandardMaterial();
            _asphaltMat.name = "asphalt";
            _asphaltMat.map = CityTextures.asphalt();
            _asphaltMat.color.setHex(0xd8dce0);
            _asphaltMat.roughness = 0.58;
            materials.push(_asphaltMat);

            _leafMat = new MeshStandardMaterial();
            _leafMat.name = "tree-leaves";
            _leafMat.map = CityTextures.leaves(0);
            _leafMat.color.setHex(0xffffff);
            _leafMat.roughness = 0.9;
            _leafMat.alphaTest = 0.45;
            _leafMat.side = MeshStandardMaterial.DoubleSide;
            materials.push(_leafMat);
        }

        // Upward quad with four explicit 3D corners and UVs.
        private function quadUV(geo:CityGeo, ax:Number, ay:Number, az:Number, u0:Number, v0:Number,
                                bx:Number, by:Number, bz:Number, u1:Number, v1:Number,
                                cx:Number, cy:Number, cz:Number, u2:Number, v2:Number,
                                dx:Number, dy:Number, dz:Number, u3:Number, v3:Number):void
        {
            // Compute normal of (B-A) x (C-A) and choose winding so normal.y > 0.
            var ux:Number = bx - ax, uy:Number = by - ay, uz:Number = bz - az;
            var vx:Number = cx - ax, vy:Number = cy - ay, vz:Number = cz - az;
            var nx:Number = uy * vz - uz * vy;
            var ny:Number = uz * vx - ux * vz;
            var nz:Number = ux * vy - uy * vx;
            var len:Number = Math.sqrt(nx * nx + ny * ny + nz * nz);
            if (len < 1e-6) return;
            nx /= len; ny /= len; nz /= len;
            if (ny < 0) {
                nx = -nx; ny = -ny; nz = -nz;
                geo.addTriXYZUV(ax, ay, az, u0, v0, cx, cy, cz, u2, v2, bx, by, bz, u1, v1, nx, ny, nz);
                geo.addTriXYZUV(ax, ay, az, u0, v0, dx, dy, dz, u3, v3, cx, cy, cz, u2, v2, nx, ny, nz);
            } else {
                geo.addTriXYZUV(ax, ay, az, u0, v0, bx, by, bz, u1, v1, cx, cy, cz, u2, v2, nx, ny, nz);
                geo.addTriXYZUV(ax, ay, az, u0, v0, cx, cy, cz, u2, v2, dx, dy, dz, u3, v3, nx, ny, nz);
            }
        }

        private function emitChunks(parent:Group, geo:CityGeo, mat:Material, name:String,
                                    castShadow:Boolean, receiveShadow:Boolean):void
        {
            if (geo == null || geo.isEmpty) return;
            var chunks:Vector.<BufferGeometry> = geo.takeGeometries();
            for (var i:int = 0; i < chunks.length; i++) {
                var mesh:Mesh = new Mesh(chunks[i], mat);
                mesh.name = name + "#" + i;
                mesh.castShadow = castShadow;
                mesh.receiveShadow = receiveShadow;
                mesh.frustumCulled = false;
                parent.add(mesh);
                drawMeshes++;
            }
        }

        private function buildGroundAndWater(d:ShData):void
        {
            var land:CityGeo = new CityGeo(60000);
            var i:int, q:int;
            var nl:int = d.landQ.length / 8;
            for (i = 0; i < nl; i++) {
                q = i * 8;
                land.addFlatTriUV(d.landQ[q], d.landQ[q + 1], 0, 0, d.landQ[q + 2], d.landQ[q + 3], 1, 0,
                                  d.landQ[q + 4], d.landQ[q + 5], 1, 1, Y_LAND);
                land.addFlatTriUV(d.landQ[q], d.landQ[q + 1], 0, 0, d.landQ[q + 4], d.landQ[q + 5], 1, 1,
                                  d.landQ[q + 6], d.landQ[q + 7], 0, 1, Y_LAND);
            }
            emitChunks(root, land, _landMat, "land", false, true);

            var water:CityGeo = new CityGeo(60000);
            var nw:int = d.waterQ.length / 8;
            for (i = 0; i < nw; i++) {
                q = i * 8;
                water.addFlatTriUV(d.waterQ[q], d.waterQ[q + 1], 0, 0, d.waterQ[q + 2], d.waterQ[q + 3], 1, 0,
                                   d.waterQ[q + 4], d.waterQ[q + 5], 1, 1, Y_WATER);
                water.addFlatTriUV(d.waterQ[q], d.waterQ[q + 1], 0, 0, d.waterQ[q + 4], d.waterQ[q + 5], 1, 1,
                                   d.waterQ[q + 6], d.waterQ[q + 7], 0, 1, Y_WATER);
            }
            emitChunks(root, water, _waterMat, "river", false, false);

            // Parks grouped by cell so distant borough parks do not draw.
            var np:int = d.parkT.length / 6;
            for (i = 0; i < np; i++) {
                var p:int = i * 6;
                var cx:Number = (d.parkT[p] + d.parkT[p + 2] + d.parkT[p + 4]) * 0.333333;
                var cz:Number = (d.parkT[p + 1] + d.parkT[p + 3] + d.parkT[p + 5]) * 0.333333;
                _parkGlobal.addFlatTriUV(d.parkT[p], d.parkT[p + 1], d.parkT[p] * 0.05, d.parkT[p + 1] * 0.05,
                               d.parkT[p + 2], d.parkT[p + 3], d.parkT[p + 2] * 0.05, d.parkT[p + 3] * 0.05,
                               d.parkT[p + 4], d.parkT[p + 5], d.parkT[p + 4] * 0.05, d.parkT[p + 5] * 0.05, Y_PARK);
            }
        }



        private function keyOf(x:Number, z:Number):String
        {
            return int(Math.floor(x / CELL)) + "_" + int(Math.floor(z / CELL));
        }

        private function bucketGeo(bucket:Object, key:String):CityGeo
        {
            var g:CityGeo = bucket[key] as CityGeo;
            if (g == null) {
                g = new CityGeo(60000);
                bucket[key] = g;
            }
            return g;
        }

        private function buildBuildings(d:ShData):void
        {
            for (var i:int = 0; i < d.nB; i++) {
                var h:Number = d.bH[i];
                var st:int = d.bStyle[i];
                if (st < 0 || st > 4) st = 0;
                var cx:Number = d.bCX[i], cz:Number = d.bCZ[i];
                var key:String = keyOf(cx, cz);
                if (_cellMaxHMap[key] == null || h > _cellMaxHMap[key]) _cellMaxHMap[key] = h;
                var geo:CityGeo = bucketGeo(_geoByKey, key + "|" + st);
                var n:int = d.bN[i];
                var s0:int = d.bStart[i] * 2;
                var pU:Number = CityTextures.facadePeriodU(st);
                var pV:Number = CityTextures.facadePeriodV(st);
                var uAcc:Number = 0;
                for (var j:int = 0; j < n; j++) {
                    var a:int = s0 + j * 2;
                    var b:int = s0 + ((j + 1) % n) * 2;
                    var ax:Number = d.bXZ[a], az:Number = d.bXZ[a + 1];
                    var bx:Number = d.bXZ[b], bz:Number = d.bXZ[b + 1];
                    var len:Number = Math.sqrt((bx - ax) * (bx - ax) + (bz - az) * (bz - az));
                    if (len > 0.15) {
                        geo.addWall(ax, az, bx, bz, 0, h, uAcc / pU, len / pU, pV, 0);
                    }
                    uAcc += len;
                }
            }
        }

        private function buildRoofs(d:ShData):void
        {
            var invU:Number = CityTextures.ROOF_UV;
            for (var st:int = 0; st < 5; st++) {
                var arr:Vector.<Number> = d.roofT[st] as Vector.<Number>;
                if (arr == null) continue;
                var n:int = arr.length / 7;
                for (var i:int = 0; i < n; i++) {
                    var o:int = i * 7;
                    var ax:Number = arr[o], az:Number = arr[o + 1];
                    var bx:Number = arr[o + 2], bz:Number = arr[o + 3];
                    var cx:Number = arr[o + 4], cz:Number = arr[o + 5];
                    var y:Number = arr[o + 6];
                    _roofGlobal.addFlatTriUV(ax, az, ax * invU, az * invU, bx, bz, bx * invU, bz * invU,
                                             cx, cz, cx * invU, cz * invU, y);
                }
            }
        }

        private function buildRoads(d:ShData):void
        {
            for (var r:int = 0; r < d.nR; r++) {
                if ((d.rFlags[r] & 2) != 0) continue; // tunnel bores stay underground (occluded by land y=0.04)
                var cnt:int = d.rCnt[r];
                if (cnt < 2) continue;
                var s:int = d.rStart[r] * 3;
                var width:Number = d.rW[r];
                var hw:Number = width * 0.5;
                var arc:Number = 0;
                for (var i:int = 0; i < cnt - 1; i++) {
                    var i0:int = s + i * 3, i1:int = i0 + 3;
                    var x0:Number = d.rXYZ[i0], y0:Number = d.rXYZ[i0 + 1], z0:Number = d.rXYZ[i0 + 2];
                    var x1:Number = d.rXYZ[i1], y1:Number = d.rXYZ[i1 + 1], z1:Number = d.rXYZ[i1 + 2];
                    var dx:Number = x1 - x0, dz:Number = z1 - z0;
                    var hl:Number = Math.sqrt(dx * dx + dz * dz);
                    if (hl < 0.5) continue;
                    // Skip tunnel approach overlaps where buried below land
                    var segY0:Number = y0 + 0.045, segY1:Number = y1 + 0.045;
                    if (segY0 < Y_ROAD) segY0 = Y_ROAD;
                    if (segY1 < Y_ROAD) segY1 = Y_ROAD;
                    var rx:Number = -dz / hl, rz:Number = dx / hl;
                    var geo:CityGeo = _roadGlobal;
                    var vA:Number = arc / 14.0, vB:Number = (arc + hl) / 14.0;
                    quadUV(geo,
                           x0 - rx * hw, segY0, z0 - rz * hw, 0, vA,
                           x0 + rx * hw, segY0, z0 + rz * hw, 1, vA,
                           x1 + rx * hw, segY1, z1 + rz * hw, 1, vB,
                           x1 - rx * hw, segY1, z1 - rz * hw, 0, vB);
                    arc += hl;
                }
            }
        }

        private function buildTrees(d:ShData):void
        {
            for (var i:int = 0; i < d.nTrees; i++) {
                var x:Number = d.treeX[i], z:Number = d.treeZ[i];
                var key:String = keyOf(x, z);
                var g:CityGeo = bucketGeo(_treeByKey, key);
                // Two intersecting vertical canopy billboards per plane tree (w 6.8 m, y 1.8..9.6)
                var h1:Number = 2.0, h2:Number = 9.8;
                var w:Number = 3.4;
                g.addTriXYZUV(x - w, h1, z - w, 0, 1, x + w, h1, z + w, 1, 1, x + w, h2, z + w, 1, 0, 0, 1, 0);
                g.addTriXYZUV(x - w, h1, z - w, 0, 1, x + w, h2, z + w, 1, 0, x - w, h2, z - w, 0, 0, 0, 1, 0);
                g.addTriXYZUV(x - w, h1, z + w, 0, 1, x + w, h1, z - w, 1, 1, x + w, h2, z - w, 1, 0, 0, 1, 0);
                g.addTriXYZUV(x - w, h1, z + w, 0, 1, x + w, h2, z - w, 1, 0, x - w, h2, z + w, 0, 0, 0, 1, 0);
            }
        }

        private function flushCells(d:ShData):void
        {
            // Global low-poly ground cover: land, water, parks, road ribbons and roofs are a
            // handful of 60k-vert meshes each, never per-cell fragments.
            emitChunks(root, _parkGlobal, _parkMat, "park", false, true);
            emitChunks(root, _roadGlobal, _asphaltMat, "road", false, true);
            emitChunks(root, _roofGlobal, _roofMat, "roof", false, true);

            var cellOnly:Object = {};
            var key:String, cellKey:String;
            for (key in _geoByKey) {
                var bar:int = key.indexOf("|");
                if (bar > 0) cellOnly[key.substring(0, bar)] = true;
            }
            var orderedKeys:Array = [];
            for (cellKey in cellOnly) orderedKeys.push(cellKey);
            orderedKeys.sort();

            var parts:Array;
            for (var i:int = 0; i < orderedKeys.length; i++) {
                cellKey = orderedKeys[i] as String;
                parts = cellKey.split("_");
                var x0:Number = Number(parts[0]) * CELL, z0:Number = Number(parts[1]) * CELL;

                var g:Group = new Group();
                g.name = "cell-" + cellKey;
                root.add(g);

                for (var gi:int = 0; gi < 5; gi++) {
                    var bg:CityGeo = _geoByKey[cellKey + "|" + gi] as CityGeo;
                    if (bg != null) emitChunks(g, bg, facadeMats[gi], "bld-" + gi, true, true);
                }
                _cellCX.push(x0 + CELL * 0.5);
                _cellCZ.push(z0 + CELL * 0.5);
                _cellMaxH.push(_cellMaxHMap[cellKey] != null ? Number(_cellMaxHMap[cellKey]) : 20);
                _cellGroups.push(g);
            }

            // Tree groups are independent of building cell visibility (trees cull at 2.2 km).
            for (key in _treeByKey) {
                var tg:Group = new Group();
                tg.name = "trees-" + key;
                root.add(tg);
                emitChunks(tg, _treeByKey[key] as CityGeo, _leafMat, "trees", false, false);
                _treeCellKeys.push(key);
                _treeGroups.push(tg);
            }
        }

        private var _treeGroups:Vector.<Group> = new Vector.<Group>();
        private var _treeCellKeys:Array = [];

        // Per-frame culling: skyline keeps tall towers out to ~11 km, low-rise cells fade earlier,
        // street trees only within 2.2 km. Camera forward in horizontal (x, z).
        public function updateCulling(camX:Number, camZ:Number, fwdX:Number, fwdZ:Number):void
        {
            var fl:Number = Math.sqrt(fwdX * fwdX + fwdZ * fwdZ);
            if (fl > 1e-4) { fwdX /= fl; fwdZ /= fl; } else { fwdX = 0; fwdZ = -1; }
            for (var i:int = 0; i < _cellGroups.length; i++) {
                var dx:Number = _cellCX[i] - camX;
                var dz:Number = _cellCZ[i] - camZ;
                var dist:Number = Math.sqrt(dx * dx + dz * dz);
                var dotDist:Number = dx * fwdX + dz * fwdZ; // distance along forward axis (signed)
                var mh:Number = _cellMaxH[i];
                var maxDist:Number = mh > 160 ? 10500 : (mh > 80 ? 6800 : (mh > 45 ? 4800 : 3200));
                // Conservative horizontal cone: half-angle ~53 deg minus cell half-diagonal (1270 m)
                var inView:Boolean = dotDist > dist * 0.60 - CELL * 0.72;
                _cellGroups[i].visible = dist < maxDist && inView;
            }
            for (var t:int = 0; t < _treeGroups.length; t++) {
                var parts:Array = (_treeCellKeys[t] as String).split("_");
                var cx:Number = (Number(parts[0]) + 0.5) * CELL, cz:Number = (Number(parts[1]) + 0.5) * CELL;
                var tdx:Number = cx - camX, tdz:Number = cz - camZ;
                var tdist:Number = Math.sqrt(tdx * tdx + tdz * tdz);
                var tdot:Number = tdx * fwdX + tdz * fwdZ;
                _treeGroups[t].visible = tdist < 2300 && (tdot > -CELL * 0.6);
            }
        }

        // Deterministic local ground collision query: building height at (x, z) or 0 if none.
        // Uses a prebuilt coarse spatial grid created on demand.
        private var _bGrid:Object = null;
        public function groundBuildingHeight(d:ShData, x:Number, z:Number):Number
        {
            if (_bGrid == null) {
                _bGrid = {};
                for (var i:int = 0; i < d.nB; i++) {
                    var gx0:int = int(Math.floor((d.bCX[i] - 80) / 100)), gx1:int = int(Math.floor((d.bCX[i] + 80) / 100));
                    var gz0:int = int(Math.floor((d.bCZ[i] - 80) / 100)), gz1:int = int(Math.floor((d.bCZ[i] + 80) / 100));
                    for (var gx:int = gx0; gx <= gx1; gx++) {
                        for (var gz:int = gz0; gz <= gz1; gz++) {
                            var k:String = gx + "_" + gz;
                            if (_bGrid[k] == null) _bGrid[k] = [];
                            (_bGrid[k] as Array).push(i);
                        }
                    }
                }
            }
            var list:Array = _bGrid[int(Math.floor(x / 100)) + "_" + int(Math.floor(z / 100))] as Array;
            if (list == null) return 0;
            for (var j:int = 0; j < list.length; j++) {
                var idx:int = list[j];
                if (d.bCX[idx] - x > 90 || x - d.bCX[idx] > 90 || d.bCZ[idx] - z > 90 || z - d.bCZ[idx] > 90) continue;
                var n:int = d.bN[idx];
                var s:int = d.bStart[idx] * 2;
                var inside:Boolean = false;
                for (var a:int = 0, b:int = (n - 1) * 2; a < n * 2; b = a, a += 2) {
                    var xi:Number = d.bXZ[s + a], zi:Number = d.bXZ[s + a + 1];
                    var xj:Number = d.bXZ[s + b], zj:Number = d.bXZ[s + b + 1];
                    if (((zi > z) != (zj > z)) && (x < (xj - xi) * (z - zi) / (zj - zi) + xi)) inside = !inside;
                }
                if (inside) return d.bH[idx];
            }
            return 0;
        }
    }
}
