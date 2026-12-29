// CityBridges -- batch 29: the four East River crossings from the reference's
// js/boroughs.js (buildSuspensionBridge / buildBrooklynBridge /
// buildQueensboroBridge), using the same specs as city-config.js
// (EAST_RIVER_BRIDGES) and the GEO.bridges anchors:
//
//   Queensboro (59th St)  cantilever   1720 m, 4 piers, double-deck truss
//   Williamsburg          suspension   2040 m, riveted lattice towers
//   Manhattan             suspension   1700 m, steel portal-arch towers
//   Brooklyn              gothic       1480 m, granite twin-arch towers
//
// The reference's beam() basis is reproduced exactly (X along the member, Y
// thickness `a`, Z width `b`) and every member is merged into one CityGeo per
// material -- the reference uses an InstancedMesh per material; here a static
// block per material (the island path D354 already proved static envelopes).
package city
{
    import asaot.three.core.BufferGeometry;
    import asaot.three.materials.Material;
    import asaot.three.materials.MeshStandardMaterial;
    import asaot.three.objects.Group;
    import asaot.three.objects.Mesh;

    public class CityBridges
    {
        private var _geos:Object;
        private var _mats:Object;
        private var _meshes:int = 0;
        private var _parts:int = 0;

        private var _ax:Number = 0, _az:Number = 0;
        private var _ux:Number = 1, _uz:Number = 0;
        private var _L:Number = 1;
        private var _profR1:Number = 0;
        private var _profR2:Number = 1;
        private var _profDeckY:Number = 40;
        private var _profRamp:Number = 0.9;
        private var _towers:Array;

        public function build(city:City, geo:Object):Group
        {
            _geos = {};
            _mats = {};
            _meshes = 0;
            _parts = 0;
            var out:Group = new Group();
            out.name = "bridges";
            _initMats();

            var br:Object = geo["bridges"] as Object;
            var land:Array = geo["land"] as Array;
            var manhattan:Array = (land != null && land.length > 0) ? (land[0] as Array) : null;
            if (br != null)
            {
                if (br["queensboro"] != null) _queensboro(br["queensboro"] as Object, manhattan);
                if (br["williamsburg"] != null) _suspension("williamsburg", br["williamsburg"] as Object, manhattan);
                if (br["manhattan"] != null) _suspension("manhattan", br["manhattan"] as Object, manhattan);
                if (br["brooklyn"] != null) _brooklyn(br["brooklyn"] as Object, manhattan);
            }

            var mats:Array = ["deck", "pier", "granite", "lamp", "necklace",
                              "queensboro", "williamsburg", "manhattan", "brooklyn"];
            var i:int;
            for (i = 0; i < mats.length; i++)
            {
                var key:String = String(mats[i]);
                var g:CityGeo = _geos[key] as CityGeo;
                var m:Material = _mats[key] as Material;
                if (g == null || m == null || g.isEmpty) continue;
                _addGeo(out, g, m, "bridge-" + key);
            }
            trace("[CityBridges] east river bridges 4 parts " + _parts + " meshes " + _meshes);
            return out;
        }

        // ----------------------------------------------------------- materials

        private function _std(key:String, hex:uint, rough:Number, metal:Number,
                              emHex:uint = 0, emI:Number = 0):MeshStandardMaterial
        {
            var m:MeshStandardMaterial = new MeshStandardMaterial();
            m.color.setHex(hex);
            m.roughness = rough;
            m.metalness = metal;
            m.name = "br-" + key;
            if (emI > 0)
            {
                m.emissive.setHex(emHex);
                m.emissiveIntensity = emI;
            }
            _mats[key] = m;
            return m;
        }

        private function _initMats():void
        {
            _std("deck", 0x5c5c5e, 0.85, 0.05);
            _std("pier", 0x8c8780, 0.90, 0.02);
            _std("granite", 0xa3967d, 0.88, 0.02);
            _std("lamp", 0xf0e6cc, 0.40, 0.0, 0xffdcaa, 0.6);
            _std("necklace", 0xfff2d8, 0.40, 0.0, 0xffefc8, 1.4);
            _std("queensboro", 0x9a9890, 0.55, 0.05);
            _std("williamsburg", 0x9a473d, 0.55, 0.05);
            _std("manhattan", 0x8099ad, 0.55, 0.05);
            _std("brooklyn", 0xa89980, 0.60, 0.05);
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

        // ----------------------------------------------------------- frame math

        private function _at(t:Number, s:Number, y:Number):Array
        {
            return [_ax + _ux * _L * t - _uz * s, y, _az + _uz * _L * t + _ux * s];
        }

        private function _ease01(x:Number):Number
        {
            if (x < 0) x = 0;
            if (x > 1) x = 1;
            return x * x * (3 - 2 * x);
        }

        private function _rampEase(x:Number):Number
        {
            return 0.55 * x + 0.45 * _ease01(x);
        }

        private function _prof(t:Number):Number
        {
            if (t <= 0 || t >= 1) return 0;
            var yR:Number = _profDeckY * _profRamp;
            if (t < _profR1) return yR * _rampEase(t / _profR1);
            if (t > _profR2) return yR * _rampEase((1 - t) / (1 - _profR2));
            return yR + (_profDeckY - yR) * Math.sin(Math.PI * (t - _profR1) / (_profR2 - _profR1));
        }

        private function _makeDeckProfile(deckY:Number, r1:Number, r2:Number, ramp:Number):void
        {
            _profDeckY = deckY;
            _profR1 = r1;
            _profR2 = r2;
            _profRamp = ramp;
        }

        private function _islandXBounds(ring:Array, z:Number):Array
        {
            var west:Number = Number.MAX_VALUE;
            var east:Number = -Number.MAX_VALUE;
            if (ring == null) return [west, east];
            var n:int = ring.length / 2;
            var i:int;
            for (i = 0; i < n; i++)
            {
                var j:int = (i + 1) % n;
                var x0:Number = Number(ring[i * 2]);
                var z0:Number = Number(ring[i * 2 + 1]);
                var x1:Number = Number(ring[j * 2]);
                var z1:Number = Number(ring[j * 2 + 1]);
                if ((z0 <= z && z1 > z) || (z1 <= z && z0 > z))
                {
                    var xi:Number = x0 + (x1 - x0) * (z - z0) / (z1 - z0);
                    if (xi < west) west = xi;
                    if (xi > east) east = xi;
                }
            }
            return [west, east];
        }

        // city-config.js shoreCrossing: first t along the deck where the deck
        // line stops being on Manhattan (the bulkhead used by tower placement).
        private function _shoreCrossing(ring:Array, a:Object, ux:Number, uz:Number, L:Number):Number
        {
            var ax:Number = Number((a["a"] as Array)[0]);
            var az:Number = Number((a["a"] as Array)[1]);
            var t:Number;
            for (t = 0; t <= L; t += 2)
            {
                var x:Number = ax + ux * t;
                var z:Number = az + uz * t;
                var b:Array = _islandXBounds(ring, z);
                var on:Boolean = (x > Number(b[0]) && x < Number(b[1]));
                if (!on) return t;
            }
            return L;
        }

        private function _setFrame(spec:Object, name:String, manhattan:Array):void
        {
            var a:Array = spec["a"] as Array;
            var d:Array = spec["dir"] as Array;
            _ax = Number(a[0]);
            _az = Number(a[1]);
            var dl:Number = Math.sqrt(Number(d[0]) * Number(d[0]) + Number(d[1]) * Number(d[1]));
            _ux = Number(d[0]) / dl;
            _uz = Number(d[1]) / dl;
            _towers = [];
        }

        // Reference createBeamSet.beam(): p0->p1, `a` along Y (thickness),
        // `b` along Z (width); optional ref vector (bridge dir) instead of +Y.
        private function _beamX(g:CityGeo, p0:Array, p1:Array, a:Number, b:Number,
                                refX:Number, refZ:Number):void
        {
            var dx:Number = Number(p1[0]) - Number(p0[0]);
            var dy:Number = Number(p1[1]) - Number(p0[1]);
            var dz:Number = Number(p1[2]) - Number(p0[2]);
            var len:Number = Math.sqrt(dx * dx + dy * dy + dz * dz);
            if (len < 1e-4) return;
            var xx:Number = dx / len, xy:Number = dy / len, xz:Number = dz / len;
            var ux:Number, uy:Number, uz:Number;
            if (refX != 0 || refZ != 0)
            {
                ux = refX; uy = 0; uz = refZ;
            }
            else if (Math.abs(xy) > 0.95)
            {
                ux = 1; uy = 0; uz = 0;
            }
            else
            {
                ux = 0; uy = 1; uz = 0;
            }
            // Z = X x U
            var zx:Number = xy * uz - xz * uy;
            var zy:Number = xz * ux - xx * uz;
            var zz:Number = xx * uy - xy * ux;
            var zl:Number = Math.sqrt(zx * zx + zy * zy + zz * zz);
            if (zl < 1e-4)
            {
                zx = 0; zy = 0; zz = 1; zl = 1;
            }
            zx /= zl; zy /= zl; zz /= zl;
            // Y = Z x X
            var yx:Number = zy * xz - zz * xy;
            var yy:Number = zz * xx - zx * xz;
            var yz:Number = zx * xy - zy * xx;
            var ah:Number = a * 0.5, bh:Number = b * 0.5;
            var p0x:Number = Number(p0[0]), p0y:Number = Number(p0[1]), p0z:Number = Number(p0[2]);
            var p1x:Number = Number(p1[0]), p1y:Number = Number(p1[1]), p1z:Number = Number(p1[2]);
            var c0x:Number = p0x - yx * ah - zx * bh;
            var c0y:Number = p0y - yy * ah - zy * bh;
            var c0z:Number = p0z - yz * ah - zz * bh;
            var c1x:Number = p0x + yx * ah - zx * bh;
            var c1y:Number = p0y + yy * ah - zy * bh;
            var c1z:Number = p0z + yz * ah - zz * bh;
            var c2x:Number = p0x + yx * ah + zx * bh;
            var c2y:Number = p0y + yy * ah + zy * bh;
            var c2z:Number = p0z + yz * ah + zz * bh;
            var c3x:Number = p0x - yx * ah + zx * bh;
            var c3y:Number = p0y - yy * ah + zy * bh;
            var c3z:Number = p0z - yz * ah + zz * bh;
            var d0x:Number = c0x + dx, d0y:Number = c0y + dy, d0z:Number = c0z + dz;
            var d1x:Number = c1x + dx, d1y:Number = c1y + dy, d1z:Number = c1z + dz;
            var d2x:Number = c2x + dx, d2y:Number = c2y + dy, d2z:Number = c2z + dz;
            var d3x:Number = c3x + dx, d3y:Number = c3y + dy, d3z:Number = c3z + dz;
            _q(g, c1x, c1y, c1z, c2x, c2y, c2z, d2x, d2y, d2z, d1x, d1y, d1z, yx, yy, yz);
            _q(g, c0x, c0y, c0z, c3x, c3y, c3z, d3x, d3y, d3z, d0x, d0y, d0z, -yx, -yy, -yz);
            _q(g, c3x, c3y, c3z, c2x, c2y, c2z, d2x, d2y, d2z, d3x, d3y, d3z, zx, zy, zz);
            _q(g, c0x, c0y, c0z, c1x, c1y, c1z, d1x, d1y, d1z, d0x, d0y, d0z, -zx, -zy, -zz);
            _q(g, c0x, c0y, c0z, c3x, c3y, c3z, c2x, c2y, c2z, c1x, c1y, c1z, -xx, -xy, -xz);
            _q(g, d0x, d0y, d0z, d1x, d1y, d1z, d2x, d2y, d2z, d3x, d3y, d3z, xx, xy, xz);
            _parts++;
        }

        private function _q(g:CityGeo, ax:Number, ay:Number, az:Number,
                            bx:Number, by:Number, bz:Number,
                            cx:Number, cy:Number, cz:Number,
                            dx:Number, dy:Number, dz:Number,
                            nx:Number, ny:Number, nz:Number):void
        {
            g.addQuad(Vector.<Number>([ax, ay, az]), Vector.<Number>([bx, by, bz]),
                      Vector.<Number>([cx, cy, cz]), Vector.<Number>([dx, dy, dz]),
                      nx, ny, nz);
        }

        private function _beam(g:CityGeo, p0:Array, p1:Array, a:Number, b:Number):void
        {
            _beamX(g, p0, p1, a, b, 0, 0);
        }

        private function _block(g:CityGeo, p:Array, along:Number, h:Number,
                                across:Number):void
        {
            var yaw:Number = Math.atan2(-_uz, _ux);
            g.addBox(Number(p[0]), Number(p[1]), Number(p[2]), along, h, across, yaw);
            _parts++;
        }

        // -------------------------------------------------------- shared pieces

        private function _buildDeck(spec:Object, steelKey:String,
                                    trussH:Number, trussFrom:Number, trussTo:Number):void
        {
            var deck:CityGeo = _g("deck");
            var steel:CityGeo = _g(steelKey);
            var lamp:CityGeo = _g("lamp");
            var pier:CityGeo = _g("pier");
            var W:Number = Number(spec["width"]);
            var n:int = Math.max(12, Math.ceil(_L / 5));
            var i:int;
            for (i = 0; i < n; i++)
            {
                var t0:Number = i / n;
                var t1:Number = (i + 1) / n;
                var y0:Number = _prof(t0);
                var y1:Number = _prof(t1);
                _beam(deck, _at(t0, 0, y0 - 1.1), _at(t1, 0, y1 - 1.1), 2.2, W);
                var suspended:Boolean = (t0 >= trussFrom && t1 <= trussTo);
                var h:Number = suspended ? trussH : 2.4;
                var yb:Number = 2.2;
                var sides:Array = [-W * 0.5, W * 0.5];
                var si:int;
                for (si = 0; si < 2; si++)
                {
                    var s:Number = Number(sides[si]);
                    var b0:Array = _at(t0, s, y0 - yb);
                    var b1:Array = _at(t1, s, y1 - yb);
                    var c0:Array = _at(t0, s, y0 - yb + h);
                    var c1:Array = _at(t1, s, y1 - yb + h);
                    _beam(steel, b0, b1, 0.9, 0.9);
                    _beam(steel, c0, c1, suspended ? 0.8 : 0.5, suspended ? 0.8 : 0.5);
                    if (suspended)
                    {
                        _beam(steel, b0, c0, 0.45, 0.45);
                        if (i % 2 == 0) _beam(steel, c0, b1, 0.35, 0.35);
                        else _beam(steel, b0, c1, 0.35, 0.35);
                    }
                }
                if (!suspended && i % 3 == 0 && y0 > 1.2)
                {
                    if (y0 < 5.5)
                    {
                        var eb:Array = _at(t0, 0, (y0 - 2.2) * 0.5);
                        _block(pier, eb, _L / n * 3.05, Math.max(0.2, y0 - 2.2), W * 0.9);
                    }
                    else
                    {
                        var feet:Array = [-W * 0.38, W * 0.38];
                        var fi:int;
                        for (fi = 0; fi < 2; fi++)
                        {
                            _beam(pier, _at(t0, Number(feet[fi]), 0),
                                  _at(t0, Number(feet[fi]), y0 - 2.2), 2.2, 2.2);
                        }
                    }
                }
                if (i % 3 == 0 && y0 > 0.5)
                {
                    var ls:Array = [-W * 0.5 + 0.6, W * 0.5 - 0.6];
                    var li:int;
                    for (li = 0; li < 2; li++)
                    {
                        var ss:Number = Number(ls[li]);
                        _beam(steel, _at(t0, ss, y0), _at(t0, ss, y0 + 6), 0.25, 0.25);
                        _block(lamp, _at(t0, ss * 0.96, y0 + 6.1), 0.9, 0.35, 0.6);
                    }
                }
            }
        }

        private function _cables(spec:Object, steelKey:String, trussH:Number,
                                 saddleY:Number, anchor1:Number, anchor2:Number,
                                 anchorY:Number, cableR:Number,
                                 offsets:Array):void
        {
            var steel:CityGeo = _g(steelKey);
            var neck:CityGeo = _g("necklace");
            var W:Number = Number(spec["width"]);
            var t1:Number = Number(_towers[0]);
            var t2:Number = Number(_towers[1]);
            var i:int;
            var cableY:Function = function(t:Number):Number
            {
                if (t >= t1 && t <= t2)
                {
                    var s0:Number = (t - t1) / (t2 - t1);
                    var tm:Number = (t1 + t2) * 0.5;
                    var sagLow:Number = _prof(tm) - 2.2 + trussH + 0.6;
                    return saddleY - (saddleY - sagLow) * (1 - (2 * s0 - 1) * (2 * s0 - 1));
                }
                var tA:Number = (t < t1) ? anchor1 : anchor2;
                var tT:Number = (t < t1) ? t1 : t2;
                var s1:Number = (t - tA) / (tT - tA);
                return anchorY + (saddleY - anchorY) * s1 - 5 * 4 * s1 * (1 - s1);
            };
            var oi:int;
            for (oi = 0; oi < offsets.length; oi++)
            {
                var s:Number = Number(offsets[oi]) * W * 0.5;
                var segsA:Array = [-1, 0, 1];
                var segT0:Array = [anchor1, t1, t2];
                var segT1:Array = [t1, t2, anchor2];
                var segN:Array = [14, 36, 14];
                var k:int;
                for (k = 0; k < 3; k++)
                {
                    var nseg:int = int(segN[k]);
                    var ta0:Number = Number(segT0[k]);
                    var tb0:Number = Number(segT1[k]);
                    var q:int;
                    for (q = 0; q < nseg; q++)
                    {
                        var ta:Number = ta0 + (tb0 - ta0) * q / nseg;
                        var tb:Number = ta0 + (tb0 - ta0) * (q + 1) / nseg;
                        _beam(steel, _at(ta, s, Number(cableY(ta))),
                              _at(tb, s, Number(cableY(tb))), cableR, cableR);
                    }
                }
                var step:Number = 5 / _L;
                var t:Number = anchor1 + step;
                var limit:Number = anchor2 - step * 0.5;
                while (t < limit)
                {
                    var yc:Number = Number(cableY(t));
                    var yd:Number = _prof(t) - 2.2 + trussH + 0.6;
                    if (yc - yd > 1.2 && Math.abs(t - t1) > step * 0.6
                        && Math.abs(t - t2) > step * 0.6)
                    {
                        _beam(steel, _at(t, s, yd), _at(t, s, yc), 0.18, 0.18);
                    }
                    t += step;
                }
                if (Math.abs(s) >= W * 0.5)
                {
                    var lstep:Number = 9 / _L;
                    t = anchor1 + lstep;
                    while (t < anchor2)
                    {
                        var ny:Number = Number(cableY(t)) + cableR * 0.5 + 0.28;
                        _block(neck, _at(t, s, ny), 0.55, 0.55, 0.55);
                        t += lstep;
                    }
                }
            }
        }

        private function _anchorage(ta:Number, len:Number, across:Number,
                                    h:Number, gothic:Boolean):void
        {
            var pier:CityGeo = _g("pier");
            var granite:CityGeo = _g("granite");
            _block(pier, _at(ta, 0, 1.6), len + 2.4, 3.2, across + 2.4);
            _block(pier, _at(ta, 0, (h - 0.1) * 0.5), len - 3, h - 0.1, across - 3);
            _block(granite, _at(ta, 0, h - 0.9), len + 1.4, 1.8, across + 1.4);
            var sgs:Array = [-1, 1];
            var i:int;
            for (i = 0; i < 2; i++)
            {
                var sg:Number = Number(sgs[i]);
                _block(granite, _at(ta, sg * (across * 0.5 - 0.3), h + 0.75),
                       len + 1.4, 1.5, 0.8);
            }
            // Blind arcades: dark recessed panels on both long faces, pointed
            // for Brooklyn and round-headed for the suspension bridges.
            var bays:int = Math.max(2, Math.round(len / 12));
            var bayLen:Number = len / bays;
            var k:int;
            for (k = 0; k < bays; k++)
            {
                var off:Number = -len * 0.5 + bayLen * (k + 0.5);
                var m:Number = 0.32;
                var top:Number = h * 0.72;
                for (i = 0; i < 2; i++)
                {
                    var sgn:Number = Number(sgs[i]);
                    var p:Array = _at(ta + off / _L, sgn * (across * 0.5 - 0.1), top * 0.5 + 1.6);
                    _block(granite, p, bayLen * 0.55, top * 0.85, 0.35);
                }
            }
        }

        // ---------------------------------------------------------- suspension

        private function _suspension(id:String, spec:Object, manhattan:Array):void
        {
            var length:Number = (id == "manhattan") ? 1700 : 2040;
            var deckY:Number = 41;
            var towerH:Number = (id == "manhattan") ? 98 : 102;
            var width:Number = (id == "manhattan") ? 37 : 36;
            var sideSpan:Number = (id == "manhattan") ? 220 : 182;
            var anchorLen:Number = 34;
            var anchorExtra:Number = 10;
            var specObj:Object = { width: width, len: length };
            _setFrame(spec, id, manhattan);
            _L = length;
            var a2:Array = spec["a"] as Array;
            var shore:Number = _shoreCrossing(manhattan, spec, _ux, _uz, length);
            var rawT:Array = (id == "manhattan") ? [shore + 25, shore + 25 + 448]
                                                : [shore + 30, shore + 30 + 488];
            _towers = [Number(rawT[0]) / length, Number(rawT[1]) / length];
            var t1:Number = Number(_towers[0]);
            var t2:Number = Number(_towers[1]);
            var sideFrac:Number = sideSpan / length;
            var anchor1:Number = t1 - sideFrac;
            var anchor2:Number = t2 + sideFrac;
            _makeDeckProfile(deckY, anchor1, anchor2, 0.86);
            var steelKey:String = (id == "manhattan") ? "manhattan" : "williamsburg";
            var steel:CityGeo = _g(steelKey);
            var pier:CityGeo = _g("pier");
            var trussH:Number = (id == "manhattan") ? 7 : 10;
            _buildDeck(specObj, steelKey, trussH, anchor1, anchor2);

            var yAnchor:Number = _prof(anchor1);
            _anchorage(anchor1, anchorLen, width + anchorExtra, yAnchor - 0.3, false);
            _anchorage(anchor2, anchorLen, width + anchorExtra, yAnchor - 0.3, false);
            var saddleY:Number = towerH - 2;
            var ttIdx:int;
            var ttArr:Array = [t1, t2];
            for (ttIdx = 0; ttIdx < 2; ttIdx++)
            {
                var tt:Number = Number(ttArr[ttIdx]);
                _block(pier, _at(tt, 0, 2), 16, 9, width + 12);
                var yDeck:Number = _prof(tt);
                var sgns:Array = [-1, 1];
                var si:int;
                for (si = 0; si < 2; si++)
                {
                    var sgn:Number = Number(sgns[si]);
                    var s:Number = sgn * (width * 0.5 + 1.6);
                    if (id == "manhattan")
                    {
                        _beamX(steel, _at(tt, s * 1.08, 6.5), _at(tt, s, towerH),
                               3.4, 2.6, _ux, _uz);
                    }
                    else
                    {
                        var dt:Number = 2.6 / length;
                        _beamX(steel, _at(tt - dt, s, 6.5), _at(tt - dt, s, towerH),
                               1.4, 1.4, _ux, _uz);
                        _beamX(steel, _at(tt + dt, s, 6.5), _at(tt + dt, s, towerH),
                               1.4, 1.4, _ux, _uz);
                        var yb:Number = 10;
                        while (yb < towerH - 4)
                        {
                            _beamX(steel, _at(tt - dt, s, yb), _at(tt + dt, s, yb + 9),
                                   0.4, 0.4, _ux, _uz);
                            _beamX(steel, _at(tt + dt, s, yb), _at(tt - dt, s, yb + 9),
                                   0.4, 0.4, _ux, _uz);
                            yb += 9;
                        }
                    }
                }
                var pYs:Array = [yDeck + 9, (yDeck + towerH) * 0.5 + 6, towerH - 1.5];
                var pi2:int;
                for (pi2 = 0; pi2 < 3; pi2++)
                {
                    var py:Number = Number(pYs[pi2]);
                    _beamX(steel, _at(tt, -width * 0.5 - 1.6, py),
                           _at(tt, width * 0.5 + 1.6, py), 2.2, 2.4, _ux, _uz);
                }
                if (id == "manhattan")
                {
                    var archN:int = 8;
                    var ak:int;
                    for (ak = 0; ak < archN; ak++)
                    {
                        var ang0:Number = Math.PI * ak / archN;
                        var ang1:Number = Math.PI * (ak + 1) / archN;
                        var ar:Number = width * 0.5 + 1.6;
                        _beamX(steel,
                               _at(tt, -Math.cos(ang0) * ar, towerH - 14 + Math.sin(ang0) * 9),
                               _at(tt, -Math.cos(ang1) * ar, towerH - 14 + Math.sin(ang1) * 9),
                               1.2, 2.0, _ux, _uz);
                    }
                    _block(steel, _at(tt, 0, towerH + 1.5), 4, 3, width + 6);
                }
                else
                {
                    var by:Number = yDeck + 12;
                    while (by < towerH - 8)
                    {
                        _beamX(steel, _at(tt, -width * 0.5 - 1.6, by),
                               _at(tt, width * 0.5 + 1.6, by + 12), 0.5, 0.5, _ux, _uz);
                        _beamX(steel, _at(tt, width * 0.5 + 1.6, by),
                               _at(tt, -width * 0.5 - 1.6, by + 12), 0.5, 0.5, _ux, _uz);
                        by += 14;
                    }
                }
            }
            var offs:Array = (id == "manhattan") ? [-1.06, -0.62, 0.62, 1.06]
                                                : [-1.09, -0.86, 0.86, 1.09];
            _cables(specObj, steelKey, trussH, saddleY, anchor1, anchor2,
                    yAnchor + 1, 0.7, offs);
        }

        // ------------------------------------------------------------- Brooklyn

        private function _brooklyn(spec:Object, manhattan:Array):void
        {
            var length:Number = 1480;
            var deckY:Number = 38;
            var towerH:Number = 84;
            var width:Number = 26;
            var sideSpan:Number = 284;
            var anchorLen:Number = 40;
            var anchorExtra:Number = 14;
            var specObj:Object = { width: width, len: length };
            _setFrame(spec, "brooklyn", manhattan);
            _L = length;
            var shore:Number = _shoreCrossing(manhattan, spec, _ux, _uz, length);
            _towers = [(shore + 20) / length, (shore + 20 + 486) / length];
            var t1:Number = Number(_towers[0]);
            var t2:Number = Number(_towers[1]);
            var sideFrac:Number = sideSpan / length;
            var anchor1:Number = t1 - sideFrac;
            var anchor2:Number = t2 + sideFrac;
            _makeDeckProfile(deckY, anchor1, anchor2, 0.84);
            var steelKey:String = "brooklyn";
            var steel:CityGeo = _g(steelKey);
            var granite:CityGeo = _g("granite");
            var pier:CityGeo = _g("pier");
            var deck:CityGeo = _g("deck");
            var trussH:Number = 5;
            _buildDeck(specObj, steelKey, trussH, anchor1, anchor2);

            var yAnchor:Number = _prof(anchor1);
            _anchorage(anchor1, anchorLen, width + anchorExtra, yAnchor - 0.3, true);
            _anchorage(anchor2, anchorLen, width + anchorExtra, yAnchor - 0.3, true);

            var H:Number = towerH;
            var deckBottom:Number = deckY - 2.6;
            var ttArr:Array = [t1, t2];
            var ttIdx:int;
            for (ttIdx = 0; ttIdx < 2; ttIdx++)
            {
                var tt:Number = Number(ttArr[ttIdx]);
                _block(pier, _at(tt, 0, -0.5), 17, 3.4, 40);
                // Solid masonry below the roadway and above the arch crowns.
                _block(granite, _at(tt, 0, (deckBottom - 2.5) * 0.5 + 0.5), 13, deckBottom - 1.5, 36);
                var topY:Number = deckY + 30;
                _block(granite, _at(tt, 0, (topY + H - 3) * 0.5), 13, H - 3 - topY, 33.2);
                // Outer piers and the central pier between the two Gothic arches.
                var pH:Number = H - 3 - deckBottom;
                var pYC:Number = (H - 3 + deckBottom) * 0.5;
                _block(granite, _at(tt, -15.05, pYC), 13, pH, 5.9);
                _block(granite, _at(tt, 15.05, pYC), 13, pH, 5.9);
                _block(granite, _at(tt, 0, pYC), 13, pH, 5.4);
                // Pointed arch shoulders: stepped infill from the springing line
                // (deckY + 17) up to the apex (deckY + 30), narrowing the opening.
                var stepCount:int = 6;
                var si:int;
                for (si = 0; si < stepCount; si++)
                {
                    var sy0:Number = deckY + 17 + (deckY + 30 - (deckY + 17)) * si / stepCount;
                    var sy1:Number = deckY + 17 + (deckY + 30 - (deckY + 17)) * (si + 1) / stepCount;
                    var syc:Number = (sy0 + sy1) * 0.5;
                    var sh:Number = sy1 - sy0;
                    // Half-width of each opening at this height: 4.7 -> 0 at apex.
                    var u:Number = (syc - (deckY + 17)) / 13.0;
                    var openHalf:Number = 4.7 * Math.sqrt(Math.max(0, 1 - u * u));
                    var fillW:Number = 4.7 - openHalf;
                    if (fillW > 0.15)
                    {
                        // Outer shoulder and central shoulder for each arch.
                        var archCenters:Array = [-7.4, 7.4];
                        var ai:int;
                        for (ai = 0; ai < 2; ai++)
                        {
                            var ac:Number = Number(archCenters[ai]);
                            var outerSide:Number = (ac < 0) ? -1 : 1;
                            var outerCenter:Number = ac + outerSide * (4.7 - fillW * 0.5);
                            var innerCenter:Number = ac - outerSide * (4.7 - fillW * 0.5);
                            _block(granite, _at(tt, outerCenter, syc), 13, sh, fillW + 0.05);
                            _block(granite, _at(tt, innerCenter, syc), 13, sh, fillW + 0.05);
                        }
                    }
                }
                // String courses, cornice and pilasters.
                _block(granite, _at(tt, 0, H - 2), 14.4, 2.2, 35.4);
                _block(granite, _at(tt, 0, H - 0.4), 12.6, 1.4, 31.5);
                _block(granite, _at(tt, 0, deckBottom - 0.75), 13.6, 1.3, 37);
                _block(granite, _at(tt, 0, deckY + 31.4), 13.6, 1.3, 34);
                // Pilasters on both arch faces: offsets 0, +-14.4 across.
                var pilS:Array = [-14.4, 0, 14.4];
                var pilW:Array = [3.4, 4.2, 3.4];
                var sgs2:Array = [-1, 1];
                var sg2:int;
                for (sg2 = 0; sg2 < 2; sg2++)
                {
                    var sg:Number = Number(sgs2[sg2]);
                    var taP:Number = tt + sg * 6.8 / length;
                    var pi3:int;
                    for (pi3 = 0; pi3 < 3; pi3++)
                    {
                        _block(granite, _at(taP, Number(pilS[pi3]), (H - 3.1) * 0.5),
                               0.6, H - 3.1, Number(pilW[pi3]));
                    }
                    // Battered buttress on the narrow end face.
                    _beamX(granite, _at(tt, sg * 18.35, -2.5),
                           _at(tt, sg * 16.95, H - 3), 5.2, 1.4, _ux, _uz);
                }
            }
            var saddleY:Number = H - 4;
            _cables(specObj, steelKey, trussH, saddleY, anchor1, anchor2,
                    yAnchor + 2, 0.55, [-1.0, -0.27, 0.27, 1.0]);

            // Diagonal stays radiating from each tower top down to the deck.
            var ttI:int;
            for (ttI = 0; ttI < 2; ttI++)
            {
                var ttS:Number = Number(ttArr[ttI]);
                var stayS:Array = [-width * 0.5, -3.5, 3.5, width * 0.5];
                var ssI:int;
                for (ssI = 0; ssI < 4; ssI++)
                {
                    var ss:Number = Number(stayS[ssI]);
                    var sg3:int;
                    for (sg3 = 0; sg3 < 2; sg3++)
                    {
                        var sgn3:Number = (sg3 == 0) ? -1 : 1;
                        var kStay:int;
                        for (kStay = 1; kStay <= 11; kStay++)
                        {
                            var td:Number = ttS + (sgn3 * kStay * 5.2) / length;
                            _beam(steel, _at(ttS + (sgn3 * 6.6) / length, ss, saddleY - 3),
                                  _at(td, ss, _prof(td) - 2.2 + trussH), 0.14, 0.14);
                        }
                    }
                }
            }
            // Elevated central promenade.
            var n:int = Math.ceil(((anchor2 - anchor1) * length) / 5);
            var i:int;
            for (i = 0; i < n; i++)
            {
                var ta:Number = anchor1 + ((anchor2 - anchor1) * i) / n;
                var tb:Number = anchor1 + ((anchor2 - anchor1) * (i + 1)) / n;
                var tm:Number = (ta + tb) * 0.5;
                if (Math.abs(tm - t1) * length < 8 || Math.abs(tm - t2) * length < 8) continue;
                _beam(deck, _at(ta, 0, _prof(ta) + 4), _at(tb, 0, _prof(tb) + 4), 0.5, 5.2);
                _beam(steel, _at(ta, -2.6, _prof(ta) + 5.1), _at(tb, -2.6, _prof(tb) + 5.1), 0.12, 0.12);
                _beam(steel, _at(ta, 2.6, _prof(ta) + 5.1), _at(tb, 2.6, _prof(tb) + 5.1), 0.12, 0.12);
            }
        }

        // ----------------------------------------------------------- Queensboro

        private function _queensboro(spec:Object, manhattan:Array):void
        {
            var length:Number = 1720;
            var deckY:Number = 41;
            var towerH:Number = 107;
            var width:Number = 27;
            var specObj:Object = { width: width, len: length };
            _setFrame(spec, "queensboro", manhattan);
            _L = length;
            var shore:Number = _shoreCrossing(manhattan, spec, _ux, _uz, length);
            var T:Array = [(shore - 60) / length, (shore + 300) / length,
                           (shore + 480) / length, (shore + 780) / length];
            _towers = T;
            _makeDeckProfile(deckY, Number(T[0]), Number(T[3]), 0.95);
            var steelKey:String = "queensboro";
            var steel:CityGeo = _g(steelKey);
            var deck:CityGeo = _g("deck");
            var granite:CityGeo = _g("granite");
            var neck:CityGeo = _g("necklace");
            _buildDeck(specObj, steelKey, 2.4, 2, -1);

            var reach:Number = 0.105;
            var trussFrom:Number = Number(T[0]) - reach;
            var trussTo:Number = Number(T[3]) + reach;
            var crownY:Number = towerH - 6;
            var topY:Function = function(t:Number):Number
            {
                var base:Number = _prof(t) + 9;
                var yBest:Number = base;
                var k:int;
                for (k = 0; k < T.length; k++)
                {
                    var d:Number = Math.abs(t - Number(T[k])) / reach;
                    if (d < 1)
                    {
                        var v:Number = base + (crownY - base) * Math.pow(1 - d, 1.5);
                        if (v > yBest) yBest = v;
                    }
                }
                return yBest;
            };
            var lowY:Function = function(t:Number):Number
            {
                return _prof(t) - 8;
            };
            var n:int = Math.ceil(((trussTo - trussFrom) * length) / 6);
            var i:int;
            for (i = 0; i < n; i++)
            {
                var ta:Number = trussFrom + ((trussTo - trussFrom) * i) / n;
                var tb:Number = trussFrom + ((trussTo - trussFrom) * (i + 1)) / n;
                _beam(deck, _at(ta, 0, Number(lowY(ta)) - 1),
                      _at(tb, 0, Number(lowY(tb)) - 1), 1.6, width * 0.92);
                var sArr:Array = [-width * 0.5, width * 0.5];
                var si:int;
                for (si = 0; si < 2; si++)
                {
                    var s:Number = Number(sArr[si]);
                    var b0:Array = _at(ta, s, Number(lowY(ta)));
                    var b1:Array = _at(tb, s, Number(lowY(tb)));
                    var c0:Array = _at(ta, s, Number(topY(ta)));
                    var c1:Array = _at(tb, s, Number(topY(tb)));
                    _beam(steel, b0, b1, 1.2, 1.0);
                    _beam(steel, c0, c1, 1.3, 1.1);
                    _beam(steel, b0, c0, 0.6, 0.6);
                    if (i % 2 == 0) _beam(steel, c0, b1, 0.5, 0.5);
                    else _beam(steel, b0, c1, 0.5, 0.5);
                    _block(neck, _at(ta, s * 1.03, Number(topY(ta)) + 0.83),
                           0.55, 0.55, 0.55);
                }
                if (i % 2 == 0 && Number(topY(ta)) - _prof(ta) > 12)
                {
                    _beamX(steel, _at(ta, -width * 0.5, Number(topY(ta))),
                           _at(ta, width * 0.5, Number(topY(ta))), 0.6, 0.6, _ux, _uz);
                }
            }
            var ti:int;
            for (ti = 0; ti < 4; ti++)
            {
                var tt:Number = Number(T[ti]);
                var pierTop:Number = _prof(tt) - 9;
                _block(granite, _at(tt, 0, (pierTop - 2.5) * 0.5), 18,
                       pierTop + 2.5, width + 10);
                var sArr2:Array = [-width * 0.5, width * 0.5];
                var si2:int;
                for (si2 = 0; si2 < 2; si2++)
                {
                    var s2:Number = Number(sArr2[si2]);
                    var offs:Array = [-3.2, 3.2];
                    var oi2:int;
                    for (oi2 = 0; oi2 < 2; oi2++)
                    {
                        var o2:Number = Number(offs[oi2]);
                        _beamX(steel, _at(tt + o2 / length, s2, pierTop),
                               _at(tt + o2 / length, s2, towerH), 1.6, 1.6, _ux, _uz);
                        _block(steel, _at(tt + o2 / length, s2, towerH + 6), 0.9, 12, 0.9);
                    }
                    var yb:Number = pierTop + 6;
                    while (yb < towerH - 3)
                    {
                        _beamX(steel, _at(tt - 3.2 / length, s2, yb),
                               _at(tt + 3.2 / length, s2, yb + 8), 0.4, 0.4, _ux, _uz);
                        _beamX(steel, _at(tt + 3.2 / length, s2, yb),
                               _at(tt - 3.2 / length, s2, yb + 8), 0.4, 0.4, _ux, _uz);
                        yb += 8;
                    }
                }
                _beamX(steel, _at(tt, -width * 0.5, towerH - 1),
                       _at(tt, width * 0.5, towerH - 1), 1.6, 1.6, _ux, _uz);
            }
        }
    }
}
