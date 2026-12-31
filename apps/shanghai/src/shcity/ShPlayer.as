// ShPlayer.as -- five player modes (1 pedestrian, 2 car, 3 bike, 4 helicopter, 5 boat).
//
// Mode 5 drives ShBoats' cruise ship 0 ( handled by Shanghai passing input into ShBoats );
// here we handle the avatar & chase camera for modes 1..4 and chase camera for mode 5.
// Ground modes collide against real OSM building polygons through a dense 30 m grid bucket
// (O(1) lookup, zero per-frame allocation, no GC pressure). Point-in-polygon exact shape
// check so narrow alleys and curved footprints stay faithful.

package shcity
{
    import asaot.three.materials.Material;
    import asaot.three.materials.MeshBasicMaterial;
    import asaot.three.materials.MeshStandardMaterial;
    import asaot.three.objects.Group;

    public class ShPlayer
    {
        public var root:Group = new Group();

        // Mode bounds
        public var mode:int = 0;
        public var x:Number = -375, y:Number = 0.14, z:Number = -80;
        public var yaw:Number = Math.PI * 0.5;
        public var speed:Number = 0;

        private var _d:ShData;
        private var _boats:ShBoats;

        // Dense spatial grid of building ids over the two high-detail cores
        private static const GX0:int = -6400, GZ0:int = -1800;
        private static const CELL:Number = 30.0;
        private static const GW:int = 320;  // covers x from -6400 to +3200
        private static const GH:int = 215;  // covers z from -1800 to +4650
        private var _head:Vector.<int>;
        private var _next:Vector.<int> = new Vector.<int>();
        private var _bld:Vector.<int> = new Vector.<int>();
        private var _gridReady:Boolean = false;
        private var _tHead:Vector.<int>;
        private var _tNext:Vector.<int> = new Vector.<int>();

        private var _bBody:DynMesh;       // painted boxes (carPaint)
        private var _bTaperP:DynMesh;     // painted taper (carPaint)
        private var _bGlass:DynMesh;      // taper glasshouse (carGlass)
        private var _bGlassB:DynMesh;     // box glass (carGlass)
        private var _bDark:DynMesh;       // charcoal trim / frame tubes / skids
        private var _bTire:DynMesh;       // SHAPE_CYL_X tyres (tireTread)
        private var _bHub:DynMesh;        // SHAPE_CYL_X alloy hubs (hubAlloy)
        private var _bCyl:DynMesh;        // SHAPE_CYL_Y masts / hubs / exhaust
        private var _bCloth:DynMesh;      // rider clothes / limbs (pedCloth)
        private var _bBikeWh:DynMesh;     // alpha-tested spoked bicycle wheels (SHAPE_QUAD)
        private var _bDecal:DynMesh;      // heliLiverySh livery band panels
        private var _bFascia:DynMesh;     // front grille fascia panel
        private var _bPlateG:DynMesh;     // NEV green 沪 plate
        private var _bTaxiDoor:DynMesh;   // taxi door badge
        private var _bTaxiSign:DynMesh;   // unlit TAXI roof sign
        private var _bBlur:DynMesh;       // rotorBlur translucent disc
        private var _glow:DynMesh = null;
        private var _rotorAngle:Number = 0;
        private var _walkPhase:Number = 0;
        private var _wheelRoll:Number = 0;
        private var _crank:Number = 0;
        private var _brakeK:Number = 0;
        private var _heliPitch:Number = 0;
        private var _camYawOff:Number = 0;
        private var _camPitchOff:Number = 0;
        private var _camDistScale:Number = 1.0;
        private var _camX:Number = -382, _camY:Number = 3.5, _camZ:Number = -80;
        private var _camInit:Boolean = false;

        public function ShPlayer(d:ShData, boats:ShBoats)
        {
            _d = d;
            _boats = boats;
            root.name = "shanghai-player-rig";

            var paintMat:MeshStandardMaterial = new MeshStandardMaterial();
            paintMat.name = "shdyn-paint-player";
            paintMat.color.setHex(0xffffff);
            paintMat.roughness = 0.28;
            paintMat.metalness = 0.06;
            paintMat.map = CityTextures.carPaint();

            var glassMat:MeshStandardMaterial = new MeshStandardMaterial();
            glassMat.name = "shdyn-pglass";
            glassMat.color.setHex(0xffffff);
            glassMat.roughness = 0.14;
            glassMat.map = CityTextures.carGlass();

            var darkMat:MeshStandardMaterial = new MeshStandardMaterial();
            darkMat.name = "shdyn-pdark";
            darkMat.color.setHex(0x262a30);
            darkMat.roughness = 0.72;

            var tireMat:MeshStandardMaterial = new MeshStandardMaterial();
            tireMat.name = "shdyn-ptyre";
            tireMat.color.setHex(0x36393e);
            tireMat.roughness = 0.88;
            tireMat.map = CityTextures.tireTread();

            var hubMat:MeshStandardMaterial = new MeshStandardMaterial();
            hubMat.name = "shdyn-phub";
            hubMat.color.setHex(0xffffff);
            hubMat.roughness = 0.32;
            hubMat.alphaTest = 0.5;
            hubMat.map = CityTextures.hubAlloyDisc();

            var clothMat:MeshStandardMaterial = new MeshStandardMaterial();
            clothMat.name = "shdyn-pcloth";
            clothMat.color.setHex(0xffffff);
            clothMat.roughness = 0.85;
            clothMat.map = CityTextures.pedCloth();

            var bikeWhMat:MeshStandardMaterial = new MeshStandardMaterial();
            bikeWhMat.name = "shdyn-bikewheel";
            bikeWhMat.color.setHex(0xffffff);
            bikeWhMat.roughness = 0.65;
            bikeWhMat.alphaTest = 0.5;
            bikeWhMat.side = Material.DoubleSide;
            bikeWhMat.map = CityTextures.bikeWheel();

            var decalMat:MeshStandardMaterial = new MeshStandardMaterial();
            decalMat.name = "shdyn-pdecal";
            decalMat.color.setHex(0xffffff);
            decalMat.roughness = 0.32;
            decalMat.map = CityTextures.heliLiverySh();

            var plateGMat:MeshStandardMaterial = new MeshStandardMaterial();
            plateGMat.name = "shdyn-pplate";
            plateGMat.color.setHex(0xffffff);
            plateGMat.roughness = 0.38;
            plateGMat.map = CityTextures.shPlateGreen();

            var tDoorMat:MeshStandardMaterial = new MeshStandardMaterial();
            tDoorMat.name = "shdyn-ptdoor";
            tDoorMat.color.setHex(0xffffff);
            tDoorMat.roughness = 0.35;
            tDoorMat.map = CityTextures.shTaxiDoor();

            var tSignMat:MeshBasicMaterial = new MeshBasicMaterial();
            tSignMat.name = "shdyn-ptsign";
            tSignMat.color.setHex(0xffffff);
            tSignMat.map = CityTextures.shTaxiSign();
            tSignMat.fog = true;

            var blurMat:MeshBasicMaterial = new MeshBasicMaterial();
            blurMat.name = "shdyn-pblur";
            blurMat.color.setHex(0xffffff);
            blurMat.map = CityTextures.rotorBlur();
            blurMat.transparent = true;
            blurMat.blending = Material.NormalBlending;
            blurMat.depthWrite = false;
            blurMat.fog = false;

            var gm:MeshBasicMaterial = new MeshBasicMaterial();
            gm.name = "shdyn-plights";
            gm.color.setHex(0xffffff);
            gm.fog = false;

            _bBody = new DynMesh(64, paintMat, "p-body", DynMesh.SHAPE_BOX);
            _bTaperP = new DynMesh(24, paintMat, "p-taper-p", DynMesh.SHAPE_TAPER);
            _bGlass = new DynMesh(8, glassMat, "p-glass", DynMesh.SHAPE_TAPER);
            _bGlassB = new DynMesh(12, glassMat, "p-glass-b", DynMesh.SHAPE_BOX);
            _bDark = new DynMesh(96, darkMat, "p-dark", DynMesh.SHAPE_BOX);
            _bTire = new DynMesh(8, tireMat, "p-tyre", DynMesh.SHAPE_CYL_X);
            _bHub = new DynMesh(8, hubMat, "p-hub", DynMesh.SHAPE_QUAD);
            _bCyl = new DynMesh(16, paintMat, "p-cyl", DynMesh.SHAPE_CYL_Y);
            _bCloth = new DynMesh(24, clothMat, "p-cloth", DynMesh.SHAPE_BOX);
            _bBikeWh = new DynMesh(4, bikeWhMat, "p-bike-wheels", DynMesh.SHAPE_QUAD);
            _bDecal = new DynMesh(8, decalMat, "p-decal", DynMesh.SHAPE_QUAD);
            var fasciaMat:MeshStandardMaterial = new MeshStandardMaterial();
            fasciaMat.name = "shdyn-pfascia";
            fasciaMat.color.setHex(0xffffff);
            fasciaMat.roughness = 0.36;
            fasciaMat.map = CityTextures.carFasciaFront();
            _bFascia = new DynMesh(4, fasciaMat, "p-fascia", DynMesh.SHAPE_QUAD);
            _bPlateG = new DynMesh(4, plateGMat, "p-plate", DynMesh.SHAPE_QUAD);
            _bTaxiDoor = new DynMesh(4, tDoorMat, "p-tdoor", DynMesh.SHAPE_QUAD);
            _bTaxiSign = new DynMesh(4, tSignMat, "p-tsign", DynMesh.SHAPE_QUAD);
            _bBlur = new DynMesh(4, blurMat, "p-blur", DynMesh.SHAPE_QUAD);
            _glow = new DynMesh(20, gm, "p-lights", DynMesh.SHAPE_BOX);

            var allB:Array = [_bBody, _bTaperP, _bGlass, _bGlassB, _bDark, _bTire, _bHub,
                              _bCyl, _bCloth, _bBikeWh, _bDecal, _bFascia, _bPlateG, _bTaxiDoor, _bTaxiSign, _bBlur, _glow];
            for (var bi:int = 0; bi < allB.length; bi++) {
                var dm:DynMesh = allB[bi] as DynMesh;
                dm.mesh.castShadow = false;
                root.add(dm.mesh);
            }
            _bBlur.mesh.renderOrder = 5;
            root.visible = false;

            buildGrid();
        }

        private function buildGrid():void
        {
            _head = new Vector.<int>(GW * GH, true);
            for (var h:int = 0; h < GW * GH; h++) _head[h] = -1;
            // Pad bbox by 10 m when inserting so adjacent-cell lookup only needs 1 cell
            var pad:Number = 10.0;
            for (var b:int = 0; b < _d.nB; b++) {
                var cx:Number = _d.bCX[b], cz:Number = _d.bCZ[b];
                if (cx < GX0 - 60 || cx > GX0 + GW * CELL + 60 || cz < GZ0 - 60 || cz > GZ0 + GH * CELL + 60) continue;
                var st:int = _d.bStart[b], n:int = _d.bN[b];
                if (n < 3) continue;
                var minX:Number = 1e9, maxX:Number = -1e9, minZ:Number = 1e9, maxZ:Number = -1e9;
                for (var i:int = 0; i < n; i++) {
                    var vx:Number = _d.bXZ[(st + i) * 2], vz:Number = _d.bXZ[(st + i) * 2 + 1];
                    if (vx < minX) minX = vx; if (vx > maxX) maxX = vx;
                    if (vz < minZ) minZ = vz; if (vz > maxZ) maxZ = vz;
                }
                var gx0:int = Math.floor((minX - pad - GX0) / CELL);
                var gx1:int = Math.floor((maxX + pad - GX0) / CELL);
                var gz0:int = Math.floor((minZ - pad - GZ0) / CELL);
                var gz1:int = Math.floor((maxZ + pad - GZ0) / CELL);
                if (gx0 < 0) gx0 = 0; if (gx1 >= GW) gx1 = GW - 1;
                if (gz0 < 0) gz0 = 0; if (gz1 >= GH) gz1 = GH - 1;
                for (var gz:int = gz0; gz <= gz1; gz++) {
                    for (var gx:int = gx0; gx <= gx1; gx++) {
                        var cidx:int = gz * GW + gx;
                        _next.push(_head[cidx]);
                        _bld.push(b);
                        _head[cidx] = _bld.length - 1;
                    }
                }
            }
            // Dense tree grid for tree-free spawn/camera placement
            _tHead = new Vector.<int>(GW * GH, true);
            for (var th:int = 0; th < GW * GH; th++) _tHead[th] = -1;
            for (var ti:int = 0; ti < _d.nTrees; ti++) {
                var tx0:Number = _d.treeX[ti], tz0:Number = _d.treeZ[ti];
                var tgx:int = Math.floor((tx0 - GX0) / CELL), tgz:int = Math.floor((tz0 - GZ0) / CELL);
                if (tgx < 0 || tgx >= GW || tgz < 0 || tgz >= GH) continue;
                var tc:int = tgz * GW + tgx;
                _tNext.push(_tHead[tc]);
                _tIdxPush(ti);
                _tHead[tc] = _tNext.length - 1;
            }
            _gridReady = true;
        }

        private var _tBld:Vector.<int> = new Vector.<int>();
        private function _tIdxPush(ti:int):void { _tBld.push(ti); }

        public function treeNear(px:Number, pz:Number, rad:Number):Boolean
        {
            if (!_gridReady) return false;
            var r2:Number = rad * rad;
            var gx0:int = Math.floor((px - rad - GX0) / CELL), gx1:int = Math.floor((px + rad - GX0) / CELL);
            var gz0:int = Math.floor((pz - rad - GZ0) / CELL), gz1:int = Math.floor((pz + rad - GZ0) / CELL);
            for (var gz:int = gz0; gz <= gz1; gz++) {
                if (gz < 0 || gz >= GH) continue;
                for (var gx:int = gx0; gx <= gx1; gx++) {
                    if (gx < 0 || gx >= GW) continue;
                    var e:int = _tHead[gz * GW + gx];
                    var guard:int = 0;
                    while (e >= 0 && guard < 300) {
                        guard++;
                        var ti:int = _tBld[e];
                        var dx:Number = _d.treeX[ti] - px, dz:Number = _d.treeZ[ti] - pz;
                        if (dx * dx + dz * dz < r2) return true;
                        e = _tNext[e];
                    }
                }
            }
            return false;
        }

        public function findOpenSpot(cx:Number, cz:Number, maxR:Number, treeR:Number):Array
        {
            if (!collidesAt(cx, cz, 1.5) && !treeNear(cx, cz, treeR)) return [cx, cz];
            for (var r:Number = 4; r <= maxR; r += 4) {
                for (var a:int = 0; a < 16; a++) {
                    var ang:Number = a * 0.392699;
                    var px:Number = cx + Math.cos(ang) * r, pz:Number = cz + Math.sin(ang) * r;
                    if (!collidesAt(px, pz, 1.5) && !treeNear(px, pz, treeR)) return [px, pz];
                }
            }
            return [cx, cz];
        }

        private function pointInPoly(b:int, px:Number, pz:Number):Boolean
        {
            var st:int = _d.bStart[b], n:int = _d.bN[b];
            var inside:Boolean = false;
            for (var i:int = 0, j:int = n - 1; i < n; j = i++) {
                var xi:Number = _d.bXZ[(st + i) * 2], zi:Number = _d.bXZ[(st + i) * 2 + 1];
                var xj:Number = _d.bXZ[(st + j) * 2], zj:Number = _d.bXZ[(st + j) * 2 + 1];
                if (((zi > pz) != (zj > pz)) && (px < (xj - xi) * (pz - zi) / ((zj - zi) != 0 ? (zj - zi) : 1e-9) + xi)) {
                    inside = !inside;
                }
            }
            return inside;
        }

        private function nearPolyEdge(b:int, px:Number, pz:Number, rad:Number):Boolean
        {
            var st:int = _d.bStart[b], n:int = _d.bN[b];
            var r2:Number = rad * rad;
            for (var i:int = 0, j:int = n - 1; i < n; j = i++) {
                var ax:Number = _d.bXZ[(st + j) * 2], az:Number = _d.bXZ[(st + j) * 2 + 1];
                var vx:Number = _d.bXZ[(st + i) * 2] - ax, vz:Number = _d.bXZ[(st + i) * 2 + 1] - az;
                var l2:Number = vx * vx + vz * vz;
                var t:Number = l2 > 1e-6 ? ((px - ax) * vx + (pz - az) * vz) / l2 : 0;
                if (t < 0) t = 0; else if (t > 1) t = 1;
                var dx:Number = px - (ax + vx * t), dz:Number = pz - (az + vz * t);
                if (dx * dx + dz * dz < r2) return true;
            }
            return false;
        }

        public function collidesAt(px:Number, pz:Number, rad:Number):Boolean
        {
            if (!_gridReady) return false;
            var gx:int = Math.floor((px - GX0) / CELL), gz:int = Math.floor((pz - GZ0) / CELL);
            if (gx < 0 || gx >= GW || gz < 0 || gz >= GH) return false;
            var e:int = _head[gz * GW + gx];
            var guard:int = 0;
            while (e >= 0 && guard < 400) {
                guard++;
                var b:int = _bld[e];
                if (Math.abs(_d.bCX[b] - px) < 90 && Math.abs(_d.bCZ[b] - pz) < 90) {
                    if (pointInPoly(b, px, pz)) return true;
                    if (rad > 0.05 && nearPolyEdge(b, px, pz, rad)) return true;
                }
                e = _next[e];
            }
            return false;
        }

        // Snap to nearest MOTOR-road lane segment near (tx,tz) that is also tree-free and outside buildings.
        // Uses quarter points (3 samples along segment) so short offsets from intersections don't overlap trees.
        // eSpeed is stored in m/s (urban arterials 11..16 m/s); eAllowBus==1 marks bus boulevards.
        public function snapToRoad(tx:Number, tz:Number, maxR:Number, minSpeed:Number = 10.5, treeR:Number = 4.0, needBus:Boolean = false):Array
        {
            var candX:Vector.<Number> = new Vector.<Number>();
            var candZ:Vector.<Number> = new Vector.<Number>();
            var candYaw:Vector.<Number> = new Vector.<Number>();
            var candD:Vector.<Number> = new Vector.<Number>();
            for (var e:int = 0; e < _d.nGE; e += 2) {
                if (_d.eSpeed[e] < minSpeed) continue;
                if (needBus && _d.eAllowBus[e] == 0) continue;
                var en:int = _d.eCnt[e];
                if (en < 2) continue;
                var st:int = _d.eStart[e] * 3;
                var x0:Number = _d.ePts[st], z0:Number = _d.ePts[st + 2];
                var x1:Number = _d.ePts[st + (en - 1) * 3], z1:Number = _d.ePts[st + (en - 1) * 3 + 2];
                if (Math.abs(_d.ePts[st + 1]) > 4.0) continue;
                var mx:Number = (x0 + x1) * 0.5, mz:Number = (z0 + z1) * 0.5;
                var dx:Number = mx - tx, dz:Number = mz - tz;
                var d2:Number = dx * dx + dz * dz;
                if (d2 < maxR * maxR) {
                    candX.push(mx); candZ.push(mz);
                    candYaw.push(Math.atan2(x1 - x0, z1 - z0));
                    candD.push(d2);
                }
            }
            // Selection-sort first few best candidates then test clearance
            var n:int = candD.length;
            for (var pass:int = 0; pass < n && pass < 80; pass++) {
                var bestK:int = pass;
                for (var j:int = pass + 1; j < n; j++) if (candD[j] < candD[bestK]) bestK = j;
                if (bestK != pass) {
                    var td:Number = candD[pass]; candD[pass] = candD[bestK]; candD[bestK] = td;
                    var txv:Number = candX[pass]; candX[pass] = candX[bestK]; candX[bestK] = txv;
                    var tzv:Number = candZ[pass]; candZ[pass] = candZ[bestK]; candZ[bestK] = tzv;
                    var tyv:Number = candYaw[pass]; candYaw[pass] = candYaw[bestK]; candYaw[bestK] = tyv;
                }
                var cy:Number = candYaw[pass];
                var fx:Number = Math.sin(cy), fz:Number = Math.cos(cy);
                for (var off:int = -10; off <= 14; off += 6) {
                    var px:Number = candX[pass] + fx * off, pz:Number = candZ[pass] + fz * off;
                    if (!treeNear(px, pz, treeR) && !treeNear(px - fz * 10, pz + fx * 10, treeR * 0.6) &&
                        !collidesAt(px, pz, 2.0)) {
                        return [px, pz, cy];
                    }
                }
            }
            return [tx, tz, 0];
        }

        public function setMode(m:int):void
        {
            m = ((m % 6) + 6) % 6;
            if (m == mode) return;
            mode = m;
            _camYawOff = 0;
            _camPitchOff = 0;
            _camDistScale = 1.0;
            _camInit = false;
            speed = 0;
            if (mode == 1) {
                // 外滩观景平台滨江步道散步
                var sp1:Array = findOpenSpot(-353, -105, 55, 7.8);
                x = sp1[0]; z = sp1[1]; yaw = Math.PI * 0.5 + 0.28;
            } else if (mode == 2) {
                // 汽车：中山东一路外滩车道
                var r:Array = snapToRoad(-395, -20, 220, 10.5, 4.0, true);
                x = r[0]; z = r[1]; yaw = r[2];
            } else if (mode == 3) {
                // 单车：武康路梧桐道靠近武康大楼
                var r3:Array = snapToRoad(-5361, 3540, 260, 8.0, 3.2, false);
                x = r3[0]; z = r3[1]; yaw = r3[2];
            } else if (mode == 4) {
                // 直升机：黄浦江外滩与陆家嘴之间低空悬停起飞
                x = -120; z = -60; y = 150; yaw = 1.25;
            } else if (mode == 5) {
                // 游船视角由 ShBoats 0 号船接管，相机在 updateCamera 中跟随
                _camInit = false;
            }
            root.visible = (mode >= 1 && mode <= 4);
        }

        public function orbit(dx:Number, dy:Number):void
        {
            _camYawOff -= dx * 0.005;
            _camPitchOff = Math.max(-0.35, Math.min(0.55, _camPitchOff + dy * 0.004));
        }

        public function zoomWheel(factor:Number):void
        {
            _camDistScale = Math.max(0.5, Math.min(3.5, _camDistScale * factor));
        }

        public function get walkPhase():Number { return _walkPhase; }

        private function beginParts():void
        {
            var a:Array = [_bBody, _bTaperP, _bGlass, _bGlassB, _bDark, _bTire, _bHub,
                           _bCyl, _bCloth, _bBikeWh, _bDecal, _bFascia, _bPlateG, _bTaxiDoor, _bTaxiSign, _bBlur, _glow];
            for (var i:int = 0; i < a.length; i++) (a[i] as DynMesh).reset();
        }

        private function endParts():void
        {
            var a:Array = [_bBody, _bTaperP, _bGlass, _bGlassB, _bDark, _bTire, _bHub,
                           _bCyl, _bCloth, _bBikeWh, _bDecal, _bFascia, _bPlateG, _bTaxiDoor, _bTaxiSign, _bBlur, _glow];
            for (var i:int = 0; i < a.length; i++) (a[i] as DynMesh).commit();
        }

        private static function srgbC(v:Number):Number
        {
            v /= 255.0;
            return v <= 0.04045 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4);
        }

        // Orient a box's local Y axis along segment A->B (for frame tubes & IK limbs).
        private function tube(b:DynMesh, ax:Number, ay:Number, az:Number, bx:Number, by:Number, bz:Number,
                              w:Number, h:Number, r:Number, g:Number, bl:Number):void
        {
            var dx:Number = bx - ax, dy:Number = by - ay, dz:Number = bz - az;
            var L:Number = Math.sqrt(dx * dx + dy * dy + dz * dz);
            if (L < 1e-4) return;
            var horiz:Number = Math.sqrt(dx * dx + dz * dz);
            var yaw:Number = Math.atan2(dx, dz);
            var pitch:Number = Math.atan2(horiz, dy);
            b.pushE((ax + bx) * 0.5, (ay + by) * 0.5, (az + bz) * 0.5, w, L, h, yaw, pitch, 0);
            b.pushColor(r, g, bl);
        }

        public function updateAvatar(dt:Number, forwardIn:Number, rightIn:Number, upIn:Number, boost:Boolean, lookCamYaw:Number):void
        {
            if (mode < 1 || mode > 4) { root.visible = false; return; }
            root.visible = true;

            var fx:Number = Math.sin(yaw), fz:Number = Math.cos(yaw);
            if (mode == 1) {
                // Pedestrian: WASD relative to view yaw (lookCamYaw = yaw of camera view direction)
                var mvx:Number = Math.sin(lookCamYaw) * forwardIn + Math.cos(lookCamYaw) * rightIn;
                var mvz:Number = Math.cos(lookCamYaw) * forwardIn - Math.sin(lookCamYaw) * rightIn;
                var ml:Number = Math.sqrt(mvx * mvx + mvz * mvz);
                var spd:Number = boost ? 5.6 : 2.2;
                if (ml > 0.05) {
                    mvx /= ml; mvz /= ml;
                    var ty:Number = Math.atan2(mvx, mvz);
                    yaw = lerpAngle(yaw, ty, Math.min(1, dt * 9));
                    var nx:Number = x + mvx * spd * dt, nz:Number = z + mvz * spd * dt;
                    if (!collidesAt(nx, z, 0.45)) x = nx;
                    if (!collidesAt(x, nz, 0.45)) z = nz;
                    _walkPhase += dt * (boost ? 13 : 8);
                    speed = spd;
                } else {
                    speed = 0;
                }
                y = 0.14;
                beginParts();
                endParts();
            } else if (mode == 2 || mode == 3) {
                var maxSp:Number = (mode == 2) ? (boost ? 36.0 : 21.0) : (boost ? 13.5 : 8.0);
                var revSp:Number = (mode == 2) ? -6.5 : -2.5;
                if (forwardIn > 0.01) speed += (maxSp - speed) * Math.min(1, dt * (mode == 2 ? 0.75 : 1.6)) + forwardIn * dt * 4.0;
                else if (forwardIn < -0.01) speed += (revSp - speed) * Math.min(1, dt * 2.5);
                else speed *= Math.max(0.0, 1.0 - dt * (mode == 2 ? 0.65 : 1.8));
                var turnK:Number = (mode == 2) ? 1.55 : 2.4;
                var eff:Number = Math.min(1.0, Math.abs(speed) / 4.5) * (speed < -0.1 ? -1.0 : 1.0);
                yaw += rightIn * turnK * eff * dt;
                fx = Math.sin(yaw); fz = Math.cos(yaw);
                var dnx:Number = x + fx * speed * dt, dnz:Number = z + fz * speed * dt;
                var rad:Number = (mode == 2) ? 1.35 : 0.6;
                var movedX:Boolean = !collidesAt(dnx, z, rad);
                if (movedX) x = dnx;
                var movedZ:Boolean = !collidesAt(x, dnz, rad);
                if (movedZ) z = dnz;
                if (!movedX && !movedZ) speed *= 0.25;
                else if (!movedX || !movedZ) speed *= 0.75;
                y = 0.08;
                _wheelRoll += speed * dt / 0.34;
                _crank += speed * dt * 1.15;
                _brakeK += (((forwardIn < -0.01) ? 1.0 : 0.0) - _brakeK) * Math.min(1.0, dt * 10.0);
                if (mode == 2) drawCar(); else drawBike();
            } else if (mode == 4) {
                // Helicopter: W/S forward/back along yaw, A/D yaw turn (pedals) + rightIn strafe via arrow? keep A/D turn + Q/C vertical handled via upIn
                yaw += rightIn * 1.35 * dt;
                fx = Math.sin(yaw); fz = Math.cos(yaw);
                var hSp:Number = boost ? 68.0 : 32.0;
                var targetS:Number = forwardIn * hSp;
                speed += (targetS - speed) * Math.min(1.0, dt * 1.8);
                x += fx * speed * dt;
                z += fz * speed * dt;
                y += upIn * (boost ? 48.0 : 24.0) * dt;
                if (y < 22) y = 22; else if (y > 1150) y = 1150;
                _rotorAngle += dt * 28.0;
                _heliPitch += ((-speed * 0.0026) - _heliPitch) * Math.min(1.0, dt * 3.0);
                drawHelicopter();
            }
        }

        public function applyCamera(cam:Object, dt:Number, nightFactor:Number):void
        {
            var tx:Number, ty:Number, tz:Number, dist:Number, hgt:Number, lx:Number, ly:Number, lz:Number;
            if (mode == 5) {
                tx = _boats.playerShipX; tz = _boats.playerShipZ; ty = 4.0;
                var syaw:Number = _boats.playerShipYaw + _camYawOff;
                dist = 66.0 * _camDistScale;
                hgt = 25.0 * _camDistScale;
                var cxf:Number = tx - Math.sin(syaw) * dist;
                var czf:Number = tz - Math.cos(syaw) * dist;
                var cyf:Number = ty + hgt;
                if (!_camInit) { _camX = cxf; _camY = cyf; _camZ = czf; _camInit = true; }
                var lerpK:Number = Math.min(1.0, dt * 6.0);
                _camX += (cxf - _camX) * lerpK;
                _camY += (cyf - _camY) * lerpK;
                _camZ += (czf - _camZ) * lerpK;
                cam.position.set(_camX, _camY, _camZ);
                cam.lookAt(tx + Math.sin(_boats.playerShipYaw) * 30, ty + 6, tz + Math.cos(_boats.playerShipYaw) * 30);
                return;
            }
            tx = x; ty = y; tz = z;
            var lookAhead:Number = 0;
            if (mode == 1) { dist = 5.0; hgt = 2.3; lookAhead = 7.0; }
            else if (mode == 2) { dist = 11.0; hgt = 5.6; lookAhead = 15.0; }
            else if (mode == 3) { dist = 8.0; hgt = 3.0; lookAhead = 9.0; }
            else { dist = 42.0; hgt = 11.0; lookAhead = 45.0; }
            dist *= _camDistScale; hgt *= _camDistScale;

            var cyaw:Number = yaw + _camYawOff;
            var pitch:Number = Math.max(-0.2, Math.min(1.1, 0.16 + _camPitchOff));
            var cpx:Number = tx - Math.sin(cyaw) * dist * Math.cos(pitch);
            var cpz:Number = tz - Math.cos(cyaw) * dist * Math.cos(pitch);
            var cpy:Number = Math.max(2.0, ty + hgt + dist * Math.sin(pitch) * 0.6);
            if (mode >= 1 && mode <= 3 && treeNear(cpx, cpz, 3.4)) {
                // Lift chase camera above roadside street-tree crowns so foliage never blocks the view
                cpy += 5.5;
            }
            if (!_camInit) { _camX = cpx; _camY = cpy; _camZ = cpz; _camInit = true; }
            var ck:Number = Math.min(1.0, dt * 7.0);
            _camX += (cpx - _camX) * ck;
            _camY += (cpy - _camY) * ck;
            _camZ += (cpz - _camZ) * ck;
            cam.position.set(_camX, _camY, _camZ);
            lx = tx + Math.sin(yaw) * lookAhead;
            ly = ty + (mode == 4 ? 3.0 : 1.7);
            lz = tz + Math.cos(yaw) * lookAhead;
            cam.lookAt(lx, ly, lz);
        }

        // Mode 1 avatar is drawn by ShCrowd's high-detail articulated pedestrian rig.
        private function drawCar():void
        {
            beginParts();
            var fx:Number = Math.sin(yaw), fz:Number = Math.cos(yaw);
            var rx:Number = fz, rz:Number = -fx;
            var L:Number = 4.66, W:Number = 1.88;
            // 上海大众薄荷绿出租 livery (linear)
            var tr:Number = srgbC(0x17), tg:Number = srgbC(0xab), tb:Number = srgbC(0x92);

            _bBody.pushE(x, y + 0.63, z, W, 0.68, L, yaw, 0, 0);
            _bBody.pushColor(tr, tg, tb);
            // White roof sign surround / roof cap
            _bBody.pushE(x - fx * 0.18, y + 1.45, z - fz * 0.18, W * 0.70, 0.08, L * 0.33, yaw, 0, 0);
            _bBody.pushColor(tr, tg, tb);
            _bGlass.pushE(x - fx * 0.18, y + 1.21, z - fz * 0.18, W * 0.90, 0.50, L * 0.55, yaw, 0, 0);
            _bGlass.pushColor(0.30, 0.38, 0.46);
            // Skirt & bumpers + mirrors
            _bDark.pushE(x, y + 0.27, z, W * 0.93, 0.12, L * 0.95, yaw, 0, 0);
            _bDark.pushE(x + fx * (L * 0.5 - 0.05), y + 0.40, z + fz * (L * 0.5 - 0.05), W * 0.99, 0.22, 0.16, yaw, 0, 0);
            _bDark.pushE(x - fx * (L * 0.5 - 0.05), y + 0.40, z - fz * (L * 0.5 - 0.05), W * 0.99, 0.22, 0.16, yaw, 0, 0);
            for (var ms:int = -1; ms <= 1; ms += 2) {
                _bBody.pushE(x + fx * 0.44 + rx * ms * (W * 0.5 + 0.06), y + 1.00, z + fz * 0.44 + rz * ms * (W * 0.5 + 0.06), 0.14, 0.10, 0.17, yaw, 0, 0);
                _bBody.pushColor(tr, tg, tb);
            }
            // Chrome grille panel
            _bFascia.pushFace(x + fx * (L * 0.5 + 0.015), y + 0.50, z + fz * (L * 0.5 + 0.015), W * 0.88, 0.27, 0.04, fx, fz);
            // Four rolling tyres + alloy hubs
            for (var a:int = 0; a < 4; a++) {
                var fwd:Number = (a < 2) ? L * 0.305 : -L * 0.305;
                var side:Number = (a % 2 == 0) ? 1 : -1;
                var wx:Number = x + fx * fwd + rx * side * (W * 0.5 - 0.10);
                var wz:Number = z + fz * fwd + rz * side * (W * 0.5 - 0.10);
                _bTire.pushE(wx, y + 0.34, wz, 0.23, 0.68, 0.68, yaw, _wheelRoll, 0);
                var ox:Number = wx + rx * side * (0.23 * 0.5 + 0.009);
                var oz:Number = wz + rz * side * (0.23 * 0.5 + 0.009);
                _bHub.pushE(ox, y + 0.34, oz, 0.64, 0.64, 1, Math.atan2(rx * side, rz * side), 0, side * _wheelRoll);
            }
            // NEV green plates front/rear + taxi door badges + roof TAXI sign
            _bPlateG.pushFace(x + fx * (L * 0.5 + 0.03), y + 0.34, z + fz * (L * 0.5 + 0.03), 0.45, 0.15, 0.03, fx, fz);
            _bPlateG.pushFace(x - fx * (L * 0.5 + 0.03), y + 0.35, z - fz * (L * 0.5 + 0.03), 0.45, 0.15, 0.03, -fx, -fz);
            _bTaxiDoor.pushFace(x + rx * (W * 0.5 + 0.015) - fx * 0.08, y + 0.69, z + rz * (W * 0.5 + 0.015) - fz * 0.08, 0.64, 0.30, 0.03, rx, rz);
            _bTaxiDoor.pushFace(x - rx * (W * 0.5 + 0.015) - fx * 0.08, y + 0.69, z - rz * (W * 0.5 + 0.015) - fz * 0.08, 0.64, 0.30, 0.03, -rx, -rz);
            _bBody.pushE(x - fx * 0.15, y + 1.60, z - fz * 0.15, 0.60, 0.24, 0.21, yaw, 0, 0);
            _bBody.pushColor(0.95, 0.92, 0.78);
            _bTaxiSign.pushFace(x - fx * 0.15 + fx * 0.108, y + 1.60, z - fz * 0.15 + fz * 0.108, 0.56, 0.22, 1, fx, fz);
            _bTaxiSign.pushFace(x - fx * 0.15 - fx * 0.108, y + 1.60, z - fz * 0.15 - fz * 0.108, 0.56, 0.22, 1, -fx, -fz);

            // Headlights, brake-brightening taillights, reverse white lamps
            _glow.pushE(x + fx * (L * 0.5) - rx * 0.64, y + 0.75, z + fz * (L * 0.5) - rz * 0.64, 0.34, 0.14, 0.09, yaw, 0, 0);
            _glow.pushColor(4.2, 4.0, 3.3);
            _glow.pushE(x + fx * (L * 0.5) + rx * 0.64, y + 0.75, z + fz * (L * 0.5) + rz * 0.64, 0.34, 0.14, 0.09, yaw, 0, 0);
            _glow.pushColor(4.2, 4.0, 3.3);
            var brake:Number = 1.0 + _brakeK * 3.0;
            _glow.pushE(x - fx * (L * 0.5) - rx * 0.66, y + 0.80, z - fz * (L * 0.5) - rz * 0.66, 0.31, 0.13, 0.09, yaw, 0, 0);
            _glow.pushColor(1.8 * brake, 0.12, 0.08);
            _glow.pushE(x - fx * (L * 0.5) + rx * 0.66, y + 0.80, z - fz * (L * 0.5) + rz * 0.66, 0.31, 0.13, 0.09, yaw, 0, 0);
            _glow.pushColor(1.8 * brake, 0.12, 0.08);
            if (speed < -0.4) {
                _glow.pushE(x - fx * (L * 0.5) - rx * 0.45, y + 0.62, z - fz * (L * 0.5) - rz * 0.45, 0.18, 0.09, 0.09, yaw, 0, 0);
                _glow.pushColor(2.4, 2.4, 2.2);
                _glow.pushE(x - fx * (L * 0.5) + rx * 0.45, y + 0.62, z - fz * (L * 0.5) + rz * 0.45, 0.18, 0.09, 0.09, yaw, 0, 0);
                _glow.pushColor(2.4, 2.4, 2.2);
            }
            endParts();
        }

        private function drawBike():void
        {
            beginParts();
            var fx:Number = Math.sin(yaw), fz:Number = Math.cos(yaw);
            var rx:Number = fz, rz:Number = -fx;
            // 哈啰-style cyan shared bike livery
            var cr:Number = srgbC(0x14), cg:Number = srgbC(0xb4), cb:Number = srgbC(0xd0);

            // Two see-through spoked wheels in bike's vertical YZ plane
            // SHAPE_QUAD faces local +Z; rotate yaw+pi/2 so local +Z points along lateral right (rx,rz)
            var wYaw:Number = yaw + 1.570796;
            var rearX:Number = x - fx * 0.56, rearZ:Number = z - fz * 0.56;
            var frontX:Number = x + fx * 0.58, frontZ:Number = z + fz * 0.58;
            _bBikeWh.pushE(rearX, y + 0.35, rearZ, 0.70, 0.70, 1, wYaw, 0, _wheelRoll * 1.4);
            _bBikeWh.pushE(frontX, y + 0.35, frontZ, 0.70, 0.70, 1, wYaw, 0, _wheelRoll * 1.4);

            // Wheel hubs (small silver cylinders along lateral X via pitch pi/2? keep short boxes)
            _bDark.pushE(rearX, y + 0.35, rearZ, 0.10, 0.09, 0.09, yaw, 0, 0);
            _bDark.pushE(frontX, y + 0.35, frontZ, 0.10, 0.09, 0.09, yaw, 0, 0);

            // Diamond frame tubes between rear axle (-0.56), bottom bracket (-0.04, y0.34), seat tube top (-0.22, y0.86), head tube (0.42, y0.86), front axle (0.58)
            var bbZ:Number = -0.04, bbY:Number = 0.34, stZ:Number = -0.22, stY:Number = 0.86, htZ:Number = 0.42, htY:Number = 0.86;
            function wp(lz:Number):Array { return [x + fx * lz, z + fz * lz]; }
            var pBB:Array = wp(bbZ), pST:Array = wp(stZ), pHT:Array = wp(htZ);
            // Chain stay & seat stay (rear axle to bb / st)
            tube(_bBody, rearX, y + 0.35, rearZ, pBB[0], y + bbY, pBB[1], 0.045, 0.05, cr, cg, cb);
            tube(_bBody, rearX, y + 0.35, rearZ, pST[0], y + stY, pST[1], 0.04, 0.045, cr, cg, cb);
            // Seat tube, down tube, top tube
            tube(_bBody, pBB[0], y + bbY, pBB[1], pST[0], y + stY, pST[1], 0.055, 0.06, cr, cg, cb);
            tube(_bBody, pBB[0], y + bbY, pBB[1], pHT[0], y + htY, pHT[1], 0.06, 0.065, cr, cg, cb);
            tube(_bBody, pST[0], y + stY, pST[1], pHT[0], y + htY, pHT[1], 0.05, 0.055, cr, cg, cb);
            // Front fork & head stem & handlebars
            for (var fk:int = -1; fk <= 1; fk += 2) {
                tube(_bBody, pHT[0] + rx * fk * 0.075, y + htY, pHT[1] + rz * fk * 0.075,
                     frontX + rx * fk * 0.075, y + 0.35, frontZ + rz * fk * 0.075, 0.035, 0.045, cr, cg, cb);
            }
            _bBody.pushE(rearX - fx * 0.10, y + 0.71, rearZ - fz * 0.10, 0.13, 0.05, 0.42, yaw, 0.12, 0);
            _bBody.pushColor(cr, cg, cb);
            _bBody.pushE(pBB[0] - fx * 0.24 - rx * 0.075, y + 0.38, pBB[1] - fz * 0.24 - rz * 0.075, 0.035, 0.15, 0.44, yaw, 0, 0);
            _bBody.pushColor(cr, cg, cb);
            _bDark.pushE(pHT[0], y + 1.04, pHT[1], 0.56, 0.04, 0.04, yaw, 0, 0);
            // Handlebar grips
            _bDark.pushE(pHT[0] + rx * 0.27, y + 1.04, pHT[1] + rz * 0.27, 0.04, 0.05, 0.12, yaw, 0, 0);
            _bDark.pushE(pHT[0] - rx * 0.27, y + 1.04, pHT[1] - rz * 0.27, 0.04, 0.05, 0.12, yaw, 0, 0);
            // Saddle & front basket + rear fender arc block
            _bDark.pushE(pST[0], y + 0.89, pST[1], 0.22, 0.06, 0.30, yaw, 0, 0);
            _bDark.pushE(x + fx * 0.50, y + 0.92, z + fz * 0.50, 0.34, 0.24, 0.26, yaw, 0, 0); // basket body
            _bBody.pushE(x + fx * 0.50, y + 1.05, z + fz * 0.50, 0.36, 0.03, 0.28, yaw, 0, 0);
            _bBody.pushColor(cr, cg, cb);

            // Rider with 2-bone IK legs pedaling crank circle, forward-leaning torso, arms on grips, helmet
            var hipZ:Number = -0.23, hipY:Number = 1.02;
            var shZ:Number = 0.06, shY:Number = 1.34;
            // Torso (leaning forward from hip toward shoulder)
            tube(_bCloth, x + fx * hipZ, y + hipY, z + fz * hipZ,
                 x + fx * shZ, y + shY, z + fz * shZ, 0.36, 0.24, srgbC(0x2b), srgbC(0x58), srgbC(0x9c));
            // Head + helmet (white/aqua safety helmet)
            var hx:Number = x + fx * (shZ + 0.03), hz:Number = z + fz * (shZ + 0.03);
            _bCloth.pushE(hx, y + shY + 0.21, hz, 0.17, 0.21, 0.19, yaw, 0, 0);
            _bCloth.pushColor(srgbC(0xe8), srgbC(0xb9), srgbC(0x8f));
            _bCloth.pushE(hx, y + shY + 0.32, hz - fz * 0.01, 0.205, 0.10, 0.22, yaw, 0, 0);
            _bCloth.pushColor(srgbC(0xec), srgbC(0xf4), srgbC(0xf6));

            // Arms from shoulders to handlebar grips (slight elbow bend via 2 tubes)
            for (var asd:int = -1; asd <= 1; asd += 2) {
                var shX:Number = x + fx * shZ + rx * asd * 0.18, shZz:Number = z + fz * shZ + rz * asd * 0.18;
                var grX:Number = pHT[0] + rx * asd * 0.24, grZ:Number = pHT[1] + rz * asd * 0.24;
                var elX:Number = (shX + grX) * 0.5 + fx * 0.08, elZ:Number = (shZz + grZ) * 0.5 + fz * 0.08;
                tube(_bCloth, shX, y + shY, shZz, elX, y + shY - 0.15, elZ, 0.085, 0.09, srgbC(0x2b), srgbC(0x58), srgbC(0x9c));
                tube(_bCloth, elX, y + shY - 0.15, elZ, grX, y + 1.05, grZ, 0.075, 0.08, srgbC(0xd8), srgbC(0xa8), srgbC(0x82));
            }

            // Legs: 2-bone analytic IK from hip to pedal (feet stay on pedals!)
            var L1:Number = 0.42, L2:Number = 0.42;
            for (var lg:int = 0; lg < 2; lg++) {
                var side:Number = lg == 0 ? -1 : 1;
                var cA:Number = _crank + lg * 3.14159265;
                var pedLz:Number = bbZ + Math.sin(cA) * 0.17;
                var pedY:Number = bbY - Math.cos(cA) * 0.17 + 0.08; // shoe sole offset above pedal axle
                var hipXw:Number = x + fx * hipZ + rx * side * 0.10, hipZw:Number = z + fz * hipZ + rz * side * 0.10;
                var ankXw:Number = x + fx * pedLz + rx * side * 0.10, ankZw:Number = z + fz * pedLz + rz * side * 0.10;
                // Solve knee in local (z, y) plane (forward +z, up +y)
                var dz:Number = pedLz - hipZ, dy:Number = (y + pedY) - (y + hipY);
                var d:Number = Math.sqrt(dz * dz + dy * dy);
                if (d < 0.1) d = 0.1;
                if (d > L1 + L2 - 0.01) d = L1 + L2 - 0.01;
                var aK:Number = (L1 * L1 - L2 * L2 + d * d) / (2.0 * d);
                var hK:Number = Math.sqrt(Math.max(0.0, L1 * L1 - aK * aK));
                var uz:Number = dz / Math.max(0.001, Math.sqrt(dz * dz + dy * dy)), uy:Number = dy / Math.max(0.001, Math.sqrt(dz * dz + dy * dy));
                var knLz:Number = hipZ + uz * aK + (-uy) * hK; // perp (-uy, uz)? forward perp is (-uy, uz): check below
                // For downward leg u=(0,-1): (-uy, uz)=(1,0) points +z forward -> knee forward
                var knLy:Number = hipY + uy * aK + uz * hK;
                var knXw:Number = x + fx * knLz + rx * side * 0.10, knZw:Number = z + fz * knLz + rz * side * 0.10;
                tube(_bCloth, hipXw, y + hipY, hipZw, knXw, y + knLy, knZw, 0.14, 0.15, 0.12, 0.14, 0.20);
                tube(_bCloth, knXw, y + knLy, knZw, ankXw, y + pedY, ankZw, 0.11, 0.12, 0.12, 0.14, 0.20);
                // Shoe on pedal
                _bDark.pushE(ankXw + fx * 0.03, y + pedY - 0.04, ankZw + fz * 0.03, 0.10, 0.08, 0.23, yaw, 0, 0);
            }

            // Headlight & tail reflector on shared bike
            _glow.pushE(x + fx * 1.0, y + 0.86, z + fz * 1.0, 0.12, 0.12, 0.08, yaw, 0, 0);
            _glow.pushColor(2.6, 2.5, 2.0);
            _glow.pushE(rearX - fx * 0.08, y + 0.62, rearZ - fz * 0.08, 0.08, 0.08, 0.06, yaw, 0, 0);
            _glow.pushColor(2.4, 0.1, 0.08);
            endParts();
        }

        private function drawHelicopter():void
        {
            beginParts();
            var fx:Number = Math.sin(yaw), fz:Number = Math.cos(yaw);
            var rx:Number = fz, rz:Number = -fx;
            var hy:Number = y;
            var hp:Number = _heliPitch;

            // Smooth sightseeing helicopter silhouette: rounded-taper fuselage, single glass
            // cabin greenhouse, ivory roof cap, forward nose cone, single tapered tail boom.
            _bBody.pushE(x, hy - 0.22, z, 3.30, 2.25, 7.2, yaw, hp, 0);
            _bBody.pushColor(0.90, 0.91, 0.94);
            // Forward lower nose taper (local +Y narrow top -> +Z bow via +pitch)
            _bTaperP.pushE(x + fx * 3.95, hy - 0.25, z + fz * 3.95, 2.65, 2.35, 2.25, yaw, hp + 1.48, 0);
            _bTaperP.pushColor(0.90, 0.91, 0.94);
            // One-piece cabin greenhouse taper (sloped windshield & tapered rear cabin)
            _bGlass.pushE(x + fx * 0.28, hy + 0.82, z + fz * 0.28, 2.86, 1.38, 5.45, yaw, hp, 0);
            _bGlass.pushColor(0.26, 0.35, 0.46);
            // Painted roof crown above greenhouse
            _bBody.pushE(x - fx * 0.15, hy + 1.56, z - fz * 0.15, 2.02, 0.26, 3.5, yaw, hp, 0);
            _bBody.pushColor(0.90, 0.91, 0.94);
            // Livery decal bands along lower fuselage sides (flat quads)
            _bDecal.pushFace(x + rx * 1.67, hy - 0.40, z + rz * 1.67, 4.8, 1.05, 1, rx, rz);
            _bDecal.pushFace(x - rx * 1.67, hy - 0.40, z - rz * 1.67, 4.8, 1.05, 1, -rx, -rz);

            // Engine cowling + twin exhaust stacks
            _bBody.pushE(x - fx * 0.4, hy + 1.86, z - fz * 0.4, 1.85, 0.52, 3.8, yaw, hp, 0);
            _bBody.pushColor(0.88, 0.89, 0.92);
            _bCyl.pushE(x + rx * 1.0 - fx * 2.1, hy + 1.82, z + rz * 1.0 - fz * 2.1, 0.50, 0.8, 0.50, yaw, hp + 1.0, 0);
            _bCyl.pushColor(0.28, 0.30, 0.33);
            _bCyl.pushE(x - rx * 1.0 - fx * 2.1, hy + 1.82, z - rz * 1.0 - fz * 2.1, 0.50, 0.8, 0.50, yaw, hp + 1.0, 0);
            _bCyl.pushColor(0.28, 0.30, 0.33);

            // Single smooth tapered tail boom (SHAPE_TAPER narrow +Y end -> -Z tail via -pi/2 pitch;
            // after Rx(-pi/2): local X = width, local Y = length along -Z, local Z = height)
            _bTaperP.pushE(x - fx * 7.2, hy + 0.78, z - fz * 7.2, 1.48, 9.4, 1.38, yaw, hp - 1.570796, 0);
            _bTaperP.pushColor(0.90, 0.91, 0.94);
            // Crimson tail boom accent collar & vertical tail fin + horizontal stabilizer
            _bBody.pushE(x - fx * 11.6, hy + 1.06, z - fz * 11.6, 0.92, 1.8, 0.88, yaw, hp - 1.570796, 0);
            _bBody.pushColor(0.74, 0.10, 0.15);
            _bBody.pushE(x - fx * 12.4, hy + 2.15, z - fz * 12.4, 0.24, 2.55, 1.55, yaw, hp, 0);
            _bBody.pushColor(0.74, 0.10, 0.15);
            _bBody.pushE(x - fx * 10.3, hy + 1.05, z - fz * 10.3, 3.5, 0.14, 0.95, yaw, hp, 0);
            _bBody.pushColor(0.90, 0.91, 0.94);

            // Landing skids & struts
            for (var s:int = -1; s <= 1; s += 2) {
                _bDark.pushE(x + rx * s * 1.88, hy - 2.1, z + rz * s * 1.88, 0.22, 0.22, 6.8, yaw, hp, 0);
                _bDark.pushE(x + rx * s * 1.58, hy - 1.5, z + rz * s * 1.58 + fx * 1.85, 0.13, 1.25, 0.13, yaw, 0, s * 0.3);
                _bDark.pushE(x + rx * s * 1.58, hy - 1.5, z + rz * s * 1.58 - fx * 1.85, 0.13, 1.25, 0.13, yaw, 0, s * 0.3);
            }

            // Main rotor mast + 4 blades + blur disc (tilt disc with heli pitch)
            _bCyl.pushE(x, hy + 2.3, z, 0.38, 0.7, 0.38, yaw, hp, 0);
            _bCyl.pushColor(0.25, 0.26, 0.28);
            for (var b:int = 0; b < 4; b++) {
                var ba:Number = yaw + _rotorAngle + b * 1.570796;
                _bDark.pushE(x, hy + 2.62, z, 0.44, 0.07, 19.0, ba, hp, 0);
            }
            _bBlur.pushE(x, hy + 2.68, z, 19.4, 19.4, 1, yaw, hp - 1.570796, _rotorAngle * 0.3);
            _bBlur.pushColor(0.24, 0.25, 0.28);

            // Tail rotor spinning in YZ plane on port side of fin
            _bDark.pushE(x - rx * 0.38 - fx * 12.2, hy + 2.15, z - rz * 0.38 - fz * 12.2, 0.06, 2.4, 0.18, yaw, _rotorAngle * 1.9, 0);
            _bDark.pushE(x - rx * 0.38 - fx * 12.2, hy + 2.15, z - rz * 0.38 - fz * 12.2, 0.06, 2.4, 0.18, yaw, _rotorAngle * 1.9 + 1.5708, 0);

            // Nav lights & blinking beacon / searchlight glow
            _glow.pushE(x - rx * 1.78, hy + 0.32, z - rz * 1.78, 0.42, 0.34, 0.42, yaw, 0, 0);
            _glow.pushColor(3.8, 0.2, 0.15);
            _glow.pushE(x + rx * 1.78, hy + 0.32, z + rz * 1.78, 0.42, 0.34, 0.42, yaw, 0, 0);
            _glow.pushColor(0.2, 3.6, 0.4);
            var strobe:Number = (Math.sin(_rotorAngle * 0.45) > 0.5) ? 4.5 : 0.4;
            _glow.pushE(x - fx * 12.4, hy + 3.35, z - fz * 12.4, 0.55, 0.45, 0.55, yaw, 0, 0);
            _glow.pushColor(strobe, strobe, strobe);
            _glow.pushE(x + fx * 3.4, hy - 1.55, z + fz * 3.4, 0.55, 0.35, 0.55, yaw, 0, 0);
            _glow.pushColor(3.6, 3.5, 3.0);
            endParts();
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
