// CityPark -- batch 30: Central Park detail from the reference's city-grid.js
// section 7 (outline wall / raised park lawn / meadows / water / reservoir
// running track / loop drives & transverses / Gapstow & Bow arch bridges / The
// Mall / Bethesda Terrace & fountain / Manhattan Schist outcrops / Belvedere
// Castle / Pulitzer Fountain & Columbus Circle).  All heights follow the
// reference: the park sits on a 1.05 m schist plinth above the street, meadow
// tops at 1.21, drives 1.24-1.255, water 1.24 (reservoir basin 1.58) and the
// park structures start on 1.22.  The perimeter inset (0.6 m), reservoir track
// (6 m) and pond/lawn polygons are generated from the same GEO data written
// into island.bin by gen-nyc.cjs (batch 30).
package city
{
    import asaot.three.core.BufferGeometry;
    import asaot.three.materials.Material;
    import asaot.three.materials.MeshStandardMaterial;
    import asaot.three.objects.Group;
    import asaot.three.objects.Mesh;

    public class CityPark
    {
        private var _mats:Object;
        private var _geos:Object;
        private var _meshes:int = 0;
        private var _parts:int = 0;

        // Central Park heights in world metres (reference city-grid.js s7).
        private static const PARK_TOP:Number = 1.05;
        private static const LAWN_TOP:Number = 1.19;
        private static const MEADOW_TOP:Number = 1.21;
        private static const WATER_TOP:Number = 1.24;
        private static const RES_BASIN:Number = 1.56;
        private static const RES_WATER:Number = 1.58;
        private static const DRIVE_TOP:Number = 1.242;
        private static const TRANS_TOP:Number = 1.257;

        public function build(city:City, geo:Object):Group
        {
            _mats = {};
            _geos = {};
            _meshes = 0;
            _parts = 0;
            var out:Group = new Group();
            out.name = "park";
            var cp:Object = (geo != null) ? (geo["centralPark"] as Object) : null;
            if (cp == null) return out;

            _initMats(city);
            _buildGround(cp);
            _buildWater(cp);
            _buildDrives(cp);
            _buildBridges(cp);
            _buildMall(cp);
            _buildRocks(cp);
            _buildCastle(cp);
            _buildCircles(cp);

            var keys:Array = ["wall", "base", "meadow", "water", "path", "drive",
                              "marble", "statue", "gold", "rock"];
            var i:int;
            for (i = 0; i < keys.length; i++)
            {
                var key:String = String(keys[i]);
                var g:CityGeo = _geos[key] as CityGeo;
                var m:Material = _mats[key] as Material;
                if (g == null || m == null || g.isEmpty) continue;
                _addGeo(out, g, m, "park-" + key);
            }
            trace("[CityPark] parts " + _parts + " meshes " + _meshes);
            return out;
        }

        // ----------------------------------------------------------- materials

        private function _std(key:String, hex:uint, rough:Number, metal:Number,
                              hasMap:Boolean):MeshStandardMaterial
        {
            var m:MeshStandardMaterial = new MeshStandardMaterial();
            m.color.setHex(hex);
            m.roughness = rough;
            m.metalness = metal;
            if (hasMap) m.map = CityTextures.park();
            m.name = "park-" + key;
            _mats[key] = m;
            return m;
        }

        private function _initMats(city:City):void
        {
            _std("wall", 0x6e6a63, 0.78, 0.0, false);
            var base:MeshStandardMaterial = _std("base", 0xffffff, 0.95, 0.0, true);
            base.emissive.setHex(0x1d2618);
            base.emissiveIntensity = 0;
            city.grounds.push(base);
            var meadow:MeshStandardMaterial = _std("meadow", 0xd7e2b2, 0.95, 0.0, true);
            meadow.emissive.setHex(0x1f2a1a);
            meadow.emissiveIntensity = 0;
            city.grounds.push(meadow);
            var water:MeshStandardMaterial = _std("water", 0x2a4a58, 0.22, 0.05, false);
            water.emissive.setHex(0x0d1a22);
            water.emissiveIntensity = 0;
            city.grounds.push(water);
            _std("path", 0xb8afa0, 0.74, 0.0, false);
            _std("drive", 0x2f333a, 0.68, 0.0, false);
            _std("marble", 0xd2cbbd, 0.62, 0.0, false);
            _std("statue", 0x5c7a68, 0.35, 0.65, false);
            _std("gold", 0xffc938, 0.22, 0.78, false);
            _std("rock", 0x4c4e52, 0.86, 0.12, false);
            // Batch 43: Central Park SDF ground covers + grass/park path/drive materials.
            _mats["base"] = NycFacadeMaterials.groundParkMaterial();
            _mats["meadow"] = NycFacadeMaterials.groundMeadowMaterial();
            _mats["path"] = NycFacadeMaterials.groundParkPathMaterial();
            _mats["drive"] = NycFacadeMaterials.groundRoadMaterial();
        }

        private function _g(key:String):CityGeo
        {
            var g:CityGeo = _geos[key] as CityGeo;
            if (g == null)
            {
                g = new CityGeo(60000);
                _geos[key] = g;
            }
            return g;
        }

        private function _addGeo(root:Group, geo:CityGeo, mat:Material, name:String):void
        {
            if (geo == null || geo.isEmpty) return;
            var chunks:Vector.<BufferGeometry> = geo.takeGeometries();
            var i:int;
            for (i = 0; i < chunks.length; i++)
            {
                var mesh:Mesh = new Mesh(chunks[i], mat);
                mesh.name = name + "#" + i;
                mesh.castShadow = false;
                mesh.receiveShadow = false;
                mesh.frustumCulled = false;
                root.add(mesh);
                _meshes++;
            }
        }

        // --------------------------------------------------------- ring helpers

        private function _ringArea(ring:Array):Number
        {
            var n:int = ring.length / 2;
            var a:Number = 0;
            var i:int;
            for (i = 0; i < n; i++)
            {
                var j:int = (i + 1) % n;
                a += Number(ring[i * 2]) * Number(ring[j * 2 + 1])
                   - Number(ring[j * 2]) * Number(ring[i * 2 + 1]);
            }
            return a * 0.5;
        }

        // Ring in CCW (x,z) order, which is what CityGeo.addWall's outward
        // normal (dz, -dx) assumes.
        private function _ccwRing(ring:Array):Array
        {
            var n:int = ring.length / 2;
            var out:Array = new Array(ring.length);
            var i:int;
            if (_ringArea(ring) >= 0)
            {
                for (i = 0; i < ring.length; i++) out[i] = ring[i];
            }
            else
            {
                for (i = 0; i < n; i++)
                {
                    out[i * 2] = ring[(n - 1 - i) * 2];
                    out[i * 2 + 1] = ring[(n - 1 - i) * 2 + 1];
                }
            }
            return out;
        }

        // Simple miter offset. `d` > 0 moves inward, d < 0 outward (matching
        // the reference offsetPolygon: negative = outward).
        private function _offsetRing(ring:Array, d:Number):Array
        {
            var n:int = ring.length / 2;
            if (n < 3) return ring;
            var ccw:Array = _ccwRing(ring);
            var sgn:Number = 1;
            var out:Array = new Array(n * 2);
            var i:int;
            for (i = 0; i < n; i++)
            {
                var ip:int = (i + n - 1) % n;
                var inx:int = (i + 1) % n;
                var px:Number = Number(ccw[ip * 2]), pz:Number = Number(ccw[ip * 2 + 1]);
                var qx:Number = Number(ccw[i * 2]), qz:Number = Number(ccw[i * 2 + 1]);
                var rx:Number = Number(ccw[inx * 2]), rz:Number = Number(ccw[inx * 2 + 1]);
                var ax:Number = qx - px, az:Number = qz - pz;
                var bx:Number = rx - qx, bz:Number = rz - qz;
                var la:Number = Math.sqrt(ax * ax + az * az);
                var lb:Number = Math.sqrt(bx * bx + bz * bz);
                if (la < 1e-6 || lb < 1e-6)
                {
                    out[i * 2] = qx;
                    out[i * 2 + 1] = qz;
                    continue;
                }
                ax /= la; az /= la; bx /= lb; bz /= lb;
                // CCW interior normal = (-dz, dx) for each edge.
                var n1x:Number = -az * sgn, n1z:Number = ax * sgn;
                var n2x:Number = -bz * sgn, n2z:Number = bx * sgn;
                var mx:Number = n1x + n2x, mz:Number = n1z + n2z;
                var ml:Number = Math.sqrt(mx * mx + mz * mz);
                if (ml < 1e-6)
                {
                    out[i * 2] = qx + n1x * d;
                    out[i * 2 + 1] = qz + n1z * d;
                    continue;
                }
                mx /= ml; mz /= ml;
                var dot:Number = mx * n1x + mz * n1z;
                if (dot < 0.35) dot = 0.35;
                var len:Number = Math.min(3 * Math.abs(d), Math.abs(d) / dot);
                if (d < 0) len = -len;
                out[i * 2] = qx + mx * len;
                out[i * 2 + 1] = qz + mz * len;
            }
            return out;
        }

        // Vertical wall ribbon around a flat ring; `baseY`..`topY` with outward
        // normals for a CCW ring.
        private function _wallRing(g:CityGeo, ring:Array, baseY:Number, topY:Number):void
        {
            var ccw:Array = _ccwRing(ring);
            var n:int = ccw.length / 2;
            var i:int;
            for (i = 0; i < n; i++)
            {
                var j:int = (i + 1) % n;
                var ax:Number = Number(ccw[i * 2]), az:Number = Number(ccw[i * 2 + 1]);
                var bx:Number = Number(ccw[j * 2]), bz:Number = Number(ccw[j * 2 + 1]);
                var dx:Number = bx - ax, dz:Number = bz - az;
                var len:Number = Math.sqrt(dx * dx + dz * dz);
                if (len < 0.05) continue;
                g.addWall(ax, az, bx, bz, baseY, topY, 0, len, 4.0);
                _parts++;
            }
        }

        // --------------------------------------------------------------- ground

        private function _buildGround(cp:Object):void
        {
            var outline:Array = cp["outline"] as Array;
            if (outline == null || outline.length < 6) return;
            var wall:CityGeo = _g("wall");
            // Schist plinth from the street to 1.05 m and its top cap.
            _wallRing(wall, outline, 0.05, PARK_TOP);
            wall.addFlatPoly(outline, PARK_TOP, 0.0);
            _parts++;
            // 0.6 m perimeter strip is the wall top; the lawn border starts
            // inside it (reference cpLawnPts = offsetPolygonInward(cpWall, 0.6)).
            var base:CityGeo = _g("base");
            var inset:Array = _offsetRing(outline, 0.6);
            base.addFlatPoly(inset, LAWN_TOP, 0.12);
            _parts++;
            var meadow:CityGeo = _g("meadow");
            var lawns:Array = cp["lawns"] as Array;
            var i:int;
            if (lawns != null)
            {
                for (i = 0; i < lawns.length; i++)
                {
                    var l:Object = lawns[i] as Object;
                    var lr:Array = l["ring"] as Array;
                    if (lr != null && lr.length >= 6)
                    {
                        meadow.addFlatPoly(lr, MEADOW_TOP, 0.12);
                        _parts++;
                    }
                }
            }
        }

        private function _buildWater(cp:Object):void
        {
            var waters:Array = cp["water"] as Array;
            if (waters == null || waters.length == 0) return;
            var i:int;
            var best:int = 0;
            var bestArea:Number = -1;
            for (i = 0; i < waters.length; i++)
            {
                var wi:Object = waters[i] as Object;
                var wr:Array = wi["ring"] as Array;
                if (wr == null) continue;
                var ar:Number = Math.abs(_ringArea(wr));
                if (ar > bestArea) { bestArea = ar; best = i; }
            }
            var water:CityGeo = _g("water");
            var path:CityGeo = _g("path");
            for (i = 0; i < waters.length; i++)
            {
                var w:Object = waters[i] as Object;
                var ring:Array = w["ring"] as Array;
                if (ring == null || ring.length < 6) continue;
                if (i == best)
                {
                    // Reservoir: raised stone basin with a 6 m running track
                    // surrounding the water (reference offsetPolygon(pts,-6)).
                    // The track is drawn as an annulus strip, not a filled
                    // polygon under the water: at 600 m the 2 cm reference gap
                    // between 1.56 and 1.58 z-fights across the whole reservoir.
                    // Both rings must run in the same vertex order: the source
                    // reservoir ring is clockwise while _offsetRing returns CCW.
                    var innerRing:Array = _ccwRing(ring);
                    var track:Array = _offsetRing(innerRing, -6);
                    _trackStrip(path, innerRing, track, RES_BASIN);
                    _wallRing(path, track, PARK_TOP, RES_BASIN);
                    _parts++;
                    water.addFlatPoly(ring, RES_WATER, 0.0);
                }
                else
                {
                    water.addFlatPoly(ring, WATER_TOP, 0.0);
                }
                _parts++;
            }
        }

        // Flat annulus between an inner ring (the water edge) and a same-count
        // outward offset ring (the track edge), facing +Y.
        private function _trackStrip(g:CityGeo, inner:Array, outer:Array, y:Number):void
        {
            var n:int = inner.length / 2;
            if (outer == null || outer.length != inner.length) return;
            var i:int;
            for (i = 0; i < n; i++)
            {
                var j:int = (i + 1) % n;
                var a:Vector.<Number> = Vector.<Number>([Number(inner[i * 2]), y, Number(inner[i * 2 + 1])]);
                var b:Vector.<Number> = Vector.<Number>([Number(outer[i * 2]), y, Number(outer[i * 2 + 1])]);
                var c:Vector.<Number> = Vector.<Number>([Number(outer[j * 2]), y, Number(outer[j * 2 + 1])]);
                var d:Vector.<Number> = Vector.<Number>([Number(inner[j * 2]), y, Number(inner[j * 2 + 1])]);
                g.addQuad(a, b, c, d, 0, 1, 0);
            }
        }

        private function _buildDrives(cp:Object):void
        {
            var drives:Array = cp["drives"] as Array;
            if (drives == null) return;
            var drive:CityGeo = _g("drive");
            var i:int;
            var k:int;
            for (i = 0; i < drives.length; i++)
            {
                var d:Object = drives[i] as Object;
                var pts:Array = d["pts"] as Array;
                if (pts == null) continue;
                var n:int = pts.length / 2;
                if (n < 2) continue;
                var w:Number = Number(d["w"]);
                if (w <= 0) w = 8.5;
                var trans:Boolean = Boolean(d["transverse"]);
                var y:Number = trans ? TRANS_TOP : DRIVE_TOP;
                for (k = 0; k < n - 1; k++)
                {
                    var x1:Number = Number(pts[k * 2]);
                    var z1:Number = Number(pts[k * 2 + 1]);
                    var x2:Number = Number(pts[(k + 1) * 2]);
                    var z2:Number = Number(pts[(k + 1) * 2 + 1]);
                    var dx:Number = x2 - x1;
                    var dz:Number = z2 - z1;
                    var len:Number = Math.sqrt(dx * dx + dz * dz);
                    if (len < 0.5) continue;
                    var L:Number = len + Math.min(2.5, w * 0.3);
                    var ux:Number = dx / len, uz:Number = dz / len;
                    var vx:Number = -uz, vz:Number = ux;
                    var mx:Number = (x1 + x2) * 0.5, mz:Number = (z1 + z2) * 0.5;
                    var hl:Number = L * 0.5, hw:Number = w * 0.5;
                    var ax:Number = mx - ux * hl, az:Number = mz - uz * hl;
                    var bx:Number = mx + ux * hl, bz:Number = mz + uz * hl;
                    var a0:Vector.<Number> = Vector.<Number>([ax - vx * hw, y, az - vz * hw]);
                    var b0:Vector.<Number> = Vector.<Number>([bx - vx * hw, y, bz - vz * hw]);
                    var c0:Vector.<Number> = Vector.<Number>([bx + vx * hw, y, bz + vz * hw]);
                    var d0:Vector.<Number> = Vector.<Number>([ax + vx * hw, y, az + vz * hw]);
                    drive.addQuad(a0, b0, c0, d0, 0, 1, 0);
                    _parts++;
                }
            }
        }

        // -------------------------------------------------------------- bridges

        // Reference addStoneArchBridge: 9 spandrel segments on a circular
        // arch, cambered deck, side parapets, heavy rusticated end abutments.
        // The boxes are emitted as oriented beams because CityGeo has no
        // arbitrary-Z-rotated box.
        private function _archBridge(cx:Number, cz:Number, rotY:Number,
                                     span:Number, width:Number, archRise:Number,
                                     wallKey:String, deckKey:String):void
        {
            var wall:CityGeo = _g(wallKey);
            var deck:CityGeo = _g(deckKey);
            var baseY:Number = 1.22;
            var cs:Number = Math.cos(rotY), sn:Number = Math.sin(rotY);
            var numSegs:int = 9;
            var segLen:Number = span / numSegs;
            var i:int;
            for (i = 0; i < numSegs; i++)
            {
                var u:Number = ((i + 0.5) / numSegs) * 2.0 - 1.0;
                var archY:Number = (1.0 - u * u) * archRise;
                if (archY < 0.15) archY = 0.15;
                var xPos:Number = u * (span * 0.48);
                var tiltZ:Number = -2.0 * u * (archRise / (span * 0.55)) * 0.65;
                var spandrelH:Number = 0.55 + (1.0 - Math.abs(u) * 0.35) * 0.45;
                // spandrel wall segment
                _tiltBox(wall, cx, baseY, cz, cs, sn, xPos,
                         archY + spandrelH * 0.35, 0, segLen * 1.08, spandrelH, width, tiltZ);
                // cambered deck
                _tiltBox(deck, cx, baseY, cz, cs, sn, xPos,
                         archY + spandrelH * 0.78, 0, segLen * 1.08, 0.22, width - 0.7, tiltZ);
                // parapets
                _tiltBox(wall, cx, baseY, cz, cs, sn, xPos,
                         archY + spandrelH * 0.78 + 0.44, width * 0.5 - 0.20,
                         segLen * 1.06, 0.78, 0.38, tiltZ);
                _tiltBox(wall, cx, baseY, cz, cs, sn, xPos,
                         archY + spandrelH * 0.78 + 0.44, -(width * 0.5 - 0.20),
                         segLen * 1.06, 0.78, 0.38, tiltZ);
            }
            // abutments
            _tiltBox(wall, cx, baseY, cz, cs, sn, span * 0.49, 0.52, 0,
                     2.6, 1.35, width + 1.0, 0);
            _tiltBox(wall, cx, baseY, cz, cs, sn, -span * 0.49, 0.52, 0,
                     2.6, 1.35, width + 1.0, 0);
        }

        // Axis-aligned box of size (lenX, hY, dZ) rotated about local Z by
        // rotZ, inside a frame rotated about Y by (cs, sn) at (cx, cz) with
        // origin y = baseY.
        private function _tiltBox(g:CityGeo, cx:Number, baseY:Number, cz:Number,
                                  cs:Number, sn:Number,
                                  lx:Number, ly:Number, lz:Number,
                                  lenX:Number, hY:Number, dZ:Number,
                                  rotZ:Number):void
        {
            var ca:Number = Math.cos(rotZ), sa:Number = Math.sin(rotZ);
            var hl:Number = lenX * 0.5;
            var x0:Number = lx - ca * hl, y0:Number = ly - sa * hl;
            var x1:Number = lx + ca * hl, y1:Number = ly + sa * hl;
            var wx0:Number = cx + x0 * cs + lz * sn;
            var wz0:Number = cz - x0 * sn + lz * cs;
            var wx1:Number = cx + x1 * cs + lz * sn;
            var wz1:Number = cz - x1 * sn + lz * cs;
            g.addBeam(wx0, baseY + y0, wz0, wx1, baseY + y1, wz1, dZ, hY);
            _parts++;
        }

        private function _site(cp:Object, name:String,
                               fx:Number, fz:Number):Object
        {
            var sites:Object = cp["sites"] as Object;
            if (sites != null)
            {
                var s:Object = sites[name] as Object;
                if (s != null) return s;
            }
            return { x: fx, z: fz, ang: 0 };
        }

        private function _buildBridges(cp:Object):void
        {
            var gap:Object = _site(cp, "Gapstow Bridge", -202.8, -1594.1);
            _archBridge(Number(gap["x"]), Number(gap["z"]),
                        -Number(gap["ang"]), 24.0, 5.2, 2.25, "wall", "path");
            var bow:Object = _site(cp, "Bow Bridge", -526.4, -2536.1);
            _archBridge(Number(bow["x"]), Number(bow["z"]),
                        -Number(bow["ang"]), 30.0, 4.8, 2.1, "marble", "path");
        }

        // --------------------------------------------------------- Mall / terrace

        private function _buildMall(cp:Object):void
        {
            var beth:Object = _site(cp, "Bethesda Fountain", -379.5, -2434.2);
            var bx:Number = Number(beth["x"]);
            var bz:Number = Number(beth["z"]);
            var drive:CityGeo = _g("drive");
            var marble:CityGeo = _g("marble");
            var statue:CityGeo = _g("statue");
            // The Mall / Literary Walk (66th to 72nd St) up to Bethesda Terrace.
            var MALL_LEN:Number = 390;
            drive.addBox(bx + 6, 1.18, bz + 46 + MALL_LEN * 0.5, 18, 0.16, MALL_LEN, 0);
            _parts++;
            // Bethesda Terrace, basin and the Angel of the Waters fountain.
            marble.addBox(bx + 4, 1.8, bz + 20, 48, 2.2, 16, 0);
            marble.addCyl(bx, bz, 0.95, 2.05, 10.2, 9.5, 20);
            marble.addDisc(bx, bz, 9.5, 2.05, 20);
            statue.addCyl(bx, bz, 1.2, 6.4, 1.6, 0.8, 10);
            _parts++;
        }

        // --------------------------------------------------------------- rocks

        private function _buildRocks(cp:Object):void
        {
            var belv:Object = _site(cp, "Belvedere Castle", -505.8, -2999.8);
            var bx:Number = Number(belv["x"]);
            var bz:Number = Number(belv["z"]);
            var rock:CityGeo = _g("rock");
            var xs:Array = [-585, -430, bx - 2, -150, -690];
            var zs:Array = [-1745, -1690, bz + 6, -1700, -2700];
            var sx:Array = [2.1, 1.7, 2.3, 1.5, 1.8];
            var sy:Array = [0.78, 0.65, 1.25, 0.62, 0.72];
            var sz:Array = [1.65, 1.40, 1.85, 1.30, 1.50];
            var i:int;
            for (i = 0; i < 5; i++)
            {
                var rx:Number = 5.6 * Number(sx[i]);
                var ry:Number = 5.6 * Number(sy[i]);
                var rz:Number = 5.6 * Number(sz[i]);
                rock.addEllipsoidTop(Number(xs[i]), 1.05, Number(zs[i]),
                                     rx, ry, rz, 8, 3);
                rock.addEllipsoidTop(Number(xs[i]) + 5.2, 0.92, Number(zs[i]) + 3.4,
                                     rx * 0.72, ry * 0.52, rz * 0.68, 8, 2);
                _parts++;
            }
        }

        private function _buildCastle(cp:Object):void
        {
            var belv:Object = _site(cp, "Belvedere Castle", -505.8, -2999.8);
            var bx:Number = Number(belv["x"]);
            var bz:Number = Number(belv["z"]);
            var wall:CityGeo = _g("wall");
            wall.addBox(bx, 10.5, bz, 12, 11, 10, 0);
            wall.addCyl(bx + 6, bz + 3, 5, 21, 3.4, 3.2, 12);
            wall.addDisc(bx + 6, bz + 3, 3.2, 21, 12);
            _parts++;
        }

        // ------------------------------------------------------------ plaza circles

        private function _buildCircles(cp:Object):void
        {
            var gap:Object = _site(cp, "Pulitzer Fountain", -31.7, -1327.2);
            var gx:Number = Number(gap["x"]);
            var gz:Number = Number(gap["z"]);
            var marble:CityGeo = _g("marble");
            var gold:CityGeo = _g("gold");
            marble.addCyl(gx, gz, 0.025, 0.475, 17, 16, 24);
            marble.addDisc(gx, gz, 16, 0.475, 24);
            gold.addBox(gx, 2.6, gz - 28, 2.4, 4.2, 4.4, 0);
            _parts++;
            var colC:Object = _site(cp, "Columbus Circle", -860.2, -1375.3);
            var cx:Number = Number(colC["x"]);
            var cz:Number = Number(colC["z"]);
            marble.addCyl(cx, cz, 0.0, 0.5, 16, 15, 24);
            marble.addDisc(cx, cz, 15, 0.5, 24);
            marble.addCyl(cx, cz, 0.5, 18.5, 1.5, 1.1, 12);
            marble.addDisc(cx, cz, 1.1, 18.5, 12);
            _parts++;
        }
    }
}
