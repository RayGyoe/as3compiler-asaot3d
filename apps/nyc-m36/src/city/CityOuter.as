// CityOuter -- batch 31: the Manhattan street grid outside the playable window.
//
// The window owns CityBuilder's road paint and street furniture. Everything
// outside it had only the 2,691 sidewalk blocks (CityIsland._buildBlocks) and
// the dark land slab: no lane lines, no crosswalks, no signals, lamps, hydrants
// or mailboxes. This class ports the same rules from street-details.js /
// CityBuilder to the full 22-avenue / 132-street runs that gen-nyc.cjs now
// writes into island.bin:
//
//   paint       lane dashes + double-yellow medians + crosswalk bars
//   signals     diagonal mast pair per avenue x street crossing
//   lamps       cobra heads along avenues, cast-iron globe posts along streets
//   hydrants    the street-details avenue-interval pair
//   mailboxes   the blue USPS box between them
//
// Furniture is written ONCE into per-material DynMesh batches (the instanced
// unit-box batches Traffic and PedRender use), not merged into static CityGeo
// meshes. Merging 115k boxes into CityGeo cost ~1.85M double-precision vertices
// and ~850 MB RSS on the native channel; the instanced batches keep the vertex
// data at one box per material and the per-instance rows are ~10 MB. They are
// committed once and never touched again. City.lampBulb / City.pedGlobe are
// shared with the window's lamps so City.setNight lights everything together;
// the outer signal lenses are static (avenue green / street red) because the
// clock-driven lens ShaderMaterial has no instanced vertex stage.
package city
{
    import asaot.three.materials.Material;
    import asaot.three.materials.MeshBasicMaterial;
    import asaot.three.materials.MeshStandardMaterial;
    import asaot.three.objects.Group;

    public class CityOuter
    {
        private static const PAINT_Y:Number = -0.018;
        private static const YELLOW_Y:Number = -0.015;
        private static const HEAD_W:Number = 0.40;
        private static const HEAD_H:Number = 1.12;
        private static const HEAD_D:Number = 0.28;

        // Slot budgets: the fixture has 2136 masts, 2713 cobras, 4827 posts,
        // 2567 hydrants and 1287 mailboxes; these leave ~50% headroom.
        private static const CAP_MASTS:int = 3200;
        private static const CAP_COBRAS:int = 4000;
        private static const CAP_POSTS:int = 6000;
        private static const CAP_HYDRANTS:int = 4000;
        private static const CAP_MAILBOXES:int = 2000;

        private var _host:CityIsland;
        private var _city:City;
        private var _avenues:Array;
        private var _streets:Array;
        private var _winX0:Number;
        private var _winZ0:Number;
        private var _winX1:Number;
        private var _winZ1:Number;

        private var _group:Group;
        private var _dPole:DynMesh;
        private var _dHousing:DynMesh;
        private var _dBlade:DynMesh;
        private var _dLens:DynMesh;
        private var _dBulb:DynMesh;
        private var _dGlobe:DynMesh;
        private var _dHydrant:DynMesh;
        private var _dMailbox:DynMesh;

        private var _signals:int = 0;
        private var _masts:int = 0;
        private var _cobras:int = 0;
        private var _posts:int = 0;
        private var _hydrants:int = 0;
        private var _mailboxes:int = 0;
        private var _paintQuads:int = 0;

        public function CityOuter()
        {
        }

        public function build(city:City, data:Object, host:CityIsland,
                              winX0:Number, winZ0:Number, winX1:Number, winZ1:Number):String
        {
            _city = city;
            _host = host;
            _avenues = data["avenues"] as Array;
            _streets = data["streets"] as Array;
            _winX0 = winX0;
            _winZ0 = winZ0;
            _winX1 = winX1;
            _winZ1 = winZ1;
            if (_avenues == null || _streets == null)
                return "no road runs";

            _makeBatches();
            _buildPaint();
            _buildSignals();
            _buildAvenueLamps();
            _buildStreetPosts();
            _buildHydrants();

            _dPole.commit();
            _dHousing.commit();
            _dBlade.commit();
            _dLens.commit();
            _dBulb.commit();
            _dGlobe.commit();
            _dHydrant.commit();
            _dMailbox.commit();
            _host.addOuterGroup(_group);
            return "signals " + _signals + " (" + _masts + " masts), cobras " + _cobras
                   + ", posts " + _posts + ", hydrants " + _hydrants
                   + ", mailboxes " + _mailboxes + ", paint quads " + _paintQuads;
        }

        // ------------------------------------------------------------ materials

        private function _std(hex:uint, rough:Number, metal:Number):MeshStandardMaterial
        {
            var m:MeshStandardMaterial = new MeshStandardMaterial();
            m.color.setHex(hex);
            m.roughness = rough;
            m.metalness = metal;
            return m;
        }

        private function _makeBatches():void
        {
            _group = new Group();
            _group.name = "outer-street";

            var poleMat:MeshStandardMaterial = _std(0x3b4046, 0.45, 0.78);
            var housingMat:MeshStandardMaterial = _std(0xe6a817, 0.38, 0.35);
            var bladeMat:MeshStandardMaterial = _std(0xffffff, 0.32, 0.0);
            bladeMat.map = CityTextures.streetBlade();
            var hydrantMat:MeshStandardMaterial = _std(0xb8241e, 0.50, 0.40);
            var mailboxMat:MeshStandardMaterial = _std(0x183c7a, 0.45, 0.35);

            var bulb:MeshBasicMaterial = _city.lampBulb;
            if (bulb == null)
            {
                bulb = new MeshBasicMaterial();
                bulb.color.setHex(0xd8d2c4);
            }
            var globe:MeshBasicMaterial = _city.pedGlobe;
            if (globe == null)
            {
                globe = new MeshBasicMaterial();
                globe.color.setHex(0xe0dccd);
            }

            _dPole = _batch(CAP_MASTS * 3 + CAP_COBRAS * 3 + CAP_POSTS * 2, poleMat, "outer-poles");
            _dHousing = _batch(CAP_MASTS * 3, housingMat, "outer-housing");
            _dBlade = _batch(CAP_MASTS, bladeMat, "outer-blades");
            _dLens = _batch(CAP_MASTS * 6, bulb, "outer-lenses");
            _dBulb = _batch(CAP_MASTS + CAP_COBRAS, bulb, "outer-bulbs");
            _dGlobe = _batch(CAP_POSTS, globe, "outer-globes");
            _dHydrant = _batch(CAP_HYDRANTS * 2, hydrantMat, "outer-hydrants");
            _dMailbox = _batch(CAP_MAILBOXES, mailboxMat, "outer-mailboxes");
        }

        private function _batch(slots:int, mat:Material, name:String):DynMesh
        {
            var d:DynMesh = new DynMesh(slots, mat, name);
            d.mesh.castShadow = false;
            d.mesh.receiveShadow = false;
            _group.add(d.mesh);
            return d;
        }

        // --------------------------------------------------------------- helpers

        private function _inWin(x:Number, z:Number, margin:Number):Boolean
        {
            return x > _winX0 - margin && x < _winX1 + margin
                   && z > _winZ0 - margin && z < _winZ1 + margin;
        }

        private function _crossesX(segs:Array, z:Number):Boolean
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

        private function _widthAt(segs:Array, z:Number):Number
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

        private function _nearCrossStreet(z:Number, margin:Number):Boolean
        {
            var i:int;
            for (i = 0; i < _streets.length; i++)
            {
                if (Math.abs(Number((_streets[i] as Object)["z"]) - z) < margin) return true;
            }
            return false;
        }

        // ----------------------------------------------------------------- paint

        private function _buildPaint():void
        {
            var white:CityGeo = new CityGeo(60000);
            var yellow:CityGeo = new CityGeo(24000);
            var i:int;
            var j:int;
            for (i = 0; i < _avenues.length; i++)
            {
                var avenue:Object = _avenues[i];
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
                        if (!_nearCrossStreet(z + 1.5, 11) && !_inWin(x, z + 1.5, 2.0))
                        {
                            var b:int;
                            for (b = 1; b < lanes; b++)
                            {
                                if (dir == 0 && b * 2 == lanes) continue;
                                var bx:Number = x + (b / lanes - 0.5) * width * 0.78;
                                white.addRect(bx - 0.07, z, bx + 0.07, z + 3, PAINT_Y);
                                _paintQuads++;
                            }
                        }
                        z += 9;
                    }
                    if (dir == 0)
                    {
                        var zz:Number = zA + 2;
                        while (zz + 3 < zB)
                        {
                            if (!_nearCrossStreet(zz + 1.5, 11) && !_inWin(x, zz + 1.5, 2.0))
                            {
                                yellow.addRect(x - 0.27, zz, x - 0.13, zz + 3, YELLOW_Y);
                                yellow.addRect(x + 0.13, zz, x + 0.27, zz + 3, YELLOW_Y);
                                _paintQuads += 2;
                            }
                            zz += 3.3;
                        }
                    }
                }
            }

            // Crosswalks: the same two bars straddling every avenue centreline.
            for (i = 0; i < _streets.length; i++)
            {
                var street:Object = _streets[i];
                var sz:Number = Number(street["z"]);
                var runs:Array = street["segs"] as Array;
                for (j = 0; j < runs.length; j++)
                {
                    var run:Array = runs[j] as Array;
                    var rx0:Number = Math.min(Number(run[0]), Number(run[1]));
                    var rx1:Number = Math.max(Number(run[0]), Number(run[1]));
                    var k:int;
                    for (k = 0; k < _avenues.length; k++)
                    {
                        var ax:Number = Number((_avenues[k] as Object)["x"]);
                        if (ax < rx0 || ax > rx1) continue;
                        if (_inWin(ax, sz, 2.0)) continue;
                        white.addRect(ax - 5.5, sz - 2.2, ax - 1.4, sz + 2.2, PAINT_Y);
                        white.addRect(ax + 1.4, sz - 2.2, ax + 5.5, sz + 2.2, PAINT_Y);
                        _paintQuads += 2;
                    }
                }
            }

            var wm:MeshStandardMaterial = _std(0xc8c2ad, 0.92, 0.0);
            var ym:MeshStandardMaterial = _std(0xc9a42e, 0.90, 0.0);
            _host.addOuterStatic(white, wm, "outer-paint");
            _host.addOuterStatic(yellow, ym, "outer-paint-yellow");
        }

        // --------------------------------------------------------------- signals

        private function _lensHead(cx:Number, cy:Number, cz:Number, rotated:Boolean,
                                  avenue:Boolean):void
        {
            var k:int;
            for (k = 0; k < 3; k++)
            {
                var ly:Number = (k == 0) ? 0.36 : (k == 1 ? 0.0 : -0.36);
                var slot:int = _dLens.usedCount();
                if (!rotated) _dLens.box(cx, cy + ly, cz, 0.25, 0.25, HEAD_D + 0.04, 0);
                else _dLens.box(cx, cy + ly, cz, HEAD_D + 0.04, 0.25, 0.25, 0);
                // Avenue heads hold green, cross-street heads red: the two
                // states the 60 s clock spends most of its time in.
                var on:Boolean = avenue ? (k == 2) : (k == 0);
                if (on)
                {
                    if (k == 0) _dLens.colorAt(slot, 0.95, 0.13, 0.08);
                    else if (k == 1) _dLens.colorAt(slot, 0.95, 0.58, 0.08);
                    else _dLens.colorAt(slot, 0.10, 0.85, 0.25);
                }
                else
                {
                    _dLens.colorAt(slot, 0.03, 0.04, 0.05);
                }
            }
        }

        private function _buildSignals():void
        {
            var ai:int;
            var si:int;
            var ci:int;
            for (ai = 0; ai < _avenues.length; ai++)
            {
                var av:Object = _avenues[ai];
                var ax:Number = Number(av["x"]);
                var aSegs:Array = av["segs"] as Array;
                for (si = 0; si < _streets.length; si++)
                {
                    var st:Object = _streets[si];
                    var stZ:Number = Number(st["z"]);
                    if (!_crossesX(aSegs, stZ)) continue;
                    var sSegs:Array = st["segs"] as Array;
                    var sWidth:Number = 0;
                    var inStreet:Boolean = false;
                    var q:int;
                    for (q = 0; q < sSegs.length; q++)
                    {
                        var rs:Array = sSegs[q] as Array;
                        var qx0:Number = Math.min(Number(rs[0]), Number(rs[1]));
                        var qx1:Number = Math.max(Number(rs[0]), Number(rs[1]));
                        if (ax >= qx0 && ax <= qx1)
                        {
                            inStreet = true;
                            sWidth = Number(rs[3]);
                            break;
                        }
                    }
                    if (!inStreet) continue;
                    if (_inWin(ax, stZ, 6.0)) continue;
                    var aWidth:Number = Math.max(_widthAt(aSegs, stZ), 7.0);
                    if (sWidth < 7.0) sWidth = 7.0;
                    var cornerOffsetX:Number = aWidth * 0.5 + 1.25;
                    var cornerOffsetZ:Number = sWidth * 0.5 + 1.25;

                    // Diagonal pair: NE (sx +1, sz -1, arm toward -x) and SW.
                    for (ci = 0; ci < 2; ci++)
                    {
                        var cSx:Number = (ci == 0) ? 1 : -1;
                        var cSz:Number = (ci == 0) ? -1 : 1;
                        var armDir:Number = (ci == 0) ? -1 : 1;
                        var px:Number = ax + cSx * cornerOffsetX;
                        var pz:Number = stZ + cSz * cornerOffsetZ;
                        if (_inWin(px, pz, 2.0)) continue;
                        if (ci == 1) _signals++;
                        _masts++;

                        // 6.4 m vertical mast, blade, WALK box, cantilever arm.
                        _dPole.box(px, 3.3, pz, 0.14, 6.4, 0.14, 0);
                        _dBlade.box(px + armDir * 0.68, 4.65, pz, 1.38, 0.34, 0.08, 0);
                        _dHousing.box(px + armDir * 0.24, 3.15, pz, 0.34, 0.40, 0.24, 0);
                        _dPole.box(px + armDir * 3.25, 6.1, pz, 6.5, 0.11, 0.11, 0);
                        // Corner cobra luminaire at 6.22 m, 1.85 m along the arm.
                        var clx:Number = px + armDir * 1.85;
                        _dPole.box(clx, 6.22, pz, 1.0, 0.20, 0.42, 0);
                        _dBulb.box(clx, 6.115, pz, 0.55, 0.035, 0.26, 0);
                        // Avenue head at 3.1 m (yaw 0), cross street's at 5.5 m
                        // (turned 90 deg): same 5.42 m centre as CityBuilder.
                        var aveX:Number = px + armDir * 3.1;
                        _dHousing.box(aveX, 5.42, pz, HEAD_W, HEAD_H, HEAD_D, 0);
                        _lensHead(aveX, 5.42, pz, false, true);
                        var stX:Number = px + armDir * 5.5;
                        _dHousing.box(stX, 5.42, pz, HEAD_D, HEAD_H, HEAD_W, 0);
                        _lensHead(stX, 5.42, pz, true, false);
                    }
                }
            }
        }

        // ------------------------------------------------------------ cobra lamps

        private function _buildAvenueLamps():void
        {
            var ai:int;
            var si:int;
            for (ai = 0; ai < _avenues.length; ai++)
            {
                var av:Object = _avenues[ai];
                var ax:Number = Number(av["x"]);
                var segs:Array = av["segs"] as Array;
                for (si = 0; si < segs.length; si++)
                {
                    var seg:Array = segs[si] as Array;
                    var zA:Number = Math.min(Number(seg[0]), Number(seg[1]));
                    var zB:Number = Math.max(Number(seg[0]), Number(seg[1]));
                    var w:Number = Number(seg[2]);
                    var z:Number = zA + 18;
                    var side:int = 1;
                    while (z < zB - 12)
                    {
                        var lx:Number = ax + side * (w * 0.5 + 1.08);
                        var lz:Number = z;
                        if (!_inWin(lx, lz, 3.0))
                        {
                            var outX:Number = -side;
                            // 8.4 m pole, 2.3 m arm, cobra head at 8.08 m.
                            _dPole.box(lx, 4.3, lz, 0.12, 8.4, 0.12, 0);
                            _dPole.box(lx + outX * 1.15, 8.2, lz, 2.3, 0.09, 0.09, 0);
                            var hx:Number = lx + outX * 2.6;
                            _dPole.box(hx, 8.08, lz, 1.0, 0.20, 0.38, 0);
                            _dBulb.box(hx, 7.975, lz, 0.55, 0.035, 0.26, 0);
                            _cobras++;
                        }
                        side = -side;
                        z += 38;
                    }
                }
            }
        }

        // -------------------------------------------------------- cast-iron posts

        private function _buildStreetPosts():void
        {
            var si:int;
            var ri:int;
            for (si = 0; si < _streets.length; si++)
            {
                var st:Object = _streets[si];
                var sz:Number = Number(st["z"]);
                var runs:Array = st["segs"] as Array;
                for (ri = 0; ri < runs.length; ri++)
                {
                    var run:Array = runs[ri] as Array;
                    var xA:Number = Math.min(Number(run[0]), Number(run[1]));
                    var xB:Number = Math.max(Number(run[0]), Number(run[1]));
                    var w:Number = Number(run[3]);
                    var x:Number = xA + 14;
                    var side:int = 1;
                    while (x < xB - 12)
                    {
                        var pz:Number = sz + side * (w * 0.5 + 1.22);
                        if (!_inWin(x, pz, 3.0))
                        {
                            // 3.7 m post + capital + opal globe (a box in the
                            // instanced batch; the window's posts use domes).
                            _dPole.box(x, 1.97, pz, 0.12, 3.70, 0.12, 0);
                            _dPole.box(x, 3.78, pz, 0.26, 0.16, 0.26, 0);
                            _dGlobe.box(x, 3.98, pz, 0.40, 0.40, 0.40, 0);
                            _posts++;
                        }
                        side = -side;
                        x += 54;
                    }
                }
            }
        }

        // ------------------------------------------------------ hydrants / boxes

        private function _buildHydrants():void
        {
            var ai:int;
            var row:int;
            for (ai = 0; ai < _avenues.length; ai++)
            {
                var av:Object = _avenues[ai];
                var ax:Number = Number(av["x"]);
                var segs:Array = av["segs"] as Array;
                for (row = 0; row + 1 < _streets.length; row++)
                {
                    var szA:Number = Number((_streets[row] as Object)["z"]);
                    var szB:Number = Number((_streets[row + 1] as Object)["z"]);
                    var zMid:Number = (szA + szB) * 0.5;
                    if (!_crossesX(segs, zMid)) continue;
                    var hw:Number = _widthAt(segs, zMid);
                    var h1x:Number = ax - hw * 0.5 - 0.8;
                    var h1z:Number = zMid - 16;
                    var h2x:Number = ax + hw * 0.5 + 0.8;
                    var h2z:Number = zMid + 16;
                    if (!_inWin(h1x, h1z, 2.0))
                    {
                        _dHydrant.box(h1x, 0.575, h1z, 0.44, 0.85, 0.44, 0);
                        _dHydrant.box(h1x, 1.04, h1z, 0.30, 0.12, 0.30, 0);
                        _hydrants++;
                    }
                    if (!_inWin(h2x, h2z, 2.0))
                    {
                        _dHydrant.box(h2x, 0.575, h2z, 0.44, 0.85, 0.44, 0);
                        _dHydrant.box(h2x, 1.04, h2z, 0.30, 0.12, 0.30, 0);
                        _hydrants++;
                    }
                    var mbx:Number = ax + hw * 0.5 + 1.2;
                    var mbz:Number = zMid - 22;
                    if (!_inWin(mbx, mbz, 2.0))
                    {
                        _dMailbox.box(mbx, 0.775, mbz, 0.65, 1.25, 0.65, 0);
                        _mailboxes++;
                    }
                }
            }
        }
    }
}
