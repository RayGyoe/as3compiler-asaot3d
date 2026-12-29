// CityLandmarks -- batch 29: the eleven hand-built Midtown landmarks from the
// reference's js/landmarks.js, rebuilt from the same part dimensions and the
// same fitToSite() scaling onto the surveyed GEO.landmarks boxes.
//
// Each model is authored around a local origin (ground y = 0), measured against
// its FIT_SITE entry, then scaled exactly like the reference:
//   sy = height / bboxY
//   stretch ? (sx = site.w / bboxX, sz = site.d / bboxZ)
//           : sx = sz = horizontal ?? min(sy, min(site.w/bboxX, site.d/bboxZ) * 1.06)
// and translated so the model bbox centre stands on the site centre. The base is
// lifted by City.SIDEWALK_Y so the parts sit on our 0.15 m sidewalk like the
// procedural shells.
//
// Parts are merged into one CityGeo per material (17 materials, one draw mesh per
// material, not 100+ per-part Meshes as the three.js reference creates) and the
// surveyed shells that occupy the same sites are hidden by CityBuilder /
// CityIsland through isReserved(); collision and the map keep the surveyed boxes.
package city
{
    import asaot.three.core.BufferGeometry;
    import asaot.three.materials.Material;
    import asaot.three.materials.MeshBasicMaterial;
    import asaot.three.materials.MeshStandardMaterial;
    import asaot.three.objects.Group;
    import asaot.three.objects.Mesh;
    import asaot.three.textures.Texture;

    public class CityLandmarks
    {
        // Surveyed-building reserve boxes (site boxes from GEO.landmarks): a
        // surveyed shell overlapping one of these is suppressed because the part
        // list below replaces it. Same test as buildings.js:235 landmark reserves.
        private static const RESERVES:Array = [
            [-145.25,  655.85,  -15.55,  715.35], // Empire State Building
            [ 479.85,  -75.05,  543.75,  -11.95], // Chrysler Building
            [ 168.60,  -76.45,  234.00,  -15.15], // One Vanderbilt
            [ 250.75, -118.45,  371.85,  -14.75], // Grand Central Terminal
            [ 266.00, -231.55,  357.00, -118.25], // MetLife Building
            [-126.20,   24.60,  -39.40,  138.40], // NYPL (Bryant Park block)
            [-570.55,  -56.30, -551.45,  -13.50], // One Times Square
            [-295.70, -630.65, -132.70, -572.55], // 30 Rockefeller Plaza
            [ 496.55, -949.95,  606.25, -887.85], // Citigroup Center
            [  14.95, 1537.95,   43.85, 1593.45], // Flatiron Building
            [ 362.00, -869.30,  423.20, -809.50], // Seagram Building
            [-237.55, 5221.75, -170.45, 5288.65]  // One World Trade Center
        ];

        public static function isReserved(x0:Number, z0:Number, x1:Number, z1:Number):Boolean
        {
            var i:int;
            for (i = 0; i < RESERVES.length; i++)
            {
                var r:Array = RESERVES[i] as Array;
                if (x0 < Number(r[2]) && x1 > Number(r[0])
                    && z0 < Number(r[3]) && z1 > Number(r[1]))
                {
                    return true;
                }
            }
            return false;
        }

        private var _city:City;
        private var _geos:Object;
        private var _mats:Object;
        private var _bbGeos:Object;
        private var _bbKinds:Array;
        private var _bbMats:Array;
        private var _parts:int = 0;
        private var _meshes:int = 0;

        public function build(city:City, geo:Object):Group
        {
            _city = city;
            _geos = {};
            _mats = {};
            _bbGeos = {};
            _bbKinds = [];
            _bbMats = [];
            _parts = 0;
            _meshes = 0;

            var out:Group = new Group();
            out.name = "landmarks";
            _initMats();
            _initBillboards();

            _empire(geo);
            _chrysler(geo);
            _vanderbilt(geo);
            _gct(geo);
            _bryant(geo);
            _ots(geo);
            _rock(geo);
            _citi(geo);
            _flatiron(geo);
            _seagram(geo);
            _owtc(geo);

            var m:String;
            var mats:Array = ["stone", "marble", "silver", "bronze", "trim", "steel",
                              "crown", "dark", "copper", "flood", "beacon", "lawn",
                              "water", "pond", "red", "gold", "fin", "ball"];
            var i:int;
            for (i = 0; i < mats.length; i++)
            {
                m = String(mats[i]);
                var g:CityGeo = _geos[m] as CityGeo;
                var mm:Material = _mats[m] as Material;
                if (g == null || mm == null || g.isEmpty) continue;
                _addGeo(out, g, mm, "landmark-" + m, true, true);
            }
            for (i = 0; i < _bbKinds.length; i++)
            {
                var kind:int = int(_bbKinds[i]);
                var bg:CityGeo = _bbGeos["bb" + kind] as CityGeo;
                if (bg == null || bg.isEmpty) continue;
                _addGeo(out, bg, _bbMats[kind % _bbMats.length] as Material,
                        "landmark-billboard" + kind, false, false);
            }
            trace("[CityLandmarks] models 11 parts " + _parts + " meshes " + _meshes);
            return out;
        }

        // ----------------------------------------------------------- materials

        private function _std(key:String, hex:uint, rough:Number, metal:Number):MeshStandardMaterial
        {
            var m:MeshStandardMaterial = new MeshStandardMaterial();
            m.color.setHex(hex);
            m.roughness = rough;
            m.metalness = metal;
            m.name = "lm-" + key;
            _mats[key] = m;
            return m;
        }

        private function _glow(key:String, hex:uint, rough:Number, metal:Number,
                               emHex:uint, emI:Number):MeshStandardMaterial
        {
            var m:MeshStandardMaterial = _std(key, hex, rough, metal);
            m.emissive.setHex(emHex);
            m.emissiveIntensity = emI;
            return m;
        }

        private function _initMats():void
        {
            _std("stone", 0xd6ccb8, 0.70, 0.10);
            _std("marble", 0xe6e0d4, 0.68, 0.10);
            _std("silver", 0x24445e, 0.28, 0.65);
            _std("bronze", 0x252b33, 0.40, 0.55);
            _std("trim", 0xdad0bc, 0.68, 0.12);
            _std("steel", 0xe2ebf4, 0.12, 0.88);
            _std("crown", 0xd4dbe0, 0.18, 0.82);
            _std("dark", 0x26221e, 0.36, 0.72);
            _std("copper", 0x4b8770, 0.52, 0.28);
            _glow("flood", 0xffe8be, 0.28, 0.0, 0xffc870, 1.35);
            _std("lawn", 0x388c42, 0.80, 0.0);
            _std("water", 0x24789c, 0.12, 0.65);
            _std("pond", 0x1e5266, 0.10, 0.70);
            _std("red", 0xb83228, 0.45, 0.0);
            _std("gold", 0xffc845, 0.22, 0.65);
            _std("fin", 0xc8d4e0, 0.22, 0.85);
            _glow("ball", 0x88f5ff, 0.30, 0.20, 0x88f5ff, 0.8);
            var beacon:MeshBasicMaterial = new MeshBasicMaterial();
            beacon.color.setHex(0xff2b2b);
            beacon.name = "lm-beacon";
            _mats["beacon"] = beacon;
        }

        private function _initBillboards():void
        {
            var i:int;
            var src:Vector.<MeshBasicMaterial> = _city.billboards;
            if (src != null && src.length >= 5)
            {
                for (i = 0; i < 5; i++) _bbMats.push(src[i]);
                return;
            }
            for (i = 0; i < 5; i++)
            {
                var m:MeshBasicMaterial = new MeshBasicMaterial();
                m.map = new Texture(CityTextures.billboardTile(i));
                m.fog = true;
                _bbMats.push(m);
                if (src != null) src.push(m);
            }
        }

        // --------------------------------------------------------- part records

        private function _boxL(a:Array, m:String, w:Number, h:Number, d:Number,
                                x:Number, y:Number, z:Number, yaw:Number = 0):void
        {
            a.push({ k: "box", m: m, w: w, h: h, d: d, x: x, y: y, z: z, yaw: yaw });
        }

        private function _cyL(a:Array, m:String, x:Number, y:Number, z:Number,
                              rTop:Number, rBot:Number, h:Number, sides:int):void
        {
            a.push({ k: "cyl", m: m, x: x, y: y, z: z, r0: rBot, r1: rTop,
                     h: h, sides: sides, phase: 0 });
        }

        private function _shaftL(a:Array, m:String, x:Number, y:Number, z:Number,
                                  rTop:Number, rBot:Number, h:Number, sides:int,
                                  phase:Number):void
        {
            a.push({ k: "cyl", m: m, x: x, y: y, z: z, r0: rBot, r1: rTop,
                     h: h, sides: sides, phase: phase });
        }

        private function _coneL(a:Array, m:String, x:Number, y:Number, z:Number,
                                 radius:Number, h:Number, sides:int):void
        {
            a.push({ k: "cyl", m: m, x: x, y: y, z: z, r0: radius, r1: 0,
                     h: h, sides: sides, phase: 0 });
        }

        private function _sphL(a:Array, m:String, x:Number, y:Number, z:Number,
                                radius:Number):void
        {
            a.push({ k: "sph", m: m, x: x, y: y, z: z, r: radius });
        }

        private function _discZL(a:Array, m:String, x:Number, y:Number, z:Number,
                                  radius:Number, thick:Number, sides:int):void
        {
            a.push({ k: "discz", m: m, x: x, y: y, z: z, r: radius,
                     t: thick, sides: sides });
        }

        private function _wedgeZL(a:Array, m:String, pts:Array, z:Number,
                                   depth:Number):void
        {
            a.push({ k: "wedge", m: m, pts: pts, z: z, depth: depth });
        }

        private function _prismYL(a:Array, m:String, pts:Array, y0:Number, y1:Number):void
        {
            a.push({ k: "prism", m: m, pts: pts, y0: y0, y1: y1 });
        }

        private function _torusL(a:Array, m:String, x:Number, y:Number, z:Number,
                                  radius:Number, tube:Number):void
        {
            a.push({ k: "torus", m: m, x: x, y: y, z: z, r: radius, tube: tube });
        }

        private function _quadBbL(a:Array, kind:int, pts:Array,
                                   nx:Number, ny:Number, nz:Number):void
        {
            a.push({ k: "quad", bb: kind, pts: pts, nx: nx, ny: ny, nz: nz });
        }

        // ---------------------------------------------------- bounds + emission

        private function _gb(bb:Array, x:Number, y:Number, z:Number):void
        {
            if (x < Number(bb[0])) bb[0] = x;
            if (y < Number(bb[1])) bb[1] = y;
            if (z < Number(bb[2])) bb[2] = z;
            if (x > Number(bb[3])) bb[3] = x;
            if (y > Number(bb[4])) bb[4] = y;
            if (z > Number(bb[5])) bb[5] = z;
        }

        private function _partBounds(p:Object, bb:Array):void
        {
            var k:String = String(p["k"]);
            if (k == "box")
            {
                var x:Number = Number(p["x"]);
                var y:Number = Number(p["y"]);
                var z:Number = Number(p["z"]);
                var c:Number = Math.cos(Number(p["yaw"]));
                var s:Number = Math.sin(Number(p["yaw"]));
                var hx:Number = Number(p["w"]) * 0.5;
                var hy:Number = Number(p["h"]) * 0.5;
                var hz:Number = Number(p["d"]) * 0.5;
                var ex:Number = Math.abs(c) * hx + Math.abs(s) * hz;
                var ez:Number = Math.abs(s) * hx + Math.abs(c) * hz;
                _gb(bb, x - ex, y - hy, z - ez);
                _gb(bb, x + ex, y + hy, z + ez);
            }
            else if (k == "cyl")
            {
                var cx:Number = Number(p["x"]);
                var cz:Number = Number(p["z"]);
                var rad:Number = Math.max(Number(p["r0"]), Number(p["r1"]));
                var cy:Number = Number(p["y"]);
                var hh:Number = Number(p["h"]);
                _gb(bb, cx - rad, cy - hh * 0.5, cz - rad);
                _gb(bb, cx + rad, cy + hh * 0.5, cz + rad);
            }
            else if (k == "sph")
            {
                var sx:Number = Number(p["x"]);
                var sy:Number = Number(p["y"]);
                var sz:Number = Number(p["z"]);
                var sr:Number = Number(p["r"]);
                _gb(bb, sx - sr, sy - sr, sz - sr);
                _gb(bb, sx + sr, sy + sr, sz + sr);
            }
            else if (k == "discz" || k == "wedge")
            {
                if (k == "discz")
                {
                    var dx:Number = Number(p["x"]);
                    var dy:Number = Number(p["y"]);
                    var dz:Number = Number(p["z"]);
                    var dr:Number = Number(p["r"]);
                    var dt:Number = Number(p["t"]) * 0.5;
                    _gb(bb, dx - dr, dy - dr, dz - dt);
                    _gb(bb, dx + dr, dy + dr, dz + dt);
                }
                else
                {
                    var wpts:Array = p["pts"] as Array;
                    var wz:Number = Number(p["z"]);
                    var wd:Number = Number(p["depth"]) * 0.5;
                    var wi:int;
                    for (wi = 0; wi + 1 < wpts.length; wi += 2)
                    {
                        _gb(bb, Number(wpts[wi]), Number(wpts[wi + 1]), wz - wd);
                        _gb(bb, Number(wpts[wi]), Number(wpts[wi + 1]), wz + wd);
                    }
                }
            }
            else if (k == "prism")
            {
                var ppts:Array = p["pts"] as Array;
                var y0:Number = Number(p["y0"]);
                var y1:Number = Number(p["y1"]);
                var pi:int;
                for (pi = 0; pi + 1 < ppts.length; pi += 2)
                {
                    _gb(bb, Number(ppts[pi]), y0, Number(ppts[pi + 1]));
                    _gb(bb, Number(ppts[pi]), y1, Number(ppts[pi + 1]));
                }
            }
            else if (k == "torus")
            {
                var tx:Number = Number(p["x"]);
                var ty:Number = Number(p["y"]);
                var tz:Number = Number(p["z"]);
                var tr:Number = Number(p["r"]);
                var tt:Number = Number(p["tube"]);
                _gb(bb, tx - tt, ty - tr - tt, tz - tr - tt);
                _gb(bb, tx + tt, ty + tr + tt, tz + tr + tt);
            }
            else if (k == "quad")
            {
                var qpts:Array = p["pts"] as Array;
                var qi:int;
                for (qi = 0; qi + 2 < qpts.length; qi += 3)
                {
                    _gb(bb, Number(qpts[qi]), Number(qpts[qi + 1]), Number(qpts[qi + 2]));
                }
            }
        }

        private function _addParts(parts:Array, site:Object, height:Number,
                                   horizontal:Number, stretch:Boolean,
                                   offX:Number, offZ:Number):void
        {
            if (site == null) return;
            var bb:Array = [Number.MAX_VALUE, Number.MAX_VALUE, Number.MAX_VALUE,
                            -Number.MAX_VALUE, -Number.MAX_VALUE, -Number.MAX_VALUE];
            var i:int;
            for (i = 0; i < parts.length; i++)
            {
                _partBounds(parts[i] as Object, bb);
            }
            var bx0:Number = Number(bb[0]), by0:Number = Number(bb[1]), bz0:Number = Number(bb[2]);
            var bx1:Number = Number(bb[3]), by1:Number = Number(bb[4]), bz1:Number = Number(bb[5]);
            var sizeX:Number = bx1 - bx0;
            var sizeY:Number = by1 - by0;
            var sizeZ:Number = bz1 - bz0;
            if (sizeX < 0.001) sizeX = 0.001;
            if (sizeY < 0.001) sizeY = 0.001;
            if (sizeZ < 0.001) sizeZ = 0.001;
            var cX:Number = (bx0 + bx1) * 0.5;
            var cY:Number = (by0 + by1) * 0.5;
            var cZ:Number = (bz0 + bz1) * 0.5;
            var sy:Number = (height > 0) ? height / sizeY : 1;
            var sx:Number;
            var sz:Number;
            if (stretch)
            {
                sx = Number(site["w"]) / sizeX;
                sz = Number(site["d"]) / sizeZ;
            }
            else
            {
                var fit:Number = Math.min(Number(site["w"]) / sizeX,
                                          Number(site["d"]) / sizeZ) * 1.06;
                var s:Number = (horizontal > 0) ? horizontal : Math.min(sy, fit);
                sx = s;
                sz = s;
            }
            var tx:Number = Number(site["x"]) + offX;
            var tz:Number = Number(site["z"]) + offZ;
            var ybase:Number = City.SIDEWALK_Y;

            for (i = 0; i < parts.length; i++)
            {
                var p:Object = parts[i] as Object;
                var k:String = String(p["k"]);
                _parts++;
                if (k == "box")
                {
                    var g:CityGeo = _geoFor(String(p["m"]));
                    var wx:Number = tx + (Number(p["x"]) - cX) * sx;
                    var wy:Number = ybase + Number(p["y"]) * sy;
                    var wz:Number = tz + (Number(p["z"]) - cZ) * sz;
                    g.addBox(wx, wy, wz, Number(p["w"]) * sx, Number(p["h"]) * sy,
                             Number(p["d"]) * sz, Number(p["yaw"]));
                }
                else if (k == "cyl")
                {
                    var gc:CityGeo = _geoFor(String(p["m"]));
                    var cxw:Number = tx + (Number(p["x"]) - cX) * sx;
                    var czw:Number = tz + (Number(p["z"]) - cZ) * sz;
                    var cy0:Number = ybase + (Number(p["y"]) - Number(p["h"]) * 0.5) * sy;
                    var cy1:Number = ybase + (Number(p["y"]) + Number(p["h"]) * 0.5) * sy;
                    var r0:Number = Number(p["r0"]);
                    var r1:Number = Number(p["r1"]);
                    _emitCyl(gc, cxw, czw, cy0, cy1,
                             r0 * sx, r0 * sz, r1 * sx, r1 * sz,
                             int(p["sides"]), Number(p["phase"]), true, true);
                }
                else if (k == "sph")
                {
                    var gs:CityGeo = _geoFor(String(p["m"]));
                    var sxp:Number = tx + (Number(p["x"]) - cX) * sx;
                    var syp:Number = ybase + Number(p["y"]) * sy;
                    var szp:Number = tz + (Number(p["z"]) - cZ) * sz;
                    var srp:Number = Number(p["r"]) * sx;
                    gs.addDome(sxp, syp, szp, srp, 10, 5, true);
                    gs.addDome(sxp, syp, szp, srp, 10, 5, false);
                }
                else if (k == "discz")
                {
                    var gd:CityGeo = _geoFor(String(p["m"]));
                    var ddx:Number = tx + (Number(p["x"]) - cX) * sx;
                    var ddy:Number = ybase + Number(p["y"]) * sy;
                    var ddz:Number = tz + (Number(p["z"]) - cZ) * sz;
                    var ddr:Number = Number(p["r"]);
                    _emitDiscZ(gd, ddx, ddy, ddz, ddr * sx, ddr * sy,
                               Number(p["t"]) * sz, int(p["sides"]));
                }
                else if (k == "wedge")
                {
                    var gw:CityGeo = _geoFor(String(p["m"]));
                    var wpts2:Array = p["pts"] as Array;
                    var nw:int = wpts2.length / 2;
                    var wxs:Array = new Array(nw);
                    var wys:Array = new Array(nw);
                    var wi2:int;
                    for (wi2 = 0; wi2 < nw; wi2++)
                    {
                        wxs[wi2] = tx + (Number(wpts2[wi2 * 2]) - cX) * sx;
                        wys[wi2] = ybase + Number(wpts2[wi2 * 2 + 1]) * sy;
                    }
                    var wzw:Number = tz + (Number(p["z"]) - cZ) * sz;
                    _emitWedgeZ(gw, wxs, wys, wzw, Number(p["depth"]) * sz);
                }
                else if (k == "prism")
                {
                    var gp:CityGeo = _geoFor(String(p["m"]));
                    var ppts2:Array = p["pts"] as Array;
                    var np:int = ppts2.length / 2;
                    var pxs:Array = new Array(np);
                    var pzs:Array = new Array(np);
                    var pi2:int;
                    for (pi2 = 0; pi2 < np; pi2++)
                    {
                        pxs[pi2] = tx + (Number(ppts2[pi2 * 2]) - cX) * sx;
                        pzs[pi2] = tz + (Number(ppts2[pi2 * 2 + 1]) - cZ) * sz;
                    }
                    var py0:Number = ybase + Number(p["y0"]) * sy;
                    var py1:Number = ybase + Number(p["y1"]) * sy;
                    _emitPrismY(gp, pxs, pzs, py0, py1);
                }
                else if (k == "torus")
                {
                    var gt:CityGeo = _geoFor(String(p["m"]));
                    var txw:Number = tx + (Number(p["x"]) - cX) * sx;
                    var tyw:Number = ybase + Number(p["y"]) * sy;
                    var tzw:Number = tz + (Number(p["z"]) - cZ) * sz;
                    _emitTorus(gt, txw, tyw, tzw, Number(p["r"]), Number(p["tube"]),
                               sx, sy, sz);
                }
                else if (k == "quad")
                {
                    var kind:int = int(p["bb"]);
                    var gb:CityGeo = _bbGeo(kind);
                    var qpts:Array = p["pts"] as Array;
                    var qv:Array = new Array(12);
                    var qi2:int;
                    for (qi2 = 0; qi2 < 4; qi2++)
                    {
                        qv[qi2 * 3] = tx + (Number(qpts[qi2 * 3]) - cX) * sx;
                        qv[qi2 * 3 + 1] = ybase + Number(qpts[qi2 * 3 + 1]) * sy;
                        qv[qi2 * 3 + 2] = tz + (Number(qpts[qi2 * 3 + 2]) - cZ) * sz;
                    }
                    gb.addQuadUV(
                        Vector.<Number>([qv[0], qv[1], qv[2]]),
                        Vector.<Number>([qv[3], qv[4], qv[5]]),
                        Vector.<Number>([qv[6], qv[7], qv[8]]),
                        Vector.<Number>([qv[9], qv[10], qv[11]]),
                        Number(p["nx"]), Number(p["ny"]), Number(p["nz"]),
                        0, 1, 1, 1, 1, 0, 0, 0);
                }
            }
        }

        private function _geoFor(m:String):CityGeo
        {
            var g:CityGeo = _geos[m] as CityGeo;
            if (g == null)
            {
                g = new CityGeo(60000);
                _geos[m] = g;
            }
            return g;
        }

        private function _bbGeo(kind:int):CityGeo
        {
            var key:String = "bb" + kind;
            var g:CityGeo = _bbGeos[key] as CityGeo;
            if (g == null)
            {
                g = new CityGeo(40000);
                _bbGeos[key] = g;
                _bbKinds.push(kind);
            }
            return g;
        }

        private function _addGeo(root:Group, geo:CityGeo, mat:Material, name:String,
                                 cast:Boolean, recv:Boolean):void
        {
            if (geo == null || geo.isEmpty) return;
            var chunks:Vector.<BufferGeometry> = geo.takeGeometries();
            var i:int;
            for (i = 0; i < chunks.length; i++)
            {
                var mesh:Mesh = new Mesh(chunks[i], mat);
                mesh.name = name + "#" + i;
                mesh.castShadow = cast;
                mesh.receiveShadow = recv;
                mesh.frustumCulled = false;
                root.add(mesh);
                _meshes++;
            }
        }

        // ------------------------------------------------------ primitive emit

        private function _capY(g:CityGeo, x:Number, y:Number, z:Number,
                               rx:Number, rz:Number, sides:int, phase:Number,
                               up:Boolean):void
        {
            if (rx < 0.02 || rz < 0.02) return;
            var step:Number = Math.PI * 2 / sides;
            var i:int;
            for (i = 0; i < sides; i++)
            {
                var a0:Number = phase + i * step;
                var a1:Number = a0 + step;
                var x0:Number = x + Math.cos(a0) * rx;
                var z0:Number = z + Math.sin(a0) * rz;
                var x1:Number = x + Math.cos(a1) * rx;
                var z1:Number = z + Math.sin(a1) * rz;
                if (up) g.addTri(x, y, z, x1, y, z1, x0, y, z0);
                else g.addTri(x, y, z, x0, y, z0, x1, y, z1);
            }
        }

        private function _emitCyl(g:CityGeo, x:Number, z:Number, y0:Number, y1:Number,
                                  rx0:Number, rz0:Number, rx1:Number, rz1:Number,
                                  sides:int, phase:Number,
                                  capTop:Boolean, capBot:Boolean):void
        {
            if (sides < 3 || y1 - y0 < 0.01) return;
            var h:Number = y1 - y0;
            var slope:Number = (rx0 - rx1) / h;
            var step:Number = Math.PI * 2 / sides;
            var i:int;
            for (i = 0; i < sides; i++)
            {
                var a0:Number = phase + i * step;
                var a1:Number = a0 + step;
                var c0:Number = Math.cos(a0), s0:Number = Math.sin(a0);
                var c1:Number = Math.cos(a1), s1:Number = Math.sin(a1);
                var nx:Number = Math.cos(a0 + step * 0.5);
                var nz:Number = Math.sin(a0 + step * 0.5);
                var ny:Number = slope;
                var nlen:Number = Math.sqrt(nx * nx + ny * ny + nz * nz);
                if (nlen < 1e-6) nlen = 1;
                g.addQuad(
                    Vector.<Number>([x + c0 * rx0, y0, z + s0 * rz0]),
                    Vector.<Number>([x + c1 * rx0, y0, z + s1 * rz0]),
                    Vector.<Number>([x + c1 * rx1, y1, z + s1 * rz1]),
                    Vector.<Number>([x + c0 * rx1, y1, z + s0 * rz1]),
                    nx / nlen, ny / nlen, nz / nlen);
            }
            if (capTop) _capY(g, x, y1, z, rx1, rz1, sides, phase, true);
            if (capBot) _capY(g, x, y0, z, rx0, rz0, sides, phase, false);
        }

        private function _emitDiscZ(g:CityGeo, x:Number, y:Number, zc:Number,
                                    rx:Number, ry:Number, thick:Number,
                                    sides:int):void
        {
            if (sides < 3 || thick <= 0.001) return;
            var half:Number = thick * 0.5;
            var zf:Number = zc + half;
            var zb:Number = zc - half;
            var step:Number = Math.PI * 2 / sides;
            var i:int;
            for (i = 0; i < sides; i++)
            {
                var a0:Number = i * step;
                var a1:Number = a0 + step;
                var c0:Number = Math.cos(a0), s0:Number = Math.sin(a0);
                var c1:Number = Math.cos(a1), s1:Number = Math.sin(a1);
                var x0:Number = x + c0 * rx, y0:Number = y + s0 * ry;
                var x1:Number = x + c1 * rx, y1:Number = y + s1 * ry;
                // Front (+Z) and back (-Z) fans.
                g.addTri(x, y, zf, x0, y0, zf, x1, y1, zf);
                g.addTri(x, y, zb, x1, y1, zb, x0, y0, zb);
                // Rim.
                var nx:Number = Math.cos(a0 + step * 0.5);
                var ny:Number = Math.sin(a0 + step * 0.5);
                g.addQuad(
                    Vector.<Number>([x0, y0, zb]),
                    Vector.<Number>([x1, y1, zb]),
                    Vector.<Number>([x1, y1, zf]),
                    Vector.<Number>([x0, y0, zf]),
                    nx, ny, 0);
            }
        }

        private function _emitWedgeZ(g:CityGeo, xs:Array, ys:Array, zc:Number,
                                     depth:Number):void
        {
            var n:int = xs.length;
            if (n < 3 || depth <= 0.001) return;
            var half:Number = depth * 0.5;
            var z0:Number = zc - half;
            var z1:Number = zc + half;
            var area:Number = 0;
            var cxm:Number = 0, cym:Number = 0;
            var i:int;
            for (i = 0; i < n; i++)
            {
                var j:int = (i + 1) % n;
                area += Number(xs[i]) * Number(ys[j]) - Number(xs[j]) * Number(ys[i]);
                cxm += Number(xs[i]);
                cym += Number(ys[i]);
            }
            cxm /= n;
            cym /= n;
            // Caps.
            for (i = 1; i + 1 < n; i++)
            {
                if (area > 0)
                {
                    g.addTri(Number(xs[0]), Number(ys[0]), z1, Number(xs[i]), Number(ys[i]), z1,
                             Number(xs[i + 1]), Number(ys[i + 1]), z1);
                    g.addTri(Number(xs[0]), Number(ys[0]), z0, Number(xs[i + 1]), Number(ys[i + 1]), z0,
                             Number(xs[i]), Number(ys[i]), z0);
                }
                else
                {
                    g.addTri(Number(xs[0]), Number(ys[0]), z1, Number(xs[i + 1]), Number(ys[i + 1]), z1,
                             Number(xs[i]), Number(ys[i]), z1);
                    g.addTri(Number(xs[0]), Number(ys[0]), z0, Number(xs[i]), Number(ys[i]), z0,
                             Number(xs[i + 1]), Number(ys[i + 1]), z0);
                }
            }
            // Sides.
            for (i = 0; i < n; i++)
            {
                j = (i + 1) % n;
                var ex:Number = Number(xs[j]) - Number(xs[i]);
                var ey:Number = Number(ys[j]) - Number(ys[i]);
                var nx:Number = -ey, ny:Number = ex;
                var mx:Number = (Number(xs[i]) + Number(xs[j])) * 0.5 - cxm;
                var my:Number = (Number(ys[i]) + Number(ys[j])) * 0.5 - cym;
                if (nx * mx + ny * my < 0) { nx = -nx; ny = -ny; }
                var nl:Number = Math.sqrt(nx * nx + ny * ny);
                if (nl < 1e-6) continue;
                g.addQuad(
                    Vector.<Number>([Number(xs[i]), Number(ys[i]), z1]),
                    Vector.<Number>([Number(xs[j]), Number(ys[j]), z1]),
                    Vector.<Number>([Number(xs[j]), Number(ys[j]), z0]),
                    Vector.<Number>([Number(xs[i]), Number(ys[i]), z0]),
                    nx / nl, ny / nl, 0);
            }
        }

        private function _emitPrismY(g:CityGeo, xs:Array, zs:Array, y0:Number, y1:Number):void
        {
            var n:int = xs.length;
            if (n < 3 || y1 - y0 < 0.01) return;
            var area:Number = 0;
            var cxm:Number = 0, czm:Number = 0;
            var i:int;
            for (i = 0; i < n; i++)
            {
                var j:int = (i + 1) % n;
                area += Number(xs[i]) * Number(zs[j]) - Number(xs[j]) * Number(zs[i]);
                cxm += Number(xs[i]);
                czm += Number(zs[i]);
            }
            cxm /= n;
            czm /= n;
            // Top (+Y) and bottom (-Y) caps; in XZ, a positive shoelace gives
            // a triangle (p0,p1,p2) facing -Y (x cross z = -y).
            for (i = 1; i + 1 < n; i++)
            {
                if (area > 0)
                {
                    g.addTri(Number(xs[0]), y1, Number(zs[0]), Number(xs[i + 1]), y1, Number(zs[i + 1]),
                             Number(xs[i]), y1, Number(zs[i]));
                    g.addTri(Number(xs[0]), y0, Number(zs[0]), Number(xs[i]), y0, Number(zs[i]),
                             Number(xs[i + 1]), y0, Number(zs[i + 1]));
                }
                else
                {
                    g.addTri(Number(xs[0]), y1, Number(zs[0]), Number(xs[i]), y1, Number(zs[i]),
                             Number(xs[i + 1]), y1, Number(zs[i + 1]));
                    g.addTri(Number(xs[0]), y0, Number(zs[0]), Number(xs[i + 1]), y0, Number(zs[i + 1]),
                             Number(xs[i]), y0, Number(zs[i]));
                }
            }
            for (i = 0; i < n; i++)
            {
                j = (i + 1) % n;
                var ex:Number = Number(xs[j]) - Number(xs[i]);
                var ez:Number = Number(zs[j]) - Number(zs[i]);
                var nx:Number = -ez, nz:Number = ex;
                var mx:Number = (Number(xs[i]) + Number(xs[j])) * 0.5 - cxm;
                var mz:Number = (Number(zs[i]) + Number(zs[j])) * 0.5 - czm;
                if (nx * mx + nz * mz < 0) { nx = -nx; nz = -nz; }
                var nl:Number = Math.sqrt(nx * nx + nz * nz);
                if (nl < 1e-6) continue;
                g.addQuad(
                    Vector.<Number>([Number(xs[i]), y0, Number(zs[i])]),
                    Vector.<Number>([Number(xs[j]), y0, Number(zs[j])]),
                    Vector.<Number>([Number(xs[j]), y1, Number(zs[j])]),
                    Vector.<Number>([Number(xs[i]), y1, Number(zs[i])]),
                    nx / nl, 0, nz / nl);
            }
        }

        private function _emitTorus(g:CityGeo, x:Number, y:Number, z:Number,
                                    radius:Number, tube:Number,
                                    sx:Number, sy:Number, sz:Number):void
        {
            var ry:Number = radius * sy;
            var rz:Number = radius * sz;
            var tr:Number = tube * (sx + sz) * 0.5;
            var segs:int = 20;
            var i:int;
            for (i = 0; i < segs; i++)
            {
                var a0:Number = i * Math.PI * 2 / segs;
                var a1:Number = (i + 1) * Math.PI * 2 / segs;
                g.addBeam(x, y + Math.cos(a0) * ry, z + Math.sin(a0) * rz,
                          x, y + Math.cos(a1) * ry, z + Math.sin(a1) * rz,
                          tr * 2, tr * 2);
            }
        }

        // ------------------------------------------------------------- models

        // 1. EMPIRE STATE BUILDING -- height 443 m onto the 129.7 x 59.5 m site.
        private function _empire(geo:Object):void
        {
            var site:Object = (geo["landmarks"] as Object)["Empire State Building"] as Object;
            var a:Array = [];
            _boxL(a, "stone", 68, 22, 50, 0, 11, 0);
            _boxL(a, "trim", 3.2, 14, 12, 34.2, 7, 0);
            _boxL(a, "stone", 54, 34, 38, 0, 39, 0);
            _boxL(a, "stone", 44, 28, 32, 0, 70, 0);
            _boxL(a, "stone", 35, 112, 26, 0, 140, 0);
            _boxL(a, "stone", 4.5, 96, 16, -18.5, 132, 0);
            _boxL(a, "stone", 4.5, 96, 16, 18.5, 132, 0);
            _boxL(a, "stone", 29, 24, 21, 0, 208, 0);
            _boxL(a, "stone", 23, 18, 17, 0, 229, 0);
            _boxL(a, "trim", 23.8, 1.1, 17.8, 0, 238.4, 0);
            _boxL(a, "steel", 23.6, 1.25, 0.32, 0, 239.5, -8.6);
            _boxL(a, "steel", 23.6, 1.25, 0.32, 0, 239.5, 8.6);
            _boxL(a, "steel", 0.32, 1.25, 17.6, -11.6, 239.5, 0);
            _boxL(a, "steel", 0.32, 1.25, 17.6, 11.6, 239.5, 0);
            _boxL(a, "flood", 18.6, 6.4, 13.6, 0, 242, 0);
            var mx:Number;
            for (mx = -7.5; mx <= 7.5; mx += 3.0)
            {
                _boxL(a, "dark", 0.45, 6.4, 13.95, mx, 242, 0);
            }
            var mz:Number;
            for (mz = -5.0; mz <= 5.0; mz += 2.5)
            {
                _boxL(a, "dark", 18.95, 6.4, 0.45, 0, 242, mz);
            }
            _boxL(a, "trim", 19.8, 0.9, 14.8, 0, 245.2, 0);
            _cyL(a, "steel", 0, 260, 0, 4.6, 6.2, 30, 16);
            _cyL(a, "flood", 0, 271, 0, 5.1, 5.1, 3.2, 16);
            _cyL(a, "steel", 0, 276.5, 0, 1.8, 4.6, 8, 16);
            _cyL(a, "steel", 0, 302.5, 0, 0.18, 1.4, 44, 12);
            _sphL(a, "beacon", 0, 325.2, 0, 0.95);
            _addParts(a, site, 443, -1, false, 0, 0);
        }

        // 2. CHRYSLER BUILDING -- 319 m, seven-tier crown + needle.
        private function _chrysler(geo:Object):void
        {
            var site:Object = (geo["landmarks"] as Object)["Chrysler Building"] as Object;
            var a:Array = [];
            _boxL(a, "marble", 50, 24, 44, 0, 12, 0);
            _boxL(a, "marble", 40, 24, 34, 0, 36, 0);
            _boxL(a, "marble", 31, 22, 28, 0, 59, 0);
            _boxL(a, "marble", 24, 102, 24, 0, 121, 0);
            var gxs:Array = [-12.2, 12.2];
            var gzs:Array = [-12.2, 12.2];
            var gi:int, gj:int;
            for (gi = 0; gi < 2; gi++)
            {
                for (gj = 0; gj < 2; gj++)
                {
                    _coneL(a, "steel", Number(gxs[gi]) * 1.06, 169, Number(gzs[gj]) * 1.06,
                           0.95, 3.8, 6);
                }
            }
            var curY:Number = 172;
            var t:int;
            for (t = 0; t < 7; t++)
            {
                var u:Number = t / 7;
                var w:Number = 22.8 * (1.0 - u * 0.72);
                var h:Number = 6.8 * (1.0 - u * 0.16);
                _boxL(a, "crown", w, h, w * 0.82, 0, curY + h * 0.5, 0);
                _boxL(a, "crown", w * 0.82, h, w, 0, curY + h * 0.5, 0);
                _boxL(a, "steel", w + 0.7, 0.55, w + 0.7, 0, curY + h, 0);
                curY += h;
            }
            _cyL(a, "steel", 0, curY + 18, 0, 0.12, 1.35, 38, 12);
            _sphL(a, "beacon", 0, curY + 37.5, 0, 0.8);
            _addParts(a, site, 319, -1, false, 0, 0);
        }

        // 3. ONE VANDERBILT -- five silver setbacks, Summit sky-box fins, spire.
        private function _vanderbilt(geo:Object):void
        {
            var site:Object = (geo["landmarks"] as Object)["One Vanderbilt"] as Object;
            var a:Array = [];
            var segW:Array = [40, 35, 29, 23, 15];
            var segD:Array = [38, 33, 28, 22, 15];
            var segH:Array = [68, 72, 62, 42, 24];
            var segY:Array = [0, 66, 136, 196, 236];
            var segX:Array = [0, 1, -1, 0.5, 0];
            var segZ:Array = [0, -1, 1, 0.5, 0];
            var i:int;
            for (i = 0; i < 5; i++)
            {
                _boxL(a, "silver", Number(segW[i]), Number(segH[i]), Number(segD[i]),
                      Number(segX[i]), Number(segY[i]) + Number(segH[i]) * 0.5,
                      Number(segZ[i]));
            }
            _boxL(a, "flood", 24.6, 8.2, 23.2, 0.5, 206, 0.5);
            var fx:Number;
            for (fx = -11; fx <= 11; fx += 2.75)
            {
                _boxL(a, "steel", 0.42, 8.6, 23.8, 0.5 + fx, 206, 0.5);
            }
            var fz:Number;
            for (fz = -10; fz <= 10; fz += 2.5)
            {
                _boxL(a, "steel", 25.2, 8.6, 0.42, 0.5, 206, 0.5 + fz);
            }
            _cyL(a, "flood", 0, 275, 0, 0.18, 0.95, 30, 8);
            _addParts(a, site, 427, -1, false, 0, 0);
        }

        // 4. GRAND CENTRAL TERMINAL + PARK AVE VIADUCT + METLIFE BUILDING.
        // The site is the union of the two surveyed landmark boxes.
        private function _gct(geo:Object):void
        {
            var lms:Object = geo["landmarks"] as Object;
            var gct:Object = lms["Grand Central Terminal"] as Object;
            var ml:Object = lms["MetLife Building"] as Object;
            var site:Object = null;
            if (gct != null && ml != null)
            {
                var x0:Number = Math.min(Number(gct["x"]) - Number(gct["w"]) * 0.5,
                                         Number(ml["x"]) - Number(ml["w"]) * 0.5);
                var x1:Number = Math.max(Number(gct["x"]) + Number(gct["w"]) * 0.5,
                                         Number(ml["x"]) + Number(ml["w"]) * 0.5);
                var z0:Number = Math.min(Number(gct["z"]) - Number(gct["d"]) * 0.5,
                                         Number(ml["z"]) - Number(ml["d"]) * 0.5);
                var z1:Number = Math.max(Number(gct["z"]) + Number(gct["d"]) * 0.5,
                                         Number(ml["z"]) + Number(ml["d"]) * 0.5);
                site = { x: (x0 + x1) * 0.5, z: (z0 + z1) * 0.5,
                         w: x1 - x0, d: z1 - z0 };
            }
            var a:Array = [];
            _boxL(a, "marble", 62, 24, 28, 0, 12, 14);
            _boxL(a, "copper", 58, 3.5, 24, 0, 25.5, 14);
            var wxs:Array = [-17, 0, 17];
            var i:int;
            for (i = 0; i < 3; i++)
            {
                var wx:Number = Number(wxs[i]);
                _boxL(a, "flood", 9.2, 14.2, 0.8, wx, 11.8, 28.05);
                _discZL(a, "flood", wx, 18.9, 28.05, 4.6, 0.8, 16);
                var mxs:Array = [-2.3, 0, 2.3];
                var mi:int;
                for (mi = 0; mi < 3; mi++)
                {
                    _boxL(a, "dark", 0.32, 16.5, 0.95, wx + Number(mxs[mi]), 13.0, 28.1);
                }
                var mys:Array = [8.5, 13.0, 17.5];
                for (mi = 0; mi < 3; mi++)
                {
                    _boxL(a, "dark", 9.2, 0.32, 0.95, wx, Number(mys[mi]), 28.1);
                }
            }
            var colXs:Array = [-25.5, -23.0, -9.8, -7.2, 7.2, 9.8, 23.0, 25.5];
            for (i = 0; i < colXs.length; i++)
            {
                _cyL(a, "trim", Number(colXs[i]), 12.2, 28.45, 0.62, 0.70, 18.2, 12);
            }
            _boxL(a, "trim", 58, 1.8, 2.2, 0, 22.4, 28.2);
            _boxL(a, "trim", 16, 4.8, 2.2, 0, 25.4, 27.6);
            _boxL(a, "trim", 9.5, 2.4, 2.2, 0, 28.6, 27.6);
            _discZL(a, "dark", 0, 25.8, 28.55, 2.55, 0.75, 20);
            _discZL(a, "flood", 0, 25.8, 28.6, 2.05, 0.85, 20);
            _boxL(a, "trim", 11, 1.8, 76, -55, 9.5, 38);
            var pzs:Array = [8, 28, 52, 70];
            for (i = 0; i < pzs.length; i++)
            {
                _boxL(a, "trim", 9.5, 9.0, 3.5, -55, 4.5, Number(pzs[i]));
            }
            _boxL(a, "bronze", 44, 198, 24, 0, 99, -12);
            _boxL(a, "bronze", 16, 198, 16, -24, 99, -12, Math.PI * 0.25);
            _boxL(a, "bronze", 16, 198, 16, 24, 99, -12, Math.PI * 0.25);
            _boxL(a, "flood", 28.5, 6.8, 25.4, 0, 191, -12);
            _addParts(a, site, 246, -1, false, 0, 0);
        }

        // 5. BRYANT PARK & NYPL -- the site is the Bryant Park curb block, whose
        // surveyed ring is [-301, 9] .. [-8, 158] (blockSite in landmarks.js:
        // width - 9.2, depth - 9.2). Stretch fit.
        private function _bryant(geo:Object):void
        {
            var site:Object = _bryantSite(geo);
            var a:Array = [];
            _boxL(a, "marble", 26, 21, 56, 20, 10.5, 0);
            _boxL(a, "copper", 22, 3.2, 50, 20, 22.5, 0);
            _boxL(a, "marble", 2.6, 18.5, 22, 32.2, 9.25, 0);
            var pzs:Array = [-6.4, 0, 6.4];
            var i:int;
            for (i = 0; i < 3; i++)
            {
                _boxL(a, "dark", 1.1, 11.8, 4.2, 33.3, 8.2, Number(pzs[i]));
                _boxL(a, "flood", 1.25, 10.6, 3.2, 33.35, 8.0, Number(pzs[i]));
            }
            var czs:Array = [-9.6, -5.8, -2.2, 2.2, 5.8, 9.6];
            for (i = 0; i < 6; i++)
            {
                _cyL(a, "trim", 34.8, 9.5, Number(czs[i]), 0.58, 0.66, 14.2, 12);
            }
            _boxL(a, "trim", 4.2, 2.2, 22.4, 33.6, 17.6, 0);
            _boxL(a, "trim", 3.6, 2.0, 16.0, 33.4, 19.6, 0);
            _boxL(a, "trim", 5.5, 2.4, 18, 35.5, 1.2, 0);
            var lzs:Array = [-10.5, 10.5];
            for (i = 0; i < 2; i++)
            {
                _boxL(a, "trim", 3.2, 2.2, 2.2, 35.8, 1.1, Number(lzs[i]));
                _boxL(a, "trim", 2.6, 1.4, 1.2, 36.0, 2.8, Number(lzs[i]));
            }
            _boxL(a, "trim", 46, 0.85, 60, -14, 0.42, 0);
            _boxL(a, "lawn", 38, 0.28, 48, -13, 0.92, 0);
            _cyL(a, "trim", -29, 0.9, 0, 5.8, 6.2, 1.1, 20);
            _cyL(a, "water", -29, 1.42, 0, 5.2, 5.2, 0.16, 20);
            _cyL(a, "trim", -12, 2.2, 21, 3.8, 4.0, 2.8, 14);
            _coneL(a, "red", -12, 4.6, 21, 4.4, 2.2, 14);
            _addParts(a, site, 30, -1, true, 0, 0);
        }

        private function _bryantSite(geo:Object):Object
        {
            var blocks:Array = geo["blocks"] as Array;
            if (blocks != null)
            {
                var i:int;
                for (i = 0; i < blocks.length; i++)
                {
                    var blk:Array = blocks[i] as Array;
                    var ring:Array = blk[0] as Array;
                    if (ring == null || ring.length < 8) continue;
                    var x0:Number = Number.MAX_VALUE, x1:Number = -Number.MAX_VALUE;
                    var z0:Number = Number.MAX_VALUE, z1:Number = -Number.MAX_VALUE;
                    var k:int;
                    for (k = 0; k + 1 < ring.length; k += 2)
                    {
                        var x:Number = Number(ring[k]);
                        var z:Number = Number(ring[k + 1]);
                        if (x < x0) x0 = x;
                        if (x > x1) x1 = x;
                        if (z < z0) z0 = z;
                        if (z > z1) z1 = z;
                    }
                    // The Bryant Park curb island: -301..-8 x 9..158.
                    if (x0 < -280 && x0 > -320 && x1 > -20 && x1 < 0
                        && z0 > 0 && z0 < 20 && z1 > 140 && z1 < 170)
                    {
                        return { x: (x0 + x1) * 0.5, z: (z0 + z1) * 0.5,
                                 w: x1 - x0 - 9.2, d: z1 - z0 - 9.2 };
                    }
                }
            }
            // Fallback: the NYPL box itself.
            return (geo["landmarks"] as Object)["Stephen A. Schwarzman Building"] as Object;
        }

        // 6. ONE TIMES SQUARE -- dark tower with the stacked LED screens on the
        // W/S/N faces (kinds s, s+1, s+3 of the reference's createBillboardMaterial).
        private function _ots(geo:Object):void
        {
            var site:Object = (geo["landmarks"] as Object)["One Times Square"] as Object;
            var a:Array = [];
            var otsX:Number = -16;
            var otsW:Number = 18;
            var otsD:Number = 26;
            var otsH:Number = 118;
            var otsZ:Number = 14;
            _boxL(a, "bronze", otsW, otsH, otsD, otsX, otsH * 0.5, otsZ);
            var s:int;
            for (s = 0; s < 5; s++)
            {
                var panelH:Number = 17.5;
                var panelY:Number = 14 + s * 19.5;
                // W face (-X), width otsD-2
                _quadBbL(a, s, [
                    otsX - otsW * 0.5 - 0.25, panelY - panelH * 0.5, otsZ - (otsD - 2) * 0.5,
                    otsX - otsW * 0.5 - 0.25, panelY + panelH * 0.5, otsZ - (otsD - 2) * 0.5,
                    otsX - otsW * 0.5 - 0.25, panelY + panelH * 0.5, otsZ + (otsD - 2) * 0.5,
                    otsX - otsW * 0.5 - 0.25, panelY - panelH * 0.5, otsZ + (otsD - 2) * 0.5],
                    -1, 0, 0);
                // S face (+Z), width otsW-2
                _quadBbL(a, s + 1, [
                    otsX - (otsW - 2) * 0.5, panelY - panelH * 0.5, otsZ + otsD * 0.5 + 0.25,
                    otsX + (otsW - 2) * 0.5, panelY - panelH * 0.5, otsZ + otsD * 0.5 + 0.25,
                    otsX + (otsW - 2) * 0.5, panelY + panelH * 0.5, otsZ + otsD * 0.5 + 0.25,
                    otsX - (otsW - 2) * 0.5, panelY + panelH * 0.5, otsZ + otsD * 0.5 + 0.25],
                    0, 0, 1);
                // N face (-Z), width otsW-2
                _quadBbL(a, s + 3, [
                    otsX + (otsW - 2) * 0.5, panelY - panelH * 0.5, otsZ - otsD * 0.5 - 0.25,
                    otsX - (otsW - 2) * 0.5, panelY - panelH * 0.5, otsZ - otsD * 0.5 - 0.25,
                    otsX - (otsW - 2) * 0.5, panelY + panelH * 0.5, otsZ - otsD * 0.5 - 0.25,
                    otsX + (otsW - 2) * 0.5, panelY + panelH * 0.5, otsZ - otsD * 0.5 - 0.25],
                    0, 0, -1);
            }
            _cyL(a, "steel", otsX, otsH + 13, otsZ, 0.35, 0.5, 26, 8);
            _sphL(a, "ball", otsX, otsH + 22, otsZ, 2.8);
            _addParts(a, site, 120, -1, false, 0, 0);
        }

        // 7. 30 ROCKEFELLER PLAZA -- slab, step-back and the golden Prometheus ring.
        private function _rock(geo:Object):void
        {
            var site:Object = (geo["landmarks"] as Object)["30 Rockefeller Plaza"] as Object;
            var a:Array = [];
            _boxL(a, "stone", 24, 212, 56, -14, 106, 0);
            _boxL(a, "stone", 34, 135, 44, -14, 67.5, 0);
            _boxL(a, "stone", 28, 28, 18, 18, 14, -18);
            _boxL(a, "stone", 28, 28, 18, 18, 14, 18);
            _torusL(a, "gold", 1, 3.8, 0, 2.6, 0.45);
            _addParts(a, site, 259, -1, false, 0, 0);
        }

        // 8. CITIGROUP CENTER -- four stilts, 145 m shaft and the wedge crown.
        private function _citi(geo:Object):void
        {
            var site:Object = (geo["landmarks"] as Object)["Citigroup Center"] as Object;
            var a:Array = [];
            _boxL(a, "steel", 7.5, 30, 7.5, -18, 15, 0);
            _boxL(a, "steel", 7.5, 30, 7.5, 18, 15, 0);
            _boxL(a, "steel", 7.5, 30, 7.5, 0, 15, -18);
            _boxL(a, "steel", 7.5, 30, 7.5, 0, 15, 18);
            _boxL(a, "steel", 16, 30, 16, 0, 15, 0);
            _boxL(a, "silver", 42, 145, 42, 0, 102.5, 0);
            _wedgeZL(a, "steel", [-21, 175, 21, 175, -21, 209], 0, 42);
            _addParts(a, site, 279, -1, false, 0, 0);
        }

        // 9. FLATIRON BUILDING -- triangular prism + cornice on the 5th Ave island.
        private function _flatiron(geo:Object):void
        {
            var site:Object = (geo["landmarks"] as Object)["Flatiron Building"] as Object;
            var a:Array = [];
            var pts:Array = [0, -26, 1.6, -25.8, 3.2, -24.6, 5.6, -21.0,
                             8.8, -9.0, 10.6, 9.0, 11, 24,
                             -13, 24, -10.6, 4.0, -7.0, -13.0,
                             -4.0, -22.2, -1.8, -25.2];
            _prismYL(a, "marble", pts, 0, 88);
            var pts2:Array = [0.6, -27.4, 1.6, -27.2, 11.8, 24.8, -13.8, 24.8, -1.6, -26.4];
            _prismYL(a, "trim", pts2, 86.4, 89.2);
            _addParts(a, site, 87, -1, false, 0, 0);
        }

        // 10. SEAGRAM BUILDING -- bronze tower, bustle and the two granite pools.
        private function _seagram(geo:Object):void
        {
            var site:Object = (geo["landmarks"] as Object)["Seagram Building"] as Object;
            var a:Array = [];
            _boxL(a, "bronze", 42, 162, 36, 8, 81, 0);
            _boxL(a, "bronze", 24, 92, 26, 22, 46, 0);
            _boxL(a, "pond", 14, 0.55, 12, -22, 0.32, -14);
            _boxL(a, "pond", 14, 0.55, 12, -22, 0.32, 14);
            _addParts(a, site, 157, -1, false, -14, 0);
        }

        // 11. ONE WORLD TRADE CENTER -- 48 m podium, chamfered antiprism shaft,
        // parapet and spire. The 1.27 horizontal fit is the reference's 61 m base.
        private function _owtc(geo:Object):void
        {
            var site:Object = (geo["landmarks"] as Object)["One World Trade Center"] as Object;
            var a:Array = [];
            _boxL(a, "silver", 48, 52, 48, 0, 26, 0);
            var f:Number;
            for (f = -20; f <= 20; f += 5)
            {
                _boxL(a, "fin", 0.45, 44, 49.2, f, 28, 0);
                _boxL(a, "fin", 49.2, 44, 0.45, 0, 28, f);
            }
            _boxL(a, "flood", 24, 9.5, 48.6, 0, 4.8, 0);
            _boxL(a, "flood", 48.6, 9.5, 24, 0, 4.8, 0);
            _boxL(a, "fin", 49.6, 1.8, 49.6, 0, 52, 0);
            _shaftL(a, "silver", 0, 169.5, 0, 23.5, 33.9, 235, 4, Math.PI * 0.25);
            _shaftL(a, "silver", 0, 169.5, 0, 33.9, 23.5, 235, 4, 0);
            _cyL(a, "flood", 0, 291, 0, 19, 19, 8, 16);
            _cyL(a, "fin", 0, 329, 0, 0.22, 2.2, 68, 12);
            _sphL(a, "flood", 0, 364, 0, 1.4);
            _addParts(a, site, 541, 1.27, false, 0, 0);
        }
    }
}
