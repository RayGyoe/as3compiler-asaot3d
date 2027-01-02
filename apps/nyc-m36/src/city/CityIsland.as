// CityIsland -- batch 28: the whole-island layer outside the midtown window.
//
// assets/nyc/island.bin (tools/gen-nyc.cjs --full, magic NYI1, big-endian)
// carries the unclipped data: 37 352 buildings, 70 680 street trees, 530 subway
// entrances and the GEO geodata (shorelines, borough outlines, island rings,
// every park, Central Park outline / lawns / water, piers, 2 691 blocks,
// landmarks, bridges). This class turns that into a static scene layer that
// sits BENEATH the playable midtown window:
//
//   water plane (0x1b2e3a) at y = -0.18   -- the harbour, seen past the shore
//   land slabs   (flat asphalt) at -0.04  -- Manhattan, upper Manhattan, the
//                                            islands and the four boroughs
//   GEO blocks   at y = 0.13              -- sidewalks (CityBuilder owns 0.15)
//   GEO parks / Central Park              -- at y = 0.16 / 0.17 / 0.18
//   piers        at y = 0.02              -- pier decks in the rivers
//   outer buildings, 2 km cells           -- five facade styles + roof caps
//   outer trees, 1 km cells, merged static -- three leaf kinds
//   outer subway entrances                -- stair hole + green rail frame
//   outer road paint + street furniture   -- CityOuter (batch 31)
//
// The midtown window keeps CityBuilder's geometry and the asphalt ground plane
// is shrunk to that window (CityBuilder.buildGround), so land / water only ever
// show OUTSIDE it -- no clipping pass is needed and no island slab can cover a
// midtown street, because everything here lies at or below y = 0.13.
//
// Culling (the AS3 side of the reference scene-culling.js): every cell carries
// its world-space XZ box; each frame the box distance against the kind's budget
// (buildings 3.2 km, trees 700 m) and the 6 camera frustum planes (AABB, y
// 0..520) decide visibility. Island cells never cast into the sun shadow map.
package city
{
    import asaot.three.cameras.PerspectiveCamera;
    import asaot.three.core.BufferAttribute;
    import asaot.three.core.BufferGeometry;
    import asaot.three.core.Object3D;
    import asaot.three.geometries.PlaneGeometry;
    import asaot.three.loaders.FileLoader;
    import asaot.three.materials.Material;
    import asaot.three.materials.MeshStandardMaterial;
    import asaot.three.math.Matrix4;
    import asaot.three.objects.Group;
    import asaot.three.objects.Mesh;
    import asaot.three.textures.Texture;
    import flash.utils.ByteArray;
    import flash.utils.Endian;

    public class CityIsland
    {
        private static const STYLE_ROUGH:Array = [0.76, 0.76, 0.24, 0.26, 0.20];

        // Chunk sizes / cull budgets. The reference uses STATIC_CELL = 1000 m
        // with CULL_PER_METRE = 1100 (CULL_MAX 2000); 2 km cells keep the draw
        // count low on the native channel (five style meshes + one roof per cell)
        // while the whole island still sits inside the fog range.
        private static const BLD_CELL:Number = 2000.0;
        private static const TREE_CELL:Number = 1000.0;
        private static const BLD_LIMIT:Number = 3200.0;
        private static const TREE_LIMIT:Number = 700.0;
        // Island cells never cast into the sun shadow map: adding them as
        // shadow casters hung the D3D12 device (0x887a0006) on the first shadow
        // pass after the island loaded; the visible shadow map only covers the
        // midtown block around the player (50 casters), so the outer island
        // does not lose a visible shadow.
        private static const BLD_SHADOW:Number = 0.0;

        private static const ISLAND_KEYS:Array =
            ["roosevelt", "randalls", "governors", "liberty", "millRock", "ellis"];
        private static const BOROUGH_KEYS:Array =
            ["brooklyn", "queens", "bronx", "statenIsland", "newJersey"];

        public var root:Group;

        private var _data:Object;
        private var _geo:Object;
        private var _winX0:Number;
        private var _winZ0:Number;
        private var _winX1:Number;
        private var _winZ1:Number;

        private var _facadeMat:Array;
        private var _leafMat:Array;
        private var _recs:Array;
        private var _vp:Matrix4;
        private var _pl:Vector.<Number>;

        // Counters for the build log.
        private var _bldBuilt:int = 0;
        private var _bldCells:int = 0;
        private var _treeBuilt:int = 0;
        private var _treeMeshes:int = 0;
        private var _subBuilt:int = 0;
        private var _parkRings:int = 0;
        private var _bldMeshes:int = 0;

        public function CityIsland()
        {
        }

        public function load(url:String, onReady:Function, onError:Function):void
        {
            var loader:FileLoader = new FileLoader();
            loader.setResponseType("arraybuffer");
            var self:CityIsland = this;
            loader.load(url, function(data:Object):void
            {
                try
                {
                    self._adopt(data as ByteArray);
                }
                catch (err:Error)
                {
                    if (onError != null) onError(err);
                    return;
                }
                if (onReady != null) onReady(self);
            }, null, onError);
        }

        private var _land:Array;

        private function _rRing(ba:ByteArray):Array
        {
            var n:int = ba.readInt();
            var out:Array = new Array(n * 2);
            var i:int;
            for (i = 0; i < n * 2; i++) out[i] = ba.readFloat();
            return out;
        }

        // NYI1 binary (tools/gen-nyc.cjs --full): big-endian, parsed with one
        // straight pass over the ByteArray (readFloat is BE in this runtime, D41).
        private function _adopt(ba:ByteArray):void
        {
            if (ba == null) throw new Error("CityIsland: no data");
            ba.endian = Endian.BIG_ENDIAN;
            var magic:String = ba.readUTFBytes(4);
            if (magic != "NYI1") throw new Error("CityIsland: bad magic '" + magic + "'");
            _winX0 = ba.readFloat();
            _winZ0 = ba.readFloat();
            _winX1 = ba.readFloat();
            _winZ1 = ba.readFloat();

            var i:int;
            var nb:int = ba.readInt();
            var buildings:Array = new Array(nb);
            for (i = 0; i < nb; i++)
            {
                var h:Number = ba.readFloat();
                var y:int = ba.readInt();
                var ns:int = ba.readInt();
                var shells:Array = new Array(ns);
                var s:int;
                for (s = 0; s < ns; s++)
                {
                    var outer:Array = _rRing(ba);
                    var nh:int = ba.readInt();
                    var holes:Array = new Array(nh);
                    var q:int;
                    for (q = 0; q < nh; q++) holes[q] = _rRing(ba);
                    shells[s] = [outer, holes];
                }
                buildings[i] = { h: h, y: y, s: shells };
            }

            var nt:int = ba.readInt();
            var trees:Array = new Array(nt * 2);
            for (i = 0; i < nt * 2; i++) trees[i] = ba.readFloat();
            var nsub:int = ba.readInt();
            var subway:Array = new Array(nsub * 2);
            for (i = 0; i < nsub * 2; i++) subway[i] = ba.readFloat();

            var nland:int = ba.readInt();
            _land = new Array(nland);
            for (i = 0; i < nland; i++) _land[i] = _rRing(ba);

            var nblk:int = ba.readInt();
            var blocks:Array = new Array(nblk);
            for (i = 0; i < nblk; i++) blocks[i] = [_rRing(ba)];

            var npk:int = ba.readInt();
            var parks:Array = new Array(npk);
            for (i = 0; i < npk; i++) parks[i] = { rings: [_rRing(ba)] };

            var cp:Object = {};
            cp["outline"] = _rRing(ba);
            var nl:int = ba.readInt();
            var lawns:Array = new Array(nl);
            for (i = 0; i < nl; i++) lawns[i] = { ring: _rRing(ba) };
            cp["lawns"] = lawns;
            var nw:int = ba.readInt();
            var waters:Array = new Array(nw);
            for (i = 0; i < nw; i++) waters[i] = { ring: _rRing(ba) };
            cp["water"] = waters;
            // Batch 30: Central Park loop drives / transverses + named sites.
            var ndr:int = ba.readInt();
            var drives:Array = new Array(ndr);
            for (i = 0; i < ndr; i++)
            {
                var dw:Number = ba.readFloat();
                var dtr:Boolean = (ba.readInt() != 0);
                var dpts:Array = _rRing(ba);
                drives[i] = { w: dw, transverse: dtr, pts: dpts };
            }
            cp["drives"] = drives;
            var nsit:int = ba.readInt();
            var sites:Object = {};
            for (i = 0; i < nsit; i++)
            {
                var sx:Number = ba.readFloat();
                var sz:Number = ba.readFloat();
                var sw:Number = ba.readFloat();
                var sd:Number = ba.readFloat();
                var sa:Number = ba.readFloat();
                var sname:String = ba.readUTF();
                sites[sname] = { x: sx, z: sz, w: sw, d: sd, ang: sa };
            }
            cp["sites"] = sites;

            var np:int = ba.readInt();
            var piers:Array = new Array(np);
            for (i = 0; i < np; i++) piers[i] = { ring: _rRing(ba) };

            var nlm:int = ba.readInt();
            var landmarks:Object = {};
            for (i = 0; i < nlm; i++)
            {
                var lx:Number = ba.readFloat();
                var lz:Number = ba.readFloat();
                var lw:Number = ba.readFloat();
                var ld:Number = ba.readFloat();
                var lh:Number = ba.readFloat();
                var lr:Array = _rRing(ba);
                var lname:String = ba.readUTF();
                landmarks[lname] = { x: lx, z: lz, w: lw, d: ld, h: lh, ring: lr };
            }
            var nbr:int = ba.readInt();
            var bridges:Object = {};
            for (i = 0; i < nbr; i++)
            {
                var ax:Number = ba.readFloat();
                var az:Number = ba.readFloat();
                var mx:Number = ba.readFloat();
                var mz:Number = ba.readFloat();
                var dx:Number = ba.readFloat();
                var dz:Number = ba.readFloat();
                var bname:String = ba.readUTF();
                bridges[bname] = { a: [ax, az], mid: [mx, mz], dir: [dx, dz] };
            }

            // Batch 31: every avenue and numbered street run, for CityOuter's
            // paint and street furniture outside the playable window.
            var nav:int = ba.readInt();
            var avenues:Array = new Array(nav);
            var avi:int;
            for (avi = 0; avi < nav; avi++)
            {
                var avx:Number = ba.readFloat();
                var navs:int = ba.readInt();
                var avSegs:Array = new Array(navs);
                var avj:int;
                for (avj = 0; avj < navs; avj++)
                {
                    var az0:Number = ba.readFloat();
                    var az1:Number = ba.readFloat();
                    var aw:Number = ba.readFloat();
                    var alanes:int = ba.readInt();
                    var adir:int = ba.readInt();
                    avSegs[avj] = [az0, az1, aw, alanes, adir];
                }
                avenues[avi] = { x: avx, segs: avSegs };
            }
            var nst:int = ba.readInt();
            var streets:Array = new Array(nst);
            var sti:int;
            for (sti = 0; sti < nst; sti++)
            {
                var stn:int = ba.readInt();
                var stz:Number = ba.readFloat();
                var nrun:int = ba.readInt();
                var runs:Array = new Array(nrun);
                var rj:int;
                for (rj = 0; rj < nrun; rj++)
                {
                    var rx0:Number = ba.readFloat();
                    var rx1:Number = ba.readFloat();
                    var rdir:int = ba.readInt();
                    var rw:Number = ba.readFloat();
                    runs[rj] = [rx0, rx1, rdir, rw];
                }
                streets[sti] = { n: stn, z: stz, segs: runs };
            }

            _geo = { blocks: blocks, parks: parks, centralPark: cp, piers: piers,
                     landmarks: landmarks, bridges: bridges, land: _land,
                     avenues: avenues, streets: streets };
            _data = { buildings: buildings, trees: trees, subway: subway };
        }

        // ------------------------------------------------------------------ build

        public function build(city:City):void
        {
            if (_data == null || city == null) return;
            var out:Group = new Group();
            out.name = "island";
            root = out;

            _recs = [];
            _facadeMat = [];
            _leafMat = [];

            _makeMaterials(city);
            if (!CityB44.replacesLegacy) _buildWater();
            _buildLand(city);
            _buildBlocks(city);
            _buildParks(city);
            if (!CityB44.replacesLegacy) {
                var pk:Group = new CityPark().build(city, _geo);
                out.add(pk);
            }
            _buildPiers(city);
            _buildBuildings(city);
            // Outer approximate trees also defer to batch 45 (alongside BoroughIslandTrees)
            // to avoid holding ~400+ MB of CPU Vector doubles plus forward VBOs on 32-bit.
            if (!CityB44.replacesLegacy && !CityTrees.replacesTrees) _buildTrees(city);
            _buildSubway(city);
            _buildOuter(city);

            // Batch 29: the eleven Midtown landmark models and the four East River
            // bridges. Both are outside the per-cell cull records on purpose:
            // they are a fixed, small set of merged material chunks.
            if (!CityB44.replacesLegacy) {
                var lm:Group = new CityLandmarks().build(city, _geo);
                out.add(lm);
                var br:Group = new CityBridges().build(city, _geo);
                out.add(br);
            }

            trace("[CityIsland] buildings " + _bldBuilt + " in " + _bldCells + " cells ("
                  + _bldMeshes + " meshes), trees " + _treeBuilt + " in " + _treeMeshes
                  + " cells, subway +" + _subBuilt + ", park rings " + _parkRings);
        }

        private function _makeMaterials(city:City):void
        {
            var j:int;
            // Batch 42: share CityBuilder's five cached G-buffer facade ShaderMaterial
            // templates (NycFacadeMaterials cache: zero new material instances or
            // programs). Outer island walls now carry aBox/aWall like inner ones, and
            // NycDeferred.walkCollect re-evaluates mesh.visible every frame so this
            // cell's distance/frustum culling keeps working unchanged.
            for (j = 0; j < CityTextures.FACADE_STYLES; j++)
            {
                _facadeMat.push(NycFacadeMaterials.facadeStyleMaterial(j));
            }
            for (j = 0; j < 3; j++)
            {
                if (j < city.treeLeaves.length)
                {
                    // Same three leaf materials the midtown trees already use.
                    _leafMat.push(city.treeLeaves[j]);
                    continue;
                }
                var lf:MeshStandardMaterial = new MeshStandardMaterial();
                lf.color.setHex(0xffffff);
                lf.roughness = 0.9;
                lf.map = CityTextures.leaves(j);
                lf.alphaTest = 0.45;
                lf.side = MeshStandardMaterial.DoubleSide;
                _leafMat.push(lf);
            }
        }

        private function _extrudeGbShell(geo:CityGeo, ring:Array, baseY:Number, topY:Number,
                                         height:Number, seedVal:Number, isHole:Boolean):void
        {
            var n:int = ring.length / 2;
            var kind:int = isHole ? 2 : 1; // rear / front (outer island: no shop cut in batch 42)
            for (var i:int = 0; i < n; i++)
            {
                var j:int = (i + 1) % n;
                var ax:Number = Number(ring[i * 2]), az:Number = Number(ring[i * 2 + 1]);
                var bx:Number = Number(ring[j * 2]), bz:Number = Number(ring[j * 2 + 1]);
                var dx:Number = bx - ax, dz:Number = bz - az;
                var width:Number = Math.sqrt(dx * dx + dz * dz);
                if (width < 0.05) continue;
                var reverse:Boolean = (Math.abs(dz) >= Math.abs(dx) ? dz : dx) < 0;
                geo.addFacadeWall(ax, az, bx, bz, baseY, topY, width, topY - 0.22,
                                  height, seedVal, reverse ? 1 : 0, reverse ? 0 : 1, kind);
            }
        }

        private function _stdMat(hex:uint, rough:Number, metal:Number, doubleSided:Boolean):MeshStandardMaterial
        {
            var m:MeshStandardMaterial = new MeshStandardMaterial();
            m.color.setHex(hex);
            m.roughness = rough;
            m.metalness = metal;
            if (doubleSided) m.side = MeshStandardMaterial.DoubleSide;
            return m;
        }

        private function _buildWater():void
        {
            var plane:PlaneGeometry = new PlaneGeometry(40000, 40000, 1, 1);
            var m:MeshStandardMaterial = new MeshStandardMaterial();
            m.color.setHex(0x1b2e3a);
            m.roughness = 0.28;
            m.metalness = 0.05;
            m.name = "island-water";
            var mesh:Mesh = new Mesh(plane, m);
            mesh.rotation.x = -Math.PI * 0.5;
            mesh.position.y = -0.18;
            mesh.receiveShadow = false;
            mesh.frustumCulled = false;
            mesh.name = "island-water";
            root.add(mesh);
        }

        private function _buildLand(city:City):void
        {
            var geo:CityGeo = new CityGeo(70000);
            var i:int;
            if (_land != null)
            {
                for (i = 0; i < _land.length; i++)
                {
                    geo.addFlatPoly(_land[i] as Array, -0.04, 0.0);
                }
            }
            if (geo.isEmpty) return;
            var m:MeshStandardMaterial = new MeshStandardMaterial();
            m.color.setHex(0x35383b);
            m.roughness = 0.9;
            m.metalness = 0.03;
            m.emissive.setHex(0x1b2027);
            m.emissiveIntensity = 0;
            _addStatic(geo, NycFacadeMaterials.groundRoadMaterial(), "island-land", false, true);
        }

        private function _buildBlocks(city:City):void
        {
            var geo:CityGeo = new CityGeo(60000);
            var blocks:Array = _geo["blocks"] as Array;
            var i:int;
            for (i = 0; i < blocks.length; i++)
            {
                var blk:Array = blocks[i] as Array;
                var ring:Array = blk[0] as Array;
                if (ring.length >= 6) geo.addFlatRing(ring, 0.13, 0.25);
            }
            if (geo.isEmpty) return;
            var m:MeshStandardMaterial = new MeshStandardMaterial();
            m.color.setHex(0xd6d3cc);
            m.roughness = 0.95;
            m.map = CityTextures.sidewalk();
            m.emissive.setHex(0x212429);
            m.emissiveIntensity = 0;
            _addStatic(geo, NycFacadeMaterials.groundSidewalkMaterial(), "island-sidewalks", false, true);
        }

        private function _buildParks(city:City):void
        {
            var geo:CityGeo = new CityGeo(40000);
            var parks:Array = _geo["parks"] as Array;
            var i:int;
            var k:int;
            for (i = 0; i < parks.length; i++)
            {
                var p:Object = parks[i] as Object;
                var rings:Array = p["rings"] as Array;
                if (rings == null) continue;
                for (k = 0; k < rings.length; k++)
                {
                    var ring:Array = rings[k] as Array;
                    if (ring.length < 6) continue;
                    geo.addFlatPoly(ring, 0.165, 0.12);
                    _parkRings++;
                }
            }
            if (geo.isEmpty) return;
            var m:MeshStandardMaterial = new MeshStandardMaterial();
            m.color.setHex(0xffffff);
            m.roughness = 0.95;
            m.map = CityTextures.park();
            m.emissive.setHex(0x1d2618);
            m.emissiveIntensity = 0;
            _addStatic(geo, NycFacadeMaterials.groundLawnMaterial(false), "island-parks", false, false);
        }

        private function _buildPiers(city:City):void
        {
            var geo:CityGeo = new CityGeo(30000);
            var piers:Array = _geo["piers"] as Array;
            var i:int;
            for (i = 0; i < piers.length; i++)
            {
                var p:Object = piers[i] as Object;
                var ring:Array = p["ring"] as Array;
                if (ring != null && ring.length >= 6) geo.addFlatPoly(ring, 0.02, 0.0);
            }
            if (geo.isEmpty) return;
            var m:MeshStandardMaterial = _stdMat(0x8a8780, 0.88, 0.0, false);
            m.emissive.setHex(0x22211d);
            m.emissiveIntensity = 0;
            city.grounds.push(m);
            _addStatic(geo, m, "island-piers", false, true);
        }

        // ---------------------------------------------------------- outer buildings

        private function _buildBuildings(city:City):void
        {
            var list:Array = _data["buildings"] as Array;
            if (list == null) return;
            var cells:Object = {};
            var keys:Array = [];
            var i:int;
            for (i = 0; i < list.length; i++)
            {
                var b:Object = list[i];
                var shells:Array = b["s"] as Array;
                if (shells == null || shells.length == 0) continue;
                var ring0:Array = (shells[0] as Array)[0] as Array;
                var rn:int = ring0.length / 2;
                if (rn < 3) continue;
                var minX:Number = Number.MAX_VALUE, maxX:Number = -Number.MAX_VALUE;
                var minZ:Number = Number.MAX_VALUE, maxZ:Number = -Number.MAX_VALUE;
                var k:int;
                for (k = 0; k < rn; k++)
                {
                    var px:Number = Number(ring0[k * 2]);
                    var pz:Number = Number(ring0[k * 2 + 1]);
                    if (px < minX) minX = px;
                    if (px > maxX) maxX = px;
                    if (pz < minZ) minZ = pz;
                    if (pz > maxZ) maxZ = pz;
                }
                // city.json already owns every building whose box touches the window.
                if (minX < _winX1 && maxX > _winX0 && minZ < _winZ1 && maxZ > _winZ0) continue;
                // Batch 29: the hand-built landmarks replace this surveyed shell.
                if (CityLandmarks.isReserved(minX, minZ, maxX, maxZ)) continue;

                var cx:Number = (minX + maxX) * 0.5;
                var cz:Number = (minZ + maxZ) * 0.5;
                var height:Number = Number(b["h"]);
                if (height < 1.0) height = 1.0;
                var year:int = int(b["y"]);
                var gx:int = int(Math.floor(cx / BLD_CELL));
                var gz:int = int(Math.floor(cz / BLD_CELL));
                var key:String = gx + "_" + gz;
                var cell:Object = cells[key];
                if (cell == null)
                {
                    cell = { geos: [null, null, null, null, null], roof: null,
                             minX: cx, maxX: cx, minZ: cz, maxZ: cz, count: 0 };
                    cells[key] = cell;
                    keys.push(key);
                }
                if (minX < Number(cell.minX)) cell.minX = minX;
                if (maxX > Number(cell.maxX)) cell.maxX = maxX;
                if (minZ < Number(cell.minZ)) cell.minZ = minZ;
                if (maxZ > Number(cell.maxZ)) cell.maxZ = maxZ;
                cell.count = int(cell.count) + 1;

                var style:int = CityBuilder.facadeStyle(cx, cz, year);
                var geos:Array = cell.geos as Array;
                var geo:CityGeo = geos[style] as CityGeo;
                if (geo == null)
                {
                    geo = new CityGeo(48000);
                    geo.enableBoxWall();
                    geos[style] = geo;
                }
                var roof:CityGeo = cell.roof as CityGeo;
                if (roof == null)
                {
                    roof = new CityGeo(48000);
                    cell.roof = roof;
                }
                var seedInt:int = Math.round(cx * 31 + cz * 17);
                var seedVal:Number = (seedInt % 1000) + 0.1 + 0.8 * CityBuilder.mulberry(seedInt);
                var s:int;
                for (s = 0; s < shells.length; s++)
                {
                    var rings:Array = shells[s] as Array;
                    var outer:Array = CityBuilder.ccw(rings[0] as Array, true);
                    if (outer.length < 6) continue;
                    _extrudeGbShell(geo, outer, City.SIDEWALK_Y, City.SIDEWALK_Y + height,
                                    City.SIDEWALK_Y + height, seedVal, false);
                    roof.addRoofCap(outer, City.SIDEWALK_Y + height, CityTextures.ROOF_UV);
                    if (rings.length > 1)
                    {
                        var holes:Array = rings[1] as Array;
                        var h:int;
                        for (h = 0; h < holes.length; h++)
                        {
                            var hole:Array = CityBuilder.ccw(holes[h] as Array, false);
                            if (hole.length < 6) continue;
                            _extrudeGbShell(geo, hole, City.SIDEWALK_Y,
                                            City.SIDEWALK_Y + height, City.SIDEWALK_Y + height, seedVal, true);
                        }
                    }
                }
                _bldBuilt++;
            }

            // CityBuilder's roof material is already mirrored and mapped.
            var roofMat:MeshStandardMaterial = null;
            if (city.roofs != null && _facadeMat.length > 0)
            {
                roofMat = city.roofs;
            }
            else
            {
                roofMat = new MeshStandardMaterial();
                roofMat.color.setHex(0xffffff);
                roofMat.roughness = 0.95;
                roofMat.map = CityTextures.roof();
            }

            var ci:int;
            for (ci = 0; ci < keys.length; ci++)
            {
                var c:Object = cells[keys[ci]];
                var ccx:Number = (Number(c.minX) + Number(c.maxX)) * 0.5;
                var ccz:Number = (Number(c.minZ) + Number(c.maxZ)) * 0.5;
                var hw:Number = (Number(c.maxX) - Number(c.minX)) * 0.5;
                var hd:Number = (Number(c.maxZ) - Number(c.minZ)) * 0.5;
                var rad:Number = Math.sqrt(hw * hw + hd * hd) + 2.0;
                var cgeos:Array = c.geos as Array;
                if (!CityB44.replacesLegacy) {
                    var j:int;
                    for (j = 0; j < CityTextures.FACADE_STYLES; j++)
                    {
                        var sg:CityGeo = cgeos[j] as CityGeo;
                        if (sg == null || sg.isEmpty) continue;
                        _addCell(sg, _facadeMat[j] as Material, "island-buildings" + j,
                                 Number(c.minX), Number(c.maxX), Number(c.minZ), Number(c.maxZ),
                                 BLD_LIMIT, BLD_SHADOW, true);
                        _bldMeshes++;
                    }
                    var rg:CityGeo = c.roof as CityGeo;
                    if (rg != null && !rg.isEmpty)
                    {
                        _addCell(rg, roofMat, "island-roofs",
                                 Number(c.minX), Number(c.maxX), Number(c.minZ), Number(c.maxZ),
                                 BLD_LIMIT, BLD_SHADOW, true);
                        _bldMeshes++;
                    }
                }
                _bldCells++;
            }
        }

        // ------------------------------------------------------------------- trees

        // Outer trees: the same two stacked crossed-card crowns + cap as
        // CityBuilder.buildTrees, merged per 1 km cell and leaf kind. Left
        // uninstanced on purpose: the kit instancing path hung the D3D12
        // device (0x887a0006) as soon as the island's tree meshes entered the
        // scene, so the island uses the proven static-envelope path the
        // midtown trees already ride, with per-cell distance culling.
        private function _buildTrees(city:City):void
        {
            var trees:Array = _data["trees"] as Array;
            if (trees == null) return;
            var cells:Object = {};
            var keys:Array = [];
            var i:int;
            for (i = 0; i + 1 < trees.length; i += 2)
            {
                var x:Number = Number(trees[i]);
                var z:Number = Number(trees[i + 1]);
                if (x > _winX0 && x < _winX1 && z > _winZ0 && z < _winZ1) continue;
                var seed:Number = (x * 12.9898 + z * 78.233) % 6.2831853;
                var size:Number = (0.85 + 0.3 * ((Math.sin(seed) + 1) * 0.5)) * 1.15;
                var kind:int = int(Math.abs(x * 7.3 + z * 3.1)) % 3;
                var gx:int = int(Math.floor(x / TREE_CELL));
                var gz:int = int(Math.floor(z / TREE_CELL));
                var key:String = gx + "_" + gz;
                var cell:Object = cells[key];
                if (cell == null)
                {
                    cell = { geos: [null, null, null], minX: x, maxX: x, minZ: z, maxZ: z };
                    cells[key] = cell;
                    keys.push(key);
                }
                if (x < Number(cell.minX)) cell.minX = x;
                if (x > Number(cell.maxX)) cell.maxX = x;
                if (z < Number(cell.minZ)) cell.minZ = z;
                if (z > Number(cell.maxZ)) cell.maxZ = z;
                var geos:Array = cell.geos as Array;
                var geo:CityGeo = geos[kind] as CityGeo;
                if (geo == null)
                {
                    geo = new CityGeo(40000);
                    geos[kind] = geo;
                }
                var trunkH:Number = 3.2 * size;
                var radius:Number = 2.1 * size;
                var cy:Number = City.SIDEWALK_Y + trunkH + 2.2 * size;
                var rr:Number = radius * 1.25;
                var hh:Number = radius * 1.15;
                var layer:int;
                var q:int;
                for (layer = 0; layer < 2; layer++)
                {
                    var ly:Number = cy + ((layer == 0) ? 0 : hh * 0.62);
                    var lr:Number = (layer == 0) ? rr : rr * 0.74;
                    var lh:Number = (layer == 0) ? hh : hh * 0.80;
                    var spin:Number = (layer == 0) ? 0 : 0.7853982;
                    for (q = 0; q < 4; q++)
                    {
                        var a:Number = seed + spin + q * 1.5707963;
                        var ux:Number = Math.cos(a) * lr;
                        var uz:Number = Math.sin(a) * lr;
                        _upQuad(geo, x - ux, ly - lh, z - uz, x + ux, ly - lh, z + uz,
                                x + ux, ly + lh, z + uz, x - ux, ly + lh, z - uz);
                    }
                }
                _upQuad(geo, x - rr, cy + hh * 0.55, z - rr, x + rr, cy + hh * 0.55, z - rr,
                        x + rr, cy + hh * 0.55, z + rr, x - rr, cy + hh * 0.55, z + rr);
                _treeBuilt++;
            }

            var ci:int;
            var k:int;
            for (ci = 0; ci < keys.length; ci++)
            {
                var c:Object = cells[keys[ci]];
                var cx:Number = (Number(c.minX) + Number(c.maxX)) * 0.5;
                var cz:Number = (Number(c.minZ) + Number(c.maxZ)) * 0.5;
                var hw:Number = (Number(c.maxX) - Number(c.minX)) * 0.5 + 8.0;
                var hd:Number = (Number(c.maxZ) - Number(c.minZ)) * 0.5 + 8.0;
                var rad:Number = Math.sqrt(hw * hw + hd * hd);
                var cgeos:Array = c.geos as Array;
                for (k = 0; k < 3; k++)
                {
                    var sg:CityGeo = cgeos[k] as CityGeo;
                    if (sg == null || sg.isEmpty) continue;
                    _addCell(sg, _leafMat[k] as Material, "island-trees" + k,
                             Number(c.minX) - 4.0, Number(c.maxX) + 4.0,
                             Number(c.minZ) - 4.0, Number(c.maxZ) + 4.0,
                             TREE_LIMIT, 0.0, true);
                    _treeMeshes++;
                }
            }
        }

        private function _upQuad(geo:CityGeo, ax:Number, ay:Number, az:Number,
                                 bx:Number, by:Number, bz:Number,
                                 cx:Number, cy:Number, cz:Number,
                                 dx:Number, dy:Number, dz:Number):void
        {
            geo.addQuadCoords(ax, ay, az, bx, by, bz, cx, cy, cz, dx, dy, dz, 0, 1, 0);
        }


        // Batch 44: retire the approximate island building/roof shells once exact
        // surveyed/TOWER reference facades (b44-city.binz) are ready. Prunes _recs so
        // CityIsland.update() never re-enables retired meshes, and detaches the old
        // simplified landmark group (replaced by exact reference lmPbr/OWTC/crown/metSign).
        public function retireB44Layers():int
        {
            var killed:int = 0;
            if (_recs != null) {
                var keep:Array = [];
                for (var i:int = 0; i < _recs.length; i++) {
                    var r:Object = _recs[i];
                    var nm:String = r.m != null ? (r.m as Mesh).name : "";
                    if (nm != null && (nm.indexOf("island-buildings") == 0 || nm.indexOf("island-roofs") == 0)) {
                        var m:Mesh = r.m as Mesh;
                        m.visible = false;
                        if (m.parent != null) m.parent.remove(m);
                        clearGeometryCpu(m);
                        killed++;
                    } else keep.push(r);
                }
                _recs = keep;
            }
            if (root != null) {
                for (var j:int = root.children.length - 1; j >= 0; j--) {
                    var ch:Object3D = root.children[j] as Object3D;
                    if (ch is Group && ch.name == "landmarks") {
                        ch.visible = false;
                        clearGroupCpu(ch as Group);
                        root.remove(ch);
                        killed++;
                    }
                }
            }
            return killed;
        }

        private static function clearGroupCpu(g:Group):void
        {
            for (var i:int = 0; i < g.children.length; i++) {
                var c:Object3D = g.children[i] as Object3D;
                if (c is Mesh) clearGeometryCpu(c as Mesh);
                else if (c is Group) clearGroupCpu(c as Group);
            }
        }

        // NSR caches VertexBuffer3D by BufferAttribute in a strong Dictionary; emptying the
        // CPU Vector of retired, never-drawn-again geometries lets GC reclaim it before BDF decode.
        private static function clearGeometryCpu(m:Mesh):void
        {
            var g:BufferGeometry = m.geometry;
            if (g == null) return;
            // BufferGeometry exposes attributes via known names; enumerate common + ours safely.
            var names:Array = ["position", "normal", "uv", "color", "aBox", "aWall", "aShopWall", "aShop"];
            for (var k:int = 0; k < names.length; k++) {
                var a:BufferAttribute = g.getAttribute(names[k]) as BufferAttribute;
                if (a != null) a.array = new Vector.<Number>(0, true);
            }
            var ix:BufferAttribute = g.getIndex() as BufferAttribute;
            if (ix != null) ix.array = new Vector.<Number>(0, true);
        }

        private function _buildOuter(city:City):void
        {
            if (_geo["avenues"] == null) return;
            var o:CityOuter = new CityOuter();
            var stats:String = o.build(city, _geo, this,
                                       _winX0, _winZ0, _winX1, _winZ1);
            trace("[CityOuter] " + stats);
        }

        // ------------------------------------------------------------------ subway

        private function _buildSubway(city:City):void
        {
            var list:Array = _data["subway"] as Array;
            if (list == null) return;
            var dark:CityGeo = new CityGeo(20000);
            var green:CityGeo = new CityGeo(30000);
            var i:int;
            for (i = 0; i + 1 < list.length; i += 2)
            {
                var x:Number = Number(list[i]);
                var z:Number = Number(list[i + 1]);
                if (x > _winX0 && x < _winX1 && z > _winZ0 && z < _winZ1) continue;
                // Stair mouth: dark well + three green frame sides (reference
                // subway-entrances.js proportions, simplified for distance).
                dark.addBox(x, City.SIDEWALK_Y + 0.04, z, 2.3, 0.06, 3.4, 0);
                green.addBox(x - 1.2, City.SIDEWALK_Y + 0.55, z, 0.12, 0.9, 3.5, 0);
                green.addBox(x + 1.2, City.SIDEWALK_Y + 0.55, z, 0.12, 0.9, 3.5, 0);
                green.addBox(x, City.SIDEWALK_Y + 0.55, z - 1.75, 2.5, 0.9, 0.12, 0);
                _subBuilt++;
            }
            var dm:MeshStandardMaterial = _stdMat(0x151a18, 0.64, 0.35, false);
            var gm:MeshStandardMaterial = _stdMat(0x254938, 0.64, 0.35, false);
            _addStatic(dark, dm, "island-subway-dark", false, true);
            _addStatic(green, gm, "island-subway-green", false, true);
        }

        // -------------------------------------------------------------- mesh helpers

        // Batch 31: CityOuter hands its per-cell geometry here so it shares the
        // island's distance + frustum cull records. Shadow casting stays off
        // (BLD_SHADOW 0), exactly like the outdoor island cells.
        public function addOuterGeo(geo:CityGeo, material:Material, name:String,
                                    x0:Number, x1:Number, z0:Number, z1:Number,
                                    limit:Number):void
        {
            if (geo == null || geo.isEmpty) return;
            _addCell(geo, material, name, x0, x1, z0, z1, limit, BLD_SHADOW, false);
        }

        // Paint is a thin flat layer over the whole street grid; it is always
        // drawn and never distance-culled.
        public function addOuterStatic(geo:CityGeo, material:Material, name:String):void
        {
            _addStatic(geo, material, name, false, false);
        }

        // Batch 31: the instanced outer street-furniture group.
        public function addOuterGroup(group:Group):void
        {
            if (group != null) root.add(group);
        }

        private function _addStatic(geo:CityGeo, material:Material, name:String,
                                    castShadow:Boolean, receiveShadow:Boolean):void
        {
            if (geo.isEmpty) return;
            var chunks:Vector.<BufferGeometry> = geo.takeGeometries();
            var i:int;
            for (i = 0; i < chunks.length; i++)
            {
                var mesh:Mesh = new Mesh(chunks[i], material);
                mesh.name = name + "#" + i;
                mesh.castShadow = castShadow;
                mesh.receiveShadow = receiveShadow;
                mesh.frustumCulled = false;
                root.add(mesh);
            }
        }

        // A culled cell: one mesh (or several chunks) sharing a world-space XZ box.
        // The distance test is to the BOX, not to the cell centre: a 2 km cell's
        // half-diagonal is ~1.4 km, so a centre-distance test kept every cell in
        // Manhattan "visible" from the chase camera.
        private function _addCell(geo:CityGeo, material:Material, name:String,
                                  x0:Number, x1:Number, z0:Number, z1:Number,
                                  limit:Number, shadowNear:Number, receive:Boolean):void
        {
            var chunks:Vector.<BufferGeometry> = geo.takeGeometries();
            var i:int;
            for (i = 0; i < chunks.length; i++)
            {
                var mesh:Mesh = new Mesh(chunks[i], material);
                mesh.name = name + "#" + i;
                mesh.castShadow = false;
                mesh.receiveShadow = receive;
                mesh.frustumCulled = false;
                root.add(mesh);
                _recs.push({ m: mesh, x0: x0, x1: x1, z0: z0, z1: z1,
                             lim: limit, sn: shadowNear, shadow: true });
            }
        }

        // ----------------------------------------------------------------- culling

        // Called every frame from NycM36 after the camera update. A cell is
        // drawn when its XZ box is inside the kind's distance budget (buildings
        // 3.2 km, trees 700 m) AND its AABB (y 0..520) intersects the camera
        // frustum. The earlier centre forward-dot test kept whole side cells
        // whose centres were only 70 deg off-axis: from the street it drew 35
        // building cells (~500k triangles) every pass, which halved the frame
        // rate on the D3D12 adapter. Shadow casting stays off for island cells
        // (BLD_SHADOW 0): the outer island is past the shadow map's reach.
        public function update(camX:Number, camZ:Number, forwardX:Number, forwardZ:Number,
                               cam:PerspectiveCamera):void
        {
            if (_recs == null) return;
            this._setFrustum(cam);
            var n:int = _recs.length;
            var i:int;
            var k:int;
            for (i = 0; i < n; i++)
            {
                var r:Object = _recs[i];
                var x0:Number = Number(r.x0);
                var x1:Number = Number(r.x1);
                var z0:Number = Number(r.z0);
                var z1:Number = Number(r.z1);
                var ddx:Number = camX < x0 ? x0 - camX : (camX > x1 ? camX - x1 : 0.0);
                var ddz:Number = camZ < z0 ? z0 - camZ : (camZ > z1 ? camZ - z1 : 0.0);
                var d2:Number = ddx * ddx + ddz * ddz;
                var lim:Number = Number(r.lim);
                var vis:Boolean = d2 <= lim * lim;
                if (vis && _pl != null)
                {
                    var bcx:Number = (x0 + x1) * 0.5;
                    var bcz:Number = (z0 + z1) * 0.5;
                    var hx:Number = (x1 - x0) * 0.5;
                    var hz:Number = (z1 - z0) * 0.5;
                    // Island cells hold at most 472 m towers: y 0..520 covers all.
                    var bcy:Number = 260.0;
                    var hy:Number = 260.0;
                    for (k = 0; k < 6; k++)
                    {
                        var pa:Number = _pl[k * 4];
                        var pb:Number = _pl[k * 4 + 1];
                        var pc:Number = _pl[k * 4 + 2];
                        var pd:Number = _pl[k * 4 + 3];
                        var dist:Number = pa * bcx + pb * bcy + pc * bcz + pd;
                        var rad:Number = Math.abs(pa) * hx + Math.abs(pb) * hy + Math.abs(pc) * hz;
                        if (dist + rad < 0.0) { vis = false; break; }
                    }
                }
                var mesh:Mesh = r.m as Mesh;
                mesh.visible = vis;
                if (r.shadow == true)
                {
                    var sn:Number = Number(r.sn);
                    mesh.castShadow = vis && sn > 0.0 && d2 < sn * sn;
                }
            }
        }

        // Six clip planes (Gribb-Hartmann rows of projection * view) into _pl.
        private function _setFrustum(cam:PerspectiveCamera):void
        {
            if (cam == null) { _pl = null; return; }
            if (_vp == null)
            {
                _vp = new Matrix4();
                _pl = new Vector.<Number>(24, true);
            }
            _vp.multiplyMatrices(cam.projectionMatrix, cam.matrixWorldInverse);
            var e:Vector.<Number> = _vp.elements;
            var r0x:Number = e[0], r0y:Number = e[4], r0z:Number = e[8], r0w:Number = e[12];
            var r1x:Number = e[1], r1y:Number = e[5], r1z:Number = e[9], r1w:Number = e[13];
            var r2x:Number = e[2], r2y:Number = e[6], r2z:Number = e[10], r2w:Number = e[14];
            var r3x:Number = e[3], r3y:Number = e[7], r3z:Number = e[11], r3w:Number = e[15];
            var p:Vector.<Number> = _pl;
            p[0] = r3x + r0x; p[1] = r3y + r0y; p[2] = r3z + r0z; p[3] = r3w + r0w;
            p[4] = r3x - r0x; p[5] = r3y - r0y; p[6] = r3z - r0z; p[7] = r3w - r0w;
            p[8] = r3x + r1x; p[9] = r3y + r1y; p[10] = r3z + r1z; p[11] = r3w + r1w;
            p[12] = r3x - r1x; p[13] = r3y - r1y; p[14] = r3z - r1z; p[15] = r3w - r1w;
            p[16] = r3x + r2x; p[17] = r3y + r2y; p[18] = r3z + r2z; p[19] = r3w + r2w;
            p[20] = r3x - r2x; p[21] = r3y - r2y; p[22] = r3z - r2z; p[23] = r3w - r2w;
        }

        public function stats():String
        {
            return "CityIsland cells " + _bldCells + " buildings " + _bldBuilt
                   + " trees " + _treeBuilt + " meshes " + _recs.length;
        }
    }
}
