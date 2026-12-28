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
    import asaot.three.core.BufferGeometry;
    import asaot.three.core.Object3D;
    import asaot.three.geometries.PlaneGeometry;
    import asaot.three.materials.Material;
    import asaot.three.materials.MeshBasicMaterial;
    import asaot.three.materials.MeshStandardMaterial;
    import asaot.three.math.Color;
    import asaot.three.objects.Group;
    import asaot.three.objects.Mesh;
    import asaot.three.textures.Texture;

    public class CityBuilder
    {
        // Era buckets.
        public static const MASONRY_WARM:int = 0;
        public static const MASONRY_PALE:int = 1;
        public static const CONCRETE:int = 2;
        public static const GLASS:int = 3;

        // These are MULTIPLIED with the facade bitmap (three.js semantics), so a
        // mid-tone here darkens twice: the first port used 0xa97c5f / 0x8fa3b3 and
        // a shaded glass wall measured (0,18,41) -- colour 0.28 linear times a
        // 0x38505f pane 0.05 linear. The tints are therefore near-white: the TILE
        // carries the hue, this table only nudges the era.
        // Deepened from [0xe0bfa4,0xece6dc,0xded8cc,0xdfe6ec]: at 0.85+ albedo the
        // sun term saturates every wall to white, so from the ESB deck the whole city
        // read as one pale mass and the generated window texture lost its contrast.
        // These are ~0.72x the old values, which keeps the hue (warm prewar, cool
        // curtain-wall) while leaving headroom for the light to shape a face.
        // Gap batch P0-C: the masonry TILE now carries its own hue (red brick /
        // pale stone / brown brick, see CityTextures.facadeTile tone), so those
        // three tints are near-white and only nudge the tone; the glass tint is
        // unchanged.
        private static const BUCKET_COLORS:Array = [0xf2e8e2, 0xf2efe6, 0xe9e4dc, 0xa8b6c2];
        // GLASS drops from 0.42 to 0.30, and to 0.24 with P2: the env probe's
        // weight is 0.06 + 0.94*(1-r)^2 (CityNativeSet.envIntensity), so 0.30 gave
        // 0.52 and 0.24 gives 0.60 -- the sky sheen on a curtain wall now reads at
        // glancing angles. It cannot go much further: at 0.17 with a single
        // unblurred sample the towers went pale.
        private static const BUCKET_ROUGH:Array = [0.92, 0.88, 0.86, 0.24];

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
            buildTrees(root);
            buildLamps(root);
            buildSubway(root);
            buildFoodCarts(root);
            buildBillboards(root);
            buildCrown(root);

            return out;
        }

        // ---------------------------------------------------------------- ground

        private function buildGround(root:Group):void
        {
            // The asphalt plane runs far past the fixture window: the fixture stops
            // at 900 m east, and from a helicopter the edge would otherwise be a
            // visible cliff into the sky. Distance + fog swallow the rest.
            var plane:PlaneGeometry = new PlaneGeometry(16000, 16000, 1, 1);
            var material:MeshStandardMaterial = new MeshStandardMaterial();
            // Tagged so CityNativeSet knows this is the one surface that takes the
            // planar reflection (CityReflection / CityNative.FS uHasReflection).
            material.name = "asphalt";
            material.color.setHex(0xffffff);
            // A wet street, but NOT a mirror, and not darker than a dry one: dropping
            // roughness narrows the sun's GGX lobe, and the road is the largest surface
            // in frame, so 0.62 measured a whole-frame mean of 61 with washed-out white
            // asphalt while 0.78 fell to 35. 0.90 is where the probe still shows a sheen
            // at grazing angles and the road keeps the luminance the exposure was tuned
            // against.
            material.roughness = 0.90;
            material.metalness = 0.03;
            var map:Texture = CityTextures.asphalt();
            map.repeat.set(400, 400);
            material.map = map;
            // Night bounce. 0x33291d was a warm sodium brown and, once the exposure went
            // to 1.30, it turned the whole street into mud: every square metre of road
            // read the same colour, which is the one thing real night asphalt never
            // does (it is dark and it is cool; the warmth comes in pools under lamps).
            material.emissive.setHex(0x1b2027);
            material.emissiveIntensity = 0;
            _city.grounds.push(material);

            var mesh:Mesh = new Mesh(plane, material);
            // PlaneGeometry lies in XY; lay it down so its +Y becomes world +Y.
            mesh.rotation.x = -Math.PI * 0.5;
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

            var material:MeshStandardMaterial = new MeshStandardMaterial();
            // Gap batch P0-A: the pavement still measured ~1.2x the reference after
            // the light-balance pass; 0xd6d3cc (0.84) lands it just under 0.85x of
            // the old value without turning the concrete into asphalt.
            material.color.setHex(0xd6d3cc);
            material.roughness = 0.95;
            material.map = CityTextures.sidewalk();
            material.emissive.setHex(0x212429);
            material.emissiveIntensity = 0;
            _city.grounds.push(material);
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

            var material:MeshStandardMaterial = new MeshStandardMaterial();
            // 0x8e8a80, not the paving's white: the curb saw the sun head-on and the
            // white texture turned the 13 cm face into a bright band brighter than
            // the pavement it edges.
            material.color.setHex(0x6e6a62);
            material.roughness = 0.98;
            material.map = CityTextures.sidewalk();
            material.side = MeshStandardMaterial.DoubleSide;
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
        // Traffic signals, hydrants, bins. The reference frame that this demo is
        // measured against is full of them, and they are what makes a street read
        // as regulated rather than as a corridor: the eye expects a signal head at
        // every corner, and its absence is far more noticeable than its cost.
        //
        // One mast per corner, two corners per intersection (diagonal). The arm
        // points at the intersection centre and the head hangs at its end, so the
        // signal faces the traffic it controls without any per-street-direction
        // analysis.
        private function buildStreetFurniture(root:Group):void
        {
            var steel:CityGeo = new CityGeo(30000);
            var redLens:CityGeo = new CityGeo(4000);
            var greenLens:CityGeo = new CityGeo(4000);
            var hydro:CityGeo = new CityGeo(6000);
            var bins:CityGeo = new CityGeo(6000);
            // P1: street-name signs and roadwork cones -- the reference frame is full
            // of them and a bare corner reads as a diorama.
            var signs:CityGeo = new CityGeo(8000);
            var cones:CityGeo = new CityGeo(6000);

            var ai:int;
            var si:int;
            var corner:int;
            var count:int = 0;
            for (ai = 0; ai < _data.avenues.length; ai++)
            {
                var av:Object = _data.avenues[ai];
                var ax:Number = Number(av["x"]);
                var aSegs:Array = av["segs"] as Array;
                for (si = 0; si < _data.streets.length; si++)
                {
                    var st:Object = _data.streets[si];
                    var sz:Number = Number(st["z"]);
                    // Does the street actually cross this avenue?
                    if (!crossesX(aSegs, sz)) continue;
                    var sSegs:Array = st["segs"] as Array;
                    var sWidth:Number = 0;
                    var inStreet:Boolean = false;
                    var q:int;
                    for (q = 0; q < sSegs.length; q++)
                    {
                        var seg:Array = sSegs[q] as Array;
                        var x0:Number = Math.min(Number(seg[0]), Number(seg[1]));
                        var x1:Number = Math.max(Number(seg[0]), Number(seg[1]));
                        if (ax > x0 && ax < x1)
                        {
                            inStreet = true;
                            sWidth = Number(seg[3]);
                            break;
                        }
                    }
                    if (!inStreet) continue;
                    var aWidth:Number = widthAt(aSegs, sz);

                    for (corner = 0; corner < 2; corner++)
                    {
                        var sgn:Number = (corner == 0) ? 1 : -1;
                        var px:Number = ax + sgn * (aWidth * 0.5 + 1.8);
                        var pz:Number = sz - sgn * (sWidth * 0.5 + 1.8);
                        var tx:Number = ax - px;
                        var tz:Number = sz - pz;
                        var len:Number = Math.sqrt(tx * tx + tz * tz);
                        if (len < 1) continue;
                        tx /= len; tz /= len;

                        // Pole: 7.2 m, thin enough to disappear at 100 m.
                        steel.addPrism(px, pz, City.SIDEWALK_Y, City.SIDEWALK_Y + 7.2, 0.14, 4);
                        // Arm: from the pole toward the centre, 0.28 m thick.
                        var armLen:Number = len + 1.2;
                        var yaw:Number = Math.atan2(-tz, tx);
                        steel.addBox(px + tx * armLen * 0.5, City.SIDEWALK_Y + 7.0,
                                     pz + tz * armLen * 0.5, armLen, 0.20, 0.20, yaw);
                        // Head: hangs below the arm end. P1: 1.3x the old
                        // 0.40 x 1.15 x 0.34 box -- at one block's distance the small
                        // head vanished entirely.
                        var hx:Number = px + tx * armLen;
                        var hz:Number = pz + tz * armLen;
                        steel.addBox(hx, City.SIDEWALK_Y + 6.0, hz, 0.52, 1.50, 0.44, yaw);
                        // One lit lens per head, alternating so a corridor is not
                        // an unbroken wall of green.
                        var lensGeo:CityGeo = ((count & 1) == 0) ? greenLens : redLens;
                        var ly:Number = City.SIDEWALK_Y + (((count & 1) == 0) ? 5.52 : 6.48);
                        lensGeo.addBox(hx + tx * 0.25, ly, hz + tz * 0.25, 0.26, 0.26, 0.26, yaw);
                        count++;

                        // Hydrant + bin on some corners only: one per corner would
                        // read as scenery repetition.
                        if ((count % 3) == 0)
                        {
                            // Batch 19: the reference hydrant is
                            // CylinderGeometry(0.22, 0.26, 0.85, 8) centred at y 0.64,
                            // i.e. 0.85 m tall standing on the 0.22 m sidewalk.
                            hydro.addCyl(px - tz * 1.0, pz + tx * 1.0, City.SIDEWALK_Y,
                                         City.SIDEWALK_Y + 0.85, 0.26, 0.22, 8);
                        }
                        if ((count % 4) == 0)
                        {
                            bins.addPrism(px + tz * 1.2, pz - tx * 1.2, City.SIDEWALK_Y,
                                          City.SIDEWALK_Y + 1.05, 0.30, 6);
                        }
                        if ((count % 5) == 1)
                        {
                            // Street-name sign: a 2.9 m pole with a green 0.95 x 0.58
                            // plate at the top, turned with the signal head's yaw.
                            var sgx:Number = px + tz * 0.9;
                            var sgz:Number = pz - tx * 0.9;
                            steel.addPrism(sgx, sgz, City.SIDEWALK_Y, City.SIDEWALK_Y + 2.9, 0.045, 4);
                            signs.addBox(sgx, City.SIDEWALK_Y + 2.62, sgz, 0.95, 0.58, 0.05, yaw);
                        }
                        if ((count % 7) == 2)
                        {
                            // Three orange cones beside the pole (stacked prisms: a
                            // wide base and a narrow top read as a cone).
                            var ci:int;
                            for (ci = 0; ci < 3; ci++)
                            {
                                var cnx:Number = px - tz * (1.9 + ci * 0.55) + tx * (ci * 0.35 - 0.3);
                                var cnz:Number = pz + tx * (1.9 + ci * 0.55) + tz * (ci * 0.35 - 0.3);
                                cones.addPrism(cnx, cnz, City.SIDEWALK_Y, City.SIDEWALK_Y + 0.34, 0.19, 6);
                                cones.addPrism(cnx, cnz, City.SIDEWALK_Y + 0.34, City.SIDEWALK_Y + 0.68, 0.08, 6);
                            }
                        }
                    }
                }
            }

            var steelMat:MeshStandardMaterial = new MeshStandardMaterial();
            steelMat.color.setHex(0x2c3238);
            steelMat.roughness = 0.55;
            steelMat.metalness = 0.0;
            addChunks(root, steel, steelMat, "signal-poles", false, true);

            var redMat:MeshStandardMaterial = new MeshStandardMaterial();
            redMat.color.setHex(0x6b1410);
            redMat.roughness = 0.4;
            redMat.emissive.setHex(0xff2a12);
            redMat.emissiveIntensity = 0.35;
            _city.signals.push(redMat);
            addChunks(root, redLens, redMat, "signal-red", false, false);

            var greenMat:MeshStandardMaterial = new MeshStandardMaterial();
            greenMat.color.setHex(0x0d3a1c);
            greenMat.roughness = 0.4;
            greenMat.emissive.setHex(0x36ff78);
            greenMat.emissiveIntensity = 0.35;
            _city.signals.push(greenMat);
            addChunks(root, greenLens, greenMat, "signal-green", false, false);

            var hydrantMat:MeshStandardMaterial = new MeshStandardMaterial();
            hydrantMat.color.setHex(0xb8241e);
            hydrantMat.roughness = 0.5;
            hydrantMat.metalness = 0.4;
            addChunks(root, hydro, hydrantMat, "hydrants", false, true);

            var binMat:MeshStandardMaterial = new MeshStandardMaterial();
            binMat.color.setHex(0x2f3a34);
            binMat.roughness = 0.9;
            addChunks(root, bins, binMat, "bins", false, true);

            var signMat:MeshStandardMaterial = new MeshStandardMaterial();
            signMat.color.setHex(0x1f6b3c);
            signMat.roughness = 0.55;
            addChunks(root, signs, signMat, "signs", false, true);

            var coneMat:MeshStandardMaterial = new MeshStandardMaterial();
            coneMat.color.setHex(0xd8641e);
            coneMat.roughness = 0.8;
            addChunks(root, cones, coneMat, "cones", false, true);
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
            for (i = 0; i < 4; i++) geos.push(new CityGeo(58000));

            var roofGeo:CityGeo = new CityGeo(58000);
            // Ground-floor shop strip. One bucket, not four: the tile carries its
            // own fascia colour, so era tinting would only wash it out.
            var storeGeo:CityGeo = new CityGeo(58000);
            // Awnings (README item 4): the one piece of street furniture the facade
            // tile cannot fake, because it has to stick OUT of the wall. Same wall
            // walk as the storefront strip, a deterministic subset of the bays.
            var awningGeo:CityGeo = new CityGeo(58000);
            // Rooftop water towers: the one silhouette that says "New York" from
            // the air, and the cheapest one to fake (a tank + a conical lid + a
            // dark leg band, six sides).
            var towerGeo:CityGeo = new CityGeo(24000);
            // Fire escapes (README gap batch 7): thin iron balconies on a street-facing
            // wall of pre-war masonry buildings. One extra mesh, built once with the
            // city -- nothing per-frame.
            var escapeGeo:CityGeo = new CityGeo(58000);

            var n:int = _data.buildingCount;
            for (i = 0; i < n; i++)
            {
                var b:Object = _data.buildings[i];
                var height:Number = Number(b["h"]);
                var year:int = int(b["y"]);
                var bucket:int = bucketFor(height, year);
                var geo:CityGeo = geos[bucket];
                var glass:Boolean = (bucket == GLASS);
                var periodU:Number = glass ? CityTextures.BAY_WIDTH * 3 : CityTextures.BAY_WIDTH * 2;
                var periodV:Number = glass ? CityTextures.FLOOR_HEIGHT * 5 : CityTextures.FLOOR_HEIGHT * 4;

                var shells:Array = b["s"] as Array;
                var s:int;
                for (s = 0; s < shells.length; s++)
                {
                    var rings:Array = shells[s] as Array;
                    var outer:Array = ccw(rings[0] as Array, true);
                    if (outer.length < 6) continue;
                    extrudeShell(geo, outer, City.SIDEWALK_Y, City.SIDEWALK_Y + height, periodU, periodV);
                    storeShell(storeGeo, awningGeo, outer, City.SIDEWALK_Y, height);
                    roofGeo.addRoofCap(outer, City.SIDEWALK_Y + height, CityTextures.ROOF_UV);
                    maybeWaterTower(towerGeo, outer, height, i);
                    maybeFireEscape(escapeGeo, outer, City.SIDEWALK_Y, height, bucket, i);

                    var holes:Array = rings[1] as Array;
                    var h:int;
                    for (h = 0; h < holes.length; h++)
                    {
                        var hole:Array = ccw(holes[h] as Array, false);
                        if (hole.length < 6) continue;
                        extrudeShell(geo, hole, City.SIDEWALK_Y, City.SIDEWALK_Y + height, periodU, periodV);
                    }
                }
            }

            var j:int;
            for (j = 0; j < 4; j++)
            {
                var material:MeshStandardMaterial = new MeshStandardMaterial();
                material.color.setHex(BUCKET_COLORS[j]);
                material.roughness = BUCKET_ROUGH[j];
                // Metalness stays 0 even though an environment probe now exists: the
                // probe is a single sky sample, so paying for it out of the diffuse
                // term (albedo * (1 - metalness)) loses more than the reflection adds.
                // The glass bucket gets its sheen from roughness instead (0.30), which
                // is what CityNativeSet.envIntensity keys off.
                material.metalness = 0.0;
                // Name the curtain-wall bucket: CityNativeSet reads it to give
                // exactly this material the reflection probe (uHasProbe).
                material.name = (j == GLASS) ? "glass" : "facade" + j;
                var kind:int = (j == GLASS) ? CityTextures.GLASS : CityTextures.MASONRY;
                material.map = CityTextures.facade(kind, false, j);
                material.emissiveMap = CityTextures.facade(kind, true, j);
                material.emissive.setHex(0xffe6c0);
                material.emissiveIntensity = 0;
                _city.facades.push(material);
                addChunks(root, geos[j], material, "buildings" + j, true, true);
            }

            // Storefronts: albedo tile + the lit companion as the emissive map, so
            // the shops come up with the street lamps rather than with the sun.
            var storeMaterial:MeshStandardMaterial = new MeshStandardMaterial();
            storeMaterial.color.setHex(0xffffff);
            storeMaterial.roughness = 0.45;
            storeMaterial.metalness = 0.0;
            storeMaterial.map = CityTextures.storefront(false);
            storeMaterial.emissiveMap = CityTextures.storefront(true);
            storeMaterial.emissive.setHex(0xffffff);
            storeMaterial.emissiveIntensity = 0;
            _city.storefronts.push(storeMaterial);
            addChunks(root, storeGeo, storeMaterial, "storefronts", true, true);

            // Awnings: matte canvas, one colour. Casting a shadow is the point --
            // an awning's shadow line across the shopfront is most of why it reads
            // as projecting instead of painted on.
            var awningMaterial:MeshStandardMaterial = new MeshStandardMaterial();
            awningMaterial.color.setHex(0xa6402e);
            awningMaterial.roughness = 0.9;
            awningMaterial.metalness = 0.0;
            addChunks(root, awningGeo, awningMaterial, "awnings", true, true);

            var towerMaterial:MeshStandardMaterial = new MeshStandardMaterial();
            // Cedar tanks weather to a grey-brown; a bright tank would read as a
            // vent box, which is exactly the thing this is meant to stop looking like.
            towerMaterial.color.setHex(0x6d6152);
            towerMaterial.roughness = 0.92;
            towerMaterial.metalness = 0.0;
            addChunks(root, towerGeo, towerMaterial, "water-towers", true, true);

            var escapeMaterial:MeshStandardMaterial = new MeshStandardMaterial();
            // Dark wrought iron, lifted off pure black so the sun still shapes it
            // (the glass-bucket lesson: a 0.05-albedo metal with no env probe reads
            // as a hole, not as ironwork).
            escapeMaterial.color.setHex(0x3a3f46);
            escapeMaterial.roughness = 0.86;
            escapeMaterial.metalness = 0.0;
            addChunks(root, escapeGeo, escapeMaterial, "fire-escapes", true, true);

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
            _city.roofs = roofMaterial;
            addChunks(root, roofGeo, roofMaterial, "roofs", true, true);

            // Bounds for the scene culling debug and the acceptance log.
            _city.wallTriangles = 0;
            for (j = 0; j < geos.length; j++) _city.wallTriangles += geos[j].triangleCount;
            _city.wallTriangles += roofGeo.triangleCount;
        }

        public static function bucketFor(height:Number, year:int):int
        {
            if (height >= 120 || year >= 1975) return GLASS;
            if (year >= 1940) return CONCRETE;
            if (height >= 45) return MASONRY_PALE;
            return MASONRY_WARM;
        }

        // One water tower per eligible roof. Eligibility is deliberately narrow:
        // only masonry-height buildings (a 300 m curtain-wall tower has plant rooms,
        // not a cedar tank) with a roof wide enough that the tank is not hanging over
        // the parapet, and only every fourth one so a block does not look combed.
        private function maybeWaterTower(geo:CityGeo, ring:Array, height:Number, index:int):void
        {
            if (height < 18 || height > 145) return;
            if ((index % 4) != 0) return;
            var n:int = ring.length / 2;
            if (n < 3) return;
            var minX:Number = Number.MAX_VALUE, maxX:Number = -Number.MAX_VALUE;
            var minZ:Number = Number.MAX_VALUE, maxZ:Number = -Number.MAX_VALUE;
            var i:int;
            for (i = 0; i < n; i++)
            {
                var px:Number = Number(ring[i * 2]);
                var pz:Number = Number(ring[i * 2 + 1]);
                if (px < minX) minX = px;
                if (px > maxX) maxX = px;
                if (pz < minZ) minZ = pz;
                if (pz > maxZ) maxZ = pz;
            }
            var sx:Number = maxX - minX;
            var sz:Number = maxZ - minZ;
            if (sx < 11 || sz < 11) return;
            var cx:Number = (minX + maxX) * 0.5;
            var cz:Number = (minZ + maxZ) * 0.5;
            // Nudged off-centre, like a real one squatting on the rear of the roof.
            cx += sx * 0.18;
            cz -= sz * 0.14;
            var roofY:Number = City.SIDEWALK_Y + height;
            var radius:Number = 2.4 + ((index % 3) * 0.35);
            // Frame: a dark stand the tank sits on, so it does not grow out of the roof.
            geo.addPrism(cx, cz, roofY, roofY + 3.2, radius * 0.62, 6);
            geo.addPrism(cx, cz, roofY + 3.2, roofY + 8.0, radius, 6);
            geo.addCone(cx, cz, roofY + 8.0, roofY + 9.9, radius * 1.06, 6);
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
                                         bucket:int, index:int):void
        {
            if (bucket != MASONRY_WARM && bucket != MASONRY_PALE) return;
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
            var fh:Number = CityTextures.FLOOR_HEIGHT;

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
        private function extrudeShell(geo:CityGeo, ring:Array, y0:Number, y1:Number,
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

        // Ring orientation, without allocating for the common case. `wantCCW`
        // selects the winding a SOLID wants (walls face out) versus the one a HOLE
        // wants (walls face into the courtyard).
        private static function ccw(ring:Array, wantCCW:Boolean):Array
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

        // ------------------------------------------------------------------ lamps

        // Street lights on the major avenues + 42nd/34th, every 42 m, alternating
        // sides. 6 m posts with an emissive head; the head material is the ONE thing
        // that changes at dusk (City.setNight).
        private function buildLamps(root:Group):void
        {
            var posts:CityGeo = new CityGeo(50000);
            var heads:CityGeo = new CityGeo(50000);
            // Night ground pools: one 20-gon disc per lamp, welded into one mesh.
            var pools:CityGeo = new CityGeo(60000);

            var majorAvenues:Array = [0.4, -310.3, -584.8, 155.2, 311, 467.2];
            var i:int;
            var j:int;
            for (i = 0; i < _data.avenues.length; i++)
            {
                var avenue:Object = _data.avenues[i];
                var ax:Number = Number(avenue["x"]);
                if (!isMajorAvenue(ax)) continue;
                var segs:Array = avenue["segs"] as Array;
                for (j = 0; j < segs.length; j++)
                {
                    var seg:Array = segs[j] as Array;
                    var width:Number = Number(seg[2]);
                    var zA:Number = Math.min(Number(seg[0]), Number(seg[1])) + 12;
                    var zB:Number = Math.max(Number(seg[0]), Number(seg[1])) - 12;
                    var side:Number = 1;
                    var z:Number = zA;
                    while (z < zB)
                    {
                        var px:Number = ax + side * (width * 0.5 + 2.1);
                        // Batch 14: the arm now points AT the roadway (it used to
                        // be armYaw = PI/2 for every lamp, i.e. straight down the
                        // kerb, so the globe and its pool sat on the pavement).
                        addLamp(posts, heads, pools, px, z, 0, side > 0 ? Math.PI : 0.0);
                        z += 42;
                        side = -side;
                    }
                }
            }
            if (posts.isEmpty) return;

            var metal:MeshStandardMaterial = new MeshStandardMaterial();
            metal.color.setHex(0x2b2f33);
            metal.roughness = 0.6;
            metal.metalness = 0.4;
            addChunks(root, posts, metal, "lamp-posts", false, false);

            // P1: a LIT head (MeshStandardMaterial + emissive) instead of the unlit
            // MeshBasicMaterial that was just a dark yellow slab by day and a flat
            // rectangle at night. City.setNight drives emissiveIntensity
            // (0.35 by day -> 2.85 at full night). Batch 14: the head is a pale
            // lantern globe (below) instead of a dark slab, so the source colour
            // is no longer 0x3a352c.
            var glow:MeshStandardMaterial = new MeshStandardMaterial();
            glow.color.setHex(0xf1e6cf);
            glow.roughness = 0.35;
            glow.metalness = 0.0;
            glow.emissive.setHex(0xffd9a0);
            glow.emissiveIntensity = 0.35;
            _city.lampHead = glow;
            addChunks(root, heads, glow, "lamp-heads", false, false);

            // Batch 14: the pool of light a sodium lamp throws on the road. No
            // point lights exist in this build (and a 352-light punctual pass
            // would cost more than the whole frame), so the pool is an unlit
            // additive disc lying on the asphalt, faded by night in City.setNight.
            // Additive + depthWrite off: it brightens whatever is under it (road,
            // paint, manholes) and is occluded by cars through the depth test.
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
        }

        private function isMajorAvenue(x:Number):Boolean
        {
            var list:Array = [0.4, -310.3, -584.8, 155.2, 311, 467.2];
            var i:int;
            for (i = 0; i < list.length; i++)
            {
                if (Math.abs(x - Number(list[i])) < 5) return true;
            }
            return false;
        }

        private function addLamp(posts:CityGeo, heads:CityGeo, pools:CityGeo, x:Number, z:Number,
                                 yaw:Number, armYaw:Number):void
        {
            posts.addBox(x, City.SIDEWALK_Y + 3.0, z, 0.22, 6.0, 0.22, 0);
            // Head is a cobra arm cantilevered over the roadway. 3.2 m: the post
            // stands 2.1 m outside the carriageway edge, so a 1.1 m arm (the old
            // value) never even reached the asphalt.
            var REACH:Number = 3.2;
            var hx:Number = x + Math.cos(armYaw) * REACH;
            var hz:Number = z - Math.sin(armYaw) * REACH;
            posts.addBox(x + Math.cos(armYaw) * (REACH * 0.5), City.SIDEWALK_Y + 5.9, z - Math.sin(armYaw) * (REACH * 0.5),
                         REACH, 0.14, 0.14, armYaw);
            // Batch 14: a lantern globe instead of a flat 0.8 x 0.16 x 0.42 box.
            // The box read as a dark slab from below (the street camera sees the
            // lamp head from underneath); an 8-gon prism with a cone cap is round
            // from every side and still 56 vertices a lamp.
            heads.addPrism(hx, hz, City.SIDEWALK_Y + 5.38, City.SIDEWALK_Y + 5.86, 0.24, 8);
            heads.addCone(hx, hz, City.SIDEWALK_Y + 5.86, City.SIDEWALK_Y + 5.98, 0.24, 8);
            // The pool lies 2 cm above the pavement, not on the road (y = 0): the
            // raised sidewalk would otherwise clip half of the disc at the curb.
            pools.addDisc(hx, hz, 7.5, City.SIDEWALK_Y + 0.02, 20);
        }


        // ------------------------------------------------------- street furniture
        //
        // Traffic signals, hydrants, bins. The reference frame that this demo is
        // measured against is full of them, and they are what makes a street read
        // as regulated rather than as a corridor: the eye expects a signal head at
        // every corner, and its absence is far more noticeable than its cost.
        //
        // One mast per corner, two corners per intersection (diagonal). The arm
        // points at the intersection centre and the head hangs at its end, so the
        // signal faces the traffic it controls without any per-street-direction
        // analysis.
        private function buildBillboards(root:Group):void
        {
            var i:int;
            var kinds:int = 5;
            var geos:Vector.<CityGeo> = new Vector.<CityGeo>();
            for (i = 0; i < kinds; i++) geos.push(new CityGeo(30000));

            // Column: z from 42nd St (0) up to 47th (-330), both walls of the
            // avenue, alternating heights so the corridor does not read as a grid.
            var slots:Array = [
                //  z,   side,  baseY, height, width(z), kind
                [-40,  1, 11, 12, 17, 0],
                [-46, -1, 14, 16, 20, 1],
                [-96,  1, 10, 20, 22, 2],
                [-104, -1, 18, 12, 16, 3],
                [-152, 1, 12, 14, 18, 4],
                [-158, -1, 9, 22, 24, 0],
                [-214, 1, 15, 13, 17, 1],
                [-222, -1, 11, 18, 21, 2],
                [-268, 1, 9, 16, 19, 3],
                [-276, -1, 13, 15, 18, 4]
            ];
            var n:int = 0;
            for (i = 0; i < slots.length; i++)
            {
                var slot:Array = slots[i] as Array;
                var z:Number = Number(slot[0]);
                var side:Number = Number(slot[1]);
                var y0:Number = Number(slot[2]);
                var hgt:Number = Number(slot[3]);
                var wid:Number = Number(slot[4]);
                var kind:int = int(Number(slot[5]));
                var bestX:Number = 0;
                // The screen hangs on the ACTUAL wall, found by scanning the
                // buildings that span this z, not at a guessed distance from the
                // avenue centreline: a hard-coded 11.4 m left the screens floating
                // in mid-air over the roadway in the first build, because 7th Ave
                // is wider than the default.
                var x:Number = TS_AVE_X + side * 12.0;
                var bestD:Number = 1e9;
                var bestBi:int = -1;
                var bi:int;
                var bn:int = _data.buildingCount;
                for (bi = 0; bi < bn; bi++)
                {
                    if (_data.minZ[bi] > z + 1 || _data.maxZ[bi] < z - 1) continue;
                    var face:Number = (side > 0) ? _data.minX[bi] : _data.maxX[bi];
                    var dist:Number = Math.abs(face - TS_AVE_X);
                    if (dist < 7 || dist > 34) continue;
                    if (dist < bestD) { bestD = dist; bestX = face + side * 0.5; bestBi = bi; }
                }
                // No wall, no screen. Keeping the 12 m fallback is what put screens
                // in mid-air over the roadway in the first build: the slot list is
                // authored by z, and a gap in the massing at that z silently turned
                // into a floating quad.
                if (bestBi < 0) continue;
                x = bestX;
                // Fit the screen to the wall it is hung on -- width to the facade's
                // z-extent, height to the building's own roof. A 24 m screen on a
                // 15 m facade overhangs its corner, which reads as a floating panel
                // from every viewpoint.
                var bz0:Number = _data.minZ[bestBi] + 1.0;
                var bz1:Number = _data.maxZ[bestBi] - 1.0;
                var bH:Number = Number((_data.buildings[bestBi] as Object)["h"]);
                var z0:Number = z - wid * 0.5;
                var z1:Number = z + wid * 0.5;
                if (z0 < bz0) z0 = bz0;
                if (z1 > bz1) z1 = bz1;
                if (z1 - z0 < wid * 0.35) continue;
                if (y0 + hgt > bH - 1.0) hgt = bH - 1.0 - y0;
                if (hgt < 5) continue;
                var nx:Number = -side;
                var geo:CityGeo = geos[kind] as CityGeo;
                var a:Vector.<Number> = Vector.<Number>([x, y0, z0]);
                var b:Vector.<Number> = Vector.<Number>([x, y0, z1]);
                var c:Vector.<Number> = Vector.<Number>([x, y0 + hgt, z1]);
                var d:Vector.<Number> = Vector.<Number>([x, y0 + hgt, z0]);
                geo.addQuad(a, b, c, d, nx, 0, 0);
                n++;
            }
            if (n == 0) return;

            for (i = 0; i < kinds; i++)
            {
                var material:MeshBasicMaterial = new MeshBasicMaterial();
                material.map = new Texture(CityTextures.billboardTile(i));
                material.fog = true;
                _city.billboards.push(material);
                addChunks(root, geos[i] as CityGeo, material, "billboard" + i, false, false);
            }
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