// ShBoats.as -- Huangpu River cruise ships & cross-river ferries + player boat mode.
//
// Sailing routes / ferry schedules / water guard unchanged. Visuals upgraded from
// rectangular colour boxes to textured maritime models (all via a handful of
// instanced DynMesh batches -- native channel only):
//   * pointed-bow plated steel hull (SHAPE_HULL + shipHull plating map), red
//     anti-fouling boot-top waterline band, teak wood decks (woodDeck map);
//   * stepped cabin tiers with mullioned cabin windows + warm lit interiors and
//     passenger silhouettes (shipCabinWall / shipCabinGlow map + emissiveMap),
//     panoramic glass bridge house, cylindrical funnel with company band & soot cap,
//     rotating radar scanner bar, white railings, orange lifebuoys;
//   * 黄浦江游览 / 上海轮渡 name boards on bow sides & stern (outward-facing +Z UV
//     keeps Chinese lettering unmirrored on both port and starboard), fluttering
//     five-star red flag on stern staff, masthead / red port / green starboard nav
//     lights and golden deck LED ribbon outlines that glow after dark;
//   * layered foamy Kelvin wake texture (wakeFoam RGBA, additive & speed-faded)
//     instead of the old opaque dark-blue wake box.

package shcity
{
    import asaot.three.materials.Material;
    import asaot.three.materials.MeshBasicMaterial;
    import asaot.three.materials.MeshStandardMaterial;
    import asaot.three.objects.Group;

    public class ShBoats
    {
        public var root:Group = new Group();

        private var _d:ShData;
        private var _rCum:Vector.<Number> = new Vector.<Number>();
        private var _rTotal:Number = 1.0;

        private var _nCruise:int = 10;
        private var _nFerry:int = 0;
        private var _nShips:int = 0;

        private var _s:Vector.<Number> = new Vector.<Number>();
        private var _dir:Vector.<Number> = new Vector.<Number>();
        private var _speed:Vector.<Number> = new Vector.<Number>();
        private var _yaw:Vector.<Number> = new Vector.<Number>();
        private var _kind:Vector.<int> = new Vector.<int>(); // 0 cruise, 1 ferry
        private var _line:Vector.<int> = new Vector.<int>();
        private var _px:Vector.<Number> = new Vector.<Number>();
        private var _pz:Vector.<Number> = new Vector.<Number>();
        private var _lastLen:Vector.<Number> = new Vector.<Number>();
        private var _lastWid:Vector.<Number> = new Vector.<Number>();

        // Textured / painted DynMesh batches
        private var _hull:DynMesh;        // SHAPE_HULL plated hull (iColor hull paint)
        private var _hullBand:DynMesh;    // SHAPE_HULL red waterline boot-top band
        private var _deck:DynMesh;        // teak deck slabs (woodDeck)
        private var _cabinWin:DynMesh;    // cabin tier blocks (shipCabinWall + glow emissiveMap)
        private var _glass:DynMesh;       // bridge panoramic glass (carGlass)
        private var _boxPaint:DynMesh;    // white-painted rails / superstructure trims (partAt)
        private var _poles:DynMesh;       // SHAPE_CYL_Y masts, funnels, flagpoles
        private var _flags:DynMesh;       // cnFlag textured flags
        private var _nameC:DynMesh;       // cruise name boards (shipNameCruise)
        private var _nameF:DynMesh;       // ferry name boards (shipNameFerry)
        private var _glow:DynMesh;        // unlit HDR nav lights & LED outline ribbons
        private var _wake:DynMesh;        // unlit additive wakeFoam quads

        private var _cabinWinMat:MeshStandardMaterial;

        private var _hornFlashShip:int = -1;
        private var _hornFlashT:Number = 0.0;
        private var _elapsed:Number = 0.0;

        // sRGB livery hex -> linear at draw
        private static const CRUISE_PAL:Array = [
            0xf4f6fa, 0xb82c28, 0x2d6fa8, 0xf0e8d8, 0x2b8c7c, 0xe8eef4, 0xc94030, 0x3b5a8a, 0xe4d6b4, 0x2f7a68
        ];

        public function ShBoats(d:ShData)
        {
            _d = d;
            root.name = "shanghai-boats";

            _rCum.push(0);
            for (var i:int = 1; i < d.nRR; i++) {
                var dx:Number = d.rrX[i] - d.rrX[i - 1];
                var dz:Number = d.rrZ[i] - d.rrZ[i - 1];
                _rCum.push(_rCum[i - 1] + Math.sqrt(dx * dx + dz * dz));
            }
            _rTotal = _rCum.length > 0 ? _rCum[_rCum.length - 1] : 1.0;

            _nFerry = d.nF * 2;
            _nShips = _nCruise + _nFerry;

            var hullMat:MeshStandardMaterial = new MeshStandardMaterial();
            hullMat.name = "shdyn-ship-hull";
            hullMat.color.setHex(0xffffff);
            hullMat.roughness = 0.42;
            hullMat.metalness = 0.08;
            hullMat.map = CityTextures.shipHull();

            var deckMat:MeshStandardMaterial = new MeshStandardMaterial();
            deckMat.name = "shdyn-ship-deck";
            deckMat.color.setHex(0xffffff);
            deckMat.roughness = 0.74;
            deckMat.map = CityTextures.woodDeck();

            _cabinWinMat = new MeshStandardMaterial();
            _cabinWinMat.name = "shdyn-ship-cabin-win";
            _cabinWinMat.color.setHex(0xffffff);
            _cabinWinMat.roughness = 0.32;
            _cabinWinMat.emissive.setHex(0xffffff);
            _cabinWinMat.emissiveIntensity = 0.05;
            _cabinWinMat.map = CityTextures.shipCabinWall();
            _cabinWinMat.emissiveMap = CityTextures.shipCabinGlow();

            var glassMat:MeshStandardMaterial = new MeshStandardMaterial();
            glassMat.name = "shdyn-ship-bridge-glass";
            glassMat.color.setHex(0xffffff);
            glassMat.roughness = 0.15;
            glassMat.map = CityTextures.carGlass();

            var paintMat:MeshStandardMaterial = new MeshStandardMaterial();
            paintMat.name = "shdyn-ship-white-paint";
            paintMat.color.setHex(0xffffff);
            paintMat.roughness = 0.45;

            var flagMat:MeshStandardMaterial = new MeshStandardMaterial();
            flagMat.name = "shdyn-cn-flag";
            flagMat.color.setHex(0xffffff);
            flagMat.roughness = 0.72;
            flagMat.side = Material.DoubleSide;
            flagMat.map = CityTextures.cnFlag();

            var nameCMat:MeshStandardMaterial = new MeshStandardMaterial();
            nameCMat.name = "shdyn-ship-name-c";
            nameCMat.color.setHex(0xffffff);
            nameCMat.roughness = 0.38;
            nameCMat.map = CityTextures.shipNameCruise();

            var nameFMat:MeshStandardMaterial = new MeshStandardMaterial();
            nameFMat.name = "shdyn-ship-name-f";
            nameFMat.color.setHex(0xffffff);
            nameFMat.roughness = 0.38;
            nameFMat.map = CityTextures.shipNameFerry();

            var glowMat:MeshBasicMaterial = new MeshBasicMaterial();
            glowMat.name = "shdyn-ship-lights";
            glowMat.color.setHex(0xffffff);
            glowMat.fog = false;

            var wakeMat:MeshBasicMaterial = new MeshBasicMaterial();
            wakeMat.name = "shdyn-ship-wake";
            wakeMat.color.setHex(0xffffff);
            wakeMat.map = CityTextures.wakeFoam();
            wakeMat.transparent = true;
            wakeMat.blending = Material.NormalBlending;
            wakeMat.depthWrite = false;
            wakeMat.fog = true;

            _hull = new DynMesh(_nShips, hullMat, "ship-hulls-tex", DynMesh.SHAPE_HULL);
            _hullBand = new DynMesh(_nShips, hullMat, "ship-waterline-red", DynMesh.SHAPE_HULL);
            _deck = new DynMesh(_nShips * 5, deckMat, "ship-teak-decks", DynMesh.SHAPE_BOX);
            _cabinWin = new DynMesh(_nShips * 4, _cabinWinMat, "ship-cabin-windows", DynMesh.SHAPE_BOX);
            _glass = new DynMesh(_nShips * 3, glassMat, "ship-bridge-glass", DynMesh.SHAPE_BOX);
            _boxPaint = new DynMesh(_nShips * 64, paintMat, "ship-paint-trim", DynMesh.SHAPE_BOX);
            _poles = new DynMesh(_nShips * 5, paintMat, "ship-poles-funnels", DynMesh.SHAPE_CYL_Y);
            _flags = new DynMesh(_nShips, flagMat, "ship-cn-flags", DynMesh.SHAPE_BOX);
            _nameC = new DynMesh(_nShips * 3, nameCMat, "cruise-name-boards", DynMesh.SHAPE_BOX);
            _nameF = new DynMesh(Math.max(8, _nFerry * 3), nameFMat, "ferry-name-boards", DynMesh.SHAPE_BOX);
            _glow = new DynMesh(_nShips * 18, glowMat, "ship-nav-lights", DynMesh.SHAPE_BOX);
            _wake = new DynMesh(_nShips * 2, wakeMat, "ship-wake-foam", DynMesh.SHAPE_PLANE_XZ);

            _hull.mesh.castShadow = false; _hullBand.mesh.castShadow = false;
            _deck.mesh.castShadow = false; _cabinWin.mesh.castShadow = false;
            _glass.mesh.castShadow = false; _boxPaint.mesh.castShadow = false;
            _poles.mesh.castShadow = false; _flags.mesh.castShadow = false;
            _nameC.mesh.castShadow = false; _nameF.mesh.castShadow = false;
            _glow.mesh.castShadow = false; _wake.mesh.castShadow = false;
            _wake.mesh.renderOrder = 4;
            _glow.mesh.renderOrder = 2;

            root.add(_hull.mesh); root.add(_hullBand.mesh); root.add(_deck.mesh);
            root.add(_cabinWin.mesh); root.add(_glass.mesh); root.add(_boxPaint.mesh);
            root.add(_poles.mesh); root.add(_flags.mesh);
            root.add(_nameC.mesh); root.add(_nameF.mesh);
            root.add(_glow.mesh); root.add(_wake.mesh);

            _s.length = _nShips; _dir.length = _nShips; _speed.length = _nShips;
            _yaw.length = _nShips; _kind.length = _nShips; _line.length = _nShips;
            _px.length = _nShips; _pz.length = _nShips;
            _lastLen.length = _nShips; _lastWid.length = _nShips;

            var sLo:Number = _rTotal * 0.14, sHi:Number = _rTotal * 0.86;
            var bestRi:int = 0, bestRd:Number = 1e30;
            for (var ri:int = 0; ri < d.nRR; ri++) {
                var rdx:Number = d.rrX[ri] - (-20.0), rdz:Number = d.rrZ[ri] - 120.0;
                var rdd:Number = rdx * rdx + rdz * rdz;
                if (rdd < bestRd) { bestRd = rdd; bestRi = ri; }
            }
            for (var c:int = 0; c < _nCruise; c++) {
                _kind[c] = 0;
                _s[c] = (c == 0) ? _rCum[bestRi] : sLo + (sHi - sLo) * ((c + 0.5) / _nCruise);
                _dir[c] = (c == 0 || c % 2 != 0) ? -1.0 : 1.0;
                _speed[c] = 4.6 + (c % 4) * 0.55;
                var p:Array = sampleRiver(_s[c], _dir[c] * 0.30);
                _px[c] = p[0]; _pz[c] = p[1];
                _yaw[c] = Math.atan2(p[2] * _dir[c], p[3] * _dir[c]);
            }
            var p0:Array = sampleRiver(_s[0], 0.22);
            var dxP:Number = 760.0 - p0[0], dzP:Number = -180.0 - p0[1];
            if (p0[2] * dxP + p0[3] * dzP < 0) {
                _dir[0] = 1.0;
            } else {
                _dir[0] = -1.0;
            }
            var p0c:Array = sampleRiver(_s[0], _dir[0] * 0.30);
            _px[0] = p0c[0]; _pz[0] = p0c[1];
            _yaw[0] = Math.atan2(dxP, dzP);
            for (var f:int = 0; f < _nFerry; f++) {
                var idx:int = _nCruise + f;
                _kind[idx] = 1;
                _line[idx] = int(f / 2);
                _s[idx] = (f % 2 == 0) ? 0.18 : 0.68;
                _speed[idx] = 0;
                var ai:int = _line[idx] * 4;
                _px[idx] = d.ferryQ[ai]; _pz[idx] = d.ferryQ[ai + 1];
                _yaw[idx] = Math.atan2(d.ferryQ[ai + 2] - d.ferryQ[ai], d.ferryQ[ai + 3] - d.ferryQ[ai + 1]);
            }
        }

        public function get shipCount():int { return _nShips; }
        public function shipXAt(i:int):Number { return (i >= 0 && i < _nShips) ? _px[i] : 0; }
        public function shipZAt(i:int):Number { return (i >= 0 && i < _nShips) ? _pz[i] : 0; }
        public function get playerShipYaw():Number { return _yaw[0]; }
        public function get playerShipX():Number { return _px[0]; }
        public function get playerShipZ():Number { return _pz[0]; }

        public function sampleRiver(s:Number, latFrac:Number):Array
        {
            var n:int = _d.nRR;
            if (n < 2) return [0, 0, 0, -1, 200];
            if (s < 0) s = 0; else if (s > _rTotal) s = _rTotal;
            var lo:int = 0, hi:int = _rCum.length - 1;
            while (lo + 1 < hi) {
                var mid:int = (lo + hi) >> 1;
                if (_rCum[mid] <= s) lo = mid; else hi = mid;
            }
            var c0:Number = _rCum[lo], c1:Number = _rCum[hi];
            var u:Number = (c1 - c0) > 1e-5 ? (s - c0) / (c1 - c0) : 0;
            var x:Number = _d.rrX[lo] + (_d.rrX[hi] - _d.rrX[lo]) * u;
            var z:Number = _d.rrZ[lo] + (_d.rrZ[hi] - _d.rrZ[lo]) * u;
            var hw:Number = _d.rrHW[lo] + (_d.rrHW[hi] - _d.rrHW[lo]) * u;
            var tx:Number = _d.rrX[hi] - _d.rrX[lo], tz:Number = _d.rrZ[hi] - _d.rrZ[lo];
            var tl:Number = Math.sqrt(tx * tx + tz * tz);
            if (tl > 1e-4) { tx /= tl; tz /= tl; } else { tx = 0; tz = -1; }
            var nx:Number = -tz, nz:Number = tx;
            return [x + nx * hw * latFrac, z + nz * hw * latFrac, tx, tz, hw];
        }

        public function nearestRiverInfo(x:Number, z:Number):Array
        {
            var bestI:int = 0, bestD2:Number = 1e30;
            for (var i:int = 0; i < _d.nRR; i += 3) {
                var dx:Number = _d.rrX[i] - x, dz:Number = _d.rrZ[i] - z;
                var d2:Number = dx * dx + dz * dz;
                if (d2 < bestD2) { bestD2 = d2; bestI = i; }
            }
            var lo:int = Math.max(0, bestI - 3), hi:int = Math.min(_d.nRR - 1, bestI + 3);
            var bestS:Number = _rCum[bestI];
            var bestLat:Number = 1e9, bx:Number = _d.rrX[bestI], bz:Number = _d.rrZ[bestI], hw:Number = _d.rrHW[bestI];
            for (var k:int = lo; k < hi; k++) {
                var ax:Number = _d.rrX[k], az:Number = _d.rrZ[k];
                var vx:Number = _d.rrX[k + 1] - ax, vz:Number = _d.rrZ[k + 1] - az;
                var l2:Number = vx * vx + vz * vz;
                var t:Number = l2 > 1e-4 ? ((x - ax) * vx + (z - az) * vz) / l2 : 0;
                if (t < 0) t = 0; else if (t > 1) t = 1;
                var qx:Number = ax + vx * t, qz:Number = az + vz * t;
                var ddx:Number = x - qx, ddz:Number = z - qz;
                var dd:Number = Math.sqrt(ddx * ddx + ddz * ddz);
                if (dd < bestLat) {
                    bestLat = dd; bx = qx; bz = qz;
                    bestS = _rCum[k] + (_rCum[k + 1] - _rCum[k]) * t;
                    hw = _d.rrHW[k] + (_d.rrHW[k + 1] - _d.rrHW[k]) * t;
                }
            }
            return [bx, bz, bestS, hw, bestLat];
        }

        public function triggerHornOnNearest(camX:Number, camZ:Number):Number
        {
            var best:int = 0, bd:Number = 1e30;
            for (var i:int = 0; i < _nShips; i++) {
                var dx:Number = _px[i] - camX, dz:Number = _pz[i] - camZ;
                var d2:Number = dx * dx + dz * dz;
                if (d2 < bd) { bd = d2; best = i; }
            }
            _hornFlashShip = best;
            _hornFlashT = 3.4;
            return Math.sqrt(bd);
        }

        private static function srgbCh(v:Number):Number
        {
            v /= 255.0;
            return v <= 0.04045 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4);
        }

        public function update(dt:Number, nightFactor:Number, playerBoatActive:Boolean,
                               inputFwd:Number, inputRight:Number):void
        {
            _elapsed += dt;
            if (_hornFlashT > 0) _hornFlashT -= dt;

            var sLo:Number = _rTotal * 0.12, sHi:Number = _rTotal * 0.88;

            // Base cabin interior emissive; horn flash on the target ship is applied per ship via material
            // (keep shared emissiveIntensity responsive to horn flash when player is near any ship)
            var hornGlow:Number = 1.0;
            if (_hornFlashT > 0.0) hornGlow = 1.0 + 0.55 * Math.sin(_elapsed * 14.0) + 0.3;
            _cabinWinMat.emissiveIntensity = (0.03 + 1.10 * nightFactor) * hornGlow;

            var bAll:Array = [_hull, _hullBand, _deck, _cabinWin, _glass, _boxPaint,
                              _poles, _flags, _nameC, _nameF, _glow, _wake];
            for (var m:int = 0; m < bAll.length; m++) (bAll[m] as DynMesh).reset();

            for (var i:int = 0; i < _nShips; i++) {
                var L:Number, W:Number, hullH:Number, speedNow:Number = 0;
                if (_kind[i] == 0) {
                    L = (i == 0) ? 42.0 : 34.0 + (i % 3) * 6.0;
                    W = L * 0.24;
                    hullH = 4.2;
                    if (i == 0 && playerBoatActive) {
                        var targetSp:Number = inputFwd * 14.0;
                        _speed[i] += (targetSp - _speed[i]) * Math.min(1.0, dt * 0.9);
                        var turnRate:Number = 0.62 * (0.35 + 0.65 * Math.min(1.0, Math.abs(_speed[i]) / 5.0));
                        _yaw[i] += inputRight * turnRate * dt;
                        var fx:Number = Math.sin(_yaw[i]), fz:Number = Math.cos(_yaw[i]);
                        var nx:Number = _px[i] + fx * _speed[i] * dt;
                        var nz:Number = _pz[i] + fz * _speed[i] * dt;
                        var info:Array = nearestRiverInfo(nx, nz);
                        var distFromC:Number = Math.sqrt((nx - info[0]) * (nx - info[0]) + (nz - info[1]) * (nz - info[1]));
                        var maxD:Number = Number(info[3]) * 0.74;
                        if (distFromC > maxD && distFromC > 1e-3) {
                            nx = Number(info[0]) + (nx - Number(info[0])) / distFromC * maxD;
                            nz = Number(info[1]) + (nz - Number(info[1])) / distFromC * maxD;
                            _speed[i] *= 0.6;
                        }
                        _px[i] = nx; _pz[i] = nz;
                        _s[i] = Number(info[2]);
                        speedNow = Math.abs(_speed[i]);
                    } else {
                        var endDist:Number = _dir[i] > 0 ? (sHi - _s[i]) : (_s[i] - sLo);
                        var cruiseSp:Number = (4.8 + (i % 4) * 0.6);
                        if (endDist < 140.0) {
                            if (endDist < 45.0) _dir[i] = -_dir[i];
                            cruiseSp *= Math.max(0.28, endDist / 140.0);
                        }
                        _s[i] += _dir[i] * cruiseSp * dt;
                        var p:Array = sampleRiver(_s[i], _dir[i] * 0.28);
                        var targetYaw:Number = Math.atan2(p[2] * _dir[i], p[3] * _dir[i]);
                        _yaw[i] = lerpAngle(_yaw[i], targetYaw, Math.min(1.0, dt * 1.4));
                        _px[i] = p[0]; _pz[i] = p[1];
                        speedNow = cruiseSp;
                    }
                } else {
                    L = 38.0; W = 13.0; hullH = 3.6;
                    var ph:Number = _s[i] + dt / 96.0;
                    if (ph >= 1.0) ph -= 1.0;
                    _s[i] = ph;
                    var u:Number = 0, forwardLeg:Boolean = true;
                    if (ph < 0.40) { u = ph / 0.40; forwardLeg = true; }
                    else if (ph < 0.50) { u = 1.0; forwardLeg = true; }
                    else if (ph < 0.90) { u = 1.0 - (ph - 0.50) / 0.40; forwardLeg = false; }
                    else { u = 0; forwardLeg = false; }
                    var ue:Number = u * u * (3.0 - 2.0 * u) * 0.35 + u * 0.65;
                    var li:int = _line[i] * 4;
                    var ax:Number = _d.ferryQ[li], az:Number = _d.ferryQ[li + 1];
                    var bx:Number = _d.ferryQ[li + 2], bz:Number = _d.ferryQ[li + 3];
                    var ldx:Number = bx - ax, ldz:Number = bz - az;
                    var ll:Number = Math.sqrt(ldx * ldx + ldz * ldz);
                    var lx:Number = ldx / ll, lz:Number = ldz / ll;
                    var laneOff:Number = (i % 2 == 0) ? -8.0 : 8.0;
                    _px[i] = ax + ldx * ue - lz * laneOff;
                    _pz[i] = az + ldz * ue + lx * laneOff;
                    _yaw[i] = Math.atan2(lx, lz);
                    speedNow = (ph < 0.40 || (ph >= 0.50 && ph < 0.90)) ? ll / 38.0 : 0.0;
                }
                _lastLen[i] = L; _lastWid[i] = W;
                drawShip(i, L, W, hullH, speedNow, nightFactor);
            }

            _hull.commit(); _hullBand.commit(); _deck.commit(); _cabinWin.commit();
            _glass.commit(); _boxPaint.commit(); _poles.commit(); _flags.commit();
            _nameC.commit(); _nameF.commit(); _glow.commit(); _wake.commit();
        }

        private function drawShip(i:int, L:Number, W:Number, hullH:Number, speed:Number, nightFactor:Number):void
        {
            var yaw:Number = _yaw[i];
            var px:Number = _px[i], pz:Number = _pz[i];
            var fx:Number = Math.sin(yaw), fz:Number = Math.cos(yaw); // local +Z forward
            var rx:Number = fz, rz:Number = -fx;                       // local +X right
            var bobY:Number = Math.sin(_elapsed * 1.3 + i) * 0.06;
            var roll:Number = Math.sin(_elapsed * 0.9 + i * 1.7) * 0.012;
            var isFerry:Boolean = (_kind[i] == 1);
            var glowK:Number = 0.28 + 0.72 * nightFactor;
            var sK:Number = L / 42.0;

            var hcol:uint = (i == 0) ? 0xf3f6fa : int(CRUISE_PAL[i % CRUISE_PAL.length]);
            var hr:Number = srgbCh((hcol >> 16) & 255);
            var hg:Number = srgbCh((hcol >> 8) & 255);
            var hb:Number = srgbCh(hcol & 255);

            // 1. Plated hull (SHAPE_HULL pointed bow at +Z) + red waterline boot-top band
            var hullBase:Number = -0.6 + bobY;
            _hull.pushE(px, hullBase + hullH * 0.5, pz, W, hullH, L, yaw, 0, roll);
            _hull.pushColor(hr, hg, hb);
            // Waterline red band slightly proud of the hull sides near the base
            _hullBand.pushE(px, hullBase + 0.75, pz, W * 1.018, 1.15, L * 1.006, yaw, 0, roll);
            _hullBand.pushColor(srgbCh(0x9a), srgbCh(0x1e), srgbCh(0x1c));

            // Main fore-and-aft teak deck over hull top (thin slab covering cabin gaps too)
            _deck.pushE(px, hullBase + hullH + 0.02, pz - fz * 0.03, W * 0.92, 0.08, L * 0.80, yaw, 0, roll);

            var deckTop:Number = hullBase + hullH + 0.06;

            if (!isFerry) {
                // --- Cruise ship stepped superstructure (3 cabin tiers + bridge)
                // Lower main cabin tier: 16-window bands wrap side and front faces
                _cabinWin.pushE(px - fx * (L * 0.03), deckTop + 1.42, pz - fz * (L * 0.03),
                               W * 0.86, 2.84, L * 0.68, yaw, 0, roll);
                _cabinWin.pushColor(0.95, 0.95, 0.96);
                _deck.pushE(px - fx * (L * 0.03), deckTop + 2.88, pz - fz * (L * 0.03), W * 0.89, 0.10, L * 0.71, yaw, 0, roll);

                // Upper observation tier
                _cabinWin.pushE(px - fx * (L * 0.05), deckTop + 4.18, pz - fz * (L * 0.05),
                               W * 0.72, 2.44, L * 0.50, yaw, 0, roll);
                _cabinWin.pushColor(1.0, 1.0, 1.0);
                _deck.pushE(px - fx * (L * 0.05), deckTop + 5.44, pz - fz * (L * 0.05), W * 0.77, 0.10, L * 0.55, yaw, 0, roll);

                // Panoramic glass bridge house forward (wrap-around dark reflective glazing)
                _glass.pushE(px + fx * (L * 0.25), deckTop + 3.05, pz + fz * (L * 0.25),
                            W * 0.78, 2.10, L * 0.14, yaw, 0, roll);
                _glass.pushColor(0.30, 0.38, 0.46);
                _boxPaint.pushE(px + fx * (L * 0.25), deckTop + 4.16, pz + fz * (L * 0.25), W * 0.84, 0.22, L * 0.16, yaw, 0, roll);
                _boxPaint.pushColor(0.88, 0.90, 0.93); // bridge roof white visor

                // Open sun-deck railings on roof terrace (port, starboard, aft)
                writeRails(px, pz, deckTop + 2.90, W * 0.88, L * 0.68, yaw, fx, fz, rx, rz);
                writeRails(px, pz, deckTop + 5.46, W * 0.75, L * 0.52, yaw, fx, fz, rx, rz);

                // Funnel (cylindrical, crimson or livery accent with gold band & soot cap)
                var fcol:uint = (i == 0) ? 0x1f6aa5 : 0xc22828;
                var fr:Number = srgbCh((fcol >> 16) & 255), fg:Number = srgbCh((fcol >> 8) & 255), fb:Number = srgbCh(fcol & 255);
                var fX:Number = px - fx * (L * 0.20), fZ:Number = pz - fz * (L * 0.20);
                _poles.pushE(fX, deckTop + 6.25, fZ, W * 0.22, 1.55, W * 0.22, yaw, 0, roll);
                _poles.pushColor(fr, fg, fb);
                _poles.pushE(fX, deckTop + 6.92, fZ, W * 0.226, 0.24, W * 0.226, yaw, 0, roll);
                _poles.pushColor(0.86, 0.66, 0.22); // gold stripe
                _poles.pushE(fX, deckTop + 7.30, fZ, W * 0.224, 0.52, W * 0.224, yaw, 0, roll);
                _poles.pushColor(0.09, 0.09, 0.11); // soot cap

                // Lifebuoys (orange-red rings/blocks along sun-deck rails)
                for (var lb:int = -2; lb <= 2; lb++) {
                    if (lb == 0) continue;
                    var lzOff:Number = lb * L * 0.12;
                    for (var lside:int = -1; lside <= 1; lside += 2) {
                        var lbx:Number = px + fx * lzOff + rx * lside * (W * 0.445);
                        var lbz:Number = pz + fz * lzOff + rz * lside * (W * 0.445);
                        _boxPaint.pushE(lbx, deckTop + 3.28, lbz, 0.12, 0.46, 0.46, yaw, 0, roll);
                        _boxPaint.pushColor(0.95, 0.24, 0.03);
                    }
                }

                // LED golden outline ribbons along roof edges (iconic Huangpu cruise light outline)
                var ledR:Number = 1.6 * glowK + 0.15, ledG:Number = 1.15 * glowK + 0.10, ledB:Number = 0.42 * glowK + 0.05;
                for (var es:int = -1; es <= 1; es += 2) {
                    // Tier-1 roof ribbon
                    _glow.pushE(px - fx * (L * 0.03) + rx * es * (W * 0.445), deckTop + 2.95, pz - fz * (L * 0.03) + rz * es * (W * 0.445),
                                0.09, 0.09, L * 0.69, yaw, 0, roll);
                    _glow.pushColor(ledR, ledG, ledB);
                    // Tier-2 roof ribbon
                    _glow.pushE(px - fx * (L * 0.05) + rx * es * (W * 0.385), deckTop + 5.50, pz - fz * (L * 0.05) + rz * es * (W * 0.385),
                                0.09, 0.09, L * 0.54, yaw, 0, roll);
                    _glow.pushColor(ledR, ledG, ledB);
                }
                // Bridge window fascia light strip
                _glow.pushE(px + fx * (L * 0.322), deckTop + 2.15, pz + fz * (L * 0.322),
                            W * 0.78, 0.08, 0.08, yaw, 0, roll);
                _glow.pushColor(ledR * 0.8, ledG * 0.8, ledB * 0.8);
            } else {
                // --- Ferry superstructure (double-ended cabin with broad window bands + bridge)
                _cabinWin.pushE(px, deckTop + 1.35, pz, W * 0.86, 2.70, L * 0.74, yaw, 0, roll);
                _cabinWin.pushColor(0.95, 0.97, 0.96);
                _deck.pushE(px, deckTop + 2.74, pz, W * 0.90, 0.10, L * 0.77, yaw, 0, roll);
                _glass.pushE(px + fx * (L * 0.27), deckTop + 3.55, pz + fz * (L * 0.27), W * 0.72, 1.60, L * 0.12, yaw, 0, roll);
                _glass.pushColor(0.30, 0.38, 0.45);
                _glass.pushE(px - fx * (L * 0.27), deckTop + 3.55, pz - fz * (L * 0.27), W * 0.72, 1.60, L * 0.12, yaw, 0, roll);
                _glass.pushColor(0.30, 0.38, 0.45);
                _boxPaint.pushE(px, deckTop + 4.42, pz, W * 0.78, 0.14, L * 0.70, yaw, 0, roll);
                _boxPaint.pushColor(0.90, 0.92, 0.95);
                writeRails(px, pz, deckTop + 2.80, W * 0.89, L * 0.75, yaw, fx, fz, rx, rz);
                // Ferry LED ribbon
                var fR:Number = 1.1 * glowK + 0.1, fG:Number = 1.4 * glowK + 0.12, fB:Number = 1.1 * glowK + 0.1;
                for (var fside:int = -1; fside <= 1; fside += 2) {
                    _glow.pushE(px + rx * fside * (W * 0.45), deckTop + 2.80, pz + rz * fside * (W * 0.45), 0.09, 0.09, L * 0.75, yaw, 0, roll);
                    _glow.pushColor(fR, fG, fB);
                }
            }

            // Common: radar mast + rotating scanner bar on bridge roof, flagpole & Chinese flag at stern
            var mastZ:Number = isFerry ? 0.0 : L * 0.25;
            var mastBaseY:Number = isFerry ? (deckTop + 4.5) : (deckTop + 4.25);
            var mx:Number = px + fx * mastZ, mz:Number = pz + fz * mastZ;
            _poles.pushE(mx, mastBaseY + 1.65, mz, 0.22, 3.3, 0.22, yaw, 0, 0);
            _poles.pushColor(0.92, 0.93, 0.95);
            _boxPaint.pushE(mx, mastBaseY + 2.2, mz, 1.8, 0.08, 0.08, yaw, 0, 0);
            _boxPaint.pushColor(0.88, 0.90, 0.93);
            _poles.pushColor(0.88, 0.90, 0.92);
            // Spinning radar scanner bar
            var raYaw:Number = yaw + _elapsed * 2.3 + i;
            _boxPaint.pushE(mx, mastBaseY + 3.05, mz, 1.65, 0.16, 0.16, raYaw, 0, 0);
            _boxPaint.pushColor(0.90, 0.92, 0.95);
            _boxPaint.pushColor(0.92, 0.92, 0.95);

            // Stern flag staff tilted slightly aft + fluttering five-star red flag
            var stX:Number = px - fx * (L * 0.465), stZ:Number = pz - fz * (L * 0.465);
            _poles.pushE(stX - fx * 0.12, hullBase + hullH + 1.3, stZ - fz * 0.12, 0.09, 2.6, 0.09, yaw, -0.16, 0);
            _poles.pushColor(0.88, 0.90, 0.92);
            var flagYaw:Number = yaw + Math.PI + Math.sin(_elapsed * 4.5 + i * 1.3) * 0.16; // stream aft
            // Fly direction vector (dx, dz) along flagYaw forward:
            var fdx:Number = Math.sin(flagYaw), fdz:Number = Math.cos(flagYaw);
            var fxYaw:Number = Math.atan2(-fdz, fdx); // maps local +X along (fdx, fdz)
            var fLen:Number = 1.75, fHt:Number = 1.15;
            var flapPitch:Number = Math.sin(_elapsed * 7.0 + i) * 0.07;
            _flags.pushE(stX + fdx * (fLen * 0.5), hullBase + hullH + 2.35, stZ + fdz * (fLen * 0.5),
                         fLen, fHt, 0.03, fxYaw, flapPitch, 0);

            // Ship name boards: port & starboard bow (flush to tapered hull normal) + stern transom
            var nbW:Number = 2.55 * sK, nbH:Number = 0.64 * sK;
            var zFrac:Number = 0.175;
            var hwFrac:Number = 0.5 * (1.0 - (zFrac - 0.14) / 0.34); // half-width in hull W units at zFrac
            var latOff:Number = hwFrac * W + 0.03;
            for (var ns:int = -1; ns <= 1; ns += 2) {
                var nbx:Number = px + fx * (L * zFrac) + rx * ns * latOff;
                var nbz:Number = pz + fz * (L * zFrac) + rz * ns * latOff;
                var nnx:Number = ns * rx + fx * 0.22, nnz:Number = ns * rz + fz * 0.22;
                if (isFerry) _nameF.pushFace(nbx, hullBase + hullH - 0.62, nbz, nbW, nbH, 0.05, nnx, nnz);
                else _nameC.pushFace(nbx, hullBase + hullH - 0.62, nbz, nbW, nbH, 0.05, nnx, nnz);
            }
            // Stern name board on transom
            if (isFerry) _nameF.pushFace(px - fx * (L * 0.502), hullBase + hullH - 0.75, pz - fz * (L * 0.502), W * 0.52, nbH, 0.05, -fx, -fz);
            else _nameC.pushFace(px - fx * (L * 0.502), hullBase + hullH - 0.75, pz - fz * (L * 0.502), W * 0.52, nbH, 0.05, -fx, -fz);

            // Navigation lights: masthead white, port red (-rx), starboard green (+rx), stern white
            var mLight:Number = 2.4 * glowK + 0.6;
            _glow.pushE(mx, mastBaseY + 3.55, mz, 0.42, 0.42, 0.42, yaw, 0, 0);
            _glow.pushColor(mLight, mLight, mLight * 0.92);
            _glow.pushE(px - rx * (W * 0.44) + fx * (L * 0.40), hullBase + hullH + 1.15, pz - rz * (W * 0.44) + fz * (L * 0.40),
                        0.46, 0.46, 0.46, yaw, 0, 0);
            _glow.pushColor(3.4 * glowK + 0.4, 0.16, 0.12);
            _glow.pushE(px + rx * (W * 0.44) + fx * (L * 0.40), hullBase + hullH + 1.15, pz + rz * (W * 0.44) + fz * (L * 0.40),
                        0.46, 0.46, 0.46, yaw, 0, 0);
            _glow.pushColor(0.15, 3.1 * glowK + 0.4, 0.40);
            _glow.pushE(stX, hullBase + hullH + 2.55, stZ, 0.34, 0.34, 0.34, yaw, 0, 0);
            _glow.pushColor(mLight, mLight, mLight);

            // Foamy Kelvin wake: main quad astern + narrow bright prop-wash strip near stern.
            // SHAPE_PLANE_XZ UV: v=0 is local +Z edge -> put local +Z end against stern.
            var wakeK:Number = Math.min(1.0, speed / 5.5);
            if (wakeK > 0.04) {
                var wl:Number = L * (0.40 + wakeK * 0.72);
                var cx:Number = px - fx * (L * 0.455 + wl * 0.5);
                var cz:Number = pz - fz * (L * 0.455 + wl * 0.5);
                _wake.pushE(cx, 0.11, cz, W * (1.25 + wakeK * 0.75), 1, wl, yaw, 0, 0);
                _wake.pushColor(0.72, 0.78, 0.80);
            }
        }

        // Port/starboard/aft white railings on an open deck rectangle (centre = px,pz offset -fx*(L*0.03) etc.)
        private function writeRails(cx:Number, cz:Number, y:Number, w:Number, l:Number,
                                    yaw:Number, fx:Number, fz:Number, rx:Number, rz:Number):void
        {
            for (var s:int = -1; s <= 1; s += 2) {
                _boxPaint.pushE(cx + rx * s * (w * 0.5), y + 0.48, cz + rz * s * (w * 0.5), 0.06, 0.06, l * 0.94, yaw, 0, 0);
                _boxPaint.pushColor(0.90, 0.92, 0.95);
                _boxPaint.pushE(cx + rx * s * (w * 0.5), y + 0.24, cz + rz * s * (w * 0.5), 0.05, 0.05, l * 0.94, yaw, 0, 0);
                _boxPaint.pushColor(0.88, 0.90, 0.93);
            }
            _boxPaint.pushE(cx - fx * (l * 0.47), y + 0.48, cz - fz * (l * 0.47), w, 0.06, 0.06, yaw, 0, 0);
            _boxPaint.pushColor(0.90, 0.92, 0.95);
        }

        private function lerpAngle(a:Number, b:Number, k:Number):Number
        {
            var d:Number = b - a;
            while (d > Math.PI) d -= 6.283185307;
            while (d < -Math.PI) d += 6.283185307;
            return a + d * k;
        }
    }
}
