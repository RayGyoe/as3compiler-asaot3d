// CityBuilder -- turns the Manhattan fixture into merged, batched geometry.
//
// The whole point of this file is DRAW CALLS. The kit has no instancing, so the
// only way to put 3,384 buildings, 354 sidewalk slabs, 1,213 trees and 15 km of
// lane paint on screen without a thousand draws is to weld them into a handful
// of buffers, split only where the 16-bit index buffer forces a split
// (CityGeo's chunk cap). Nothing here is per-frame: the city is static, built
// once from CityData, and every per-frame system (traffic, pedestrians) owns its
// own geometry and rewrites it in place.
//
// Buckets. A single facade material would make every building the same colour,
// and mesh vertex colours are not supported by the standard program, so the
// buildings are split by ERA (the reference tints by construction decade too):
//
//   masonry warm  pre-war brick          (year < 1940, not tall)
//   masonry pale  pre-war limestone      (year < 1940, tall)
//   concrete      post-war slab          (1940 <= year < 1975)
//   glass         1975+ / >= 120 m       curtain wall
//
// That is four (geometry, material) pairs; each may need two chunks, so the city
// costs ~10 draws instead of 3,384.
package city
{
    import flash.utils.Dictionary;
    import asaot.three.core.BufferAttribute;
    import asaot.three.core.BufferGeometry;
    import asaot.three.core.Object3D;
    import asaot.three.geometries.PlaneGeometry;
    import asaot.three.materials.Material;
    import asaot.three.materials.MeshBasicMaterial;
    import asaot.three.materials.MeshStandardMaterial;
    import asaot.three.materials.ShaderMaterial;
    import asaot.three.math.Color;
    import asaot.three.objects.Group;
    import asaot.three.objects.Mesh;
    import asaot.three.textures.Texture;

    public class CityBuilder
    {
        // Facade styles (batch 21): five, indexed as the reference's facades[]:
        // 0 pre-war limestone, 1 red brick, 2 blue-teal curtain wall, 3 dark
        // bronze curtain wall, 4 silver curtain wall. The TILE carries the
        // reference's exact stone / glass / frame hues (CityTextures), so the
        // material colour is white. Roughness: masonry 0.76 (reference pre-war
        // 0.76); curtain wall 0.24 / 0.26 / 0.20 -- the same env-probe weight
        // band (0.06 + 0.94*(1-r)^2, CityNativeSet.envIntensity) the old single
        // glass bucket used, which is what gave the towers their sky sheen.
        public static const CITY_STYLES:int = 5;
        private static const STYLE_ROUGH:Array = [0.76, 0.76, 0.24, 0.26, 0.20];

        // 7th Ave & 47th-ish: the avenue the Times Square billboards hang on.
        private static const TS_AVE_X:Number = -584.8;

        // Awning strip (README item 4). Height above the pavement, how far it
        // projects, how much it slopes down toward the street, the hanging
        // valance, and the bay selection: segments shorter than the minimum get
        // none, and a canopy is capped at AWNING_LEN so a 60 m block wall gets a
        // shop-size awning instead of a sail.
        private static const AWNING_MIN_LEN:Number = 5.5;
        private static const AWNING_LEN:Number = 5.0;
        // One canopy per ~AWNING_CELL metres of wall, at most AWNING_MAX per segment:
        // the first pass put ONE in the middle of each wall segment, which left a
        // 40 m block front bare either side of it.
        private static const AWNING_CELL:Number = 11.0;
        private static const AWNING_MAX:int = 3;
        private static const AWNING_PROJ:Number = 1.25;
        private static const AWNING_TOP:Number = 3.45;
        private static const AWNING_DROP:Number = 0.32;
        private static const AWNING_VALANCE:Number = 0.26;

        private var _data:CityData;
        private var _city:City;
        // Deterministic awning selector (LCG state, one draw per qualifying bay).
        private var _awnRnd:uint = 0x2f6e2b1;

        public function build(data:CityData):City
        {
            _data = data;
            // NOT `var city:` -- mxmlc rejects a local whose name matches the
            // enclosing package ("the name conflicts with a definition imported
            // from another package"), while as-aot's front end accepts it. Same
            // source has to compile on both backends, so the local is `out`.
            var out:City = new City();
            _city = out;
            out.data = data;

            var root:Group = new Group();
            root.name = "city";
            out.root = root;

            buildGround(root);
            buildBlocks(root);
            buildCurbs(root);
            buildContactShadow(root);
            buildStreetFurniture(root);
            buildSteam(root);
            buildMailboxes(root);
            buildParks(root);
            buildStreetPaint(root);
            buildManholes(root);
            buildBuildings(root);
            if (!CityTrees.replacesTrees) buildTrees(root);
            buildSubway(root);
            buildFoodCarts(root);
            buildBillboards(root);
            buildCrown(root);

            return out;
        }

        // ---------------------------------------------------------------- ground

        private function buildGround(root:Group):void
        {
            // Batch 28: the asphalt plane is the playable midtown window only.
            // Past the window, CityIsland draws the island's land slabs and the
            // harbour water (the old 16 km square would have covered both).
            var gw:Number = _data.windowX1 - _data.windowX0;
            var gd:Number = _data.windowZ1 - _data.windowZ0;
            var plane:PlaneGeometry = new PlaneGeometry(gw, gd, 1, 1);
            // Batch 43: LEaN/water-wave puddle asphalt in deferred G-buffer (SSR handles puddle mirror).
            var material:ShaderMaterial = NycFacadeMaterials.groundRoadMaterial();

            var mesh:Mesh = new Mesh(plane, material);
            // PlaneGeometry lies in XY; lay it down so its +Y becomes world +Y.
            mesh.rotation.x = -Math.PI * 0.5;
            mesh.position.x = (_data.windowX0 + _data.windowX1) * 0.5;
            mesh.position.z = (_data.windowZ0 + _data.windowZ1) * 0.5;
            mesh.receiveShadow = true;
            mesh.name = "ground";
            root.add(mesh);
            _city.drawMeshes++;
        }

        // ---------------------------------------------------------------- blocks
        //
        // Every curb island from the fixture, as a raised cap at sidewalk height.
        // The vertical faces are buildCurbs(); they were skipped at first on the
        // argument that contrast alone sells the 15 cm step, which is true from a
        // helicopter and false at eye level.
        private function buildBlocks(root:Group):void
        {
            var geo:CityGeo = new CityGeo();
            var i:int;
            for (i = 0; i < _data.blocks.length; i++)
            {
                var ring:Array = _data.blocks[i] as Array;
                geo.addFlatRing(ring, City.SIDEWALK_Y, 0.25);
            }
            if (geo.isEmpty) return;

            var material:Material = NycFacadeMaterials.groundSidewalkMaterial();
            addChunks(root, geo, material, "sidewalks", false, true);
        }

        // Curb faces: a 15 cm vertical band round every block.
        //
        // The caps above already sell the step from a distance ("pale concrete over
        // dark asphalt"), but at eye level the missing face is glaring: the pavement
        // looks like a rug laid on the road. Cost is one quad per ring segment
        // (~20.9 k segments city-wide = 41.8 k triangles) in ONE draw.
        //
        // Winding: the fixture's block rings are CW in this +x-east / +z-south frame
        // (negative signed area, see CityGeo._fan), while addWall derives its
        // outward normal for a CCW ring. So the ring's orientation decides whether
        // the normal points into the street or into the block -- get it wrong and
        // the whole curb is lit as if it were facing the buildings. The material is
        // DoubleSide anyway, so a wrong call here costs shading, not visibility.
        private function buildCurbs(root:Group):void
        {
            var geo:CityGeo = new CityGeo(60000);
            var i:int;
            var k:int;
            for (i = 0; i < _data.blocks.length; i++)
            {
                var ring:Array = _data.blocks[i] as Array;
                var n:int = ring.length / 2;
                if (n < 3) continue;

                var area:Number = 0;
                for (k = 0; k < n; k++)
                {
                    var xa:Number = Number(ring[k * 2]);
                    var za:Number = Number(ring[k * 2 + 1]);
                    var k2:int = (k + 1) % n;
                    var xb:Number = Number(ring[k2 * 2]);
                    var zb:Number = Number(ring[k2 * 2 + 1]);
                    area += xa * zb - xb * za;
                }

                // uv runs along the perimeter in metres so the concrete joints line
                // up with the paving above instead of drifting.
                var run:Number = 0;
                for (k = 0; k < n; k++)
                {
                    var i2:int = (k + 1) % n;
                    var ax:Number = Number(ring[k * 2]);
                    var az:Number = Number(ring[k * 2 + 1]);
                    var bx:Number = Number(ring[i2 * 2]);
                    var bz:Number = Number(ring[i2 * 2 + 1]);
                    var seg:Number = Math.sqrt((bx - ax) * (bx - ax) + (bz - az) * (bz - az));
                    if (seg < 0.4) continue;
                    if (area > 0)
                        geo.addWall(ax, az, bx, bz, 0.02, City.SIDEWALK_Y, run * 0.25, seg * 0.25, 1);
                    else
                        geo.addWall(bx, bz, ax, az, 0.02, City.SIDEWALK_Y, run * 0.25, seg * 0.25, 1);
                    run += seg;
                }
            }
            if (geo.isEmpty) return;

            var material:Material = NycFacadeMaterials.groundCurbMaterial();
            addChunks(root, geo, material, "curbs", false, true);
        }

        // Contact shadow: a 1.4 m strip of black at 60% alpha laid round the base
        // of every building.
        //
        // This build has no working shadow map on D3D12 (see the README defect
        // list), so nothing anchors a wall to the pavement: buildings look pasted
        // onto the sidewalk. A real shadow map is out of reach; ambient occlusion
        // at the contact line is not, because it does not depend on the sun at all.
        // Normal blending with black darkens whatever is underneath by exactly the
        // alpha, which is the same arithmetic ambient occlusion wants.
        private function buildContactShadow(root:Group):void
        {
            var geo:CityGeo = new CityGeo(60000);
            var i:int;
            var k:int;
            var n:int = _data.buildingCount;
            for (i = 0; i < n; i++)
            {
                if (CityLandmarks.isReserved(_data.minX[i], _data.minZ[i],
                                             _data.maxX[i], _data.maxZ[i])) continue;
                var shells:Array = (_data.buildings[i] as Object)["s"] as Array;
                var s:int;
                for (s = 0; s < shells.length; s++)
                {
                    var rings:Array = (shells[s] as Array);
                    var outer:Array = ccw(rings[0] as Array, true);
                    var cnt:int = outer.length / 2;
                    if (cnt < 3) continue;
                    for (k = 0; k < cnt; k++)
                    {
                        var k2:int = (k + 1) % cnt;
                        var ax:Number = Number(outer[k * 2]);
                        var az:Number = Number(outer[k * 2 + 1]);
                        var bx:Number = Number(outer[k2 * 2]);
                        var bz:Number = Number(outer[k2 * 2 + 1]);
                        var dx:Number = bx - ax;
                        var dz:Number = bz - az;
                        var len:Number = Math.sqrt(dx * dx + dz * dz);
                        if (len < 1.0) continue;
                        // ccw(..., true) has already made (dz,-dx) the outward normal.
                        var ox:Number = dz / len * 1.4;
                        var oz:Number = -dx / len * 1.4;
                        // Sit 1.5 cm above the pavement: coplanar would z-fight, and
                        // a bigger gap makes the strip float on the curb edge.
                        var y:Number = City.SIDEWALK_Y + 0.015;
                        shadowQuad(geo,
                                   ax, y, az,
                                   bx, y, bz,
                                   bx + ox, y, bz + oz,
                                   ax + ox, y, az + oz);
                    }
                }
            }
            if (geo.isEmpty) return;

            var material:MeshStandardMaterial = new MeshStandardMaterial();
            material.color.setHex(0x000000);
            material.roughness = 1;
            material.map = CityTextures.contactShadow();
            material.transparent = true;
            // No depth writes: two neighbouring strips overlap and would otherwise
            // punch holes in each other. Depth TEST stays on so a strip behind a
            // parked car is still hidden by it.
            material.depthWrite = false;
            var mesh:Mesh = null;
            addChunks(root, geo, material, "contact-shadow", false, false);
        }

        private function shadowQuad(geo:CityGeo, ax:Number, ay:Number, az:Number,
                                    bx:Number, by:Number, bz:Number,
                                    cx:Number, cy:Number, cz:Number,
                                    dx:Number, dy:Number, dz:Number):void
        {
            var a:Vector.<Number> = new Vector.<Number>(3);
            var b:Vector.<Number> = new Vector.<Number>(3);
            var c:Vector.<Number> = new Vector.<Number>(3);
            var d:Vector.<Number> = new Vector.<Number>(3);
            a[0] = ax; a[1] = ay; a[2] = az;
            b[0] = bx; b[1] = by; b[2] = bz;
            c[0] = cx; c[1] = cy; c[2] = cz;
            d[0] = dx; d[1] = dy; d[2] = dz;
            // uv: (a,b) sit at the wall and get v = 0 = opaque; the outer corners
            // get v = 1 = fully transparent.
            geo.addQuadUV(a, b, c, d, 0, 1, 0, 0, 0, 1, 0, 1, 1, 0, 1);
        }

        // ------------------------------------------------------- street furniture
        //
        // Batch 20: a faithful port of the reference's street furniture
        // (street-details.js §1 signals, §2 cobra + pedestrian lamps, §6 hydrants).
        //
        // §1: every avenue x street intersection carries a diagonal pair of masts
        // (NE + SW corners); each mast is a 6.4 m pole with a 6.5 m cantilever arm
        // over the avenue, two yellow three-section heads (the avenue's 3.1 m out,
        // the cross street's 5.5 m out turned 90 deg), a green street-name blade
        // at 4.65 m, a WALK box at 3.15 m and a cobra luminaire over the corner.
        // Placement is verified against the block rings (mast on a curb island,
        // arm over the roadway) and a pole-spacing grid (POLE_CELL 8 m; 6.0 m
        // clear for masts, 6.5 m for cobra poles, 5.2 / 5.5 m for ped posts).
        //
        // §2: lamps follow every block's curb edge. Cobra heads on the avenue
        // edges (fractions [0.26, 0.72] or [0.32, 0.78] by inward side, pole
        // 1.08 m in, head 2.6 m out over the road) and cast-iron pedestrian
        // post-top globes on both avenue (1.42 m in) and cross-street edges
        // (1.22 m in). Park blocks get none.
        //
        // §6: hydrants, two per avenue block row, 0.8 m outside the kerb and
        // +-16 m of the row midpoint. (Mailboxes are buildMailboxes().)
        //
        // Everything here is INSTANCED through iXform / iSize -- one unit mesh
        // per shape; 3,879 pedestrian posts and 1,358 cobra heads would otherwise
        // be ~600k welded vertices. Only three things stay welded: the lens discs
        // (CitySignals' fragment stage reads the lens's world height), the WALK
        // panels (clock material) and the night ground pools.
        //
        // The reference's inPlaza() (Times Square / Herald Square paved plazas)
        // has no counterpart: this demo models no plaza rects.
        private function buildStreetFurniture(root:Group):void
        {
            _poleCells = new Object();

            var poleXf:Vector.<Number> = new Vector.<Number>();
            var poleSz:Vector.<Number> = new Vector.<Number>();
            var armXf:Vector.<Number> = new Vector.<Number>();
            var armSz:Vector.<Number> = new Vector.<Number>();
            var headXf:Vector.<Number> = new Vector.<Number>();
            var headSz:Vector.<Number> = new Vector.<Number>();
            var lensXf:Vector.<Number> = new Vector.<Number>();
            var lensSz:Vector.<Number> = new Vector.<Number>();
            var sigXf:Vector.<Number> = new Vector.<Number>();
            var sigSz:Vector.<Number> = new Vector.<Number>();
            var walkXf:Vector.<Number> = new Vector.<Number>();
            var walkSz:Vector.<Number> = new Vector.<Number>();
            var bladeXf:Vector.<Number> = new Vector.<Number>();
            var bladeSz:Vector.<Number> = new Vector.<Number>();
            var postXf:Vector.<Number> = new Vector.<Number>();
            var postSz:Vector.<Number> = new Vector.<Number>();
            var globeXf:Vector.<Number> = new Vector.<Number>();
            var globeSz:Vector.<Number> = new Vector.<Number>();
            var hydroXf:Vector.<Number> = new Vector.<Number>();
            var hydroSz:Vector.<Number> = new Vector.<Number>();

            // Welded, clock-driven geometry.
            var aveLensGeo:CityGeo = new CityGeo(40000);
            var streetLensGeo:CityGeo = new CityGeo(40000);
            var walkPanelGeo:CityGeo = new CityGeo(8000);
            // Night ground pools under the cobra heads (batch 14's unlit additive
            // discs; the reference gets them from ~240 clustered punctual lights).
            var pools:CityGeo = new CityGeo(60000);

            // ============================================================ §1 signals
            var intersections:int = 0;
            var masts:int = 0;
            var ai:int;
            var si:int;
            var ci:int;
            for (ai = 0; ai < _data.avenues.length; ai++)
            {
                var av:Object = _data.avenues[ai];
                var ax:Number = Number(av["x"]);
                var aSegs:Array = av["segs"] as Array;
                for (si = 0; si < _data.streets.length; si++)
                {
                    var st:Object = _data.streets[si];
                    var stZ:Number = Number(st["z"]);
                    if (!crossesX(aSegs, stZ)) continue;
                    var sSegs:Array = st["segs"] as Array;
                    var sWidth:Number = 0;
                    var inStreet:Boolean = false;
                    var q:int;
                    for (q = 0; q < sSegs.length; q++)
                    {
                        var seg:Array = sSegs[q] as Array;
                        var segX0:Number = Math.min(Number(seg[0]), Number(seg[1]));
                        var segX1:Number = Math.max(Number(seg[0]), Number(seg[1]));
                        if (ax >= segX0 && ax <= segX1)
                        {
                            inStreet = true;
                            sWidth = Number(seg[3]);
                            break;
                        }
                    }
                    if (!inStreet) continue;
                    var aWidth:Number = widthAt(aSegs, stZ);
                    var cornerOffsetX:Number = aWidth * 0.5 + 1.25;
                    var cornerOffsetZ:Number = sWidth * 0.5 + 1.25;
                    var placedSignal:Boolean = false;

                    // Diagonal pair: NE (sx +1, sz -1, arm toward -x) and SW.
                    for (ci = 0; ci < 2; ci++)
                    {
                        var cSx:Number = (ci == 0) ? 1 : -1;
                        var cSz:Number = (ci == 0) ? -1 : 1;
                        var armDir:Number = (ci == 0) ? -1 : 1;
                        var px:Number = ax + cSx * cornerOffsetX;
                        var pz:Number = stZ + cSz * cornerOffsetZ;
                        if (!_isOnCurbIsland(px, pz, 0.55))
                        {
                            // Nudge 0.85 m deeper into the block corner.
                            var altX:Number = ax + cSx * (cornerOffsetX + 0.85);
                            var altZ:Number = stZ + cSz * (cornerOffsetZ + 0.85);
                            if (_isOnCurbIsland(altX, altZ, 0.55))
                            {
                                px = altX;
                                pz = altZ;
                            }
                            else
                            {
                                continue;
                            }
                        }
                        // The arm must overhang the avenue roadway.
                        if (_blockAt(px + armDir * 3.1, pz) >= 0) continue;
                        if (!_isClearOfPoles(px, pz, 6.0)) continue;
                        _addPole(px, pz);
                        if (!placedSignal)
                        {
                            intersections++;
                            // Batch 23: record the crossing for the traffic ROAD GRAPH --
                            // these are exactly the signalised nodes (RoadNetwork reads them).
                            _city.signalNodes.push(ax);
                            _city.signalNodes.push(stZ);
                            placedSignal = true;
                        }

                        // 6.4 m vertical mast.
                        _inst(poleXf, poleSz, px, 3.3, pz, 0, 0.14, 6.4, 0.14);
                        // Green street-name blade at 4.65 m, 0.68 m along the arm.
                        _inst(bladeXf, bladeSz, px + armDir * 0.68, 4.65, pz, 0, 1.38, 0.34, 0.08);
                        // WALK / don't-walk box at 3.15 m, 0.24 m along the arm.
                        var wx:Number = px + armDir * 0.24;
                        _inst(walkXf, walkSz, wx, 3.15, pz, 0, 0.34, 0.4, 0.24);
                        _walkPanel(walkPanelGeo, wx, 3.15, pz);
                        // Cantilever arm at 6.1 m.
                        _inst(armXf, armSz, px + armDir * 3.25, 6.1, pz, 0, 6.5, 0.11, 0.11);
                        // Corner cobra luminaire at 6.22 m, 1.85 m along the arm.
                        var cornerLampX:Number = px + armDir * 1.85;
                        _inst(headXf, headSz, cornerLampX, 6.22, pz, 0, 1, 1, 1);
                        _inst(lensXf, lensSz, cornerLampX, 6.22, pz, 0, 1, 1, 1);
                        pools.addDisc(cornerLampX, pz, 7.5, City.SIDEWALK_Y + 0.02, 12);
                        // The avenue's head at 3.1 m (yaw 0), the cross street's at
                        // 5.5 m (turned 90 deg).
                        var aveHeadX:Number = px + armDir * 3.1;
                        _inst(sigXf, sigSz, aveHeadX, 5.42, pz, 0, 1, 1, 1);
                        _lensHead(aveLensGeo, aveHeadX, 5.42, pz, 0);
                        var stHeadX:Number = px + armDir * 5.5;
                        _inst(sigXf, sigSz, stHeadX, 5.42, pz, Math.PI * 0.5, 1, 1, 1);
                        _lensHead(streetLensGeo, stHeadX, 5.42, pz, Math.PI * 0.5);
                        masts++;
                    }
                }
            }

            // ============================================================= §2 lamps
            var cobra:int = 0;
            var pedPosts:int = 0;
            var nb:int = _data.blocks.length;
            var b:int;
            var e:int;
            for (b = 0; b < nb; b++)
            {
                if (_isParkBlock(b)) continue;
                var cRing:Array = _data.blocks[b] as Array;
                var rn:int = cRing.length / 2;
                for (e = 0; e < rn; e++)
                {
                    var e1:int = (e + 1) % rn;
                    var p0x:Number = Number(cRing[e * 2]);
                    var p0z:Number = Number(cRing[e * 2 + 1]);
                    var p1x:Number = Number(cRing[e1 * 2]);
                    var p1z:Number = Number(cRing[e1 * 2 + 1]);
                    var dx:Number = p1x - p0x;
                    var dz:Number = p1z - p0z;
                    var elen:Number = Math.sqrt(dx * dx + dz * dz);
                    if (elen < 24) continue;
                    var ux:Number = dx / elen;
                    var uz:Number = dz / elen;
                    var mx:Number = (p0x + p1x) * 0.5;
                    var mz:Number = (p0z + p1z) * 0.5;
                    // Inward normal (into the block), then confirm it, then confirm
                    // the outward side fronts an open roadway.
                    var inx:Number = -uz;
                    var inz:Number = ux;
                    if (_blockAt(mx + inx * 1.6, mz + inz * 1.6) != b)
                    {
                        inx = uz;
                        inz = -ux;
                    }
                    if (_blockAt(mx + inx * 1.6, mz + inz * 1.6) != b) continue;
                    var outX:Number = -inx;
                    var outZ:Number = -inz;
                    if (_blockAt(mx + outX * 2.5, mz + outZ * 2.5) >= 0) continue;

                    var fi:int;
                    if (Math.abs(uz) > 0.65)
                    {
                        // ---- avenue edge: cobra heads + pedestrian posts
                        var armYaw:Number = Math.atan2(-outZ, outX);
                        for (fi = 0; fi < 2; fi++)
                        {
                            var cf:Number;
                            if (inx > 0) cf = (fi == 0) ? 0.26 : 0.72;
                            else cf = (fi == 0) ? 0.32 : 0.78;
                            var ccx:Number = p0x + dx * cf;
                            var ccz:Number = p0z + dz * cf;
                            var clx:Number = ccx + inx * 1.08;
                            var clz:Number = ccz + inz * 1.08;
                            var chx:Number = clx + outX * 2.6;
                            var chz:Number = clz + outZ * 2.6;
                            if (!_isOnSidewalk(clx, clz, 0.55)) continue;
                            if (_blockAt(ccx + outX * 2.5, ccz + outZ * 2.5) >= 0) continue;
                            if (_blockAt(chx, chz) >= 0) continue;
                            if (!_isClearOfPoles(clx, clz, 6.5)) continue;
                            _addPole(clx, clz);
                            // 8.4 m pole, arm 2.3 m toward the road at 8.2 m, cobra
                            // head at the arm's end (8.08 m).
                            _inst(poleXf, poleSz, clx, 4.3, clz, 0, 0.12, 8.4, 0.12);
                            _inst(armXf, armSz, clx + outX * 1.15, 8.2, clz + outZ * 1.15,
                                  armYaw, 2.3, 0.09, 0.09);
                            _inst(headXf, headSz, chx, 8.08, chz, armYaw, 1, 1, 1);
                            _inst(lensXf, lensSz, chx, 8.08, chz, armYaw, 1, 1, 1);
                            pools.addDisc(chx, chz, 7.5, City.SIDEWALK_Y + 0.02, 12);
                            cobra++;
                        }
                        var naveF:int = (elen >= 48) ? 3 : 2;
                        for (fi = 0; fi < naveF; fi++)
                        {
                            var af:Number;
                            if (naveF == 3) af = (fi == 0) ? 0.16 : (fi == 1 ? 0.50 : 0.84);
                            else af = (fi == 0) ? 0.24 : 0.76;
                            var acx:Number = p0x + dx * af;
                            var acz:Number = p0z + dz * af;
                            var apx:Number = acx + inx * 1.42;
                            var apz:Number = acz + inz * 1.42;
                            if (!_isOnSidewalk(apx, apz, 0.55)) continue;
                            if (_blockAt(acx + outX * 2.2, acz + outZ * 2.2) >= 0) continue;
                            if (!_isClearOfPoles(apx, apz, 5.2)) continue;
                            _addPole(apx, apz);
                            _pedPost(postXf, postSz, globeXf, globeSz, apx, apz);
                            pedPosts++;
                        }
                    }
                    else if (elen >= 36)
                    {
                        // ---- cross-street edge: pedestrian posts only
                        var ncrossF:int = (elen >= 115) ? 4 : 3;
                        for (fi = 0; fi < ncrossF; fi++)
                        {
                            var xf:Number;
                            if (ncrossF == 4)
                            {
                                xf = (fi == 0) ? 0.20 : (fi == 1 ? 0.40 : (fi == 2 ? 0.60 : 0.80));
                            }
                            else
                            {
                                xf = (fi == 0) ? 0.24 : (fi == 1 ? 0.50 : 0.76);
                            }
                            var xcx:Number = p0x + dx * xf;
                            var xcz:Number = p0z + dz * xf;
                            var xpx:Number = xcx + inx * 1.22;
                            var xpz:Number = xcz + inz * 1.22;
                            if (!_isOnSidewalk(xpx, xpz, 0.55)) continue;
                            if (_blockAt(xcx + outX * 2.2, xcz + outZ * 2.2) >= 0) continue;
                            if (!_isClearOfPoles(xpx, xpz, 5.5)) continue;
                            _addPole(xpx, xpz);
                            _pedPost(postXf, postSz, globeXf, globeSz, xpx, xpz);
                            pedPosts++;
                        }
                    }
                }
            }

            // ========================================================== §6 hydrants
            var hydrants:int = 0;
            var aveI:int;
            var row:int;
            for (aveI = 0; aveI < _data.avenues.length; aveI++)
            {
                var hyAve:Object = _data.avenues[aveI];
                var hyX:Number = Number(hyAve["x"]);
                var hySegs:Array = hyAve["segs"] as Array;
                for (row = 0; row + 1 < _data.streets.length; row++)
                {
                    var hzA:Number = Number((_data.streets[row] as Object)["z"]);
                    var hzB:Number = Number((_data.streets[row + 1] as Object)["z"]);
                    var hzMid:Number = (hzA + hzB) * 0.5;
                    if (!crossesX(hySegs, hzMid)) continue;
                    var hw:Number = widthAt(hySegs, hzMid);
                    var h1x:Number = hyX - hw * 0.5 - 0.8;
                    var h1z:Number = hzMid - 16;
                    var h2x:Number = hyX + hw * 0.5 + 0.8;
                    var h2z:Number = hzMid + 16;
                    if (_isOnSidewalk(h1x, h1z, 0.45))
                    {
                        _inst(hydroXf, hydroSz, h1x, City.SIDEWALK_Y + 0.42, h1z, 0, 1, 1, 1);
                        hydrants++;
                    }
                    if (_isOnSidewalk(h2x, h2z, 0.45))
                    {
                        _inst(hydroXf, hydroSz, h2x, City.SIDEWALK_Y + 0.42, h2z, 0, 1, 1, 1);
                        hydrants++;
                    }
                }
            }

            // ========================================================== materials
            var poleMetal:MeshStandardMaterial = _stdMat(0x3b4046, 0.45, 0.78, false);
            var signalHousing:MeshStandardMaterial = _stdMat(0xe6a817, 0.38, 0.35, true);
            var hydrantMat:MeshStandardMaterial = _stdMat(0xb8241e, 0.5, 0.4, false);
            var bladeMat:MeshStandardMaterial = _stdMat(0xffffff, 0.32, 0.0, false);
            bladeMat.name = "street-blade";
            bladeMat.map = CityTextures.streetBlade();

            // Cobra lens / pedestrian globe: unlit (MeshBasicMaterial), driven by
            // the interior-glow curve in City.setNight. Display-referred day values
            // here; setNight() lerps to the lit ones.
            var bulbMat:MeshBasicMaterial = new MeshBasicMaterial();
            bulbMat.name = "lamp-bulb";
            bulbMat.color.setRGB(0.6216, 0.6292, 0.6099);
            _city.lampBulb = bulbMat;
            var globeMat:MeshBasicMaterial = new MeshBasicMaterial();
            globeMat.name = "ped-globe";
            globeMat.color.setRGB(0.8256, 0.8221, 0.8041);
            _city.pedGlobe = globeMat;

            var aveLensMat:ShaderMaterial = CitySignals.lensMaterial(true);
            var streetLensMat:ShaderMaterial = CitySignals.lensMaterial(false);
            var walkMat:ShaderMaterial = CitySignals.walkMaterial();
            _city.signalMats.push(aveLensMat);
            _city.signalMats.push(streetLensMat);
            _city.signalMats.push(walkMat);

            // ========================================================= unit shapes
            var unitCyl:CityGeo = new CityGeo(256);
            unitCyl.addCyl(0, 0, -0.5, 0.5, 1.0, 1.0, 10);

            // Signal housing: 0.4 x 1.12 x 0.28 box, hanger, two tunnel visors per
            // lens on both faces (the reference's Array of 6 half-tubes; 8 segments
            // here instead of 14).
            var headGeo:CityGeo = new CityGeo(1024);
            headGeo.addBox(0, 0, 0, HEAD_W, HEAD_H, HEAD_D, 0);
            headGeo.addBox(0, HEAD_H * 0.5 + 0.1, 0, 0.07, 0.2, 0.07, 0);
            var hk:int;
            for (hk = 0; hk < 3; hk++)
            {
                var hly:Number = (hk == 0) ? 0.36 : (hk == 1 ? 0.0 : -0.36);
                headGeo.addVisor(0, hly, HEAD_D * 0.5 + 0.12, LENS_R + 0.03, 0.24, 0, 8);
                headGeo.addVisor(0, hly, -(HEAD_D * 0.5 + 0.12), LENS_R + 0.03, 0.24, Math.PI, 8);
            }

            // Cobra luminaire: flattened grey dome + flat lens underneath.
            var cobraHeadGeo:CityGeo = new CityGeo(512);
            cobraHeadGeo.addEllipsoidTop(0, 0, 0, 0.7, 0.2, 0.3, 12, 3);
            var cobraLensGeo:CityGeo = new CityGeo(128);
            cobraLensGeo.addEllipseDown(0, -0.005, 0, 0.6, 0.24, 14);

            // Pedestrian post-top: fluted base, shaft, capital, opal globe.
            // The reference plants the post at y 0.18 on its 0.22 m sidewalk;
            // this demo's pavement is 0.15 m, so the instance sits at 0.11
            // (D307: 4 cm into the slab) and the globe at 0.11 + 3.84 = 3.95.
            var postGeo:CityGeo = new CityGeo(2048);
            postGeo.addCyl(0, 0, 0, 0.85, 0.16, 0.11, 8);
            postGeo.addCyl(0, 0, 0.845, 3.595, 0.085, 0.065, 8);
            postGeo.addCyl(0, 0, 3.54, 3.70, 0.07, 0.14, 8);
            var globeGeo:CityGeo = new CityGeo(1024);
            globeGeo.addDome(0, 0, 0, 0.23, 8, 2, true);
            globeGeo.addDome(0, 0, 0, 0.23, 8, 2, false);

            // Hydrant: CylinderGeometry(0.22, 0.26, 0.85, 8), centred on its own
            // origin so the instance's y is its centre.
            var hydroGeo:CityGeo = new CityGeo(128);
            hydroGeo.addCyl(0, 0, -0.425, 0.425, 0.26, 0.22, 8);

            // ============================================================ meshes
            // Each instanced mesh wants its OWN unit BoxGeometry (the per-instance
            // streams are attached to the geometry object).
            _addInstanced(root, unitCyl, poleMetal, "signal-poles", poleXf, poleSz, true, true);
            _addInstanced(root, _unitBox(), poleMetal, "signal-arms", armXf, armSz, true, true);
            _addInstanced(root, headGeo, signalHousing, "signal-heads", sigXf, sigSz, true, true);
            _addInstanced(root, _unitBox(), bladeMat, "street-blades", bladeXf, bladeSz, true, true);
            _addInstanced(root, _unitBox(), signalHousing, "walk-boxes", walkXf, walkSz, true, true);
            _addInstanced(root, cobraHeadGeo, poleMetal, "lamp-cobras", headXf, headSz, true, true);
            _addInstanced(root, cobraLensGeo, bulbMat, "lamp-bulbs", lensXf, lensSz, false, false);
            // ~3,900 posts: no shadow (the reference swaps in a 16-triangle
            // stand-in for the shadow pass; CityShadow has no stand-in path).
            _addInstanced(root, postGeo, poleMetal, "ped-posts", postXf, postSz, false, true);
            _addInstanced(root, globeGeo, globeMat, "ped-globes", globeXf, globeSz, false, false);
            _addInstanced(root, hydroGeo, hydrantMat, "hydrants", hydroXf, hydroSz, false, true);

            addChunks(root, aveLensGeo, aveLensMat, "signal-lens-avenue", false, false);
            addChunks(root, streetLensGeo, streetLensMat, "signal-lens-street", false, false);
            addChunks(root, walkPanelGeo, walkMat, "signal-walk", false, false);

            if (!pools.isEmpty)
            {
                var pool:MeshBasicMaterial = new MeshBasicMaterial();
                pool.name = "lamp-pool";
                pool.color.setHex(0xffbe6e);
                pool.map = CityTextures.lampPool();
                pool.transparent = true;
                pool.blending = Material.AdditiveBlending;
                pool.depthWrite = false;
                pool.fog = false;
                pool.opacity = 0;
                _city.lampPool = pool;
                addChunks(root, pools, pool, "lamp-pool", false, false);
            }

            // ================================================= §2B canyon god rays
            var rays:CityGodRays = new CityGodRays();
            root.add(rays.mesh);
            _city.godRays = rays;

            trace("[CityBuilder] signals: " + intersections + " intersections, " + masts
                  + " masts (2 heads), " + masts + " walk boxes + blades");
            trace("[CityBuilder] lamps: " + cobra + " cobra heads, " + pedPosts
                  + " pedestrian post-top globes; hydrants " + hydrants);
        }

        // A fresh unit box (1 x 1 x 1). Instanced meshes each own their geometry.
        private function _unitBox():CityGeo
        {
            var g:CityGeo = new CityGeo(64);
            g.addBox(0, 0, 0, 1, 1, 1, 0);
            return g;
        }

        // Push one instance (centre, yaw, size) onto the per-instance streams.
        private function _inst(xf:Vector.<Number>, size:Vector.<Number>,
                               cx:Number, cy:Number, cz:Number, yaw:Number,
                               sx:Number, sy:Number, sz:Number):void
        {
            xf.push(cx, cy, cz, yaw);
            size.push(sx, sy, sz, 0.0);
        }

        // The pedestrian post + globe pair (one instance of each).
        private function _pedPost(postXf:Vector.<Number>, postSz:Vector.<Number>,
                                  globeXf:Vector.<Number>, globeSz:Vector.<Number>,
                                  px:Number, pz:Number):void
        {
            _inst(postXf, postSz, px, 0.11, pz, 0, 1, 1, 1);
            _inst(globeXf, globeSz, px, 3.95, pz, 0, 1, 1, 1);
        }

        // One unit geometry repeated by the per-instance streams, uploaded ONCE
        // (the city is static) instead of DynMesh's per-frame rewrite. The stream
        // shape is the one the lit instanced stage, CityShadow.SOLID_INST_VS and
        // CityNative.UNLIT_INST_VS already read: iXform = (cx, cy, cz, yaw) at
        // location 3, iSize = (sx, sy, sz, 0) at 4, both divisor 1.
        private function _addInstanced(root:Group, unit:CityGeo, material:Material,
                                       name:String,
                                       xf:Vector.<Number>, size:Vector.<Number>,
                                       castShadow:Boolean, receive:Boolean):void
        {
            if (size.length == 0) return;
            var chunks:Vector.<BufferGeometry> = unit.takeGeometries();
            var geo:BufferGeometry = chunks[0];
            var xa:BufferAttribute = new BufferAttribute(xf, 4);
            xa.divisor = 1;
            var sa:BufferAttribute = new BufferAttribute(size, 4);
            sa.divisor = 1;
            geo.setAttribute("iXform", xa);
            geo.setAttribute("iSize", sa);
            // Batch 23: every instanced geometry now carries iColor @5 (white), so
            // CityNative.addTree routes it to the VS_INSTANCED_COLOR / UNLIT_INST_COLOR
            // stages, which declare that stream unconditionally.
            var nInst:int = size.length >> 2;
            var col:Vector.<Number> = new Vector.<Number>(nInst * 4, false);
            var ci:int;
            for (ci = 0; ci < nInst; ci++)
            {
                col[ci * 4] = 1;
                col[ci * 4 + 1] = 1;
                col[ci * 4 + 2] = 1;
                col[ci * 4 + 3] = 1;
            }
            var ca:BufferAttribute = new BufferAttribute(col, 4);
            ca.divisor = 1;
            geo.setAttribute("iColor", ca);
            var mesh:Mesh = new Mesh(geo, material);
            mesh.name = name;
            mesh.castShadow = castShadow;
            mesh.receiveShadow = receive;
            mesh.frustumCulled = false;
            root.add(mesh);
            _city.drawMeshes++;
        }

        // Both faces of a WALK panel: PlaneGeometry(0.27, 0.31) at local z =
        // +-0.125 (the reference shares walkBoxMatrices for housing and panel).
        private function _walkPanel(geo:CityGeo, cx:Number, cy:Number, cz:Number):void
        {
            var hw:Number = 0.135;
            var hh:Number = 0.155;
            var a:Vector.<Number> = new Vector.<Number>(3, false);
            var b:Vector.<Number> = new Vector.<Number>(3, false);
            var c:Vector.<Number> = new Vector.<Number>(3, false);
            var d:Vector.<Number> = new Vector.<Number>(3, false);
            var zf:Number = cz + 0.125;
            a[0] = cx - hw; a[1] = cy - hh; a[2] = zf;
            b[0] = cx + hw; b[1] = cy - hh; b[2] = zf;
            c[0] = cx + hw; c[1] = cy + hh; c[2] = zf;
            d[0] = cx - hw; d[1] = cy + hh; d[2] = zf;
            geo.addQuad(a, b, c, d, 0, 0, 1);
            var zb:Number = cz - 0.125;
            a[0] = cx + hw; a[1] = cy - hh; a[2] = zb;
            b[0] = cx - hw; b[1] = cy - hh; b[2] = zb;
            c[0] = cx - hw; c[1] = cy + hh; c[2] = zb;
            d[0] = cx + hw; d[1] = cy + hh; d[2] = zb;
            geo.addQuad(a, b, c, d, 0, 0, -1);
        }

        // The three lenses of one head, on both faces (+-z): CircleGeometry(
        // LENS_R, 18) at z = HEAD_D / 2 + 0.004, the back face wound the other
        // way. Welded: CitySignals.LENS_FS picks the lit lens from the disc's
        // world height (5.78 / 5.42 / 5.06).
        private function _lensHead(geo:CityGeo, cx:Number, cy:Number, cz:Number, yaw:Number):void
        {
            var k:int;
            for (k = 0; k < 3; k++)
            {
                var ly:Number = (k == 0) ? 0.36 : (k == 1 ? 0.0 : -0.36);
                _lensDisc(geo, cx, cy + ly, cz, yaw, 1, LENS_R, 10);
                _lensDisc(geo, cx, cy + ly, cz, yaw, -1, LENS_R, 10);
            }
        }

        private function _lensDisc(geo:CityGeo, cx:Number, cy:Number, cz:Number, yaw:Number,
                                   facing:Number, radius:Number, sides:int):void
        {
            var cs:Number = Math.cos(yaw);
            var sn:Number = Math.sin(yaw);
            var dz:Number = facing * (HEAD_D * 0.5 + 0.004);
            var pcx:Number = cx + dz * sn;
            var pcy:Number = cy;
            var pcz:Number = cz + dz * cs;
            var i:int;
            for (i = 0; i < sides; i++)
            {
                var a0:Number = i * Math.PI * 2 / sides;
                var a1:Number = (i + 1) * Math.PI * 2 / sides;
                var x0:Number = cx + Math.cos(a0) * radius * cs + dz * sn;
                var y0:Number = cy + Math.sin(a0) * radius;
                var z0:Number = cz - Math.cos(a0) * radius * sn + dz * cs;
                var x1:Number = cx + Math.cos(a1) * radius * cs + dz * sn;
                var y1:Number = cy + Math.sin(a1) * radius;
                var z1:Number = cz - Math.cos(a1) * radius * sn + dz * cs;
                if (facing > 0) geo.addTri(pcx, pcy, pcz, x0, y0, z0, x1, y1, z1);
                else geo.addTri(pcx, pcy, pcz, x1, y1, z1, x0, y0, z0);
            }
        }

        // Batch 20 placement bookkeeping: the reference's poleCells grid (8 m
        // cells hold the (x, z) pairs of every pole planted so far) plus the
        // block-is-a-park flag the reference reads as block.park.
        private static const POLE_CELL:Number = 8;
        private static const HEAD_W:Number = 0.4;
        private static const HEAD_H:Number = 1.12;
        private static const HEAD_D:Number = 0.28;
        private static const LENS_R:Number = 0.145;
        private var _poleCells:Object = null;
        private var _blkPark:Vector.<int> = null;

        private function _addPole(x:Number, z:Number):void
        {
            var key:String = int(Math.floor(x / POLE_CELL)) + "," + int(Math.floor(z / POLE_CELL));
            var cell:Array = _poleCells[key] as Array;
            if (cell == null)
            {
                cell = [];
                _poleCells[key] = cell;
            }
            cell.push(x, z);
        }

        private function _isClearOfPoles(x:Number, z:Number, minDist:Number):Boolean
        {
            var md2:Number = minDist * minDist;
            var ix0:int = Math.floor((x - minDist) / POLE_CELL);
            var ix1:int = Math.floor((x + minDist) / POLE_CELL);
            var iz0:int = Math.floor((z - minDist) / POLE_CELL);
            var iz1:int = Math.floor((z + minDist) / POLE_CELL);
            var ix:int;
            var iz:int;
            var k:int;
            for (ix = ix0; ix <= ix1; ix++)
            {
                for (iz = iz0; iz <= iz1; iz++)
                {
                    var cell:Array = _poleCells[ix + "," + iz] as Array;
                    if (cell == null) continue;
                    for (k = 0; k < cell.length; k += 2)
                    {
                        var dx:Number = Number(cell[k]) - x;
                        var dz:Number = Number(cell[k + 1]) - z;
                        if (dx * dx + dz * dz < md2) return false;
                    }
                }
            }
            return true;
        }

        // The reference's block.park > 0.6: a block whose centre lies in a park
        // polygon carries no street furniture.
        private function _isParkBlock(b:int):Boolean
        {
            if (_blkPark == null)
            {
                var nb:int = _data.blocks.length;
                var i:int;
                _blkPark = new Vector.<int>(nb, false);
                for (i = 0; i < nb; i++)
                {
                    var ring:Array = _data.blocks[i] as Array;
                    var n:int = ring.length / 2;
                    var sx:Number = 0;
                    var sz:Number = 0;
                    var k:int;
                    for (k = 0; k < n; k++)
                    {
                        sx += Number(ring[k * 2]);
                        sz += Number(ring[k * 2 + 1]);
                    }
                    _blkPark[i] = _inPark2(sx / n, sz / n) ? 1 : 0;
                }
            }
            return _blkPark[b] != 0;
        }

        // True when (x, z) and its +-pad footprint are inside one block (never in
        // a roadway).
        private function _isOnCurbIsland(x:Number, z:Number, pad:Number):Boolean
        {
            if (_blockAt(x, z) < 0) return false;
            if (pad <= 0) return true;
            return _blockAt(x - pad, z) >= 0 && _blockAt(x + pad, z) >= 0
                && _blockAt(x, z - pad) >= 0 && _blockAt(x, z + pad) >= 0;
        }

        // On a sidewalk: inside a curb island with `pad` clearance, and the block
        // is not a park.
        private function _isOnSidewalk(x:Number, z:Number, pad:Number):Boolean
        {
            if (!_isOnCurbIsland(x, z, pad)) return false;
            var b:int = _blockAt(x, z);
            return b >= 0 && !_isParkBlock(b);
        }

        // Is z inside any segment of an avenue's list?
        private function crossesX(segs:Array, z:Number):Boolean
        {
            var i:int;
            for (i = 0; i < segs.length; i++)
            {
                var seg:Array = segs[i] as Array;
                var z0:Number = Math.min(Number(seg[0]), Number(seg[1]));
                var z1:Number = Math.max(Number(seg[0]), Number(seg[1]));
                if (z > z0 && z < z1) return true;
            }
            return false;
        }

        private function widthAt(segs:Array, z:Number):Number
        {
            var i:int;
            for (i = 0; i < segs.length; i++)
            {
                var seg:Array = segs[i] as Array;
                var z0:Number = Math.min(Number(seg[0]), Number(seg[1]));
                var z1:Number = Math.max(Number(seg[0]), Number(seg[1]));
                if (z > z0 && z < z1) return Number(seg[2]);
            }
            return 18;
        }

        // Con Edison steam stacks (batch 18): the static parts only -- five
        // stacked tapered bands and four NYCDOT sawhorse barricades per site.
        // The plume is city.Steam's instanced sprite draw; Steam.sites() owns
        // the placement rule (avenue half-width * SIDE_FRAC, south of a cross
        // street). Band radii 0.36 -> 0.26 m, total height 2.8 m, barricades at
        // +-0.92 m: the reference's street-details.js §3 numbers.
        private function buildSteam(root:Group):void
        {
            var sites:Array = Steam.sites(_data);
            if (sites.length == 0) return;

            var orange:CityGeo = new CityGeo(4000);
            var white:CityGeo = new CityGeo(4000);
            var i:int;
            for (i = 0; i < sites.length; i++)
            {
                var st:Object = sites[i];
                var sx:Number = Number(st["x"]);
                var sz:Number = Number(st["z"]);
                // Five alternating orange/white bands, 0.56 m each.
                var b:int;
                for (b = 0; b < 5; b++)
                {
                    var rScale:Number = 0.36 - b * 0.025;
                    var geo:CityGeo = ((b % 2) == 0) ? orange : white;
                    geo.addPrism(sx, sz, b * 0.56, (b + 1) * 0.56, rScale, 10);
                }
                // Cap the mouth (addPrism is open-ended) with the top band's colour.
                orange.addDisc(sx, sz, 0.26, 2.8, 10);

                // Four sawhorse barricades around the base: white legs, two
                // rails of five 0.34 m strips with orange/white alternation.
                var bHalf:Number = 0.92;
                var side:int;
                for (side = 0; side < 4; side++)
                {
                    var ox:Number = 0;
                    var oz:Number = 0;
                    if (side == 0) oz = bHalf;
                    else if (side == 1) oz = -bHalf;
                    else if (side == 2) ox = bHalf;
                    else ox = -bHalf;
                    var alongX:Boolean = (side < 2);
                    var leg:int;
                    for (leg = 0; leg < 2; leg++)
                    {
                        var legOff:Number = (leg == 0) ? -0.72 : 0.72;
                        var lx:Number = sx + ox + (alongX ? legOff : 0);
                        var lz:Number = sz + oz + (alongX ? 0 : legOff);
                        white.addBox(lx, 0.48, lz, 0.08, 0.96, 0.08, 0);
                    }
                    var rail:int;
                    for (rail = 0; rail < 2; rail++)
                    {
                        var railY:Number = (rail == 0) ? 0.82 : 0.46;
                        var seg:int;
                        for (seg = -2; seg <= 2; seg++)
                        {
                            var segOff:Number = seg * 0.34;
                            var rx:Number = sx + ox + (alongX ? segOff : 0);
                            var rz:Number = sz + oz + (alongX ? 0 : segOff);
                            var rgeo:CityGeo = ((seg & 1) == 0) ? orange : white;
                            rgeo.addBox(rx, railY, rz, alongX ? 0.34 : 0.06, 0.16,
                                        alongX ? 0.06 : 0.34, 0);
                        }
                    }
                }
            }

            var orangeMat:MeshStandardMaterial = new MeshStandardMaterial();
            orangeMat.color.setHex(0xff5518);
            orangeMat.roughness = 0.42;
            addChunks(root, orange, orangeMat, "steam-stack-orange", true, true);

            var whiteMat:MeshStandardMaterial = new MeshStandardMaterial();
            whiteMat.color.setHex(0xf4f6f8);
            whiteMat.roughness = 0.45;
            addChunks(root, white, whiteMat, "steam-stack-white", true, true);

            // The plume: one instanced draw, its own native ShaderMaterial.
            // CityNative.addTree() leaves a ShaderMaterial alone, so it is not
            // mirrored; it is already GLSL ES 3.00.
            var steam:Steam = new Steam(sites);
            root.add(steam.mesh);
            _city.steam = steam;
            _city.drawMeshes++;
        }

        // USPS blue relay boxes along the east kerb (batch 18). The reference's
        // street-details.js §6 plants one 0.65 m cube 1.2 m outside the kerb of
        // every block, 22 m north of the block midpoint; a point-in-block test
        // keeps it on the pavement and the building check keeps it off a lot.
        // One draw for the whole grid.
        private function buildMailboxes(root:Group):void
        {
            var geo:CityGeo = new CityGeo(20000);
            var i:int;
            var r:int;
            for (i = 0; i < _data.avenues.length; i++)
            {
                var av:Object = _data.avenues[i];
                var ax:Number = Number(av["x"]);
                // Avenues outside the fixture window have no blocks to stand on.
                if (ax <= _data.windowX0 + 2 || ax >= _data.windowX1 - 2) continue;
                var segs:Array = av["segs"] as Array;
                for (r = 0; r + 1 < _data.streets.length; r++)
                {
                    var za:Number = Number((_data.streets[r] as Object)["z"]);
                    var zb:Number = Number((_data.streets[r + 1] as Object)["z"]);
                    var zMid:Number = (za + zb) * 0.5;
                    // widthAt() defaults to 18 outside every segment (Park Ave's
                    // gap at Grand Central), so the crossing test comes first.
                    if (!crossesX(segs, zMid)) continue;
                    var w:Number = widthAt(segs, zMid);
                    var mx:Number = ax + w * 0.5 + 1.2;
                    var mz:Number = zMid - 22;
                    if (!onBlock(mx, mz)) continue;
                    if (_data.blocked(mx, mz, 0.55)) continue;
                    geo.addBox(mx, City.SIDEWALK_Y + 0.625, mz, 0.65, 1.25, 0.65, 0);
                }
            }
            if (geo.isEmpty) return;
            var mat:MeshStandardMaterial = new MeshStandardMaterial();
            mat.color.setHex(0x183c7a);
            mat.roughness = 0.45;
            mat.metalness = 0.35;
            addChunks(root, geo, mat, "mailboxes", true, true);
        }

        // Even-odd point-in-ring against every block's curb outline. The block
        // rings are CW in this frame, so orientation carries no hint; even-odd
        // needs none.
        private function onBlock(x:Number, z:Number):Boolean
        {
            var b:int;
            for (b = 0; b < _data.blocks.length; b++)
            {
                var ring:Array = _data.blocks[b] as Array;
                var n:int = ring.length / 2;
                var inside:Boolean = false;
                var j:int = n - 1;
                var k:int;
                for (k = 0; k < n; k++)
                {
                    var xi:Number = Number(ring[k * 2]);
                    var zi:Number = Number(ring[k * 2 + 1]);
                    var xj:Number = Number(ring[j * 2]);
                    var zj:Number = Number(ring[j * 2 + 1]);
                    if (((zi > z) != (zj > z)) &&
                        (x < (xj - xi) * (z - zi) / (zj - zi) + xi))
                    {
                        inside = !inside;
                    }
                    j = k;
                }
                if (inside) return true;
            }
            return false;
        }

        private function buildParks(root:Group):void
        {
            var geo:CityGeo = new CityGeo();
            var i:int;
            for (i = 0; i < _data.parks.length; i++)
            {
                var park:Object = _data.parks[i];
                var ring:Array = park["ring"] as Array;
                // Parks sit a hair above the sidewalk so they never z-fight with the
                // curb caps of the blocks they replace.
                geo.addFlatRing(ring, City.SIDEWALK_Y + 0.04, 0.12);
            }
            if (geo.isEmpty) return;

            var material:MeshStandardMaterial = new MeshStandardMaterial();
            material.color.setHex(0xffffff);
            material.roughness = 0.95;
            material.map = CityTextures.park();
            // A park is lit by its own lamps, not by the sodium of the avenue, so
            // its emissive floor is dimmer and greener than the roadway's.
            material.emissive.setHex(0x1d2618);
            material.emissiveIntensity = 0;
            _city.grounds.push(material);
            addChunks(root, geo, material, "parks", false, false);
        }

        // ------------------------------------------------------------ street paint

        // Lane lines, painted on the LANE GRID the traffic actually uses: a lane
        // sits at ax + ((k + 0.5) / lanes - 0.5) * width * 0.78 (Traffic.LANE_INSET),
        // so the separator between lane k and k+1 is ax + ((k + 1) / lanes - 0.5) *
        // width * 0.78. The old paint drew ONE dashed line at ax -- right for an
        // even lane count, but on a 3-lane avenue (a third of the window's avenue
        // length) that line ran down the middle of the centre lane, and a two-way
        // avenue had no yellow median at all. Dashes are 3 m on / 6 m off and are
        // cut across the intersections (a marking inside the junction box is the
        // one thing a driver would notice immediately).
        //
        // Streets are still left bare: too narrow for the dashes to survive at
        // street level and 30 k more vertices (registered as a divergence).
        private function buildStreetPaint(root:Group):void
        {
            var geo:CityGeo = new CityGeo(60000);
            var yellow:CityGeo = new CityGeo(12000);
            var i:int;
            var j:int;
            for (i = 0; i < _data.avenues.length; i++)
            {
                var avenue:Object = _data.avenues[i];
                var x:Number = Number(avenue["x"]);
                var segs:Array = avenue["segs"] as Array;
                for (j = 0; j < segs.length; j++)
                {
                    var seg:Array = segs[j] as Array;
                    var z0:Number = Number(seg[0]);
                    var z1:Number = Number(seg[1]);
                    var width:Number = Number(seg[2]);
                    var lanes:int = int(seg[3]);
                    var dir:int = int(seg[4]);
                    if (lanes < 1) lanes = 1;
                    if (lanes > 4) lanes = 4;
                    var zA:Number = Math.min(z0, z1);
                    var zB:Number = Math.max(z0, z1);
                    var z:Number = zA + 4;
                    while (z + 3 < zB)
                    {
                        if (!nearCrossStreet(z + 1.5, 11))
                        {
                            var b:int;
                            for (b = 1; b < lanes; b++)
                            {
                                // A two-way avenue's median is the double yellow below.
                                if (dir == 0 && b * 2 == lanes) continue;
                                var bx:Number = x + (b / lanes - 0.5) * width * 0.78;
                                geo.addRect(bx - 0.07, z, bx + 0.07, z + 3, 0.02);
                            }
                        }
                        z += 9;
                    }
                    if (dir == 0)
                    {
                        // Two-way: two solid yellow lines 0.26 m apart on either side
                        // of the centreline (0.14 m wide each), laid in 3.3 m pieces
                        // so the intersection cut has somewhere to fall.
                        var zz:Number = zA + 2;
                        while (zz + 3 < zB)
                        {
                            if (!nearCrossStreet(zz + 1.5, 11))
                            {
                                yellow.addRect(x - 0.27, zz, x - 0.13, zz + 3, 0.022);
                                yellow.addRect(x + 0.13, zz, x + 0.27, zz + 3, 0.022);
                            }
                            zz += 3.3;
                        }
                    }
                }
            }

            // Crosswalks: a ladder of white bars either side of every numbered
            // street crossing an avenue, which is the reference's most readable
            // street-level detail.
            for (i = 0; i < _data.streets.length; i++)
            {
                var street:Object = _data.streets[i];
                var sz:Number = Number(street["z"]);
                var runs:Array = street["segs"] as Array;
                for (j = 0; j < runs.length; j++)
                {
                    var run:Array = runs[j] as Array;
                    var rx0:Number = Math.min(Number(run[0]), Number(run[1]));
                    var rx1:Number = Math.max(Number(run[0]), Number(run[1]));
                    var k:int;
                    for (k = 0; k < _data.avenues.length; k++)
                    {
                        var ax:Number = Number(_data.avenues[k]["x"]);
                        if (ax < rx0 || ax > rx1) continue;
                        // Two bars 5 m apart straddling the avenue centreline.
                        geo.addRect(ax - 5.5, sz - 2.2, ax - 1.4, sz + 2.2, 0.025);
                        geo.addRect(ax + 1.4, sz - 2.2, ax + 5.5, sz + 2.2, 0.025);
                    }
                }
            }

            if (!geo.isEmpty)
            {
                // LIT, not unlit: street paint is paint. As a MeshBasicMaterial the
                // crosswalk bars stayed 0xd8d2bd whatever the hour, so they glowed
                // like strip lights at 21:30 while the road under them went black.
                var material:MeshStandardMaterial = new MeshStandardMaterial();
                material.color.setHex(0xc8c2ad);
                material.roughness = 0.92;
                material.metalness = 0.0;
                material.fog = true;
                addChunks(root, geo, material, "paint", false, false);
            }

            if (yellow.isEmpty) return;
            // Same lit paint, warmer and a little darker: a yellow that was as
            // bright as the white dashes read as cream from the Empire State deck.
            var yellowMat:MeshStandardMaterial = new MeshStandardMaterial();
            yellowMat.color.setHex(0xc9a42e);
            yellowMat.roughness = 0.9;
            yellowMat.metalness = 0.0;
            yellowMat.fog = true;
            addChunks(root, yellow, yellowMat, "paint-yellow", false, false);
        }

        // -------------------------------------------------------------- manholes
        //
        // Cast-iron covers: 16-gon discs lying 3 cm above the asphalt (the paint sits
        // at 2-2.5 cm), welded into ONE static chunk. They are the cheapest cue that
        // the road is a surface and not a colour: a dark half-metre ring that takes
        // the sun and the wet sheen differently from the asphalt around it.
        //
        // Placement is an LCG walk along every avenue and street segment, with a
        // lateral offset that stays off the curb. A clearance check keeps them out
        // of the zebra bars at intersections (crosswalks straddle an avenue from
        // z-2.2 to z+2.2, and a cover there would be a hole under the paint) and out
        // of competing avenues. Count at the chosen spacing: 691 on avenues (36-50 m)
        // + 425 on streets (90-150 m) = 1,116 covers = 53,568 vertices -- one chunk.
        private function buildManholes(root:Group):void
        {
            var geo:CityGeo = new CityGeo(60000);
            var seed:uint = 0x1d872b41;
            var i:int;
            var j:int;
            var RADIUS:Number = 0.40;
            var Y:Number = 0.03;
            // Avenues: run along z at a fixed x; seg = [z0, z1, width, lanes, dir].
            for (i = 0; i < _data.avenues.length; i++)
            {
                var avenue:Object = _data.avenues[i];
                var ax:Number = Number(avenue["x"]);
                var segs:Array = avenue["segs"] as Array;
                for (j = 0; j < segs.length; j++)
                {
                    var seg:Array = segs[j] as Array;
                    var zA:Number = Math.min(Number(seg[0]), Number(seg[1])) + 5;
                    var zB:Number = Math.max(Number(seg[0]), Number(seg[1])) - 5;
                    var hw:Number = Number(seg[2]) * 0.5 - 1.1;
                    var z:Number = zA + 6;
                    while (z < zB)
                    {
                        seed = (seed * 1664525 + 1013904223) >>> 0;
                        var off:Number = (((seed >>> 8) & 1023) / 1023.0 * 2 - 1) * hw;
                        if (!nearCrossStreet(z, 5)) geo.addDisc(ax + off, z, RADIUS, Y, 16);
                        seed = (seed * 1664525 + 1013904223) >>> 0;
                        z += 36 + ((seed >>> 12) & 255) / 255.0 * 14;
                    }
                }
            }
            // Streets: run along x at a fixed z; seg = [x0, x1, dir, width].
            for (i = 0; i < _data.streets.length; i++)
            {
                var street:Object = _data.streets[i];
                var sz:Number = Number(street["z"]);
                var runs:Array = street["segs"] as Array;
                for (j = 0; j < runs.length; j++)
                {
                    var run:Array = runs[j] as Array;
                    var xA:Number = Math.min(Number(run[0]), Number(run[1])) + 5;
                    var xB:Number = Math.max(Number(run[0]), Number(run[1])) - 5;
                    var shw:Number = Number(run[3]) * 0.5 - 1.1;
                    var x:Number = xA + 10;
                    while (x < xB)
                    {
                        seed = (seed * 1664525 + 1013904223) >>> 0;
                        var soff:Number = (((seed >>> 8) & 1023) / 1023.0 * 2 - 1) * shw;
                        if (!nearAvenueLine(x, 13)) geo.addDisc(x, sz + soff, RADIUS, Y, 16);
                        seed = (seed * 1664525 + 1013904223) >>> 0;
                        x += 90 + ((seed >>> 12) & 255) / 255.0 * 60;
                    }
                }
            }
            if (geo.isEmpty) return;
            // Dark cast iron. Metalness 0.25 (not 0) so the wet street still gives
            // it a little of the environment probe; roughness 0.74 keeps it matte.
            var material:MeshStandardMaterial = new MeshStandardMaterial();
            material.color.setHex(0x30343a);
            material.roughness = 0.74;
            material.metalness = 0.25;
            material.fog = true;
            addChunks(root, geo, material, "manholes", false, false);
        }

        private function nearCrossStreet(z:Number, margin:Number):Boolean
        {
            for (var i:int = 0; i < _data.streets.length; i++)
            {
                if (Math.abs(Number(_data.streets[i]["z"]) - z) < margin) return true;
            }
            return false;
        }

        private function nearAvenueLine(x:Number, margin:Number):Boolean
        {
            for (var i:int = 0; i < _data.avenues.length; i++)
            {
                if (Math.abs(Number(_data.avenues[i]["x"]) - x) < margin) return true;
            }
            return false;
        }

        // ------------------------------------------------------------- buildings

        private function buildBuildings(root:Group):void
        {
            var geos:Vector.<CityGeo> = new Vector.<CityGeo>();
            var i:int;
            for (i = 0; i < CITY_STYLES; i++)
            {
                var cgStyle:CityGeo = new CityGeo(58000);
                cgStyle.enableBoxWall();
                geos.push(cgStyle);
            }
            buildNeighbourIndex();

            var roofGeo:CityGeo = new CityGeo(58000);
            // Ground-floor shop strip. One bucket, not four: the tile carries its
            // own fascia colour, so era tinting would only wash it out.
            var storeGeo:CityGeo = new CityGeo(58000);
            // Awnings (README item 4): the one piece of street furniture the facade
            // tile cannot fake, because it has to stick OUT of the wall. Same wall
            // walk as the storefront strip, a deterministic subset of the bays.
            var awningGeo:CityGeo = new CityGeo(58000);
            // Fire escapes (README gap batch 7): thin iron balconies on a street-facing
            // wall of pre-war masonry buildings. One extra mesh, built once with the
            // city -- nothing per-frame.
            var escapeGeo:CityGeo = new CityGeo(58000);

            var styleCount:Vector.<int> = new Vector.<int>(CityTextures.FACADE_STYLES, true);
            var n:int = _data.buildingCount;
            for (i = 0; i < n; i++)
            {
                if (CityLandmarks.isReserved(_data.minX[i], _data.minZ[i],
                                             _data.maxX[i], _data.maxZ[i])) continue;
                var b:Object = _data.buildings[i];
                var height:Number = Number(b["h"]);
                var year:int = int(b["y"]);
                var shells:Array = b["s"] as Array;
                // Footprint centre (bbox of the outer ring) -- the seed of the
                // reference's facade style pick (buildings.js:339).
                var ring0:Array = (shells[0] as Array)[0] as Array;
                var rn:int = ring0.length / 2;
                var bminX:Number = Number.MAX_VALUE, bmaxX:Number = -Number.MAX_VALUE;
                var bminZ:Number = Number.MAX_VALUE, bmaxZ:Number = -Number.MAX_VALUE;
                var k:int;
                for (k = 0; k < rn; k++)
                {
                    var bpx:Number = Number(ring0[k * 2]);
                    var bpz:Number = Number(ring0[k * 2 + 1]);
                    if (bpx < bminX) bminX = bpx;
                    if (bpx > bmaxX) bmaxX = bpx;
                    if (bpz < bminZ) bminZ = bpz;
                    if (bpz > bmaxZ) bmaxZ = bpz;
                }
                var cxFoot:Number = (bminX + bmaxX) * 0.5, czFoot:Number = (bminZ + bmaxZ) * 0.5;
                var style:int = facadeStyle(cxFoot, czFoot, year);
                styleCount[style]++;
                var geo:CityGeo = geos[style];
                var seedInt:int = Math.round(cxFoot * 31 + czFoot * 17);
                var bTone:Number = mulberry(seedInt);
                var seedVal:Number = (seedInt % 1000) + 0.1 + 0.8 * bTone;
                var topY:Number = City.SIDEWALK_Y + height;
                var boxY:Number = topY - 0.22;
                // buildings.js:392 storefronts = !inPark && !landmark && height>=6 && rand^store < 0.55
                // (landmarks already skipped by CityLandmarks.isReserved above).
                var hasStorefront:Boolean = height >= 6 && !_inPark2(cxFoot, czFoot) && mulberry((seedInt ^ 0x53544f52) | 0) < 0.55;
                b["storefronts"] = hasStorefront;
                var groundFloorB:Number = storeyFloorHeight(style);
                var neighboursOK:Boolean = style < 2 && height <= 60;

                var s:int;
                for (s = 0; s < shells.length; s++)
                {
                    var rings:Array = shells[s] as Array;
                    var outer:Array = ccw(rings[0] as Array, true);
                    if (outer.length < 6) continue;
                    extrudeGBufferShell(geo, outer, City.SIDEWALK_Y, topY, height, boxY, seedVal, false,
                                        hasStorefront, neighboursOK, i, groundFloorB);
                    roofGeo.addRoofCap(outer, topY, CityTextures.ROOF_UV);
                    maybeFireEscape(escapeGeo, outer, City.SIDEWALK_Y, height, style, i);

                    var holes:Array = rings[1] as Array;
                    var h:int;
                    for (h = 0; h < holes.length; h++)
                    {
                        var hole:Array = ccw(holes[h] as Array, false);
                        if (hole.length < 6) continue;
                        extrudeGBufferShell(geo, hole, City.SIDEWALK_Y, topY, height, boxY, seedVal, true,
                                            false, false, i);
                    }
                }
            }


            // Batch 41: reference addBuildingDetails roof placement (128 m reserve grid +
            // roofSpot polygon checks), 3-part 12-side cedar water towers, weathered
            // stone cornices and fan/louver HVAC in G-buffer instanced draws.
            var b41RoofStats:Object = NycRoofDetails.buildAndAdd(_data, root);
            _city.drawMeshes += int(b41RoofStats["drawCalls"]);

            trace("[CityBuilder] facades: " + styleCount[0] + "/" + styleCount[1] + "/"
                  + styleCount[2] + "/" + styleCount[3] + "/" + styleCount[4]
                  + " (limestone/brick/teal/bronze/silver)");

            var j:int;
            // Batch 42: five surveyed facade styles rendered by per-pixel G-buffer
            // ShaderMaterial templates (parallax interiors, window frames/sills/piers,
            // entrance doors, bump normals). Per-building look comes from aBox.w in the
            // vertex shader -- still exactly 5 shared programs for 5 styles (plus
            // style 5 cached on demand). uInteriorGlow flows via NycDeferred custom
            // G-buffer lightState (opts.lightState["interiorGlow"]), so _city.facades
            // (legacy MeshStandardMaterial list) is intentionally left untouched.
            for (j = 0; j < CityTextures.FACADE_STYLES; j++)
            {
                var facadeMat:ShaderMaterial = NycFacadeMaterials.facadeStyleMaterial(j);
                if (!CityB44.replacesLegacy) addChunks(root, geos[j], facadeMat, "buildings-gb" + j, true, true);
            }

            // Batch 43 replaces this legacy ground-floor strip with createStorefrontMaterial
            // 3D shop interiors cut at each style's groundFloor height; until then the
            // G-buffer facade's own ground-floor glazing/masks render ground floors without
            // double-drawn bitmap strips. Awnings above still come from awningGeo below.

            // Batch 43: storefront interiors, reference awnings & blade signs built from NycRoofDetails streams.
            buildB43StorefrontsAndAwnings(root);

            var escapeMaterial:MeshStandardMaterial = new MeshStandardMaterial();
            // Dark wrought iron, lifted off pure black so the sun still shapes it
            // (the glass-bucket lesson: a 0.05-albedo metal with no env probe reads
            // as a hole, not as ironwork).
            escapeMaterial.color.setHex(0x3a3f46);
            escapeMaterial.roughness = 0.86;
            escapeMaterial.metalness = 0.0;
            if (!CityB44.replacesLegacy) addChunks(root, escapeGeo, escapeMaterial, "fire-escapes", true, true);

            var roofMaterial:MeshStandardMaterial = new MeshStandardMaterial();
            // 0x6f6b63 read as a black slab from the Empire State deck: a roof is
            // tar and gravel, and with no shadow term the only thing separating it
            // from the sky is its own albedo.
            // Batch 14: the cap now carries a tiling roof map (CityTextures.roof,
            // 24 m a period -- membrane strips, gravel grain, damp patches,
            // drains). The colour goes white because the map holds the albedo
            // (0x74xx base) that the old flat colour used to supply.
            roofMaterial.color.setHex(0xffffff);
            roofMaterial.roughness = 0.95;
            roofMaterial.map = CityTextures.roof();
            // _city.roofs stays the MeshStandardMaterial used by CityIsland's outer
            // island roofs; inner-island roof caps render procedural flatRoof()
            // (roofing felt rolls, tar laps, pond rings, patches) in G-buffer.
            _city.roofs = roofMaterial;
            if (!CityB44.replacesLegacy) addChunks(root, roofGeo, NycFacadeMaterials.roofFlatMaterial(), "roofs-b41-flatroof", true, true);

            // Bounds for the scene culling debug and the acceptance log.
            _city.wallTriangles = 0;
            for (j = 0; j < geos.length; j++) _city.wallTriangles += geos[j].triangleCount;
            _city.wallTriangles += roofGeo.triangleCount;
        }

        // Deterministic facade style for a surveyed building: the reference picks
        // it from b.year and the FIRST mulberry32(round(cx*31 + cz*17)) draw
        // (buildings.js:339-344). Reproduced bit-for-bit so the street mix matches.
        public static const GROUND_FLOOR_HEIGHTS:Array = [3.7, 3.5, 3.9, 3.8, 4.1, 3.6];
        public static var lastStorefrontQuadCount:int = 0;
        public static var lastAwningCount:int = 0;
        public static var lastBladeCount:int = 0;

        public static function storeyFloorHeight(style:int):Number
        {
            var k:int = style < 0 ? 0 : (style > 5 ? 5 : style);
            return Number(GROUND_FLOOR_HEIGHTS[k]);
        }

        // Exact building-details.js shopAt(x, z) integer hash (zero rand() draws).
        public static function shopAt(x:Number, z:Number):Object
        {
            var ix:int = int(Math.round(x * 4.0));
            var iz:int = int(Math.round(z * 4.0));
            var h:int = (mulberryImul(ix, int(0x9e3779b1)) ^ mulberryImul(iz, int(0x85ebca77))) | 0;
            var i:int, u:Number, r:Array = [];
            for (i = 0; i < 3; i++) {
                h = mulberryImul(h ^ (h >>> 16), int(0x7feb352d));
                h = mulberryImul(h ^ (h >>> 15), int(0x846ca68b));
                h = (h ^ (h >>> 16)) | 0;
                u = (h < 0 ? Number(h) + 4294967296.0 : Number(h)) / 4294967296.0;
                r.push(u);
            }
            return { "shop": ix + "," + iz,
                "namePick": (Math.floor(Number(r[0]) * 4096.0) + 0.5) / 4096.0,
                "seed": Math.floor(Number(r[1]) * 1000.0),
                "lit": Number(r[2]) < 0.72 };
        }
        public static function facadeStyle(cx:Number, cz:Number, year:int):int
        {
            var tone:Number = mulberry(Math.round(cx * 31 + cz * 17));
            if (year > 0 && year < 1945) return tone < 0.8 ? 0 : 1;
            if (year > 0 && year < 1980) return tone < 0.55 ? 0 : 3;
            return tone < 0.6 ? 2 : 4;
        }

        // First draw of the reference's mulberry32 PRNG (random.js).
        public static function mulberry(seed:int):Number
        {
            var a:int = (seed + 0x6d2b79f5) | 0;
            var t:int = mulberryImul(a ^ (a >>> 15), 1 | a);
            t = (t + mulberryImul(t ^ (t >>> 7), 61 | t)) ^ t;
            return ((t ^ (t >>> 14)) >>> 0) / 4294967296.0;
        }

        // 32-bit multiply with a 16-bit split (AS3 has no Math.imul; our ints wrap).
        private static function mulberryImul(a:int, b:int):int
        {
            var ah:int = (a >> 16) & 0xffff;
            var al:int = a & 0xffff;
            var bh:int = (b >> 16) & 0xffff;
            var bl:int = b & 0xffff;
            return (al * bl + (((ah * bl + al * bh) << 16) >>> 0)) | 0;
        }

        // A fresh mulberry32 stream for per-building detail placement.
        private static function roofRng(seed:int):Function
        {
            var a:int = seed | 0;
            return function():Number
            {
                a = (a + 0x6d2b79f5) | 0;
                var t:int = CityBuilder.mulberryImul(a ^ (a >>> 15), 1 | a);
                t = (t + CityBuilder.mulberryImul(t ^ (t >>> 7), 61 | t)) ^ t;
                return ((t ^ (t >>> 14)) >>> 0) / 4294967296.0;
            };
        }

        // Fire escape: a stack of iron landings on a STREET-FACING wall of a
        // pre-war masonry building, with a zig-zag stair stringer between floors
        // (README 第四批 item 3's optional second batch).
        //
        // Selection is a hash of the building INDEX, not an LCG draw and not
        // `index % n`: a rebuild is byte-identical and the choice does not move
        // when the fixture changes, and it does not comb every n-th building down
        // a block in a visible grid.
        //
        // WHICH WALL: the first version took the longest edge, which in this
        // fixture is almost always a lot-line side wall -- a magenta probe build
        // found ZERO escape pixels in the 5th Ave and Bryant Park presets. The
        // wall is now the longest edge with OPEN SPACE in front of it (a point
        // 5 m along the outward normal is not inside any footprint). With that
        // rule 1,808 of the 2,055 eligible buildings have a street wall.
        //
        // Budget: ~1 in 4 eligible (masonry, 10..60 m) buildings -- 446 stacks /
        // 2,536 landings / 25,360 triangles / 50,720 vertices, which fits ONE
        // 58,000-vertex chunk: one more static mesh (46) and one more shadow
        // caster, never a per-frame cost.
        //
        // Geometry per landing: the slab (top face + underside -- the street looks
        // UP at the underside) and two rail strips at the outer edge. One stair quad
        // per floor (from landing k down to k-1, alternating ends) gives the
        // Z-shaped ironwork the street elevation reads as a fire escape.
        private function maybeFireEscape(geo:CityGeo, ring:Array, baseY:Number, height:Number,
                                         style:int, index:int):void
        {
            if (style >= 2) return;
            if (height < 10 || height > 60) return;
            var hash:uint = ((index * 1103515245 + 12345) >>> 0);
            if (((hash >>> 22) & 255) >= 64) return;

            var n:int = ring.length / 2;
            if (n < 3) return;
            var best:int = -1;
            var bestLen:Number = 0;
            var i:int;
            for (i = 0; i < n; i++)
            {
                var j:int = (i + 1) % n;
                var ex0:Number = Number(ring[i * 2]);
                var ez0:Number = Number(ring[i * 2 + 1]);
                var ex1:Number = Number(ring[j * 2]);
                var ez1:Number = Number(ring[j * 2 + 1]);
                var edx:Number = ex1 - ex0;
                var edz:Number = ez1 - ez0;
                var elen:Number = Math.sqrt(edx * edx + edz * edz);
                if (elen < 6) continue;
                // Outward normal for a CCW ring, the same rule as CityGeo.addWall.
                var enx:Number = edz / elen;
                var enz:Number = -edx / elen;
                // Street frontage test: 5 m out from the wall must be open air.
                // blocked() also covers the building's own box, so a courtyard or
                // lot-line wall is rejected even when it is the longest edge.
                if (_data.blocked((ex0 + ex1) * 0.5 + enx * 5, (ez0 + ez1) * 0.5 + enz * 5, 0.3)) continue;
                if (elen > bestLen) { bestLen = elen; best = i; }
            }
            if (best < 0 || bestLen < 6) return;

            var i0:int = best;
            var i1:int = (best + 1) % n;
            var ax:Number = Number(ring[i0 * 2]);
            var az:Number = Number(ring[i0 * 2 + 1]);
            var bx:Number = Number(ring[i1 * 2]);
            var bz:Number = Number(ring[i1 * 2 + 1]);
            var ux:Number = (bx - ax) / bestLen;
            var uz:Number = (bz - az) / bestLen;
            // Outward normal: the same rule as CityGeo.addWall for a CCW ring.
            var nx:Number = uz;
            var nz:Number = -ux;

            var lw:Number = 2.4;
            if (lw > bestLen - 1.2) lw = bestLen - 1.2;
            if (lw < 1.6) return;
            // Off-centre by the hash so a block does not read as a row of symbols.
            var mid:Number = bestLen * (0.32 + 0.36 * (((hash >>> 8) & 255) / 255));
            var u0:Number = mid - lw * 0.5;
            var u1:Number = mid + lw * 0.5;
            if (u0 < 0.3) { u0 = 0.3; u1 = u0 + lw; }
            if (u1 > bestLen - 0.3) { u1 = bestLen - 0.3; u0 = u1 - lw; }

            var dIn:Number = 0.07;      // proud of the facade, like the storefront strip
            var dOut:Number = 1.02;     // how far the landing projects
            var dMid:Number = 0.52;     // stair plane
            var slab:Number = 0.07;     // slab thickness
            var fh:Number = CityTextures.facadeFloorH(style);

            // Landings sit at the sill line of floor 1 upward, stopping 2 m under
            // the roof.
            var yTop:Number = baseY + height - 2.0;
            var y:Number = baseY + fh + 0.95;
            if (y > yTop) return;

            var k:int = 0;
            while (y <= yTop)
            {
                // slab: top face, then underside
                geo.addQuad(
                    _fp(ax, az, ux, uz, nx, nz, u0, y, dIn),
                    _fp(ax, az, ux, uz, nx, nz, u1, y, dIn),
                    _fp(ax, az, ux, uz, nx, nz, u1, y, dOut),
                    _fp(ax, az, ux, uz, nx, nz, u0, y, dOut),
                    0, 1, 0);
                geo.addQuad(
                    _fp(ax, az, ux, uz, nx, nz, u0, y - slab, dIn),
                    _fp(ax, az, ux, uz, nx, nz, u1, y - slab, dIn),
                    _fp(ax, az, ux, uz, nx, nz, u1, y - slab, dOut),
                    _fp(ax, az, ux, uz, nx, nz, u0, y - slab, dOut),
                    0, -1, 0);
                // two rail strips at the outer edge: top rail and mid rail
                geo.addQuad(
                    _fp(ax, az, ux, uz, nx, nz, u0, y + 0.86, dOut),
                    _fp(ax, az, ux, uz, nx, nz, u1, y + 0.86, dOut),
                    _fp(ax, az, ux, uz, nx, nz, u1, y + 0.97, dOut),
                    _fp(ax, az, ux, uz, nx, nz, u0, y + 0.97, dOut),
                    nx, 0, nz);
                geo.addQuad(
                    _fp(ax, az, ux, uz, nx, nz, u0, y + 0.42, dOut),
                    _fp(ax, az, ux, uz, nx, nz, u1, y + 0.42, dOut),
                    _fp(ax, az, ux, uz, nx, nz, u1, y + 0.52, dOut),
                    _fp(ax, az, ux, uz, nx, nz, u0, y + 0.52, dOut),
                    nx, 0, nz);
                // stair stringer down to the landing below, alternating ends
                if (k > 0)
                {
                    var sgn:Number = ((k % 2) == 0) ? 1 : -1;
                    var ua:Number = (sgn > 0) ? (u0 + 0.24) : (u1 - 0.24);
                    var ub:Number = (sgn > 0) ? (u1 - 0.24) : (u0 + 0.24);
                    var yLow:Number = y - fh;
                    geo.addQuad(
                        _fp(ax, az, ux, uz, nx, nz, ua, y - 0.12, dMid),
                        _fp(ax, az, ux, uz, nx, nz, ub, yLow - 0.12, dMid),
                        _fp(ax, az, ux, uz, nx, nz, ub, yLow - 0.30, dMid),
                        _fp(ax, az, ux, uz, nx, nz, ua, y - 0.30, dMid),
                        nx, 0, nz);
                }
                y += fh;
                k++;
            }
        }

        // One point in a wall's local frame: u metres along the edge from (ax,az),
        // d metres out along the outward normal, y world height.
        private function _fp(ax:Number, az:Number, ux:Number, uz:Number, nx:Number, nz:Number,
                             u:Number, y:Number, d:Number):Vector.<Number>
        {
            return _q(ax + ux * u + nx * d, y, az + uz * u + nz * d);
        }

        // Storefront strip for one ring: the bottom STORE_HEIGHT of every wall,
        // 8 cm proud, uv run accumulating in metres so a 40 m block gets ten 4 m
        // bays. Skipped entirely on buildings too short to have a shopfront --
        // a 6 m garage rendered with a plinth + sign band looks like a kiosk.
        private function storeShell(geo:CityGeo, awn:CityGeo, ring:Array, baseY:Number, height:Number):void
        {
            if (height < 7) return;
            var band:Number = CityTextures.STORE_HEIGHT;
            if (height < band + 3) band = height - 3;
            var n:int = ring.length / 2;
            var i:int;
            var run:Number = 0;
            for (i = 0; i < n; i++)
            {
                var j:int = (i + 1) % n;
                var ax:Number = Number(ring[i * 2]);
                var az:Number = Number(ring[i * 2 + 1]);
                var bx:Number = Number(ring[j * 2]);
                var bz:Number = Number(ring[j * 2 + 1]);
                var len:Number = Math.sqrt((bx - ax) * (bx - ax) + (bz - az) * (bz - az));
                if (len < 0.05) continue;
                if (len >= 1.5)
                {
                    geo.addWall(ax, az, bx, bz, baseY, baseY + band,
                                run / CityTextures.STORE_BAY, len / CityTextures.STORE_BAY,
                                band, 0.08);
                    if (len >= AWNING_MIN_LEN) addAwnings(awn, ax, az, bx, bz, len, baseY);
                }
                run += len;
            }
        }

        // A projecting canopy over part of one shopfront wall segment.
        //
        // Every awning is THREE quads: a sloped top (wall high -> street low, so
        // rain runs off and the sun catches it), a soffit 0.12 m under it facing
        // DOWN (without it the street view sees the sun-lit top face through the
        // wall, which reads as a glowing shelf), and a front valance that hangs
        // 0.26 m below the street edge -- that strip is what you actually see from
        // under the awning, and it is where the shop's colour band would be.
        // No end caps: they are edge-on from the pavement and cost two more quads.
        //
        // Selection is deterministic (an LCG seeded once per build) at 45% of the
        // qualifying segments, so the street has awnings in runs and gaps rather
        // than on every bay like a shed.
        private function addAwnings(awn:CityGeo, ax:Number, az:Number, bx:Number, bz:Number,
                                     len:Number, baseY:Number):void
        {
            var bays:int = int(len / AWNING_CELL);
            if (bays < 1) bays = 1;
            if (bays > AWNING_MAX) bays = AWNING_MAX;
            var cell:Number = len / bays;
            var span:Number = cell - 2.4;
            if (span > AWNING_LEN) span = AWNING_LEN;
            if (span < 2.2) return;

            var ux:Number = (bx - ax) / len;
            var uz:Number = (bz - az) / len;
            // Outward normal: same rule as CityGeo.addWall.
            var nx:Number = uz;
            var nz:Number = -ux;

            // wall face, 10 cm proud of the facade (the storefront strip is 8 cm)
            var sx:Number = ax + nx * 0.10;
            var sz:Number = az + nz * 0.10;
            var yTop:Number = baseY + AWNING_TOP;
            var yOut:Number = yTop - AWNING_DROP;
            var ox:Number = nx * AWNING_PROJ;
            var oz:Number = nz * AWNING_PROJ;
            var slopeN:Number = Math.sqrt(0.9 * 0.9 + 0.45 * 0.45);

            var k:int;
            for (k = 0; k < bays; k++)
            {
                _awnRnd = (_awnRnd * 1664525 + 1013904223) >>> 0;
                if (((_awnRnd >>> 8) & 255) >= 115) continue;

                var t0:Number = k * cell + (cell - span) * 0.5;
                var t1:Number = t0 + span;
                var w0x:Number = sx + ux * t0;
                var w0z:Number = sz + uz * t0;
                var w1x:Number = sx + ux * t1;
                var w1z:Number = sz + uz * t1;

                // sloped top, normal tilted 26 deg out of vertical
                awn.addQuad(
                    _q(w0x, yTop, w0z), _q(w1x, yTop, w1z),
                    _q(w1x + ox, yOut, w1z + oz), _q(w0x + ox, yOut, w0z + oz),
                    nx * 0.45 / slopeN, 0.9 / slopeN, nz * 0.45 / slopeN);
                // soffit, facing down
                awn.addQuad(
                    _q(w0x, yTop - 0.12, w0z), _q(w0x + ox, yOut - 0.12, w0z + oz),
                    _q(w1x + ox, yOut - 0.12, w1z + oz), _q(w1x, yTop - 0.12, w1z),
                    0, -1, 0);
                // front valance
                awn.addQuad(
                    _q(w0x + ox, yOut, w0z + oz), _q(w1x + ox, yOut, w1z + oz),
                    _q(w1x + ox, yOut - AWNING_VALANCE, w1z + oz),
                    _q(w0x + ox, yOut - AWNING_VALANCE, w0z + oz),
                    nx, 0, nz);
            }
        }

        private function _q(x:Number, y:Number, z:Number):Vector.<Number>
        {
            var v:Vector.<Number> = new Vector.<Number>(3, true);
            v[0] = x;
            v[1] = y;
            v[2] = z;
            return v;
        }

        // Walls for one closed ring, with the uv run accumulating along the
        // perimeter so the window grid never stretches on a long facade.
        public static function extrudeShell(geo:CityGeo, ring:Array, y0:Number, y1:Number,
                                            periodU:Number, periodV:Number):void
        {
            var n:int = ring.length / 2;
            var i:int;
            var run:Number = 0;
            for (i = 0; i < n; i++)
            {
                var j:int = (i + 1) % n;
                var ax:Number = Number(ring[i * 2]);
                var az:Number = Number(ring[i * 2 + 1]);
                var bx:Number = Number(ring[j * 2]);
                var bz:Number = Number(ring[j * 2 + 1]);
                var len:Number = Math.sqrt((bx - ax) * (bx - ax) + (bz - az) * (bz - az));
                if (len < 0.05) continue;
                geo.addWall(ax, az, bx, bz, y0, y1, run / periodU, len / periodU, periodV);
                run += len;
            }
        }


        // Batch 42: neighbour bbox + footprint spatial hash (128 m cells) for partyWallHeight
        // (building-footprints.js:6-23; reference queries getNeighbours only for masonry i<2,
        // height <= 60, padding = 2 m). Sample points sit 1 m outside the wall along its
        // outward normal (for CCW rings outward is (dz, -dx)/len, matching addWall).
        private var _nbCellOwner:Dictionary = new Dictionary();
        private var _nbX0:Vector.<Number> = new Vector.<Number>();
        private var _nbX1:Vector.<Number> = new Vector.<Number>();
        private var _nbZ0:Vector.<Number> = new Vector.<Number>();
        private var _nbZ1:Vector.<Number> = new Vector.<Number>();

        private function buildNeighbourIndex():void
        {
            _nbCellOwner = new Dictionary();
            _nbX0 = new Vector.<Number>(); _nbX1 = new Vector.<Number>();
            _nbZ0 = new Vector.<Number>(); _nbZ1 = new Vector.<Number>();
            var n:int = _data.buildingCount;
            for (var i:int = 0; i < n; i++)
            {
                var b:Object = _data.buildings[i];
                var h:Number = Number(b["h"]);
                if (!(h > 0)) continue;
                var x0:Number = Number(b["minX"]), x1:Number = Number(b["maxX"]);
                var z0:Number = Number(b["minZ"]), z1:Number = Number(b["maxZ"]);
                if (isNaN(x0) || isNaN(z0)) {
                    var s0:Array = (b["s"] as Array)[0] as Array;
                    var r0:Array = s0[0] as Array;
                    x0 = Number.MAX_VALUE; z0 = Number.MAX_VALUE;
                    x1 = -Number.MAX_VALUE; z1 = -Number.MAX_VALUE;
                    for (var k:int = 0; k < r0.length / 2; k++) {
                        var px:Number = Number(r0[k * 2]), pz:Number = Number(r0[k * 2 + 1]);
                        if (px < x0) x0 = px; if (px > x1) x1 = px;
                        if (pz < z0) z0 = pz; if (pz > z1) z1 = pz;
                    }
                }
                _nbX0.push(x0); _nbX1.push(x1); _nbZ0.push(z0); _nbZ1.push(z1);
                var ix0:int = Math.floor((x0 - 2) / 128), ix1:int = Math.floor((x1 + 2) / 128);
                var iz0:int = Math.floor((z0 - 2) / 128), iz1:int = Math.floor((z1 + 2) / 128);
                for (var ix:int = ix0; ix <= ix1; ix++) {
                    for (var iz:int = iz0; iz <= iz1; iz++) {
                        var key:String = ix + "," + iz;
                        var list:Vector.<int> = _nbCellOwner[key] as Vector.<int>;
                        if (list == null) { list = new Vector.<int>(); _nbCellOwner[key] = list; }
                        list.push(i);
                    }
                }
            }
        }

        private function partyWallHeightLocal(selfIdx:int, ax:Number, az:Number, bx:Number, bz:Number, wallH:Number):Number
        {
            var dx:Number = bx - ax, dz:Number = bz - az;
            var length:Number = Math.sqrt(dx * dx + dz * dz);
            if (length < 0.05) return 0;
            var nx:Number = dz / length, nz:Number = -dx / length;
            var outH:Number = 0;
            var ts:Array = [0.15, 0.5, 0.85];
            for (var ti:int = 0; ti < 3; ti++) {
                var t:Number = Number(ts[ti]);
                var sx:Number = ax + dx * t + nx, sz:Number = az + dz * t + nz;
                var key:String = Math.floor(sx / 128) + "," + Math.floor(sz / 128);
                var list:Vector.<int> = _nbCellOwner[key] as Vector.<int>;
                var roof:Number = 0;
                if (list != null) {
                    for (var li:int = 0; li < list.length; li++) {
                        var k:int = list[li];
                        if (k == selfIdx) continue;
                        var b:Object = _data.buildings[k];
                        var kh:Number = Number(b["h"]);
                        if (!(kh > 0)) continue;
                        if (sx < _nbX0[k] || sx > _nbX1[k] || sz < _nbZ0[k] || sz > _nbZ1[k]) continue;
                        var shells:Array = b["s"] as Array;
                        var insideAny:Boolean = false;
                        for (var si:int = 0; si < shells.length; si++) {
                            var outer:Array = (shells[si] as Array)[0] as Array;
                            if (pointInFlatRing(outer, sx, sz)) { insideAny = true; break; }
                        }
                        if (insideAny && kh > roof) roof = kh;
                    }
                }
                if (roof <= 0) return 0;
                if (roof > outH) outH = roof;
            }
            return outH;
        }

        private static function pointInFlatRing(ring:Array, x:Number, z:Number):Boolean
        {
            var n:int = ring.length / 2;
            var inside:Boolean = false;
            var j:int = n - 1;
            for (var i:int = 0; i < n; j = i++) {
                var xi:Number = Number(ring[i * 2]), zi:Number = Number(ring[i * 2 + 1]);
                var xj:Number = Number(ring[j * 2]), zj:Number = Number(ring[j * 2 + 1]);
                if (((zi > z) != (zj > z)) && (x < (xj - xi) * (z - zi) / ((zj - zi) + 1e-12) + xi)) inside = !inside;
            }
            return inside;
        }

        // Extrude a closed CCW ring (outer) or CW hole ring with outward-facing winding
        // matching addWall, attaching aBox/aWall for nycFacadeCell footprintLocal mode.
        private function extrudeGBufferShell(geo:CityGeo, ring:Array, baseY:Number, topY:Number,
                                             height:Number, boxY:Number, seedVal:Number, isHole:Boolean,
                                             hasStorefront:Boolean, neighboursOK:Boolean, selfIdx:int, groundFloor:Number = -1.0):void
        {
            var n:int = ring.length / 2;
            for (var i:int = 0; i < n; i++) {
                var j:int = (i + 1) % n;
                var ax:Number = Number(ring[i * 2]), az:Number = Number(ring[i * 2 + 1]);
                var bx:Number = Number(ring[j * 2]), bz:Number = Number(ring[j * 2 + 1]);
                var dx:Number = bx - ax, dz:Number = bz - az;
                var width:Number = Math.sqrt(dx * dx + dz * dz);
                if (width < 0.05) continue;
                var adjacentH:Number = 0;
                if (!isHole && neighboursOK) adjacentH = partyWallHeightLocal(selfIdx, ax, az, bx, bz, height);
                var kind:int;
                if (isHole) kind = 2;            // WALL_KINDS.rear
                else if (adjacentH > 0) kind = 3; // WALL_KINDS.lotLine
                else if (hasStorefront) kind = 0; // WALL_KINDS.shop
                else kind = 1;                   // WALL_KINDS.front
                var exposedH:Number = adjacentH > 0 ? Math.max(0, topY - adjacentH) : height;
                var reverse:Boolean = (Math.abs(dz) >= Math.abs(dx) ? dz : dx) < 0;
                var alongA:Number = reverse ? 1 : 0;
                var alongB:Number = reverse ? 0 : 1;
                var wallBottom:Number = baseY;
                if (kind == 0 && groundFloor > baseY + 0.05 && topY - groundFloor > 0.05) wallBottom = groundFloor;
                geo.addFacadeWall(ax, az, bx, bz, wallBottom, topY, width, boxY, exposedH, seedVal, alongA, alongB, kind);
            }
        }

        // Ring orientation, without allocating for the common case. wantCCW
        // selects the winding a SOLID wants (walls face out) versus the one a HOLE
        // wants (walls face into the courtyard).
        public static function ccw(ring:Array, wantCCW:Boolean):Array
        {
            var n:Number = ring.length;
            var area:Number = 0;
            var i:int;
            var points:int = n / 2;
            for (i = 0; i < points; i++)
            {
                var j:int = (i + 1) % points;
                area += Number(ring[i * 2]) * Number(ring[j * 2 + 1]) - Number(ring[j * 2]) * Number(ring[i * 2 + 1]);
            }
            var isCCW:Boolean = area > 0;
            if (isCCW == wantCCW) return ring;
            var out:Array = new Array(n);
            for (i = 0; i < points; i++)
            {
                out[i * 2] = Number(ring[(points - 1 - i) * 2]);
                out[i * 2 + 1] = Number(ring[(points - 1 - i) * 2 + 1]);
            }
            return out;
        }

        // ------------------------------------------------------------------ trees

        private function buildTrees(root:Group):void
        {
            var trunks:CityGeo = new CityGeo(50000);
            // Batch 19: kerbside tree pits -- surround, soil bed and (avenues only)
            // a cast-iron ring grate at the foot of every STREET tree.
            var pitsCurb:CityGeo = new CityGeo(24000);
            var pitsSoil:CityGeo = new CityGeo(24000);
            var grates:CityGeo = new CityGeo(16000);
            // Three leaf variants, so a row of street trees is not a row of clones.
            // Each is one mesh: the palette lives in the generated tile, and a
            // material colour per tree is not available (no vertex colour).
            var KINDS:int = 3;
            var leaves:Vector.<CityGeo> = new Vector.<CityGeo>();
            var k:int;
            for (k = 0; k < KINDS; k++) leaves.push(new CityGeo(60000));

            var trees:Array = _data.trees;
            var i:int;
            for (i = 0; i + 1 < trees.length; i += 2)
            {
                var x:Number = Number(trees[i]);
                var z:Number = Number(trees[i + 1]);
                // A curbside pit only: the tree must stand on a block, outside every
                // park, within 5 m of that block's curb ring. The reference snaps
                // its surveyed street trees onto the sidewalk (placeStreetTrees);
                // this filter is the same idea on our stride-sampled fixture.
                var pb:int = _inPark2(x, z) ? -1 : _blockAt(x, z);
                if (pb >= 0 && _ringDist(_data.blocks[pb] as Array, x, z) <= 5.0)
                {
                    // rotation 0 (long axis z) on an avenue, 90 degrees on a cross
                    // street -- whichever centreline is nearer.
                    var onAve:Boolean = _nearAvenue(x) <= _nearStreet(z);
                    if (onAve)
                    {
                        pitsCurb.addBox(x, City.SIDEWALK_Y - 0.03, z, 1.7, 0.22, 2.6, 0);
                        pitsSoil.addBox(x, City.SIDEWALK_Y - 0.02, z, 1.35, 0.23, 2.25, 0);
                        grates.addRing(x, z, 0.24, 0.82, City.SIDEWALK_Y + 0.005, 12);
                    }
                    else
                    {
                        pitsCurb.addBox(x, City.SIDEWALK_Y - 0.03, z, 2.6, 0.22, 1.7, 0);
                        pitsSoil.addBox(x, City.SIDEWALK_Y - 0.02, z, 2.25, 0.23, 1.35, 0);
                    }
                }
                // Deterministic size jitter from the position: same tree, same size.
                var seed:Number = (x * 12.9898 + z * 78.233) % 6.2831853;
                // P1: 1.15x taller than the first pass -- a Manhattan street tree
                // tops out around 8-9 m, above the 6 m lamp posts; the old canopies
                // sat below every lamp.
                var size:Number = (0.85 + 0.3 * ((Math.sin(seed) + 1) * 0.5)) * 1.15;
                var trunkH:Number = 3.2 * size;
                var radius:Number = 2.1 * size;
                trunks.addPrism(x, z, City.SIDEWALK_Y, City.SIDEWALK_Y + trunkH + 1.4 * size,
                                0.22 * size, 5);

                // Canopy = two stacked crowns of three crossed alpha-tested billboards,
                // plus one horizontal cap. Four flat quads read as a paper cut-out when
                // the light comes from one side: every leaf texel is lit by the same
                // normal, so the silhouette has no volume and the underside is as bright
                // as the top. A second, smaller crown sitting 0.62 of a radius higher
                // gives the silhouette a shoulder -- the upper mass catches the sun and
                // the lower one falls into its own shadowed band -- which is the thing
                // the reference build's street trees have and ours did not. Cost: 14
                // triangles per tree instead of 8 (17k across the whole city).
                var kind:int = int(Math.abs((x * 7.3 + z * 3.1)) ) % KINDS;
                var geo:CityGeo = leaves[kind];
                var cy:Number = City.SIDEWALK_Y + trunkH + 2.2 * size;
                var rr:Number = radius * 1.25;
                var hh:Number = radius * 1.15;
                var q:int;
                var layer:int;
                for (layer = 0; layer < 2; layer++)
                {
                    var ly:Number = cy + ((layer == 0) ? 0 : hh * 0.62);
                    var lr:Number = (layer == 0) ? rr : rr * 0.74;
                    var lh:Number = (layer == 0) ? hh : hh * 0.80;
                    // The upper crown is turned 60 degrees so its quads do not sit
                    // directly above the lower ones -- stacked on the same angles the
                    // two layers aliased into a single cross when seen from the street.
                    // P1: four crossed cards per layer instead of three (90 degrees
                    // apart, upper layer offset 45 degrees from the lower): a
                    // three-card crown has a visible paper-thin direction from the
                    // pavement, four does not. 18 triangles per tree vs 14.
                    var spin:Number = (layer == 0) ? 0 : 0.7853982;
                    for (q = 0; q < 4; q++)
                    {
                        var a:Number = seed + spin + q * 1.5707963;   // 90 degrees apart
                        var ux:Number = Math.cos(a) * lr;
                        var uz:Number = Math.sin(a) * lr;
                        staticQuad(geo,
                                   x - ux, ly - lh, z - uz,
                                   x + ux, ly - lh, z + uz,
                                   x + ux, ly + lh, z + uz,
                                   x - ux, ly + lh, z - uz);
                    }
                }
                // Horizontal cap: without it a canopy seen from above (helicopter,
                // ESB deck) collapses to a cross of thin lines.
                staticQuad(geo,
                           x - rr, cy + hh * 0.55, z - rr,
                           x + rr, cy + hh * 0.55, z - rr,
                           x + rr, cy + hh * 0.55, z + rr,
                           x - rr, cy + hh * 0.55, z + rr);
            }

            var bark:MeshStandardMaterial = new MeshStandardMaterial();
            bark.color.setHex(0x54443a);
            bark.roughness = 0.95;
            addChunks(root, trunks, bark, "trunks", false, true);

            for (k = 0; k < KINDS; k++)
            {
                var foliage:MeshStandardMaterial = new MeshStandardMaterial();
                foliage.color.setHex(0xffffff);
                foliage.roughness = 0.9;
                foliage.map = CityTextures.leaves(k);
                // Cut-out: keeps the foliage in the OPAQUE pass (no sorting, depth
                // writes on) while discarding the transparent texels.
                foliage.alphaTest = 0.45;
                foliage.side = MeshStandardMaterial.DoubleSide;
                _city.treeLeaves.push(foliage);
                addChunks(root, leaves[k], foliage, "leaves" + k, false, true);
            }

            var pitCurbMat:MeshStandardMaterial = new MeshStandardMaterial();
            pitCurbMat.color.setHex(0x484642);
            pitCurbMat.roughness = 0.88;
            addChunks(root, pitsCurb, pitCurbMat, "tree-pit-curb", false, true);

            var pitSoilMat:MeshStandardMaterial = new MeshStandardMaterial();
            pitSoilMat.color.setHex(0x241c14);
            pitSoilMat.roughness = 0.96;
            addChunks(root, pitsSoil, pitSoilMat, "tree-pit-soil", false, true);

            var grateMat:MeshStandardMaterial = new MeshStandardMaterial();
            grateMat.color.setHex(0xffffff);
            grateMat.map = CityTextures.grate();
            grateMat.roughness = 0.68;
            grateMat.metalness = 0.45;
            addChunks(root, grates, grateMat, "tree-grate", false, true);
        }

        // A foliage quad. The normal is UP, not the quad's own normal: three
        // billboards at 120 degrees would otherwise catch the sun on one and fall
        // into shadow on the next, and the canopy reads as three lit stripes. With
        // a uniform up-facing normal the whole cluster is lit like a dome, which is
        // much closer to how a real canopy presents itself. Winding is irrelevant
        // here because the material is DoubleSide.
        private function staticQuad(geo:CityGeo, ax:Number, ay:Number, az:Number,
                                    bx:Number, by:Number, bz:Number,
                                    cx:Number, cy:Number, cz:Number,
                                    dx:Number, dy:Number, dz:Number):void
        {
            var nx:Number = 0;
            var ny:Number = 1;
            var nz:Number = 0;
            var a:Vector.<Number> = new Vector.<Number>(3);
            var b:Vector.<Number> = new Vector.<Number>(3);
            var c:Vector.<Number> = new Vector.<Number>(3);
            var d:Vector.<Number> = new Vector.<Number>(3);
            a[0] = ax; a[1] = ay; a[2] = az;
            b[0] = bx; b[1] = by; b[2] = bz;
            c[0] = cx; c[1] = cy; c[2] = cz;
            d[0] = dx; d[1] = dy; d[2] = dz;
            geo.addQuad(a, b, c, d, nx, ny, nz);
        }

        private function buildBillboards(root:Group):void
        {
            var slots:Array = [
                [-40,  1, 11, 12, 17, 0], [-46, -1, 14, 16, 20, 1], [-96,  1, 10, 20, 22, 2],
                [-104, -1, 18, 12, 16, 3], [-152, 1, 12, 14, 18, 4], [-158, -1, 9, 22, 24, 0],
                [-214, 1, 15, 13, 17, 1], [-222, -1, 11, 18, 21, 2], [-268, 1, 9, 16, 19, 3],
                [-276, -1, 13, 15, 18, 4]
            ];
            // Keep 5 legacy materials for CityLandmarks._initBillboards contract (never drawn).
            for (var k:int = 0; k < 5; k++) {
                var legacy:MeshBasicMaterial = new MeshBasicMaterial();
                legacy.map = new Texture(CityTextures.billboardTile(k));
                legacy.fog = true;
                _city.billboards.push(legacy);
            }
            var pos:Vector.<Number> = new Vector.<Number>();
            var nrm:Vector.<Number> = new Vector.<Number>();
            var uv:Vector.<Number> = new Vector.<Number>();
            var ch:Vector.<Number> = new Vector.<Number>();
            var idx:Vector.<Number> = new Vector.<Number>();
            var countQ:int = 0;
            for (var i:int = 0; i < slots.length; i++) {
                var slot:Array = slots[i] as Array;
                var z:Number = Number(slot[0]), side:Number = Number(slot[1]);
                var y0:Number = Number(slot[2]), hgt:Number = Number(slot[3]), wid:Number = Number(slot[4]);
                var x:Number = TS_AVE_X + side * 12.0, bestX:Number = 0, bestD:Number = 1e9, bestBi:int = -1;
                for (var bi:int = 0; bi < _data.buildingCount; bi++) {
                    if (CityLandmarks.isReserved(_data.minX[bi], _data.minZ[bi], _data.maxX[bi], _data.maxZ[bi])) continue;
                    if (_data.minZ[bi] > z + 1 || _data.maxZ[bi] < z - 1) continue;
                    var face:Number = (side > 0) ? _data.minX[bi] : _data.maxX[bi];
                    var dist:Number = Math.abs(face - TS_AVE_X);
                    if (dist < 7 || dist > 34) continue;
                    if (dist < bestD) { bestD = dist; bestX = face - side * 0.35; bestBi = bi; }
                }
                if (bestBi < 0) continue;
                x = bestX;
                var bz0:Number = _data.minZ[bestBi] + 1.0, bz1:Number = _data.maxZ[bestBi] - 1.0;
                var bH:Number = Number((_data.buildings[bestBi] as Object)["h"]);
                var z0:Number = z - wid * 0.5, z1:Number = z + wid * 0.5;
                if (z0 < bz0) z0 = bz0;
                if (z1 > bz1) z1 = bz1;
                if (z1 - z0 < wid * 0.35) continue;
                if (y0 + hgt > bH - 1.0) hgt = bH - 1.0 - y0;
                if (hgt < 5) continue;
                var nx:Number = -side;
                var scrW:Number = z1 - z0;
                var asp:Number = scrW / hgt;
                var bucket:int = 0;
                if (Math.abs(asp - 1.36) < Math.abs(asp - 2.0)) bucket = Math.abs(asp - 1.36) < Math.abs(asp - 0.62) ? 1 : 2;
                else bucket = Math.abs(asp - 2.0) < Math.abs(asp - 0.62) ? 0 : 2;
                var ci:int = bucket * 4 + (countQ % 4);
                // Viewer right on screen = (nz, 0, -nx) -> for nx=-1 is +z, for nx=+1 is -z.
                var tz:Number = -nx;
                var lx:Number = x, lz:Number = z - tz * (scrW * 0.5), rx:Number = x, rz:Number = z + tz * (scrW * 0.5);
                var baseV:int = pos.length / 3;
                // A bottom-left, B bottom-right, C top-right, D top-left
                pos.push(lx, y0, lz, rx, y0, rz, rx, y0 + hgt, rz, lx, y0 + hgt, lz);
                for (var v:int = 0; v < 4; v++) { nrm.push(nx, 0, 0); ch.push(ci); }
                uv.push(0, 0, 1, 0, 1, 1, 0, 1);
                idx.push(baseV, baseV + 1, baseV + 2, baseV, baseV + 2, baseV + 3);
                countQ++;
            }
            if (countQ == 0) return;
            var g:BufferGeometry = new BufferGeometry();
            g.setAttribute("position", new BufferAttribute(pos, 3));
            g.setAttribute("normal", new BufferAttribute(nrm, 3));
            g.setAttribute("uv", new BufferAttribute(uv, 2));
            g.setAttribute("aChannel", new BufferAttribute(ch, 1));
            g.setIndex(new BufferAttribute(idx, 1));
            g.computeBoundingSphere();
            var m:Mesh = new Mesh(g, NycFacadeMaterials.billboardLedMaterial());
            m.name = "billboards-led-b43";
            m.castShadow = false;
            m.receiveShadow = false;
            m.frustumCulled = false;
            root.add(m);
            _city.drawMeshes++;
            trace("[CityBuilder] b43 Times Square LED screens: " + countQ + " quads in 1 forward draw");
        }

        // Batch 43 storefront quads (shop-interiors.js) + exact awnings and blade signs.
        private function buildB43StorefrontsAndAwnings(root:Group):void
        {
            var shopGeo:CityGeo = new CityGeo(50000);
            shopGeo.enableShopAttrs();
            var quads:int = 0;
            for (var i:int = 0; i < _data.buildingCount; i++) {
                var b:Object = _data.buildings[i];
                if (CityLandmarks.isReserved(_data.minX[i], _data.minZ[i], _data.maxX[i], _data.maxZ[i])) continue;
                var height:Number = Number(b["h"]);
                var hasSf:Boolean = b["storefronts"] != null ? Boolean(b["storefronts"]) : false;
                if (!hasSf || height <= 0) continue;
                var cxFoot:Number = (_data.minX[i] + _data.maxX[i]) * 0.5, czFoot:Number = (_data.minZ[i] + _data.maxZ[i]) * 0.5;
                var style:int = facadeStyle(cxFoot, czFoot, int(b["y"]));
                var groundFloor:Number = storeyFloorHeight(style);
                var topY:Number = City.SIDEWALK_Y + height;
                if (topY - groundFloor < 0.05) continue;
                var neighboursOK:Boolean = style < 2 && height <= 60;
                var shells:Array = b["s"] as Array;
                if (shells == null || shells.length == 0) continue;
                var outer:Array = ccw((shells[0] as Array)[0] as Array, true);
                var n:int = outer.length / 2;
                for (var k:int = 0; k < n; k++) {
                    var j:int = (k + 1) % n;
                    var ax:Number = Number(outer[k * 2]), az:Number = Number(outer[k * 2 + 1]);
                    var bx:Number = Number(outer[j * 2]), bz:Number = Number(outer[j * 2 + 1]);
                    var dx:Number = bx - ax, dz:Number = bz - az;
                    var width:Number = Math.sqrt(dx * dx + dz * dz);
                    if (width < 0.05) continue;
                    var adjacentH:Number = neighboursOK ? partyWallHeightLocal(i, ax, az, bx, bz, height) : 0;
                    if (adjacentH > 0) continue;
                    var units:int = Math.max(int(Math.round(width / 7.5)), 1);
                    var shopWidth:Number = width / units;
                    for (var u:int = 0; u < units; u++) {
                        var x0:Number = ax + dx * u / units, z0:Number = az + dz * u / units;
                        var x1:Number = ax + dx * (u + 1) / units, z1:Number = az + dz * (u + 1) / units;
                        var sh:Object = shopAt((x0 + x1) * 0.5, (z0 + z1) * 0.5);
                        var hasAw:Number = NycRoofDetails.lastAwningShops[String(sh["shop"])] != null ? 1.0 : 0.0;
                        shopGeo.addShopQuad(x0, z0, x1, z1, City.SIDEWALK_Y, groundFloor, shopWidth,
                            Number(sh["seed"]), Number(sh["namePick"]), sh["lit"] ? 1.0 : 0.0, hasAw);
                        quads++;
                    }
                }
            }
            lastStorefrontQuadCount = quads;
            var b43ShopM:Material = NycFacadeMaterials.storefrontMaterial();
            if (!CityB44.replacesLegacy) addChunks(root, shopGeo, b43ShopM, "storefronts-b43", false, true);

            // Awning instances (ref storefront-details.js awningGeometry + wallAnchor).
            var list:Array = NycRoofDetails.lastAwnings;
            var palette:Array = [0x8e1b23, 0x1d5236, 0x1f3561, 0x5a1626, 0x1d1d20, 0xc8641e, 0xd9a52a, 0x2456a6];
            var palLin:Array = [];
            for (var p:int = 0; p < palette.length; p++) palLin.push(NycFacadeMaterials.srgbHexToLinearArray(uint(palette[p])));
            var nAw:int = Math.min(list.length, 90000);
            var aXf:Vector.<Number> = new Vector.<Number>();
            var aSz:Vector.<Number> = new Vector.<Number>();
            var aCol:Vector.<Number> = new Vector.<Number>();
            var aStyle:Vector.<Number> = new Vector.<Number>();
            var bXf:Vector.<Number> = new Vector.<Number>();
            var bSz:Vector.<Number> = new Vector.<Number>();
            var bCol:Vector.<Number> = new Vector.<Number>();
            var bSign:Vector.<Number> = new Vector.<Number>();
            for (var a:int = 0; a < nAw; a++) {
                var rec:Object = list[a];
                var wx:Number = Number(rec["x"]), wz:Number = Number(rec["z"]), wy:Number = Number(rec["y"]);
                var ry:Number = Number(rec["ry"]), dd:Number = Number(rec["d"]);
                var ci2:int = int(rec["colorIdx"]) % 8; if (ci2 < 0) ci2 += 8;
                var lc:Array = palLin[ci2] as Array;
                var nameRow:Number = Math.floor(Number(rec["namePick"]) * 32.0);
                nameRow = Math.max(0, Math.min(31, nameRow));
                var litB:Boolean = Boolean(rec["lit"]);
                aXf.push(wx, wy, wz, ry);
                aSz.push(1.0, 1.0, dd, 0.0);
                aCol.push(Number(lc[0]), Number(lc[1]), Number(lc[2]), 0.0);
                aStyle.push(nameRow, rec["stripes"] ? 1.0 : 0.0, (rec["backlit"] && litB) ? 1.0 : 0.0, dd);
                var bladeSide:int = int(rec["blade"]);
                if (bladeSide != 0) {
                    var nxB:Number = Math.cos(ry), nzB:Number = -Math.sin(ry);
                    var alongB:Number = bladeSide * (dd * 0.5 - 0.05);
                    var outB:Number = 0.15 + 0.6 * 0.5;
                    bXf.push(wx + nxB * outB - nzB * alongB, wy + 0.2 + 0.9 * 0.5, wz + nzB * outB + nxB * alongB, ry);
                    bSz.push(0.6, 0.9, 0.07, 0.0);
                    bCol.push(Number(lc[0]), Number(lc[1]), Number(lc[2]), 0.0);
                    bSign.push(nameRow, litB ? 1.0 : 0.0, 0.0, 0.0);
                }
            }
            lastAwningCount = aXf.length >> 2;
            lastBladeCount = bXf.length >> 2;
            var awUnit:BufferGeometry = buildAwningUnitGeo();
            addB43InstancedMesh(root, awUnit, NycFacadeMaterials.awningMaterial(), "shop-awnings-b43", aXf, aSz,
                ["aAwnCol", "aAwnStyle"], [aCol, aStyle], buildAwnPartPerVertex(nAw));
            var blUnit:BufferGeometry = buildUnitBoxB43Geo();
            addB43InstancedMesh(root, blUnit, NycFacadeMaterials.bladeMaterial(), "shop-blades-b43", bXf, bSz,
                ["aBladeCol", "aBladeInfo"], [bCol, bSign]);
            trace("[CityBuilder] b43 storefront quads=" + quads + " awnings=" + lastAwningCount + " blades=" + lastBladeCount);
        }

        private function addB43InstancedMesh(root:Group, unit:BufferGeometry, material:Material, name:String,
                                             xf:Vector.<Number>, size:Vector.<Number>, extraNames:Array, extraArrs:Array,
                                             perVertexColor:Vector.<Number> = null):void
        {
            var nInst:int = size.length >> 2;
            if (nInst == 0) return;
            var geo:BufferGeometry = unit;
            var xa:BufferAttribute = new BufferAttribute(xf, 4); xa.divisor = 1;
            geo.setAttribute("iXform", xa);
            var sa:BufferAttribute = new BufferAttribute(size, 4); sa.divisor = 1;
            geo.setAttribute("iSize", sa);
            if (perVertexColor != null) {
                geo.setAttribute("iColor", new BufferAttribute(perVertexColor, 4)); // divisor 0: per-vertex iColor.x = awnPart
            } else {
                var col:Vector.<Number> = new Vector.<Number>(nInst * 4, false);
                for (var i:int = 0; i < col.length; i++) col[i] = 1.0;
                var ca:BufferAttribute = new BufferAttribute(col, 4); ca.divisor = 1;
                geo.setAttribute("iColor", ca);
            }
            for (var e:int = 0; e < extraNames.length; e++) {
                var ea:BufferAttribute = new BufferAttribute(extraArrs[e] as Vector.<Number>, 4);
                ea.divisor = 1;
                geo.setAttribute(String(extraNames[e]), ea);
            }
            var mesh:Mesh = new Mesh(geo, material);
            mesh.name = name;
            mesh.castShadow = false;
            mesh.receiveShadow = true;
            mesh.frustumCulled = false;
            root.add(mesh);
            _city.drawMeshes++;
        }

        private function buildAwnPartPerVertex(vertCountSrc:int):Vector.<Number>
        {
            // Unit awning geometry has 16 vertices (4 quads of 4); divisor 0 repeats it for every instance.
            var parts:Array = [0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 2, 2, 2, 2];
            var out:Vector.<Number> = new Vector.<Number>(parts.length * 4, false);
            for (var i:int = 0; i < parts.length; i++) { out[i * 4] = Number(parts[i]); out[i * 4 + 3] = 1.0; }
            return out;
        }
        private function buildAwningUnitGeo():BufferGeometry
        {
            var outA:Number = 1.4, lowA:Number = -0.7, hemA:Number = lowA - 0.28;
            var pos:Vector.<Number> = new Vector.<Number>(), nrm:Vector.<Number> = new Vector.<Number>();
            var uv:Vector.<Number> = new Vector.<Number>(), part:Vector.<Number> = new Vector.<Number>(), idx:Vector.<Number> = new Vector.<Number>();
            var quads:Array = [
                { c: [[0, 0, -0.5], [0, 0, 0.5], [outA, lowA, 0.5], [outA, lowA, -0.5]], uv: [[0, 0], [1, 0], [1, 1], [0, 1]], p: 0 },
                { c: [[outA, lowA, -0.5], [outA, lowA, 0.5], [outA, hemA, 0.5], [outA, hemA, -0.5]], uv: [[0, 0], [1, 0], [1, 1], [0, 1]], p: 1 },
                { c: [[0, 0, -0.5], [outA, lowA, -0.5], [outA, hemA, -0.5], [0, lowA, -0.5]], uv: null, p: 2 },
                { c: [[0, 0, 0.5], [outA, lowA, 0.5], [outA, hemA, 0.5], [0, lowA, 0.5]], uv: null, flip: true, p: 2 }
            ];
            for (var q:int = 0; q < quads.length; q++) {
                var qo:Object = quads[q] as Object;
                var cs:Array = (qo["c"] as Array).concat();
                var uvs:Array = qo["uv"] != null ? (qo["uv"] as Array).concat() : null;
                if (uvs == null) {
                    uvs = [];
                    for (var ci:int = 0; ci < 4; ci++) uvs.push([Number(cs[ci][0]) / outA, Number(cs[ci][1]) / hemA]);
                }
                if (qo["flip"] === true) { cs.reverse(); uvs.reverse(); }
                var p0:Array = cs[0] as Array, p1:Array = cs[1] as Array, p2:Array = cs[2] as Array;
                var e1x:Number = Number(p1[0]) - Number(p0[0]), e1y:Number = Number(p1[1]) - Number(p0[1]), e1z:Number = Number(p1[2]) - Number(p0[2]);
                var e2x:Number = Number(p2[0]) - Number(p0[0]), e2y:Number = Number(p2[1]) - Number(p0[1]), e2z:Number = Number(p2[2]) - Number(p0[2]);
                var fnx:Number = e1y * e2z - e1z * e2y, fny:Number = e1z * e2x - e1x * e2z, fnz:Number = e1x * e2y - e1y * e2x;
                var fl:Number = Math.sqrt(fnx * fnx + fny * fny + fnz * fnz) || 1.0;
                fnx /= fl; fny /= fl; fnz /= fl;
                var baseV:int = pos.length / 3;
                for (var k:int = 0; k < 4; k++) {
                    pos.push(Number(cs[k][0]), Number(cs[k][1]), Number(cs[k][2]));
                    nrm.push(fnx, fny, fnz);
                    uv.push(Number(uvs[k][0]), Number(uvs[k][1]));
                    part.push(Number(qo["p"]));
                }
                idx.push(baseV, baseV + 1, baseV + 2, baseV, baseV + 2, baseV + 3);
            }
            var g:BufferGeometry = new BufferGeometry();
            g.setAttribute("position", new BufferAttribute(pos, 3));
            g.setAttribute("normal", new BufferAttribute(nrm, 3));
            g.setAttribute("uv", new BufferAttribute(uv, 2));
            g.setIndex(new BufferAttribute(idx, 1));
            g.computeBoundingSphere();
            return g;
        }

        private function buildUnitBoxB43Geo():BufferGeometry
        {
            var pos:Vector.<Number> = new Vector.<Number>(), nrm:Vector.<Number> = new Vector.<Number>();
            var uv:Vector.<Number> = new Vector.<Number>(), idx:Vector.<Number> = new Vector.<Number>();
            var faces:Array = [
                { n: [1, 0, 0], c: [[0.5, -0.5, 0.5], [0.5, -0.5, -0.5], [0.5, 0.5, -0.5], [0.5, 0.5, 0.5]] },
                { n: [-1, 0, 0], c: [[-0.5, -0.5, -0.5], [-0.5, -0.5, 0.5], [-0.5, 0.5, 0.5], [-0.5, 0.5, -0.5]] },
                { n: [0, 1, 0], c: [[-0.5, 0.5, 0.5], [0.5, 0.5, 0.5], [0.5, 0.5, -0.5], [-0.5, 0.5, -0.5]] },
                { n: [0, -1, 0], c: [[-0.5, -0.5, -0.5], [0.5, -0.5, -0.5], [0.5, -0.5, 0.5], [-0.5, -0.5, 0.5]] },
                { n: [0, 0, 1], c: [[-0.5, -0.5, 0.5], [0.5, -0.5, 0.5], [0.5, 0.5, 0.5], [-0.5, 0.5, 0.5]] },
                { n: [0, 0, -1], c: [[0.5, -0.5, -0.5], [-0.5, -0.5, -0.5], [-0.5, 0.5, -0.5], [0.5, 0.5, -0.5]] }
            ];
            for (var f:int = 0; f < 6; f++) {
                var fo:Object = faces[f] as Object, nn:Array = fo["n"] as Array, cc:Array = fo["c"] as Array;
                var b0:int = pos.length / 3;
                for (var k:int = 0; k < 4; k++) {
                    pos.push(Number(cc[k][0]), Number(cc[k][1]), Number(cc[k][2]));
                    nrm.push(Number(nn[0]), Number(nn[1]), Number(nn[2]));
                    uv.push(k % 2, k < 2 ? 0 : 1);
                }
                idx.push(b0, b0 + 1, b0 + 2, b0, b0 + 2, b0 + 3);
            }
            var g:BufferGeometry = new BufferGeometry();
            g.setAttribute("position", new BufferAttribute(pos, 3));
            g.setAttribute("normal", new BufferAttribute(nrm, 3));
            g.setAttribute("uv", new BufferAttribute(uv, 2));
            g.setIndex(new BufferAttribute(idx, 1));
            g.computeBoundingSphere();
            return g;
        }

        // Empire State crown: three setbacks and a mast on the tallest roof near
        // the Empire State's block, tinted by City.setNight. The fixture already
        // carries the tower itself; what is missing is the lit lantern, and that is
        // the silhouette New Yorkers actually recognise from a distance.
        private function buildCrown(root:Group):void
        {
            var targetX:Number = 201;
            var targetZ:Number = -46;
            var best:int = -1;
            var bestH:Number = 0;
            var i:int;
            var count:int = _data.buildingCount;
            for (i = 0; i < count; i++)
            {
                if (CityLandmarks.isReserved(_data.minX[i], _data.minZ[i],
                                             _data.maxX[i], _data.maxZ[i])) continue;
                var h:Number = Number((_data.buildings[i] as Object)["h"]);
                var cbx:Number = (_data.minX[i] + _data.maxX[i]) * 0.5;
                var cbz:Number = (_data.minZ[i] + _data.maxZ[i]) * 0.5;
                if (Math.abs(cbx - targetX) > 260 || Math.abs(cbz - targetZ) > 260) continue;
                if (h > bestH) { bestH = h; best = i; }
            }
            if (best < 0) return;

            var cx:Number = (_data.minX[best] + _data.maxX[best]) * 0.5;
            var cz:Number = (_data.minZ[best] + _data.maxZ[best]) * 0.5;
            var roof:Number = Number((_data.buildings[best] as Object)["y"]) + bestH;

            var geo:CityGeo = new CityGeo(8000);
            // Setbacks: each stage is 60% of the last, 9 m tall.
            var w:Number = 26;
            var y:Number = roof;
            var stage:int;
            for (stage = 0; stage < 3; stage++)
            {
                geo.addBox(cx, y + 4.5, cz, w, 9, w, 0.7853982);
                y += 9;
                w *= 0.62;
            }
            // Mast.
            geo.addBox(cx, y + 21, cz, 2.2, 42, 2.2, 0);

            var crown:MeshBasicMaterial = new MeshBasicMaterial();
            crown.color.setHex(0xb9b2a4);
            crown.fog = true;
            _city.crown = crown;
            addChunks(root, geo, crown, "crown", false, false);
        }

        // ---- batch 19: subway entrance -----------------------------------------
        // The reference builds each entrance from createSubwayEntranceParts()
        // (street-props.js:43-130): a 2.1 x 1.22 x 6.2 frame of grey rails and
        // green posts, six atlas planes (rail decal, painted stairwell, the
        // "Subway" sign front and back) and two green/cream globe lamps on one
        // 2.07 m front post. Placement is subway-entrances.js:createSubwayEntrances
        // -- the surveyed MTA point is nudged onto a block's sidewalk inside a
        // 12 m disk, box-collision tested against buildings and earlier entrances,
        // and yawed to the nearest curb edge.
        private static const SUB_HW:Number = 1.26;
        private static const SUB_HL:Number = 3.21;

        private var _subSites:Array = null;

        private function buildSubway(root:Group):void
        {
            var sites:Array = subwaySites();
            trace("[CityBuilder] subway: " + sites.length + " of "
                  + (_data.subway.length / 2) + " MTA entrances fitted");
            if (sites.length == 0) return;

            var frame:CityGeo = new CityGeo(20000);
            var greenGeo:CityGeo = new CityGeo(20000);
            var stepGeo:CityGeo = new CityGeo(4000);
            var darkGeo:CityGeo = new CityGeo(4000);
            var details:CityGeo = new CityGeo(12000);
            var globeTop:CityGeo = new CityGeo(4000);
            var globeBot:CityGeo = new CityGeo(4000);

            var i:int;
            for (i = 0; i < sites.length; i++)
            {
                var s:Object = sites[i];
                // ---- structure (local y = 0 is the sidewalk top)
                _siteBox(frame, s, 0, -0.39, 0, 2.1, 1.22, 6.2);
                var sgn:int;
                for (sgn = -1; sgn <= 1; sgn += 2)
                {
                    var rx:Number = sgn * 0.98;
                    _siteBox(frame, s, rx, 0.285, 0, 0.14, 0.13, 6.2);
                    _siteBox(greenGeo, s, rx, 1.32, 2.98, 0.09, 2.07, 0.09);
                    _siteBox(greenGeo, s, rx, 0.84, -2.98, 0.09, 1.12, 0.09);
                    _siteBox(greenGeo, s, rx, 0.84, 0, 0.09, 1.12, 0.09);
                    _siteBox(greenGeo, s, rx, 0.46, 0, 0.07, 0.065, 6.02);
                    _siteBox(greenGeo, s, rx, 1.37, 0, 0.07, 0.065, 6.02);
                }
                _siteBox(frame, s, 0, 0.285, -3.03, 1.96, 0.13, 0.14);
                _siteBox(greenGeo, s, 0, 0.46, -2.98, 2.02, 0.065, 0.07);
                _siteBox(greenGeo, s, 0, 1.37, -2.98, 2.02, 0.065, 0.07);
                _siteBox(stepGeo, s, 0, 0.26, 2.98, 1.78, 0.08, 0.24);
                _siteBox(darkGeo, s, 0, 1.66, -2.98, 1.9, 0.42, 0.09);

                // ---- atlas planes: [left, top, w, h] in uv, the same rects the
                // reference passes to atlasPlane().
                _atlasPlane(details, s, 5.94, 0.88, 0, 0.008, 1, 0.234, 0.98, 0.915, 0, 0, Math.PI / 2);
                _atlasPlane(details, s, 5.94, 0.88, 0, 0.008, 1, 0.234, -0.98, 0.915, 0, 0, Math.PI / 2);
                _atlasPlane(details, s, 1.88, 0.88, 0, 0.008, 0.316, 0.234, 0, 0.915, -2.98, 0, 0);
                _atlasPlane(details, s, 1.81, 5.92, 0.008, 0.266, 0.477, 0.469, 0, 0.235, 0, -Math.PI / 2, 0);
                _atlasPlane(details, s, 1.86, 0.4, 520 / 1024, 264 / 1024, 504 / 1024, 108 / 1024,
                            0, 1.66, -2.926, 0, 0);
                _atlasPlane(details, s, 1.86, 0.4, 520 / 1024, 264 / 1024, 504 / 1024, 108 / 1024,
                            0, 1.66, -3.034, 0, Math.PI);

                // ---- globes: upper half green, lower half cream, radius 0.23
                for (sgn = -1; sgn <= 1; sgn += 2)
                {
                    _siteDome(globeTop, s, sgn * 0.98, 2.57, 2.98, true);
                    _siteDome(globeBot, s, sgn * 0.98, 2.57, 2.98, false);
                }
            }

            addChunks(root, frame, _stdMat(0x777c78, 0.64, 0.35, false), "subway-frame", true, true);
            addChunks(root, greenGeo, _stdMat(0x254938, 0.64, 0.35, false), "subway-green", true, true);
            addChunks(root, stepGeo, _stdMat(0xa5aaa5, 0.64, 0.35, false), "subway-step", true, true);
            addChunks(root, darkGeo, _stdMat(0x151a18, 0.64, 0.35, false), "subway-dark", true, true);

            var detailMat:MeshStandardMaterial = new MeshStandardMaterial();
            detailMat.name = "subway-details";
            detailMat.map = CityTextures.subwayAtlas();
            detailMat.roughness = 0.8;
            detailMat.alphaTest = 0.1;
            detailMat.side = MeshStandardMaterial.DoubleSide;
            addChunks(root, details, detailMat, "subway-details", true, true);

            var globeA:MeshStandardMaterial = new MeshStandardMaterial();
            globeA.color.setHex(0x3b9761);
            globeA.roughness = 0.4;
            globeA.emissive.setHex(0xb7d9ba);
            globeA.emissiveIntensity = 0.18;
            addChunks(root, globeTop, globeA, "subway-globe-top", false, false);

            var globeB:MeshStandardMaterial = new MeshStandardMaterial();
            globeB.color.setHex(0xe2e6ce);
            globeB.roughness = 0.4;
            globeB.emissive.setHex(0xb7d9ba);
            globeB.emissiveIntensity = 0.18;
            addChunks(root, globeBot, globeB, "subway-globe-bottom", false, false);
        }

        // ---- batch 19: NYC hot dog / halal carts -------------------------------
        // Ten corners in the reference's old (pre-grid-mapping) frame
        // (street-details.js:738-750). fromOldFrame() has been evaluated for each
        // (city-config.js: OLD_AVE_X / OLD_ST_Z, row-scale 0.6 / 0.68); nine fall
        // inside our fixture window -- Flatiron Plaza maps to z 1280.6, past the
        // 950 m edge.
        private static const CART_SITES:Array = [
            [-10.20, 538.77, "Empire State corner"],
            [-10.20, 90.91, "NYPL / Bryant Park"],
            [-320.20, 90.91, "6th Ave & 42nd"],
            [-574.20, -53.02, "Times Square"],
            [-574.20, -276.40, "Duffy Square"],
            [321.20, -47.31, "Grand Central"],
            [477.20, -47.31, "Chrysler Building corner"],
            [-10.20, -332.94, "Rockefeller Center"],
            [321.20, -571.34, "Seagram Plaza corner"]
        ];

        private function buildFoodCarts(root:Group):void
        {
            var sites:Array = [];
            var i:int;
            for (i = 0; i < CART_SITES.length; i++)
            {
                var raw:Array = CART_SITES[i] as Array;
                var st:Object = _propSite(Number(raw[0]), Number(raw[1]), 3.5, 3.5);
                if (st != null) sites.push(st);
            }
            trace("[CityBuilder] food carts: " + sites.length + " of "
                  + CART_SITES.length + " sites fitted");
            if (sites.length == 0) return;

            // World y offset: the reference authors the cart at y = 0 with its wheel
            // bottoms at the 0.22 m sidewalk top; ours is at City.SIDEWALK_Y (0.15),
            // so every local y is shifted by SIDEWALK_Y - 0.22 to keep the wheels
            // on the pavement.
            var gy:Number = City.SIDEWALK_Y - 0.22;

            // One geometry per reference vertex colour (vertex colours do not
            // exist in this renderer): street-props.js:131-221.
            var steelBody:CityGeo = new CityGeo(6000);    // 0xabb7b8
            var steelLight:CityGeo = new CityGeo(8000);   // 0xe2e6df counter top + roof
            var steelPost:CityGeo = new CityGeo(8000);    // 0xc9d3d1 canopy posts
            var steelPan:CityGeo = new CityGeo(4000);     // 0x4f5b59 food pans
            var steelLid:CityGeo = new CityGeo(4000);     // 0xced2c4 pan lids
            var steelPole:CityGeo = new CityGeo(2000);    // 0xe0e1d4 umbrella pole
            var trimWheel:CityGeo = new CityGeo(12000);   // 0x242a29
            var trimRed:CityGeo = new CityGeo(3000);      // 0xd13120
            var trimYellow:CityGeo = new CityGeo(3000);   // 0xf0bf20
            var canopyBlue:CityGeo = new CityGeo(4000);   // 0x2361a4
            var canopyYellow:CityGeo = new CityGeo(4000); // 0xf4bd33
            var menu:CityGeo = new CityGeo(2000);
            var glass:CityGeo = new CityGeo(2000);

            for (i = 0; i < sites.length; i++)
            {
                var s:Object = sites[i];
                var x:Number = Number(s.x);
                var z:Number = Number(s.z);
                steelBody.addBox(x, gy + 0.88, z, 1.3, 0.75, 2.04, 0);
                steelLight.addBox(x, gy + 1.29, z, 1.5, 0.09, 2.2, 0);
                steelLight.addBox(x, gy + 1.77, z - 0.32, 1.23, 0.06, 1.38, 0);
                var sgn:int;
                for (sgn = -1; sgn <= 1; sgn += 2)
                {
                    var px:Number = sgn * 0.58;
                    steelPost.addBox(x + px, gy + 1.53, z - 0.97, 0.035, 0.45, 0.035, 0);
                    steelPost.addBox(x + px, gy + 1.53, z + 0.33, 0.035, 0.45, 0.035, 0);
                    trimWheel.addWheelX(x + px + sgn * 0.07, gy + 0.44, z - 0.73, 0.22, 0.12, 8);
                    trimWheel.addWheelX(x + px + sgn * 0.07, gy + 0.44, z + 0.73, 0.22, 0.12, 8);
                }
                // recessed food pans and lids behind the serving counter
                var pz:Array = [-0.7, -0.12];
                var pi:int;
                for (pi = 0; pi < 2; pi++)
                {
                    steelPan.addBox(x, gy + 1.355, z + Number(pz[pi]), 1.05, 0.045, 0.46, 0);
                    steelLid.addBox(x, gy + 1.38, z + Number(pz[pi]), 0.94, 0.035, 0.36, 0);
                }
                // condiment bottles: red at x -0.43, yellow at x -0.22, z 0.77
                trimRed.addCyl(x - 0.43, z + 0.77, gy + 1.335, gy + 1.545, 0.065, 0.055, 6);
                trimRed.addCone(x - 0.43, z + 0.77, gy + 1.545, gy + 1.615, 0.035, 6);
                trimYellow.addCyl(x - 0.22, z + 0.77, gy + 1.335, gy + 1.545, 0.065, 0.055, 6);
                trimYellow.addCone(x - 0.22, z + 0.77, gy + 1.545, gy + 1.615, 0.035, 6);
                // umbrella pole: r 0.027, 1.62 m, from y 1.29 to 2.91
                steelPole.addCyl(x + 0.13, z - 0.17, gy + 1.29, gy + 2.91, 0.027, 0.027, 6);
                // 8-wedge canopy, radius 1.58, apex 2.91, rim 2.46, valance to 2.32,
                // blue/yellow alternating
                var ci:int;
                for (ci = 0; ci < 8; ci++)
                {
                    var a:Number = ci * Math.PI / 4;
                    var ab:Number = (ci + 1) * Math.PI / 4;
                    var x1:Number = Math.cos(a) * 1.58 + 0.13;
                    var z1:Number = Math.sin(a) * 1.58 - 0.17;
                    var x2:Number = Math.cos(ab) * 1.58 + 0.13;
                    var z2:Number = Math.sin(ab) * 1.58 - 0.17;
                    var cg:CityGeo = ((ci % 2) == 1) ? canopyYellow : canopyBlue;
                    cg.addTri(x + 0.13, gy + 2.91, z - 0.17,
                              x + x2, gy + 2.46, z + z2,
                              x + x1, gy + 2.46, z + z1);
                    cg.addTri(x + x1, gy + 2.46, z + z1,
                              x + x2, gy + 2.46, z + z2,
                              x + x2, gy + 2.32, z + z2);
                    cg.addTri(x + x1, gy + 2.46, z + z1,
                              x + x2, gy + 2.32, z + z2,
                              x + x1, gy + 2.32, z + z1);
                }
                // menu boards (uv 0..1: the whole 512x256 card), whole card on all 3
                _plane(menu, 1.18, 0.59, 0, 0, 1, 1, x, gy + 0.89, z + 1.026, 0, 0, 0);
                _plane(menu, 1.7, 0.64, 0, 0, 1, 1, x - 0.656, gy + 0.89, z, 0, -Math.PI / 2, 0);
                _plane(menu, 1.7, 0.64, 0, 0, 1, 1, x + 0.656, gy + 0.89, z, 0, Math.PI / 2, 0);
                // sneeze-guard glass
                _plane(glass, 1.14, 0.38, 0, 0, 1, 1, x, gy + 1.54, z + 0.33, 0, 0, 0);
                _plane(glass, 1.26, 0.38, 0, 0, 1, 1, x - 0.58, gy + 1.54, z - 0.32, 0, -Math.PI / 2, 0);
                _plane(glass, 1.26, 0.38, 0, 0, 1, 1, x + 0.58, gy + 1.54, z - 0.32, 0, Math.PI / 2, 0);
            }

            addChunks(root, steelBody, _stdMat(0xabb7b8, 0.36, 0.72, false), "cart-body", true, true);
            addChunks(root, steelLight, _stdMat(0xe2e6df, 0.36, 0.72, false), "cart-light", true, true);
            addChunks(root, steelPost, _stdMat(0xc9d3d1, 0.36, 0.72, false), "cart-post", true, true);
            addChunks(root, steelPan, _stdMat(0x4f5b59, 0.36, 0.72, false), "cart-pan", true, true);
            addChunks(root, steelLid, _stdMat(0xced2c4, 0.36, 0.72, false), "cart-lid", true, true);
            addChunks(root, steelPole, _stdMat(0xe0e1d4, 0.36, 0.72, false), "cart-pole", true, true);
            addChunks(root, trimWheel, _stdMat(0x242a29, 0.75, 0.0, true), "cart-wheel", true, true);
            addChunks(root, trimRed, _stdMat(0xd13120, 0.75, 0.0, true), "cart-bottle-red", true, true);
            addChunks(root, trimYellow, _stdMat(0xf0bf20, 0.75, 0.0, true), "cart-bottle-yellow", true, true);
            addChunks(root, canopyBlue, _stdMat(0x2361a4, 0.75, 0.0, true), "cart-canopy-blue", true, true);
            addChunks(root, canopyYellow, _stdMat(0xf4bd33, 0.75, 0.0, true), "cart-canopy-yellow", true, true);

            var menuMat:MeshStandardMaterial = new MeshStandardMaterial();
            menuMat.name = "cart-menu";
            menuMat.map = CityTextures.cartMenu();
            menuMat.roughness = 0.8;
            addChunks(root, menu, menuMat, "cart-menu", true, true);

            var glassMat:MeshStandardMaterial = new MeshStandardMaterial();
            glassMat.color.setHex(0xb5dbd7);
            glassMat.roughness = 0.15;
            glassMat.metalness = 0.15;
            glassMat.transparent = true;
            glassMat.opacity = 0.25;
            glassMat.depthWrite = false;
            glassMat.side = MeshStandardMaterial.DoubleSide;
            addChunks(root, glass, glassMat, "cart-glass", false, false);
        }

        // ---- batch 19 helpers --------------------------------------------------

        private function _stdMat(hex:uint, rough:Number, metal:Number, doubleSided:Boolean):MeshStandardMaterial
        {
            var m:MeshStandardMaterial = new MeshStandardMaterial();
            m.color.setHex(hex);
            m.roughness = rough;
            m.metalness = metal;
            if (doubleSided) m.side = MeshStandardMaterial.DoubleSide;
            return m;
        }

        // A box in a site's local frame: the offset is rotated by the site yaw and
        // the box itself carries it too (three's Matrix4.makeRotationY(yaw).
        // setPosition(x, y, z) applied to an axis-aligned BoxGeometry).
        // Y: the reference authors every part in world-y on a 0.22 m sidewalk
        // (site.y = ground - 0.22 = 0), so ly is absolute relative to the road --
        // shift by SIDEWALK_Y - 0.22 to keep the base box flush with OUR 0.15 m
        // sidewalk (first render had it 7 cm airborne, top at 0.37).
        private function _siteBox(geo:CityGeo, s:Object, lx:Number, ly:Number, lz:Number,
                                  sx:Number, sy:Number, sz:Number):void
        {
            var yaw:Number = Number(s.yaw);
            var cs:Number = Math.cos(yaw);
            var sn:Number = Math.sin(yaw);
            geo.addBox(Number(s.x) + lx * cs + lz * sn, City.SIDEWALK_Y - 0.22 + ly,
                       Number(s.z) - lx * sn + lz * cs, sx, sy, sz, yaw);
        }

        private function _siteDome(geo:CityGeo, s:Object, lx:Number, ly:Number, lz:Number,
                                   upper:Boolean):void
        {
            var yaw:Number = Number(s.yaw);
            var cs:Number = Math.cos(yaw);
            var sn:Number = Math.sin(yaw);
            geo.addDome(Number(s.x) + lx * cs + lz * sn, City.SIDEWALK_Y - 0.22 + ly,
                        Number(s.z) - lx * sn + lz * cs, 0.23, 8, 2, upper);
        }

        // atlasPlane() from street-props.js:32-42: PlaneGeometry(w, h), its uv
        // remapped into the atlas rect [rl, rt, rw, rh] (u = left + u*w,
        // v = 1 - top - h + v*h in three's bottom-up uv), then rotateX, rotateY,
        // translate -- with the site's yaw folded into rotateY. The remap holds as
        // written: sampled in the built exe, a plane carrying the cart menu with
        // v = 0 at its bottom corner drew the bitmap upside down, i.e. this
        // renderer's v = 1 is the bitmap's FIRST row, exactly like a flipped
        // three.js CanvasTexture. So bottom corners get 1 - rt - rh, top 1 - rt.
        private function _plane(geo:CityGeo, w:Number, h:Number,
                                rl:Number, rt:Number, rw:Number, rh:Number,
                                cx:Number, cy:Number, cz:Number,
                                rotX:Number, rotY:Number, yaw:Number):void
        {
            var rx:Number = Math.cos(rotX);
            var rxs:Number = Math.sin(rotX);
            var ry:Number = Math.cos(rotY + yaw);
            var rys:Number = Math.sin(rotY + yaw);
            var hw:Number = w * 0.5;
            var hh:Number = h * 0.5;
            var lx:Array = [-hw, hw, hw, -hw];
            var ly:Array = [-hh, -hh, hh, hh];
            var pts:Array = [
                new Vector.<Number>(3), new Vector.<Number>(3),
                new Vector.<Number>(3), new Vector.<Number>(3)
            ];
            var i:int;
            for (i = 0; i < 4; i++)
            {
                var px:Number = Number(lx[i]);
                var py:Number = Number(ly[i]);
                var y1:Number = py * rx;
                var z1:Number = py * rxs;
                var x2:Number = px * ry + z1 * rys;
                var z2:Number = -px * rys + z1 * ry;
                var v:Vector.<Number> = pts[i] as Vector.<Number>;
                v[0] = cx + x2;
                v[1] = cy + y1;
                v[2] = cz + z2;
            }
            geo.addQuadUV(pts[0] as Vector.<Number>, pts[1] as Vector.<Number>,
                          pts[2] as Vector.<Number>, pts[3] as Vector.<Number>,
                          rys * rx, -rxs, ry * rx,
                          rl, 1 - rt - rh, rl + rw, 1 - rt - rh, rl + rw, 1 - rt, rl, 1 - rt);
        }

        private function _atlasPlane(geo:CityGeo, s:Object, w:Number, h:Number,
                                     rl:Number, rt:Number, rw:Number, rh:Number,
                                     lx:Number, ly:Number, lz:Number,
                                     rotX:Number, rotY:Number):void
        {
            var yaw:Number = Number(s.yaw);
            var cs:Number = Math.cos(yaw);
            var sn:Number = Math.sin(yaw);
            _plane(geo, w, h, rl, rt, rw, rh,
                   Number(s.x) + lx * cs + lz * sn, City.SIDEWALK_Y - 0.22 + ly,
                   Number(s.z) - lx * sn + lz * cs, rotX, rotY, yaw);
        }

        // ---- block lookup (batch 19) -------------------------------------------
        // Subway entrance placement asks "is this point inside THIS block" dozens
        // of times per raw entrance, so the 354 curb rings get bounding boxes once
        // and only blocks whose box is near the query are point-tested.
        private var _blkMinX:Vector.<Number> = null;
        private var _blkMaxX:Vector.<Number> = null;
        private var _blkMinZ:Vector.<Number> = null;
        private var _blkMaxZ:Vector.<Number> = null;
        private var _subOffs:Array = null;

        private function _blockBoxes():void
        {
            if (_blkMinX != null) return;
            var nb:int = _data.blocks.length;
            _blkMinX = new Vector.<Number>(nb);
            _blkMaxX = new Vector.<Number>(nb);
            _blkMinZ = new Vector.<Number>(nb);
            _blkMaxZ = new Vector.<Number>(nb);
            var b:int;
            for (b = 0; b < nb; b++)
            {
                var ring:Array = _data.blocks[b] as Array;
                var n:int = ring.length / 2;
                var x0:Number = Number.MAX_VALUE;
                var x1:Number = -Number.MAX_VALUE;
                var z0:Number = Number.MAX_VALUE;
                var z1:Number = -Number.MAX_VALUE;
                var k:int;
                for (k = 0; k < n; k++)
                {
                    var x:Number = Number(ring[k * 2]);
                    var z:Number = Number(ring[k * 2 + 1]);
                    if (x < x0) x0 = x;
                    if (x > x1) x1 = x;
                    if (z < z0) z0 = z;
                    if (z > z1) z1 = z;
                }
                _blkMinX[b] = x0;
                _blkMaxX[b] = x1;
                _blkMinZ[b] = z0;
                _blkMaxZ[b] = z1;
            }
        }

        // Even-odd point-in-ring (the same test onBlock() runs over all blocks).
        private function _ringHas(ring:Array, x:Number, z:Number):Boolean
        {
            var n:int = ring.length / 2;
            var inside:Boolean = false;
            var j:int = n - 1;
            var k:int;
            for (k = 0; k < n; k++)
            {
                var xi:Number = Number(ring[k * 2]);
                var zi:Number = Number(ring[k * 2 + 1]);
                var xj:Number = Number(ring[j * 2]);
                var zj:Number = Number(ring[j * 2 + 1]);
                if (((zi > z) != (zj > z)) &&
                    (x < (xj - xi) * (z - zi) / (zj - zi) + xi))
                {
                    inside = !inside;
                }
                j = k;
            }
            return inside;
        }

        // Index of the block whose curb ring holds (x, z), or -1.
        private function _blockAt(x:Number, z:Number):int
        {
            _blockBoxes();
            var nb:int = _data.blocks.length;
            var b:int;
            for (b = 0; b < nb; b++)
            {
                if (x < _blkMinX[b] || x > _blkMaxX[b] || z < _blkMinZ[b] || z > _blkMaxZ[b]) continue;
                if (_ringHas(_data.blocks[b] as Array, x, z)) return b;
            }
            return -1;
        }

        // Distance from (x, z) to the nearest edge of a ring.
        private function _ringDist(ring:Array, x:Number, z:Number):Number
        {
            var n:int = ring.length / 2;
            var best:Number = Number.MAX_VALUE;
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
                var d:Number = Math.sqrt((qx - x) * (qx - x) + (qz - z) * (qz - z));
                if (d < best) best = d;
            }
            return best;
        }

        private function _inPark2(x:Number, z:Number):Boolean
        {
            var i:int;
            for (i = 0; i < _data.parks.length; i++)
            {
                var p:Object = _data.parks[i];
                if (_ringHas(p["ring"] as Array, x, z)) return true;
            }
            return false;
        }

        private function _nearAvenue(x:Number):Number
        {
            var best:Number = Number.MAX_VALUE;
            var i:int;
            for (i = 0; i < _data.avenues.length; i++)
            {
                var d:Number = Math.abs(x - Number((_data.avenues[i] as Object)["x"]));
                if (d < best) best = d;
            }
            return best;
        }

        private function _nearStreet(z:Number):Number
        {
            var best:Number = Number.MAX_VALUE;
            var i:int;
            for (i = 0; i < _data.streets.length; i++)
            {
                var d:Number = Math.abs(z - Number((_data.streets[i] as Object)["z"]));
                if (d < best) best = d;
            }
            return best;
        }

        // Oriented-box overlap, verbatim from the reference's overlaps() in its
        // non-polygon branch (subway-entrances.js:30-36).
        private function _obbOverlap(ax:Number, az:Number, ahx:Number, ahz:Number, acs:Number, asn:Number,
                                     bx:Number, bz:Number, bhx:Number, bhz:Number, bcs:Number, bsn:Number):Boolean
        {
            var dx:Number = bx - ax;
            var dz:Number = bz - az;
            var c:Number = Math.abs(acs * bcs + asn * bsn);
            var s:Number = Math.abs(acs * bsn - asn * bcs);
            if (Math.abs(dx * acs - dz * asn) >= ahx + bhx * c + bhz * s) return false;
            if (Math.abs(dx * asn + dz * acs) >= ahz + bhx * s + bhz * c) return false;
            if (Math.abs(dx * bcs - dz * bsn) >= bhx + ahx * c + ahz * s) return false;
            if (Math.abs(dx * bsn + dz * bcs) >= bhz + ahx * s + ahz * c) return false;
            return true;
        }

        // The reference's offset spiral (subway-entrances.js:8-15): a 0.75 m grid
        // inside a 12 m circle, nearest first. Built once.
        private function _subwayOffsets():Array
        {
            if (_subOffs != null) return _subOffs;
            var arr:Array = [];
            var ix:int;
            var iz:int;
            for (ix = -16; ix <= 16; ix++)
            {
                for (iz = -16; iz <= 16; iz++)
                {
                    var dx:Number = ix * 0.75;
                    var dz:Number = iz * 0.75;
                    if (dx * dx + dz * dz > 144) continue;
                    arr.push([dx, dz, dx * dx + dz * dz]);
                }
            }
            var n:int = arr.length;
            var i:int;
            for (i = 1; i < n; i++)
            {
                var v:Array = arr[i] as Array;
                var key:Number = Number(v[2]);
                var j:int = i - 1;
                while (j >= 0 && Number((arr[j] as Array)[2]) > key)
                {
                    arr[j + 1] = arr[j];
                    j--;
                }
                arr[j + 1] = v;
            }
            _subOffs = arr;
            return _subOffs;
        }

        private function subwaySites():Array
        {
            if (_subSites != null) return _subSites;
            _blockBoxes();
            var blocks:Array = _data.blocks;
            var nb:int = blocks.length;
            var raw:Array = _data.subway;
            var out:Array = [];
            var occ:Vector.<Number> = new Vector.<Number>();
            var offs:Array = _subwayOffsets();
            var i:int;
            for (i = 0; i + 1 < raw.length; i += 2)
            {
                var sx:Number = Number(raw[i]);
                var sz:Number = Number(raw[i + 1]);

                // blocks whose box comes within 16 m of the surveyed point
                var cand:Array = [];
                var b:int;
                for (b = 0; b < nb; b++)
                {
                    if (sx < _blkMinX[b] - 16 || sx > _blkMaxX[b] + 16 ||
                        sz < _blkMinZ[b] - 16 || sz > _blkMaxZ[b] + 16) continue;
                    cand.push(b);
                }
                if (cand.length == 0) continue;

                var home:int = -1;
                for (b = 0; b < cand.length; b++)
                {
                    if (_ringHas(blocks[cand[b]] as Array, sx, sz)) { home = int(cand[b]); break; }
                }

                // buildings whose footprint box is near the 12 m search disk
                var near:Array = [];
                var nbld:int = _data.buildings.length;
                for (b = 0; b < nbld; b++)
                {
                    if (sx < _data.minX[b] - 20 || sx > _data.maxX[b] + 20 ||
                        sz < _data.minZ[b] - 20 || sz > _data.maxZ[b] + 20) continue;
                    near.push(b);
                }

                // nearest curb edges: (dist, yaw, block), insertion-sorted by dist
                var ed:Array = [];
                var ne:int = 0;
                for (b = 0; b < cand.length; b++)
                {
                    var bi:int = int(cand[b]);
                    if (home >= 0 && bi != home) continue;
                    var ring:Array = blocks[bi] as Array;
                    var n:int = ring.length / 2;
                    var k:int;
                    for (k = 0; k < n; k++)
                    {
                        var j2:int = (k + 1) % n;
                        var ax:Number = Number(ring[k * 2]);
                        var az:Number = Number(ring[k * 2 + 1]);
                        var bx:Number = Number(ring[j2 * 2]);
                        var bz:Number = Number(ring[j2 * 2 + 1]);
                        var dx:Number = bx - ax;
                        var dz:Number = bz - az;
                        var len:Number = Math.sqrt(dx * dx + dz * dz);
                        if (len < 0.1) continue;
                        var t:Number = ((sx - ax) * dx + (sz - az) * dz) / len;
                        if (t < 0) t = 0;
                        if (t > len) t = len;
                        var qx:Number = ax + dx * t / len;
                        var qz:Number = az + dz * t / len;
                        var dd:Number = Math.sqrt((qx - sx) * (qx - sx) + (qz - sz) * (qz - sz));
                        if (home < 0 && dd > 12) continue;
                        var yw:Number = Math.atan2(dx, dz) + ((t < len / 2) ? Math.PI : 0);
                        var pos:int = ne;
                        while (pos > 0 && Number(ed[(pos - 1) * 3]) > dd)
                        {
                            ed[pos * 3] = ed[(pos - 1) * 3];
                            ed[pos * 3 + 1] = ed[(pos - 1) * 3 + 1];
                            ed[pos * 3 + 2] = ed[(pos - 1) * 3 + 2];
                            pos--;
                        }
                        ed[pos * 3] = dd;
                        ed[pos * 3 + 1] = yw;
                        ed[pos * 3 + 2] = bi;
                        ne++;
                    }
                }
                if (ne == 0) continue;

                var block:int = int(ed[2]);
                var dirs:Array = [];
                for (k = 0; k < ne && dirs.length < 2; k++)
                {
                    if (int(ed[k * 3 + 2]) == block) dirs.push(Number(ed[k * 3 + 1]));
                }
                var poly:Array = blocks[block] as Array;

                var site:Object = null;
                var oi:int;
                for (oi = 0; oi < offs.length && site == null; oi++)
                {
                    var ox:Number = sx + Number((offs[oi] as Array)[0]);
                    var oz:Number = sz + Number((offs[oi] as Array)[1]);
                    if (!_ringHas(poly, ox, oz)) continue;
                    var di:int;
                    for (di = 0; di < dirs.length && site == null; di++)
                    {
                        var yaw:Number = Number(dirs[di]);
                        var cs:Number = Math.cos(yaw);
                        var sn:Number = Math.sin(yaw);
                        var hit:Boolean = false;
                        var bb:int;
                        for (bb = 0; bb < near.length && !hit; bb++)
                        {
                            var id:int = int(near[bb]);
                            if (_obbOverlap(ox, oz, SUB_HW, SUB_HL, cs, sn,
                                            (_data.minX[id] + _data.maxX[id]) * 0.5,
                                            (_data.minZ[id] + _data.maxZ[id]) * 0.5,
                                            (_data.maxX[id] - _data.minX[id]) * 0.5,
                                            (_data.maxZ[id] - _data.minZ[id]) * 0.5,
                                            1, 0))
                            {
                                hit = true;
                            }
                        }
                        if (hit) continue;
                        var o:int;
                        for (o = 0; o < occ.length; o += 6)
                        {
                            if (_obbOverlap(ox, oz, SUB_HW, SUB_HL, cs, sn,
                                            occ[o], occ[o + 1], occ[o + 2], occ[o + 3],
                                            occ[o + 4], occ[o + 5]))
                            {
                                hit = true;
                                break;
                            }
                        }
                        if (hit) continue;
                        // 3 columns x 9 rows of the 2.1 x 6.2 box must stay on the block
                        var fits:Boolean = true;
                        var col:int;
                        for (col = -1; col <= 1 && fits; col++)
                        {
                            for (k = 0; k <= 8; k++)
                            {
                                var lx:Number = col * SUB_HW;
                                var lz:Number = -SUB_HL + k * SUB_HL / 4;
                                if (!_ringHas(poly, ox + lx * cs + lz * sn, oz - lx * sn + lz * cs))
                                {
                                    fits = false;
                                    break;
                                }
                            }
                        }
                        if (!fits) continue;
                        occ.push(ox, oz, SUB_HW, SUB_HL, cs, sn);
                        site = { x: ox, z: oz, yaw: yaw };
                    }
                }
                if (site != null) out.push(site);
            }
            _subSites = out;
            return _subSites;
        }

        // Keep a 3.5 x 3.5 m prop on one block, off building lots and clear of the
        // fitted subway entrances; spiral out 2..40 m in 2 m rings when the raw
        // corner is blocked (street-details.js:723-745).
        private function _propSite(x:Number, z:Number, w:Number, d:Number):Object
        {
            var hw:Number = w * 0.5 + 0.15;
            var hd:Number = d * 0.5 + 0.15;
            if (_cartFits(x, z, hw, hd)) return { x: x, z: z };
            var r:int;
            var k:int;
            for (r = 2; r <= 40; r += 2)
            {
                for (k = 0; k < 16; k++)
                {
                    var ang:Number = k / 16 * Math.PI * 2;
                    var px:Number = x + Math.cos(ang) * r;
                    var pz:Number = z + Math.sin(ang) * r;
                    if (_cartFits(px, pz, hw, hd)) return { x: px, z: pz };
                }
            }
            return null;
        }

        private function _cartFits(px:Number, pz:Number, hw:Number, hd:Number):Boolean
        {
            var b:int = _blockAt(px, pz);
            if (b < 0) return false;
            var dx:Array = [-hw, 0, hw];
            var dz:Array = [-hd, 0, hd];
            var i:int;
            for (i = 0; i < 3; i++)
            {
                var j:int;
                for (j = 0; j < 3; j++)
                {
                    if (_blockAt(px + Number(dx[i]), pz + Number(dz[j])) != b) return false;
                }
            }
            // building lots: blocked() grows every building box by the pad
            if (_data.blocked(px, pz, hw)) return false;
            // fitted subway entrances, as their axis-aligned boxes
            var sub:Array = subwaySites();
            var k:int;
            for (k = 0; k < sub.length; k++)
            {
                var s:Object = sub[k];
                var cs:Number = Math.cos(Number(s.yaw));
                var sn:Number = Math.sin(Number(s.yaw));
                var ex:Number = Math.abs(cs) * SUB_HW + Math.abs(sn) * SUB_HL;
                var ez:Number = Math.abs(sn) * SUB_HW + Math.abs(cs) * SUB_HL;
                var sx:Number = Number(s.x);
                var sz:Number = Number(s.z);
                if (px + hw > sx - ex && px - hw < sx + ex &&
                    pz + hd > sz - ez && pz - hd < sz + ez) return false;
            }
            return true;
        }

        // ----------------------------------------------------------------- helper

        private function addChunks(root:Group, geo:CityGeo, material:Material, name:String,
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
                _city.drawMeshes++;
            }
        }
    }
}