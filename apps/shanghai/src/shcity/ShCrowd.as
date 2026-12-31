// ShCrowd.as -- ambient pedestrians along the Bund & Lujiazui riverside promenades,
// East Nanjing Road pedestrian street and Wukang Road sidewalks + shared articulated
// figure rig also used for the mode-1 player avatar.
//
// Walkable segments are discovered once at init from real data:
//   * river promenades: points offset just outside the river half-width (rrHW)
//     along the OSM river centerline tangent/normal, kept only where start, mid
//     and end pass ShPlayer.collidesAt AND treeNear clearance checks;
//   * East Nanjing Road pedestrian street & Wukang Road sidewalk grids, same
//     collision/tree filtering. Pedestrians ping-pong along their verified segment
//     with smooth turn-around yaw so nobody walks through buildings or tree trunks.
//
// Rendering: ONE shared pedCloth material (1 native mirror material) across rigid
// per-bone DynMesh batches (near tier: 16 body parts + backpack/long hair variants;
// far tier: 7 parts). Rain opens coloured umbrella canopies (SHAPE_CONE + shaft).
// All opaque/ground contact meshes use unlit softShadow & skip the mirror pass.

package shcity
{
    import asaot.three.materials.Material;
    import asaot.three.materials.MeshBasicMaterial;
    import asaot.three.materials.MeshStandardMaterial;
    import asaot.three.objects.Group;

    public class ShCrowd
    {
        public var root:Group = new Group();

        private static const MAX_P:int = 2000;
        private static const MAX_SEG:int = 1120;
        private static const NEAR_CAP:int = 280;  // max full-detail pedestrians in slots
        private static const FAR_CAP:int = 820;
        private static const NEAR_DIST:Number = 52.0;
        private static const DRAW_DIST:Number = 470.0;

        // 16 near-tier part DynMesh batches (shared cloth material)
        private var _near:Array = [];
        // 7 far-tier part DynMesh batches
        private var _far:Array = [];
        private var _bUmb:DynMesh;      // umbrella canopies (SHAPE_CONE)
        private var _bUmbShaft:DynMesh; // umbrella shafts (SHAPE_CYL_Y)
        private var _bPedShadow:DynMesh;// soft contact shadows on promenade

        // Segment geometry & pedestrian state
        private var _sx0:Vector.<Number> = new Vector.<Number>();
        private var _sz0:Vector.<Number> = new Vector.<Number>();
        private var _sux:Vector.<Number> = new Vector.<Number>();
        private var _suz:Vector.<Number> = new Vector.<Number>();
        private var _slen:Vector.<Number> = new Vector.<Number>();
        private var _sfx:Vector.<Number> = new Vector.<Number>();
        private var _sfz:Vector.<Number> = new Vector.<Number>();
        private var _baseYaw:Vector.<Number> = new Vector.<Number>(2000, true);
        private var _nSeg:int = 0;

        private var _ax:Vector.<Number>;   // segment start x
        private var _az:Vector.<Number>;   // segment start z
        private var _ux:Vector.<Number>;
        private var _uz:Vector.<Number>;
        private var _t:Vector.<Number>;    // distance along segment from start
        private var _dir:Vector.<Number>;  // +1 / -1
        private var _spd:Vector.<Number>;
        private var _len:Vector.<Number>;
        private var _px:Vector.<Number>;   // current position
        private var _pz:Vector.<Number>;
        private var _yaw:Vector.<Number>;
        private var _phase:Vector.<Number>;
        private var _scale:Vector.<Number>;
        private var _topC:Vector.<Number>; // packed 0xRRGGBB
        private var _pantC:Vector.<Number>;
        private var _skinC:Vector.<Number>;
        private var _hairC:Vector.<Number>;
        private var _bag:Vector.<int>;     // 0 none, 1 backpack
        private var _longHair:Vector.<int>;
        private var _paxSeed:Vector.<Number>;

        private var _rng:int = 718293;
        private var _elapsed:Number = 0;
        private var _activeDrawn:int = 0;

        private static const TOPS:Array = [
            0x2b303a, 0x1e3557, 0xeceae4, 0xb83228, 0xb58d5a, 0x6e737b, 0x4c5b43,
            0xd48c9c, 0x3c5f8a, 0x17191d, 0xf2f4f6, 0x7b2d5b, 0x2f7d6b, 0xc8a23a
        ];
        private static const PANTS:Array = [0x263549, 0x1a1c20, 0x9b8768, 0x525861, 0x36527a, 0x3b332c];
        private static const SKINS:Array = [0xe8be98, 0xdca982, 0xf0ccb0, 0xd4a17c];
        private static const HAIRS:Array = [0x171516, 0x231c19, 0x3a281f, 0x171516, 0x4d3628];
        private static const BAGS:Array = [0x22262e, 0x6b2d26, 0x304c78, 0x5b4b3a, 0x1e1e22];
        private static const UMBS:Array = [0xb8242e, 0x1d3557, 0x1d5c4c, 0xe8e4d8, 0x23262c, 0xd9849b, 0x3b7cc4];

        public function ShCrowd(d:ShData, player:ShPlayer)
        {
            root.name = "shanghai-crowd";

            var clothMat:MeshStandardMaterial = new MeshStandardMaterial();
            clothMat.name = "shdyn-ped-cloth";
            clothMat.color.setHex(0xffffff);
            clothMat.roughness = 0.86;
            clothMat.map = CityTextures.pedCloth();

            // Near batches: 16 articulated parts (torso/pelvis/head/hair/2 upper arms/
            // 2 forearms/2 thighs/2 shins/2 shoes + hair-back/backpack reserved in 16 via torso parts)
            var i:int;
            for (i = 0; i < 17; i++) {
                var nm:DynMesh = new DynMesh(NEAR_CAP + 4, clothMat, "ped-near-" + i, DynMesh.SHAPE_BOX);
                nm.mesh.castShadow = false;
                root.add(nm.mesh);
                _near.push(nm);
            }
            // Far batches: 7 simplified parts (torso, head, hair cap, 2 legs, 2 arms)
            for (i = 0; i < 7; i++) {
                var fm:DynMesh = new DynMesh(FAR_CAP, clothMat, "ped-far-" + i, DynMesh.SHAPE_BOX);
                fm.mesh.castShadow = false;
                root.add(fm.mesh);
                _far.push(fm);
            }

            var umbMat:MeshStandardMaterial = new MeshStandardMaterial();
            umbMat.name = "shdyn-umbrella";
            umbMat.color.setHex(0xffffff);
            umbMat.roughness = 0.36;
            umbMat.side = Material.DoubleSide;
            umbMat.map = CityTextures.pedCloth();
            _bUmb = new DynMesh(900, umbMat, "ped-umbrellas", DynMesh.SHAPE_CONE);
            _bUmb.mesh.castShadow = false;
            root.add(_bUmb.mesh);

            _bUmbShaft = new DynMesh(900, clothMat, "ped-umbrella-shafts", DynMesh.SHAPE_CYL_Y);
            _bUmbShaft.mesh.castShadow = false;
            root.add(_bUmbShaft.mesh);

            var shMat:MeshBasicMaterial = new MeshBasicMaterial();
            shMat.name = "shdyn-ped-shadow";
            shMat.color.setHex(0xffffff);
            shMat.map = CityTextures.softShadow();
            shMat.transparent = true;
            shMat.blending = Material.NormalBlending;
            shMat.depthWrite = false;
            shMat.opacity = 0.72;
            _bPedShadow = new DynMesh(MAX_P + 4, shMat, "ped-shadow-contact", DynMesh.SHAPE_PLANE_XZ);
            _bPedShadow.mesh.castShadow = false;
            _bPedShadow.mesh.renderOrder = 2;
            root.add(_bPedShadow.mesh);

            buildSegments(d, player);

            _ax = new Vector.<Number>(MAX_P, true); _az = new Vector.<Number>(MAX_P, true);
            _ux = new Vector.<Number>(MAX_P, true); _uz = new Vector.<Number>(MAX_P, true);
            _t = new Vector.<Number>(MAX_P, true); _dir = new Vector.<Number>(MAX_P, true);
            _spd = new Vector.<Number>(MAX_P, true); _len = new Vector.<Number>(MAX_P, true);
            _px = new Vector.<Number>(MAX_P, true); _pz = new Vector.<Number>(MAX_P, true);
            _yaw = new Vector.<Number>(MAX_P, true); _phase = new Vector.<Number>(MAX_P, true);
            _scale = new Vector.<Number>(MAX_P, true); _topC = new Vector.<Number>(MAX_P, true);
            _pantC = new Vector.<Number>(MAX_P, true); _skinC = new Vector.<Number>(MAX_P, true);
            _hairC = new Vector.<Number>(MAX_P, true); _bag = new Vector.<int>(MAX_P, true);
            _longHair = new Vector.<int>(MAX_P, true); _paxSeed = new Vector.<Number>(MAX_P, true);

            for (var p:int = 0; p < MAX_P; p++) {
                if (_nSeg == 0) { _spd[p] = 0; continue; }
                var si:int = p % _nSeg;
                _ax[p] = _sx0[si]; _az[p] = _sz0[si];
                _ux[p] = _sux[si]; _uz[p] = _suz[si];
                var ln:Number = _slen[si];
                _len[p] = ln;
                // Spread walkers along segment with deterministic jitter
                _t[p] = (((p * 0.6180339) % 1.0) * 0.8 + 0.1) * ln;
                _dir[p] = ((p + si) % 2 == 0) ? 1.0 : -1.0;
                // ~36% standing sightseers facing the river, rest strolling 0.95..1.5 m/s
                var stand:Boolean = rnd() < 0.36;
                _spd[p] = stand ? 0.0 : (0.95 + rnd() * 0.55);
                _px[p] = _ax[p] + _ux[p] * _t[p];
                _pz[p] = _az[p] + _uz[p] * _t[p];
                if (stand) {
                    var fxS:Number = _sfx[si], fzS:Number = _sfz[si];
                    if (Math.abs(fxS) > 100) { fxS = _ux[p]; fzS = _uz[p]; }
                    _baseYaw[p] = Math.atan2(fxS, fzS) + (rnd() - 0.5) * 0.55;
                    _yaw[p] = _baseYaw[p];
                } else {
                    _yaw[p] = Math.atan2(_ux[p] * _dir[p], _uz[p] * _dir[p]);
                    _baseYaw[p] = _yaw[p];
                }
                _phase[p] = rnd() * 6.28318;
                _scale[p] = 0.92 + rnd() * 0.16;
                _topC[p] = int(TOPS[int(rnd() * TOPS.length)]);
                _pantC[p] = int(PANTS[int(rnd() * PANTS.length)]);
                _skinC[p] = int(SKINS[int(rnd() * SKINS.length)]);
                _hairC[p] = int(HAIRS[int(rnd() * HAIRS.length)]);
                _bag[p] = (rnd() < 0.26) ? 1 : 0;
                _longHair[p] = (rnd() < 0.36) ? 1 : 0;
                _paxSeed[p] = rnd();
            }
        }

        public function get activeDrawn():int { return _activeDrawn; }

        private function rnd():Number
        {
            _rng = ((_rng * 1664525) + 1013904223) & 0x7fffffff;
            return (_rng & 0xfffffff) / 268435456.0;
        }

        private function trySeg(px:Number, pz:Number, ux:Number, uz:Number, len:Number, player:ShPlayer,
                                minSpace:Number = 7.0, faceX:Number = 999, faceZ:Number = 0):void
        {
            if (_nSeg >= MAX_SEG) return;
            var ul:Number = Math.sqrt(ux * ux + uz * uz);
            if (ul < 1e-5) return;
            ux /= ul; uz /= ul;
            var x0:Number = px - ux * len * 0.5, z0:Number = pz - uz * len * 0.5;
            for (var s:int = 0; s <= 4; s++) {
                var u:Number = s / 4.0;
                var cx:Number = x0 + ux * len * u, cz:Number = z0 + uz * len * u;
                if (player.collidesAt(cx, cz, 0.58) || player.treeNear(cx, cz, 0.85)) return;
            }
            // Avoid piling multiple segments on the exact same spot (min spacing 9 m)
            for (var k:int = 0; k < _nSeg; k++) {
                var mx1:Number = _sx0[k] + _sux[k] * _slen[k] * 0.5, mz1:Number = _sz0[k] + _suz[k] * _slen[k] * 0.5;
                var mx2:Number = x0 + ux * len * 0.5, mz2:Number = z0 + uz * len * 0.5;
                var dx:Number = mx1 - mx2, dz:Number = mz1 - mz2;
                if (dx * dx + dz * dz < minSpace * minSpace) return;
            }
            _sx0.push(x0); _sz0.push(z0);
            _sux.push(ux); _suz.push(uz);
            _slen.push(len);
            _sfx.push(faceX); _sfz.push(faceZ);
            _nSeg++;
        }

        private function buildSegments(d:ShData, player:ShPlayer):void
        {
            // District-budgeted segments so Nanjing Rd & Wukang Rd always get their share.
            var capCore:int = 380, capOuter:int = 280, capNanjing:int = 180, capWukang:int = 140;

            var corePool:Array = [];
            var i:int, side:int, li:int;
            for (i = 0; i < d.nRR - 1; i++) {
                var z0:Number = d.rrZ[i];
                if (z0 < -650 || z0 > 420) continue;
                var x0:Number = d.rrX[i];
                if (x0 < -1800 || x0 > 1800) continue;
                var tx:Number = d.rrX[i + 1] - d.rrX[i], tz:Number = d.rrZ[i + 1] - d.rrZ[i];
                var tl:Number = Math.sqrt(tx * tx + tz * tz);
                if (tl < 1) continue;
                tx /= tl; tz /= tl;
                var nx:Number = -tz, nz:Number = tx;
                for (li = 0; li < 3; li++) {
                    var lat:Number = d.rrHW[i] * (1.04 + li * 0.032);
                    for (side = -1; side <= 1; side += 2) {
                        corePool.push([x0 + nx * side * lat, z0 + nz * side * lat, tx, tz, -nx * side, -nz * side]);
                    }
                }
            }
            fillQuota(corePool, capCore, 28.0, 6.2, player);

            var outerPool:Array = [];
            for (i = 0; i < d.nRR - 1; i++) {
                var zo:Number = d.rrZ[i];
                if ((zo >= -650 && zo <= 420) || zo < -1900 || zo > 2100) continue;
                var xo:Number = d.rrX[i];
                if (xo < -1800 || xo > 1800) continue;
                var otx:Number = d.rrX[i + 1] - d.rrX[i], otz:Number = d.rrZ[i + 1] - d.rrZ[i];
                var otl:Number = Math.sqrt(otx * otx + otz * otz);
                if (otl < 1) continue;
                otx /= otl; otz /= otl;
                var onx:Number = -otz, onz:Number = otx;
                for (side = -1; side <= 1; side += 2) {
                    var olat:Number = d.rrHW[i] * 1.06;
                    outerPool.push([xo + onx * side * olat, zo + onz * side * olat, otx, otz, -onx * side, -onz * side]);
                }
            }
            fillQuota(outerPool, capOuter, 30.0, 13.0, player);

            var njPool:Array = [];
            for (var gx:Number = -1080; gx <= -560; gx += 7) {
                for (var gz:Number = -430; gz <= -360; gz += 6.5) {
                    njPool.push([gx, gz, 1, 0, 0, 1]);
                    njPool.push([gx, gz, 1, 0.1, 0, -1]);
                }
            }
            fillQuota(njPool, capNanjing, 22.0, 4.5, player);

            var wkPool:Array = [];
            for (var wx:Number = -5490; wx <= -5260; wx += 7) {
                for (var wz:Number = 3450; wz <= 3630; wz += 7) {
                    wkPool.push([wx, wz, 0, 1, 1, 0]);
                    wkPool.push([wx, wz, 1, 0.32, 0, 1]);
                }
            }
            fillQuota(wkPool, capWukang, 20.0, 4.5, player);
        }

        private function fillQuota(pool:Array, quota:int, len:Number, minSpace:Number, player:ShPlayer):void
        {
            if (pool.length === 0 || quota <= 0) return;
            // Deterministic stride subsampling so accepted segments cover the whole district evenly
            var target:int = Math.min(quota, pool.length);
            var got:int = 0, step:Number = pool.length / Math.max(1, target);
            for (var t:Number = 0.0; t < pool.length && got < quota && _nSeg < MAX_SEG; t += step) {
                var idx:int = Math.floor(t) % pool.length;
                var c:Array = pool[idx] as Array;
                var n0:int = _nSeg;
                trySeg(c[0], c[1], c[2], c[3], len, player, minSpace, c[4], c[5]);
                if (_nSeg > n0) got++;
            }
        }

        public function update(dt:Number, nightFactor:Number, rain:Number, camX:Number, camZ:Number,
                               avatarOn:Boolean, ax:Number, ay:Number, az:Number,
                               ayaw:Number, aPhase:Number, aSpeed:Number):void
        {
            _elapsed += dt;
            var nearB:Array = _near;
            for (var m:int = 0; m < nearB.length; m++) (nearB[m] as DynMesh).reset();
            for (var f:int = 0; f < _far.length; f++) (_far[f] as DynMesh).reset();
            _bUmb.reset(); _bUmbShaft.reset(); _bPedShadow.reset();

            // Player mode-1 avatar always drawn in full near detail first
            if (avatarOn) {
                writeNearFigure(ax, ay, az, ayaw, aPhase, aSpeed > 0.1, rain,
                                0xb83228, 0x1f2b3d, 0xe8be98, 0x231c19, 1, 0);
            }

            var nNear:int = avatarOn ? 1 : 0;
            var nFar:int = 0;
            var drawD2:Number = DRAW_DIST * DRAW_DIST;
            var nearD2:Number = NEAR_DIST * NEAR_DIST;
            var umbOn:Boolean = rain > 0.18;

            for (var i:int = 0; i < MAX_P; i++) {
                var spd:Number = _spd[i];
                var ph:Number;
                if (spd > 0.01) {
                    var t:Number = _t[i] + _dir[i] * spd * dt;
                    var ln:Number = _len[i];
                    if (t >= ln) { t = ln - (t - ln); _dir[i] = -1.0; }
                    else if (t <= 0) { t = -t; _dir[i] = 1.0; }
                    if (t > ln) t = ln; else if (t < 0) t = 0;
                    _t[i] = t;
                    _px[i] = _ax[i] + _ux[i] * t;
                    _pz[i] = _az[i] + _uz[i] * t;
                    var targetYaw:Number = Math.atan2(_ux[i] * _dir[i], _uz[i] * _dir[i]);
                    _yaw[i] = lerpAngle(_yaw[i], targetYaw, Math.min(1.0, dt * 5.0));
                    _phase[i] += dt * spd * 5.6;
                    ph = _phase[i];
                } else {
                    // Standing sightseer: subtle idle sway, mostly facing river/skyline
                    ph = _phase[i] + _elapsed * 0.7;
                }

                var px:Number = _px[i], pz:Number = _pz[i];
                var dx:Number = px - camX, dz:Number = pz - camZ;
                var d2:Number = dx * dx + dz * dz;
                if (d2 > drawD2) continue;

                // Ground soft contact shadow (every drawn pedestrian)
                _bPedShadow.pushE(px, 0.05, pz, 1.15, 1, 1.15, _yaw[i], 0, 0);

                if (d2 < nearD2 && nNear < NEAR_CAP) {
                    writeNearFigure(px, 0.0, pz, _yaw[i], ph, spd > 0.01, rain,
                                    _topC[i], _pantC[i], _skinC[i], _hairC[i], _bag[i], _longHair[i]);
                    nNear++;
                    if (umbOn && _paxSeed[i] < 0.72) writeUmbrella(px, pz, _yaw[i], _scale[i], i);
                } else if (nFar < FAR_CAP) {
                    writeFarFigure(px, pz, _yaw[i], ph, spd > 0.01, _topC[i], _pantC[i], _skinC[i], _hairC[i]);
                    if (umbOn && _paxSeed[i] < 0.72) writeUmbrella(px, pz, _yaw[i], _scale[i], i);
                    nFar++;
                }
            }
            _activeDrawn = nNear + nFar;

            for (var c1:int = 0; c1 < _near.length; c1++) (_near[c1] as DynMesh).commit();
            for (var c2:int = 0; c2 < _far.length; c2++) (_far[c2] as DynMesh).commit();
            _bUmb.commit(); _bUmbShaft.commit(); _bPedShadow.commit();
        }

        private function writeUmbrella(px:Number, pz:Number, yaw:Number, sc:Number, seedIdx:int):void
        {
            var fx:Number = Math.sin(yaw), fz:Number = Math.cos(yaw);
            var rx:Number = Math.cos(yaw), rz:Number = -Math.sin(yaw);
            // Held slightly to right and forward, tilted a touch into wind
            var ux:Number = px + rx * 0.18 + fx * 0.12, uz:Number = pz + rz * 0.18 + fz * 0.12;
            var tilt:Number = 0.12 + Math.sin(_elapsed * 1.4 + seedIdx) * 0.03;
            _bUmb.pushE(ux, 2.08 * sc, uz, 1.28, 0.34, 1.28, yaw, tilt, 0);
            var col:uint = int(UMBS[seedIdx % UMBS.length]);
            _bUmb.pushColor(srgbC((col >> 16) & 255), srgbC((col >> 8) & 255), srgbC(col & 255));
            _bUmbShaft.pushE(ux, 1.70 * sc, uz, 0.028, 0.78, 0.028, yaw, tilt, 0);
            _bUmbShaft.pushColor(0.12, 0.12, 0.13);
        }

        // 16-part articulated pedestrian in bind model (facing +Z, hip height ~0.90, head ~1.60).
        private function writeNearFigure(x:Number, y:Number, z:Number, yaw:Number, phase:Number,
                                         moving:Boolean, rain:Number,
                                         topHex:Number, pantHex:Number, skinHex:Number, hairHex:Number,
                                         bagKind:int, longHair:int):void
        {
            var fx:Number = Math.sin(yaw), fz:Number = Math.cos(yaw);
            var rx:Number = Math.cos(yaw), rz:Number = -Math.sin(yaw);
            var swing:Number = moving ? Math.sin(phase) * 0.46 : Math.sin(phase) * 0.018;
            var bob:Number = moving ? Math.abs(Math.sin(phase)) * 0.035 : 0.0;

            var tr:Number = srgbC((int(topHex) >> 16) & 255), tg:Number = srgbC((int(topHex) >> 8) & 255), tb:Number = srgbC(int(topHex) & 255);
            var pr:Number = srgbC((int(pantHex) >> 16) & 255), pg:Number = srgbC((int(pantHex) >> 8) & 255), pb:Number = srgbC(int(pantHex) & 255);
            var sr:Number = srgbC((int(skinHex) >> 16) & 255), sg:Number = srgbC((int(skinHex) >> 8) & 255), sb:Number = srgbC(int(skinHex) & 255);
            var hr:Number = srgbC((int(hairHex) >> 16) & 255), hg:Number = srgbC((int(hairHex) >> 8) & 255), hb:Number = srgbC(int(hairHex) & 255);

            // Slot 0: pelvis (trousers)
            partLocal(_near[0] as DynMesh, x, y, z, fx, fz, rx, rz, 0, 0.91 + bob, 0, 0.31, 0.20, 0.21, yaw, 0, pr, pg, pb);
            // Slot 1: torso (top)
            partLocal(_near[1] as DynMesh, x, y, z, fx, fz, rx, rz, 0, 1.21 + bob, 0, 0.37, 0.43, 0.23, yaw, 0, tr, tg, tb);
            // Slot 2: head (skin)
            partLocal(_near[2] as DynMesh, x, y, z, fx, fz, rx, rz, 0, 1.60 + bob, 0.01, 0.165, 0.22, 0.19, yaw, 0, sr, sg, sb);
            // Slot 3: hair crown
            partLocal(_near[3] as DynMesh, x, y, z, fx, fz, rx, rz, 0, 1.69 + bob, -0.01, 0.18, 0.10, 0.20, yaw, 0, hr, hg, hb);
            // Slot 4: backpack OR collar (always write 1 box so batch index contract stays fixed)
            if (bagKind == 1) {
                partLocal(_near[4] as DynMesh, x, y, z, fx, fz, rx, rz, 0, 1.23 + bob, -0.18, 0.28, 0.35, 0.15, yaw, 0, 0.08, 0.10, 0.14);
            } else {
                // Jacket collar / hood bunched behind neck
                partLocal(_near[4] as DynMesh, x, y, z, fx, fz, rx, rz, 0, 1.43 + bob, -0.07, 0.25, 0.09, 0.12, yaw, 0, tr * 0.8, tg * 0.8, tb * 0.8);
            }
            // Slots 5 & 6: hair back (long hair) or shoes? Keep slot 5 = left upper arm, 6 = right upper arm,
            // 7 = left forearm, 8 = right forearm, 9 = left hand, 10 = right hand? We have 17 batches (0..16):
            // 0 pelvis, 1 torso, 2 head, 3 hair, 4 pack/collar, 5 L-upper-arm, 6 R-upper-arm,
            // 7 L-forearm, 8 R-forearm, 9 L-thigh, 10 R-thigh, 11 L-shin, 12 R-shin,
            // 13 L-shoe, 14 R-shoe, 15 hair-back/hood, 16 bag strap / crossbody accent.
            writeArm(_near[5] as DynMesh, _near[7] as DynMesh, x, y, z, fx, fz, rx, rz, -0.215, bob, -swing * 0.78, yaw, tr, tg, tb, sr, sg, sb);
            writeArm(_near[6] as DynMesh, _near[8] as DynMesh, x, y, z, fx, fz, rx, rz, 0.215, bob, swing * 0.78, yaw, tr, tg, tb, sr, sg, sb);
            writeLeg(_near[9] as DynMesh, _near[11] as DynMesh, _near[13] as DynMesh, x, y, z, fx, fz, rx, rz, -0.088, bob, swing, yaw, pr, pg, pb);
            writeLeg(_near[10] as DynMesh, _near[12] as DynMesh, _near[14] as DynMesh, x, y, z, fx, fz, rx, rz, 0.088, bob, -swing, yaw, pr, pg, pb);

            if (longHair == 1) {
                partLocal(_near[15] as DynMesh, x, y, z, fx, fz, rx, rz, 0, 1.53 + bob, -0.095, 0.16, 0.24, 0.07, yaw, 0, hr, hg, hb);
            } else {
                partLocal(_near[15] as DynMesh, x, y, z, fx, fz, rx, rz, 0, 1.62 + bob, -0.085, 0.17, 0.12, 0.05, yaw, 0, hr, hg, hb);
            }
            // Neck / small lapel accent
            partLocal(_near[16] as DynMesh, x, y, z, fx, fz, rx, rz, 0, 1.46 + bob, 0.02, 0.11, 0.09, 0.11, yaw, 0, sr * 0.95, sg * 0.95, sb * 0.95);
        }

        private function writeArm(upperB:DynMesh, foreB:DynMesh, x:Number, y:Number, z:Number,
                                  fx:Number, fz:Number, rx:Number, rz:Number, sxOff:Number, bob:Number,
                                  swing:Number, yaw:Number, tr:Number, tg:Number, tb:Number,
                                  sr:Number, sg:Number, sb:Number):void
        {
            var shY:Number = 1.37 + bob;
            var elY:Number = shY - 0.28 * Math.cos(swing), elZ:Number = 0.28 * Math.sin(swing);
            // Upper arm along shoulder->elbow
            partLocal(upperB, x, y, z, fx, fz, rx, rz, sxOff, (shY + elY) * 0.5, elZ * 0.5, 0.095, 0.29, 0.10, yaw, -swing, tr, tg, tb);
            // Forearm bends forward slightly at elbow (elbowBend = 0.38 rad forward)
            var fa:Number = swing + 0.32;
            var wrY:Number = elY - 0.25 * Math.cos(fa), wrZ:Number = elZ + 0.25 * Math.sin(fa);
            partLocal(foreB, x, y, z, fx, fz, rx, rz, sxOff, (elY + wrY) * 0.5, (elZ + wrZ) * 0.5, 0.08, 0.26, 0.085, yaw, -fa, tr * 0.92, tg * 0.92, tb * 0.92);
        }

        private function writeLeg(thighB:DynMesh, shinB:DynMesh, shoeB:DynMesh,
                                  x:Number, y:Number, z:Number,
                                  fx:Number, fz:Number, rx:Number, rz:Number, lx:Number, bob:Number,
                                  legAng:Number, yaw:Number, pr:Number, pg:Number, pb:Number):void
        {
            var hipY:Number = 0.88 + bob;
            var kneeY:Number = hipY - 0.41 * Math.cos(legAng), kneeZ:Number = 0.41 * Math.sin(legAng);
            partLocal(thighB, x, y, z, fx, fz, rx, rz, lx, (hipY + kneeY) * 0.5, kneeZ * 0.5, 0.145, 0.42, 0.15, yaw, -legAng, pr, pg, pb);
            // Shin with slight natural knee flex when leg swings back
            var shAng:Number = legAng - Math.max(0.0, -Math.sin(legAng)) * 0.25;
            var ankY:Number = kneeY - 0.40 * Math.cos(shAng), ankZ:Number = kneeZ + 0.40 * Math.sin(shAng);
            partLocal(shinB, x, y, z, fx, fz, rx, rz, lx, (kneeY + ankY) * 0.5, (kneeZ + ankZ) * 0.5, 0.115, 0.41, 0.125, yaw, -shAng, pr * 0.94, pg * 0.94, pb * 0.94);
            // Shoe (dark, slightly forward from ankle)
            partLocal(shoeB, x, y, z, fx, fz, rx, rz, lx, Math.max(0.05, ankY - 0.04), ankZ + 0.035, 0.105, 0.09, 0.25, yaw, 0, 0.04, 0.04, 0.045);
        }

        private function writeFarFigure(x:Number, z:Number, yaw:Number, phase:Number, moving:Boolean,
                                        topHex:Number, pantHex:Number, skinHex:Number, hairHex:Number):void
        {
            var fx:Number = Math.sin(yaw), fz:Number = Math.cos(yaw);
            var rx:Number = Math.cos(yaw), rz:Number = -Math.sin(yaw);
            var swing:Number = moving ? Math.sin(phase) * 0.34 : 0.0;
            var tr:Number = srgbC((int(topHex) >> 16) & 255), tg:Number = srgbC((int(topHex) >> 8) & 255), tb:Number = srgbC(int(topHex) & 255);
            var pr:Number = srgbC((int(pantHex) >> 16) & 255), pg:Number = srgbC((int(pantHex) >> 8) & 255), pb:Number = srgbC(int(pantHex) & 255);
            var sr:Number = srgbC((int(skinHex) >> 16) & 255), sg:Number = srgbC((int(skinHex) >> 8) & 255), sb:Number = srgbC(int(skinHex) & 255);
            var hr:Number = srgbC((int(hairHex) >> 16) & 255), hg:Number = srgbC((int(hairHex) >> 8) & 255), hb:Number = srgbC(int(hairHex) & 255);

            partLocal(_far[0] as DynMesh, x, 0, z, fx, fz, rx, rz, 0, 1.18, 0, 0.36, 0.62, 0.22, yaw, 0, tr, tg, tb);
            partLocal(_far[1] as DynMesh, x, 0, z, fx, fz, rx, rz, 0, 1.60, 0, 0.17, 0.22, 0.19, yaw, 0, sr, sg, sb);
            partLocal(_far[2] as DynMesh, x, 0, z, fx, fz, rx, rz, 0, 1.69, -0.01, 0.18, 0.10, 0.20, yaw, 0, hr, hg, hb);
            partLocal(_far[3] as DynMesh, x, 0, z, fx, fz, rx, rz, -0.088, 0.45, swing * 0.35, 0.13, 0.84, 0.14, yaw, -swing, pr, pg, pb);
            partLocal(_far[4] as DynMesh, x, 0, z, fx, fz, rx, rz, 0.088, 0.45, -swing * 0.35, 0.13, 0.84, 0.14, yaw, swing, pr, pg, pb);
            partLocal(_far[5] as DynMesh, x, 0, z, fx, fz, rx, rz, -0.22, 1.18, -swing * 0.3, 0.10, 0.54, 0.11, yaw, swing * 0.8, tr * 0.9, tg * 0.9, tb * 0.9);
            partLocal(_far[6] as DynMesh, x, 0, z, fx, fz, rx, rz, 0.22, 1.18, swing * 0.3, 0.10, 0.54, 0.11, yaw, -swing * 0.8, tr * 0.9, tg * 0.9, tb * 0.9);
        }

        private static function partLocal(b:DynMesh, x:Number, y:Number, z:Number,
                                          fx:Number, fz:Number, rx:Number, rz:Number,
                                          lx:Number, ly:Number, lz:Number,
                                          sx:Number, sy:Number, sz:Number,
                                          yaw:Number, pitch:Number,
                                          r:Number, g:Number, bl:Number):void
        {
            var wx:Number = x + rx * lx + fx * lz;
            var wz:Number = z + rz * lx + fz * lz;
            b.pushE(wx, y + ly, wz, sx, sy, sz, yaw, pitch, 0);
            b.pushColor(r, g, bl);
        }

        private static function srgbC(v:Number):Number
        {
            v /= 255.0;
            return v <= 0.04045 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4);
        }

        private static function lerpAngle(a:Number, b:Number, k:Number):Number
        {
            var d:Number = b - a;
            while (d > Math.PI) d -= 6.283185307;
            while (d < -Math.PI) d += 6.283185307;
            return a + d * k;
        }
    }
}
