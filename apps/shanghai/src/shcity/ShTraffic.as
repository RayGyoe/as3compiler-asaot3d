// ShTraffic.as -- right-hand lane traffic on ShData's directed lane graph.
//
// Simulation: directed right-hand lane polylines + IDM car-following (same-edge
// leaders via per-edge linked lists + cross-junction leader lookahead) + 2-phase
// signalized intersections (pole/crossarm R-Y-G heads facing oncoming drivers,
// stop lines & zebra bars, yellow clearance & red stop-line IDM wall) and NPC
// queuing behind the player's car/bike. Rendering is
// upgraded from 3 flat colour DynMesh boxes to textured multi-part vehicles:
//   * sedans & Shanghai taxis (mint-green Volkswagen-style livery, TAXI roof
//     lamp, 上海出租 door badges, blue / NEV-green 沪 plates) and red 都市观光
//     double-decker / city buses (passenger-silhouette window bands, LED
//     dot-matrix rollsign, warm cabin interior emissive at night);
//   * metallic-flake carPaint + reflective carGlass, rolling wheels (tireTread
//     + hubAlloy spoke caps rotated by wheel odometer), chrome grilles, mirrors;
//   * day DRLs + night headlights/taillights, night asphalt light pools and soft
//     ground contact shadows (lamp-pool / contact-shadow names stay out of the
//     reflection pass per CityReflection._skipInReflection).

package shcity
{
    import asaot.three.materials.Material;
    import asaot.three.materials.MeshBasicMaterial;
    import asaot.three.materials.MeshStandardMaterial;
    import asaot.three.objects.Group;
    import asaot.three.objects.Mesh;
    import asaot.three.core.BufferGeometry;
    import asaot.three.core.BufferAttribute;
    import flash.utils.Dictionary;

    public class ShTraffic
    {
        public var root:Group = new Group();

        private var _d:ShData;
        private var _count:int;

        // Instanced textured part batches (all share shapes via DynMesh unit geometry)
        private var _bBody:DynMesh;       // painted boxes (lower body, roof cap, bus blocks)
        private var _bCabin:DynMesh;      // SHAPE_TAPER glasshouse (carGlass)
        private var _bGlassBox:DynMesh;   // SHAPE_BOX windshields
        private var _bDark:DynMesh;       // bumpers, mirrors, skirts, dark interior cores
        private var _bWheel:DynMesh;      // SHAPE_CYL_X tyres (tireTread)
        private var _bHub:DynMesh;        // SHAPE_QUAD flat alloy hubcap discs (hubAlloyDisc)
        private var _bFasciaF:DynMesh;    // front grille face panel
        private var _bFasciaR:DynMesh;    // rear chrome bumper face panel
        private var _bPlateB:DynMesh;     // blue 沪 plates
        private var _bPlateG:DynMesh;     // green NEV 沪 plates
        private var _bTaxiDoor:DynMesh;   // 上海出租 door badges
        private var _bTaxiSign:DynMesh;   // unlit TAXI roof sign
        private var _bBusWin:DynMesh;     // bus window band (map + emissiveMap)
        private var _bBusDest:DynMesh;    // unlit LED destination sign
        private var _bLamp:DynMesh;       // unlit lamps (HDR iColor)
        private var _bShadow:DynMesh;     // soft ground contact shadow
        private var _bPool:DynMesh;       // night headlight pool on road

        private var _busWinMat:MeshStandardMaterial;

        private var _edge:Vector.<int>;
        private var _s:Vector.<Number>;
        private var _speed:Vector.<Number>;
        private var _kind:Vector.<int>;   // 0 sedan, 1 taxi, 2 city bus, 3 double-decker tour bus
        private var _cr:Vector.<Number>;
        private var _cg:Vector.<Number>;
        private var _cb:Vector.<Number>;
        private var _odo:Vector.<Number>; // wheel roll angle (radians)
        private var _greenPlate:Vector.<int>;
        private var _wx:Vector.<Number>;  // cached world pose (px, py, pz, theta)
        private var _wy:Vector.<Number>;
        private var _wz:Vector.<Number>;
        private var _wt:Vector.<Number>;
        private var _poolE:Vector.<int> = new Vector.<int>();
        private var _poolMX:Vector.<Number> = new Vector.<Number>();
        private var _poolMZ:Vector.<Number> = new Vector.<Number>();
        private var _hotE:Vector.<int> = new Vector.<int>();

        private var _focusX:Number = 0, _focusZ:Number = 0;
        private var _seed:int = 20261231;
        private var _nightK:Number = 0;
        private var _drawBrake:Boolean = false;
        private var _activeCars:int = 0;
        private var _activeBuses:int = 0;
        public var redCrossTotal:int = 0;
        public var minGapReport:Number = 99;
        public var stoppedRedNow:int = 0;
        private var _minGapWin:Number = 99;
        private var _statFrames:int = 0;

        // ---- IDM car-following & signal state ----
        private var _edgeHead:Vector.<int>;
        private var _edgeNext:Vector.<int>;
        private var _edgeLen:Vector.<Number>;
        private var _nextE:Vector.<int>;
        private var _halfLen:Vector.<Number>;
        private var _sub:Vector.<int>;
        private var _latCur:Vector.<Number>;
        private var _edgeStep:Vector.<Number>;
        private var _edgeMergeStamp:Vector.<int>;
        private var _frameStamp:int = 1;
        private var _accNow:Vector.<Number>;
        private var _sigOfEdge:Vector.<int>;
        private var _phaseOfEdge:Vector.<int>;
        private var _stopSOfEdge:Vector.<Number>;

        private static const MAX_SIG:int = 170;
        private static const SIG_G:Number = 24.0;
        private static const SIG_Y:Number = 3.4;
        private static const SIG_AR:Number = 2.0;
        private static const SIG_DUR:Array = [25.0, 3.0, 1.5, 25.0, 3.0, 1.5];
        private var _nSig:int = 0;
        private var _sigState:Vector.<int> = new Vector.<int>();
        private var _sigTimer:Vector.<Number> = new Vector.<Number>();
        // Flat signal arm records for pole/crossarm/head drawing
        private var _armX:Vector.<Number> = new Vector.<Number>();
        private var _armY:Vector.<Number> = new Vector.<Number>();
        private var _armZ:Vector.<Number> = new Vector.<Number>();
        private var _armFx:Vector.<Number> = new Vector.<Number>();
        private var _armFz:Vector.<Number> = new Vector.<Number>();
        private var _armRx:Vector.<Number> = new Vector.<Number>();
        private var _armRz:Vector.<Number> = new Vector.<Number>();
        private var _armYaw:Vector.<Number> = new Vector.<Number>();
        private var _armSig:Vector.<int> = new Vector.<int>();
        private var _armPh:Vector.<int> = new Vector.<int>();
        private var _nArm:int = 0;
        private var _nSigEdges:int = 0;

        // Player vehicle as a moving obstacle for NPC car following (modes 2 & 3)
        private var _poActive:Boolean = false;
        private var _poX:Number = 0, _poZ:Number = 0, _poSpeed:Number = 0, _poHalfLen:Number = 2.31, _poLatTol:Number = 1.6;

        private var _bSigBox:DynMesh;
        private var _bSigLamp:DynMesh;

        // Body paints in sRGB hex, converted to linear at spawn
        private static const PALETTE:Array = [
            0xf0f2f5, 0x9aa2ab, 0x16191e, 0x1c2433, 0x3a4a5c, 0x8e1b1b, 0xd0d5db, 0x253d68
        ];
        private static const TAXI_PAL:Array = [0x18a88a, 0x18a88a, 0x1db596, 0x2899a8, 0xe6c118]; // 大众薄荷绿为主 + 少量强生黄
        private static const BUS_PAL:Array = [0x2c9d86, 0x3b7fc4, 0x2c9d86, 0xd9dde3];

        public function ShTraffic(d:ShData, maxCars:int = 1400)
        {
            _d = d;
            _count = maxCars;
            root.name = "shanghai-traffic";

            var paintMat:MeshStandardMaterial = new MeshStandardMaterial();
            paintMat.name = "shdyn-car-paint";
            paintMat.color.setHex(0xffffff);
            paintMat.roughness = 0.28;
            paintMat.metalness = 0.08;
            paintMat.map = CityTextures.carPaint();

            var glassMat:MeshStandardMaterial = new MeshStandardMaterial();
            glassMat.name = "shdyn-car-window";
            glassMat.color.setHex(0xffffff);
            glassMat.roughness = 0.14;
            glassMat.metalness = 0.05;
            glassMat.map = CityTextures.carGlass();

            var darkMat:MeshStandardMaterial = new MeshStandardMaterial();
            darkMat.name = "shdyn-car-trim";
            darkMat.color.setHex(0x25292f);
            darkMat.roughness = 0.78;
            darkMat.metalness = 0.0;

            var tireMat:MeshStandardMaterial = new MeshStandardMaterial();
            tireMat.name = "shdyn-tyre";
            tireMat.color.setHex(0x35383d);
            tireMat.roughness = 0.88;
            tireMat.map = CityTextures.tireTread();

            var hubMat:MeshStandardMaterial = new MeshStandardMaterial();
            hubMat.name = "shdyn-hubcap";
            hubMat.color.setHex(0xffffff);
            hubMat.roughness = 0.32;
            hubMat.metalness = 0.18;
            hubMat.map = CityTextures.hubAlloy();

            var fasciaFMat:MeshStandardMaterial = new MeshStandardMaterial();
            fasciaFMat.name = "shdyn-fascia-f";
            fasciaFMat.color.setHex(0xffffff);
            fasciaFMat.roughness = 0.36;
            fasciaFMat.map = CityTextures.carFasciaFront();

            var fasciaRMat:MeshStandardMaterial = new MeshStandardMaterial();
            fasciaRMat.name = "shdyn-fascia-r";
            fasciaRMat.color.setHex(0xffffff);
            fasciaRMat.roughness = 0.36;
            fasciaRMat.map = CityTextures.carFasciaRear();

            var plateBMat:MeshStandardMaterial = new MeshStandardMaterial();
            plateBMat.name = "shdyn-plate-b";
            plateBMat.color.setHex(0xffffff);
            plateBMat.roughness = 0.40;
            plateBMat.map = CityTextures.shPlateBlue();

            var plateGMat:MeshStandardMaterial = new MeshStandardMaterial();
            plateGMat.name = "shdyn-plate-g";
            plateGMat.color.setHex(0xffffff);
            plateGMat.roughness = 0.40;
            plateGMat.map = CityTextures.shPlateGreen();

            var taxiDoorMat:MeshStandardMaterial = new MeshStandardMaterial();
            taxiDoorMat.name = "shdyn-taxi-door";
            taxiDoorMat.color.setHex(0xffffff);
            taxiDoorMat.roughness = 0.35;
            taxiDoorMat.map = CityTextures.shTaxiDoor();

            var taxiSignMat:MeshBasicMaterial = new MeshBasicMaterial();
            taxiSignMat.name = "shdyn-taxi-sign";
            taxiSignMat.color.setHex(0xffffff);
            taxiSignMat.map = CityTextures.shTaxiSign();
            taxiSignMat.fog = true;

            _busWinMat = new MeshStandardMaterial();
            _busWinMat.name = "shdyn-bus-win";
            _busWinMat.color.setHex(0xffffff);
            _busWinMat.roughness = 0.22;
            _busWinMat.emissive.setHex(0xffffff);
            _busWinMat.emissiveIntensity = 0.0;
            _busWinMat.map = CityTextures.busWindowBand();
            _busWinMat.emissiveMap = CityTextures.busWindowGlow();

            var busDestMat:MeshBasicMaterial = new MeshBasicMaterial();
            busDestMat.name = "shdyn-bus-dest";
            busDestMat.color.setHex(0xffffff);
            busDestMat.map = CityTextures.shBusDest();
            busDestMat.fog = true;

            var lampMat:MeshBasicMaterial = new MeshBasicMaterial();
            lampMat.name = "shdyn-traffic-lamps";
            lampMat.color.setHex(0xffffff);
            lampMat.fog = true;

            var shadowMat:MeshBasicMaterial = new MeshBasicMaterial();
            shadowMat.name = "shdyn-car-shadow";
            shadowMat.color.setHex(0xffffff);
            shadowMat.map = CityTextures.softShadow();
            shadowMat.transparent = true;
            shadowMat.blending = Material.NormalBlending;
            shadowMat.depthWrite = false;
            shadowMat.opacity = 0.85;

            var poolMat:MeshBasicMaterial = new MeshBasicMaterial();
            poolMat.name = "shdyn-headpool";
            poolMat.color.setHex(0xffffff);
            poolMat.map = CityTextures.lampPool();
            poolMat.transparent = true;
            poolMat.blending = Material.AdditiveBlending;
            poolMat.depthWrite = false;
            poolMat.fog = false;

            _bBody = new DynMesh(maxCars * 4, paintMat, "car-body-tex", DynMesh.SHAPE_BOX);
            _bCabin = new DynMesh(maxCars, glassMat, "car-glasshouse", DynMesh.SHAPE_TAPER);
            _bGlassBox = new DynMesh(maxCars * 2, glassMat, "bus-windshield", DynMesh.SHAPE_BOX);
            _bDark = new DynMesh(maxCars * 7, darkMat, "car-dark-trim", DynMesh.SHAPE_BOX);
            _bWheel = new DynMesh(maxCars * 4, tireMat, "car-tyres", DynMesh.SHAPE_CYL_X);
            hubMat.alphaTest = 0.5;
            hubMat.map = CityTextures.hubAlloyDisc();
            _bHub = new DynMesh(maxCars * 4, hubMat, "car-alloy-hubs", DynMesh.SHAPE_QUAD);
            _bFasciaF = new DynMesh(maxCars, fasciaFMat, "car-grille-front", DynMesh.SHAPE_QUAD);
            _bFasciaR = new DynMesh(maxCars, fasciaRMat, "car-bumper-rear", DynMesh.SHAPE_QUAD);
            _bPlateB = new DynMesh(maxCars * 2, plateBMat, "car-plates-blue", DynMesh.SHAPE_QUAD);
            _bPlateG = new DynMesh(maxCars * 2, plateGMat, "car-plates-green", DynMesh.SHAPE_QUAD);
            _bTaxiDoor = new DynMesh(maxCars * 2, taxiDoorMat, "taxi-door-badges", DynMesh.SHAPE_QUAD);
            _bTaxiSign = new DynMesh(maxCars * 2, taxiSignMat, "taxi-roof-signs", DynMesh.SHAPE_QUAD);
            _bBusWin = new DynMesh(maxCars * 4, _busWinMat, "bus-window-bands", DynMesh.SHAPE_QUAD);
            _bBusDest = new DynMesh(maxCars, busDestMat, "bus-led-signs", DynMesh.SHAPE_QUAD);
            _bLamp = new DynMesh(maxCars * 8, lampMat, "car-lamp-lights", DynMesh.SHAPE_BOX);
            _bShadow = new DynMesh(maxCars, shadowMat, "contact-shadow-shcar", DynMesh.SHAPE_PLANE_XZ);
            _bPool = new DynMesh(maxCars, poolMat, "lamp-pool-headlight", DynMesh.SHAPE_PLANE_XZ);

            _bBody.mesh.castShadow = false; _bCabin.mesh.castShadow = false;
            _bGlassBox.mesh.castShadow = false; _bDark.mesh.castShadow = false;
            _bWheel.mesh.castShadow = false; _bHub.mesh.castShadow = false;
            _bShadow.mesh.castShadow = false; _bPool.mesh.castShadow = false;
            _bShadow.mesh.renderOrder = 2;
            _bPool.mesh.renderOrder = 3;
            _bBusDest.mesh.renderOrder = 1;

            root.add(_bBody.mesh); root.add(_bCabin.mesh); root.add(_bGlassBox.mesh);
            root.add(_bDark.mesh); root.add(_bWheel.mesh); root.add(_bHub.mesh);
            root.add(_bFasciaF.mesh); root.add(_bFasciaR.mesh);
            root.add(_bPlateB.mesh); root.add(_bPlateG.mesh);
            root.add(_bTaxiDoor.mesh); root.add(_bTaxiSign.mesh);
            root.add(_bBusWin.mesh); root.add(_bBusDest.mesh);
            _bSigBox = new DynMesh(3072, darkMat, "traffic-signal-heads", DynMesh.SHAPE_BOX);
            _bSigLamp = new DynMesh(3072, lampMat, "traffic-signal-lenses", DynMesh.SHAPE_BOX);
            _bSigBox.mesh.castShadow = false;
            _bSigLamp.mesh.castShadow = false;
            root.add(_bLamp.mesh); root.add(_bShadow.mesh); root.add(_bPool.mesh);
            root.add(_bSigBox.mesh); root.add(_bSigLamp.mesh);

            _edge = new Vector.<int>(maxCars, true);
            _s = new Vector.<Number>(maxCars, true);
            _speed = new Vector.<Number>(maxCars, true);
            _kind = new Vector.<int>(maxCars, true);
            _cr = new Vector.<Number>(maxCars, true);
            _cg = new Vector.<Number>(maxCars, true);
            _cb = new Vector.<Number>(maxCars, true);
            _odo = new Vector.<Number>(maxCars, true);
            _greenPlate = new Vector.<int>(maxCars, true);

            // Pre-filter vehicle-capable lanes (real road speed 8..16 m/s, length >= 32 m)
            // so cars never spawn onto parking aisles / ramps and never diffuse city-wide.
            for (var pe:int = 0; pe < d.nGE; pe++) {
                var sp:Number = d.eSpeed[pe];
                if (sp < 8.0 || sp > 16.5) continue;
                var ln:Number = d.eCum[d.eStart[pe] + d.eCnt[pe] - 1];
                if (ln < 32.0 || d.eCnt[pe] < 2) continue;
                var midIdx:int = d.eStart[pe] + (d.eCnt[pe] >> 1);
                _poolE.push(pe);
                _poolMX.push(d.ePts[midIdx * 3]);
                _poolMZ.push(d.ePts[midIdx * 3 + 2]);
                if (sp >= 10.5 && ln >= 60.0) _hotE.push(pe);
            }
            _wx = new Vector.<Number>(maxCars, true);
            _wy = new Vector.<Number>(maxCars, true);
            _wz = new Vector.<Number>(maxCars, true);
            _wt = new Vector.<Number>(maxCars, true);
            _focusX = -40; _focusZ = -120;
            _edgeLen = new Vector.<Number>(d.nGE, true);
            for (var el:int = 0; el < d.nGE; el++) {
                var ec:int = d.eCnt[el];
                var ev:Number = ec >= 2 ? d.eCum[d.eStart[el] + ec - 1] : 1.0;
                _edgeLen[el] = ev > 0.5 ? ev : 1.0;
            }
            _edgeStep = new Vector.<Number>(d.nGE, true);
            for (var es0:int = 0; es0 < d.nGE; es0++) {
                var sp0:Number = d.eSpeed[es0];
                _edgeStep[es0] = sp0 >= 9.5 ? 2.75 : (sp0 >= 8.0 ? 1.85 : 0.0);
            }
            _edgeMergeStamp = new Vector.<int>(d.nGE * 4, true);
            _edgeHead = new Vector.<int>(d.nGE, true);
            for (var eh:int = 0; eh < d.nGE; eh++) _edgeHead[eh] = -1;
            _edgeNext = new Vector.<int>(maxCars, true);
            _nextE = new Vector.<int>(maxCars, true);
            _halfLen = new Vector.<Number>(maxCars, true);
            _sub = new Vector.<int>(maxCars, true);
            _latCur = new Vector.<Number>(maxCars, true);
            for (var sub0:int = 0; sub0 < maxCars; sub0++) { _sub[sub0] = sub0 % 4; _latCur[sub0] = 0; }
            _accNow = new Vector.<Number>(maxCars, true);
            _sigOfEdge = new Vector.<int>(d.nGE, true);
            _phaseOfEdge = new Vector.<int>(d.nGE, true);
            _stopSOfEdge = new Vector.<Number>(d.nGE, true);
            for (var se:int = 0; se < d.nGE; se++) { _sigOfEdge[se] = -1; _phaseOfEdge[se] = 0; _stopSOfEdge[se] = 0; }

            for (var en0:int = 0; en0 < maxCars; en0++) _edgeNext[en0] = -1;
            for (var i:int = 0; i < maxCars; i++) {
                _nextE[i] = -1;
                spawnCar(i, -40, -120, 680);
                var eiNew:int = _edge[i];
                _edgeNext[i] = _edgeHead[eiNew];
                _edgeHead[eiNew] = i;
            }
            buildSignals();
            buildEdgeLists();
        }

        private function signalLamp(sIdx:int, ph:int):int
        {
            // Returns 0 = red, 1 = yellow, 2 = green for approach movement phase ph (0 or 1)
            var st:int = _sigState[sIdx];
            var gState:int = (ph == 0) ? 0 : 3;
            if (st == gState) return 2;
            if (st == gState + 1) return 1;
            return 0;
        }

        private static function len2(dx:Number, dz:Number):Number { return Math.sqrt(dx * dx + dz * dz); }

        private static function wrapHalfPi(a:Number):Number
        {
            var r:Number = Math.atan2(Math.sin(a), Math.cos(a));
            if (r > Math.PI * 0.5) r -= Math.PI;
            else if (r < -Math.PI * 0.5) r += Math.PI;
            return r;
        }

        private static function wrapFull(a:Number):Number
        {
            return Math.atan2(Math.sin(a), Math.cos(a));
        }

        private function sampleEdgeAt(e:int, s:Number, out:Vector.<Number>):void
        {
            var en:int = _d.eCnt[e];
            if (en < 2) { out.length = 0; return; }
            var base:int = _d.eStart[e];
            var maxCum:Number = _d.eCum[base + en - 1];
            if (s > maxCum) s = maxCum; else if (s < 0) s = 0;
            var kSeg:int = 0;
            while (kSeg < en - 2 && _d.eCum[base + kSeg + 1] < s) kSeg++;
            var c0:Number = _d.eCum[base + kSeg], c1:Number = _d.eCum[base + kSeg + 1];
            var u:Number = (c1 - c0) > 1e-5 ? (s - c0) / (c1 - c0) : 0;
            if (u < 0) u = 0; else if (u > 1) u = 1;
            var p0:int = (base + kSeg) * 3, p1:int = p0 + 3;
            out[0] = _d.ePts[p0] + (_d.ePts[p1] - _d.ePts[p0]) * u;
            out[1] = _d.ePts[p0 + 1] + (_d.ePts[p1 + 1] - _d.ePts[p0 + 1]) * u;
            out[2] = _d.ePts[p0 + 2] + (_d.ePts[p1 + 2] - _d.ePts[p0 + 2]) * u;
            out[3] = Math.atan2(_d.ePts[p1] - _d.ePts[p0], _d.ePts[p1 + 2] - _d.ePts[p0 + 2]);
        }

        private var _nodeGrid:Dictionary = null;

        private function buildSignals():void
        {
            _nodeGrid = new Dictionary();
            for (var gi0:int = 0; gi0 < _d.nGN; gi0++) {
                var gk:int = (int(Math.floor(_d.gX[gi0] / 64.0)) + 512) * 4096 + (int(Math.floor(_d.gZ[gi0] / 64.0)) + 512);
                var arrN:Vector.<int> = _nodeGrid[gk] as Vector.<int>;
                if (arrN == null) { arrN = new Vector.<int>(); _nodeGrid[gk] = arrN; }
                arrN.push(gi0);
            }
            // Build CSR-like linked list of incoming lane edges per graph node (once).
            var nGN:int = _d.nGN, nGE:int = _d.nGE;
            var inHead:Vector.<int> = new Vector.<int>(nGN, true);
            var inNext:Vector.<int> = new Vector.<int>(nGE, true);
            for (var h0:int = 0; h0 < nGN; h0++) inHead[h0] = -1;
            for (var e0:int = nGE - 1; e0 >= 0; e0--) {
                var toN:int = _d.eTo[e0];
                if (toN >= 0 && toN < nGN) { inNext[e0] = inHead[toN]; inHead[toN] = e0; }
            }

            var sigX:Vector.<Number> = new Vector.<Number>();
            var sigZ:Vector.<Number> = new Vector.<Number>();
            var sigScore:Vector.<Number> = new Vector.<Number>();
            var sigEdges:Array = [];
            var sigPhases:Array = [];   // parallel to sigEdges: per edge phase 0/1
            var sigArmRec:Array = [];   // per signal: Array of arm summaries {ang, phase, ex, ey, ez, yaw, fx, fz, rx, rz}

            var used:Vector.<int> = new Vector.<int>(nGN, true);
            var tmpPos:Vector.<Number> = new Vector.<Number>(4, true);

            for (var g0:int = 0; g0 < nGN; g0++) {
                if (_nSig >= MAX_SIG * 2) break; // gather generous candidates, then thin by spacing
                if (used[g0] || _d.gOutCount[g0] < 2) continue;
                var gx:Number = _d.gX[g0], gz:Number = _d.gZ[g0];
                var inCore:Boolean = (gx > -1650 && gx < 1550 && gz > -1200 && gz < 1400) ||
                                     (gx > -5700 && gx < -4550 && gz > 1300 && gz < 3700);
                if (!inCore) continue;

                // Spatial hash cell lookup (prebuilt grid64 -> node arrays, zero GC per neighbour scan)
                var cellKey:int = (int(Math.floor(gx / 64.0)) + 512) * 4096 + (int(Math.floor(gz / 64.0)) + 512);
                used[g0] = 1;
                for (var cxO:int = -1; cxO <= 1; cxO++) {
                    for (var czO:int = -1; czO <= 1; czO++) {
                        var bkt:Vector.<int> = _nodeGrid[(cellKey + cxO * 4096 + czO)] as Vector.<int>;
                        if (bkt == null) continue;
                        for (var bi:int = 0; bi < bkt.length; bi++) {
                            var mh:int = bkt[bi];
                            if (!used[mh] && _d.gOutCount[mh] >= 1 &&
                                len2(_d.gX[mh] - gx, _d.gZ[mh] - gz) <= 26.0) used[mh] = 1;
                        }
                    }
                }
                var nodes48:Array = [];
                for (var cx2:int = -1; cx2 <= 1; cx2++) {
                    for (var cz2:int = -1; cz2 <= 1; cz2++) {
                        var bkt2:Vector.<int> = _nodeGrid[(cellKey + cx2 * 4096 + cz2)] as Vector.<int>;
                        if (bkt2 == null) continue;
                        for (var bj:int = 0; bj < bkt2.length; bj++) {
                            var nh:int = bkt2[bj];
                            if (len2(_d.gX[nh] - gx, _d.gZ[nh] - gz) <= 48.0) nodes48.push(nh);
                        }
                    }
                }

                var candEdges:Array = [];
                for (var ni:int = 0; ni < nodes48.length; ni++) {
                    var nd:int = nodes48[ni] as int;
                    for (var ie:int = inHead[nd]; ie != -1; ie = inNext[ie]) {
                        if (ie < 0 || ie >= nGE) continue;
                        if (candEdges.indexOf(ie) >= 0) continue;
                        var lnE:Number = _edgeLen[ie];
                        var spE:Number = _d.eSpeed[ie];
                        if (lnE < 26.0 || lnE > 6000 || spE < 6.5 || spE > 18.0 || _d.eCnt[ie] < 2) continue;
                        var sE:int = _d.eStart[ie], nE:int = _d.eCnt[ie];
                        if (Math.abs(_d.ePts[(sE + nE - 2) * 3 + 1] - _d.ePts[(sE + 1) * 3 + 1]) > 4.5) continue;
                        candEdges.push(ie);
                    }
                }
                if (candEdges.length < 2) continue;

                // Group approach headings (within 28 deg) into arms
                var armAng:Array = [];
                var armEdges:Array = [];
                for (var ci:int = 0; ci < candEdges.length; ci++) {
                    var ec2:int = candEdges[ci] as int;
                    var es:int = _d.eStart[ec2], en2:int = _d.eCnt[ec2];
                    var tgt:Number = lnELocal(ec2) - 9.0;
                    var ks:int = en2 - 2;
                    while (ks > 0 && _d.eCum[es + ks] > tgt) ks--;
                    var p0:int = (es + ks) * 3, p1:int = (es + en2 - 1) * 3;
                    var ang:Number = Math.atan2(_d.ePts[p1] - _d.ePts[p0], _d.ePts[p1 + 2] - _d.ePts[p0 + 2]);
                    var bestA:int = -1, bestDiff:Number = 1e9;
                    for (var ai:int = 0; ai < armAng.length; ai++) {
                        var ad:Number = Math.abs(wrapFull(ang - (armAng[ai] as Number)));
                        if (ad < 0.49 && ad < bestDiff) { bestA = ai; bestDiff = ad; }
                    }
                    if (bestA < 0) {
                        armAng.push(ang);
                        armEdges.push([ec2]);
                    } else {
                        var aE:Array = armEdges[bestA] as Array;
                        var L:Number = aE.length;
                        var prevAng:Number = armAng[bestA] as Number;
                        armAng[bestA] = Math.atan2(Math.sin(prevAng) * L + Math.sin(ang), Math.cos(prevAng) * L + Math.cos(ang));
                        aE.push(ec2);
                    }
                }
                var nArms:int = armAng.length;
                if (nArms < 2 || nArms > 4) continue;

                // Optimal 2-phase split axis (minimise mod-180 spread within each phase)
                var bestAxis:Number = 0, bestCost:Number = 1e9;
                for (var tAx:int = 0; tAx < 36; tAx++) {
                    var ax:Number = tAx * Math.PI / 36.0;
                    var cost:Number = 0;
                    for (var a2:int = 0; a2 < nArms; a2++) cost += Math.abs(wrapHalfPi((armAng[a2] as Number) - ax));
                    if (cost < bestCost) { bestCost = cost; bestAxis = ax; }
                }
                var armPhs:Array = [], p0n:int = 0, p1n:int = 0;
                for (var a3:int = 0; a3 < nArms; a3++) {
                    var ph:int = Math.abs(wrapHalfPi((armAng[a3] as Number) - bestAxis)) < Math.PI * 0.25 ? 0 : 1;
                    armPhs.push(ph);
                    if (ph === 0) p0n++; else p1n++;
                }
                if (p0n === 0 || p1n === 0) continue;

                var flatE:Array = [], flatP:Array = [], armMeta:Array = [];
                for (var a4:int = 0; a4 < nArms; a4++) {
                    var aE4:Array = armEdges[a4] as Array;
                    var ph4:int = armPhs[a4] as int;
                    for (var ei:int = 0; ei < aE4.length; ei++) {
                        flatE.push(aE4[ei]);
                        flatP.push(ph4);
                    }
                    // Representative edge & stop line position: prefer longest edge in arm
                    var repE:int = aE4[0] as int;
                    for (var r2:int = 1; r2 < aE4.length; r2++) {
                        var reC:int = aE4[r2] as int;
                        if (_edgeLen[reC] > _edgeLen[repE]) repE = reC;
                    }
                    var sStopRep:Number = Math.max(10.0, _edgeLen[repE] - 7.6);
                    sampleEdgeAt(repE, sStopRep, tmpPos);
                    var stX:Number = tmpPos[0], stY:Number = tmpPos[1], stZ:Number = tmpPos[2];
                    var fxA:Number = Math.sin(tmpPos[3]), fzA:Number = Math.cos(tmpPos[3]);
                    var rxA:Number = fzA, rzA:Number = -fxA;
                    armMeta.push({x: stX, y: stY, z: stZ, fx: fxA, fz: fzA, rx: rxA, rz: rzA, ph: ph4});
                }

                sigX.push(gx); sigZ.push(gz);
                sigScore.push(nArms * 10.0 + flatE.length * 2.0);
                sigEdges.push(flatE); sigPhases.push(flatP); sigArmRec.push(armMeta);
            }

            // Sort candidate indices by priority score desc (selection sort / insertion over small array)
            var order:Array = [];
            var topN:int = sigX.length < MAX_SIG * 2 ? sigX.length : MAX_SIG * 2;
            var picked:Vector.<int> = new Vector.<int>(sigX.length, true);
            for (var pk:int = 0; pk < sigX.length; pk++) picked[pk] = 0;
            for (var oi:int = 0; oi < topN; oi++) {
                var bestIdx:int = -1, bestSc:Number = -1e9;
                for (var cj:int = 0; cj < sigX.length; cj++) {
                    if (picked[cj] == 1) continue;
                    var scV:Number = sigScore[cj] as Number;
                    if (scV > bestSc) { bestSc = scV; bestIdx = cj; }
                }
                if (bestIdx < 0) break;
                picked[bestIdx] = 1;
                order.push(bestIdx);
            }

            var selX:Array = [], selZ:Array = [];
            var whitePos:Vector.<Number> = new Vector.<Number>();
            for (var oi2:int = 0; oi2 < order.length && _nSig < MAX_SIG; oi2++) {
                var idx:int = order[oi2] as int;
                var cxS:Number = sigX[idx] as Number, czS:Number = sigZ[idx] as Number;
                var clear:Boolean = true;
                for (var kS:int = 0; kS < selX.length; kS++) {
                    var ddx:Number = (selX[kS] as Number) - cxS, ddz:Number = (selZ[kS] as Number) - czS;
                    if (ddx * ddx + ddz * ddz < 85 * 85) { clear = false; break; }
                }
                if (!clear) continue;

                selX.push(cxS); selZ.push(czS);
                var sIdxOut:int = _nSig++;
                // Initial state staggered across the 6-state cycle for natural desynchronised timing
                _sigState.push((sIdxOut * 5 + 1) % 6);
                _sigTimer.push((sIdxOut * 7.3) % 15.0);

                var fE:Array = sigEdges[idx] as Array;
                var fP:Array = sigPhases[idx] as Array;
                for (var qE:int = 0; qE < fE.length; qE++) {
                    var eId:int = fE[qE] as int;
                    if (_sigOfEdge[eId] >= 0) continue; // edge already claimed by another nearby signal
                    _sigOfEdge[eId] = sIdxOut;
                    _phaseOfEdge[eId] = fP[qE] as int;
                    _stopSOfEdge[eId] = Math.max(10.0, _edgeLen[eId] - 7.6);
                    _nSigEdges++;
                    emitStopAndZebra(whitePos, eId, _stopSOfEdge[eId]);
                }

                var aMeta:Array = sigArmRec[idx] as Array;
                for (var aM:int = 0; aM < aMeta.length; aM++) {
                    var m:Object = aMeta[aM] as Object;
                    _armX.push(m.x as Number); _armY.push(m.y as Number); _armZ.push(m.z as Number);
                    _armFx.push(m.fx as Number); _armFz.push(m.fz as Number);
                    _armRx.push(m.rx as Number); _armRz.push(m.rz as Number);
                    _armYaw.push(Math.atan2(-(m.fx as Number), -(m.fz as Number)));
                    _armSig.push(sIdxOut); _armPh.push(m.ph as int);
                    _nArm++;
                }
            }

            buildStopPaintMesh(whitePos);
            trace("[ShTraffic] signals ready: signals=" + _nSig + " arms=" + _nArm + " mappedEdges=" + _nSigEdges);
        }

        private function lnELocal(e:int):Number { return _edgeLen[e]; }

        private static function pushQuadFlat(arr:Vector.<Number>, cx:Number, cy:Number, cz:Number,
                                             ux:Number, uz:Number, hu:Number,
                                             vx:Number, vz:Number, hv:Number):void
        {
            // CCW from above (+Y normal): -u-v, +u-v, +u+v, -u+v
            arr.push(cx - ux * hu - vx * hv, cy, cz - uz * hu - vz * hv);
            arr.push(cx + ux * hu - vx * hv, cy, cz + uz * hu - vz * hv);
            arr.push(cx + ux * hu + vx * hv, cy, cz + uz * hu + vz * hv);
            arr.push(cx - ux * hu + vx * hv, cy, cz - uz * hu + vz * hv);
        }

        private function emitStopAndZebra(arr:Vector.<Number>, e:int, sStop:Number):void
        {
            var p:Vector.<Number> = new Vector.<Number>(4, true);
            sampleEdgeAt(e, sStop, p);
            if (p.length < 4) return;
            var stX:Number = p[0], stZ:Number = p[2];
            var fx:Number = Math.sin(p[3]), fz:Number = Math.cos(p[3]);
            var rx:Number = fz, rz:Number = -fx;
            var yLine:Number = p[1] + 0.082;
            if (yLine < 0.085) yLine = 0.085;
            pushQuadFlat(arr, stX, yLine, stZ, rx, rz, 5.2, fx, fz, 0.22);
            // Zebra stripes just past stop bar (6 stripes across lane width)
            sampleEdgeAt(e, Math.min(_edgeLen[e] - 1.0, sStop + 2.3), p);
            var zx:Number = p[0], zz:Number = p[2], zy:Number = p[1] + 0.081;
            if (zy < 0.084) zy = 0.084;
            for (var s: int = -4; s <= 4; s++) {
                var off:Number = s * 1.08;
                pushQuadFlat(arr, zx + rx * off, zy, zz + rz * off, rx, rz, 0.34, fx, fz, 1.65);
            }
        }

        private function buildStopPaintMesh(posArr:Vector.<Number>):void
        {
            var vCount:int = int(posArr.length / 3);
            if (vCount < 4) return;
            var idx:Vector.<Number> = new Vector.<Number>();
            var nrm:Vector.<Number> = new Vector.<Number>(vCount * 3, true);
            for (var v:int = 0; v < vCount; v += 4) {
                idx.push(v, v + 2, v + 1, v, v + 3, v + 2);
                for (var k:int = 0; k < 4; k++) {
                    var b:int = (v + k) * 3;
                    nrm[b] = 0; nrm[b + 1] = 1; nrm[b + 2] = 0;
                }
            }
            var geo:BufferGeometry = new BufferGeometry();
            geo.setAttribute("position", new BufferAttribute(posArr, 3));
            geo.setAttribute("normal", new BufferAttribute(nrm, 3));
            geo.setIndex(new BufferAttribute(idx, 1));
            var mat:MeshBasicMaterial = new MeshBasicMaterial();
            mat.name = "sh-paint-stop-zebra";
            mat.color.setHex(0xdfe3e6);
            mat.fog = true;
            var m:Mesh = new Mesh(geo, mat);
            m.name = "paint-signal-zebra";
            m.castShadow = false;
            m.receiveShadow = false;
            m.frustumCulled = false;
            root.add(m);
        }

        private function rnd():Number
        {
            _seed = ((_seed * 1664525) + 1013904223) & 0x7fffffff;
            return (_seed & 0xfffffff) / 268435456.0;
        }

        public function get activeCars():int { return _activeCars; }
        public function get activeBuses():int { return _activeBuses; }

        private static function srgbCh(v:Number):Number
        {
            v /= 255.0;
            return v <= 0.04045 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4);
        }

        private function setPaint(i:int, hex:uint):void
        {
            _cr[i] = srgbCh((hex >> 16) & 255);
            _cg[i] = srgbCh((hex >> 8) & 255);
            _cb[i] = srgbCh(hex & 255);
        }

        private function spawnCar(i:int, fx:Number, fz:Number, radius:Number):void
        {
            if (_d.nGE == 0 || _poolE.length == 0) { _edge[i] = 0; _halfLen[i] = 2.31; return; }
            var k:int = 0;
            var rKind:Number = rnd();
            var eGuess:int = _poolE[int(rnd() * _poolE.length)];
            if (_d.eAllowBus[eGuess] == 1 && rKind < 0.09) k = 2;
            else if (rKind < 0.33) k = 1;
            // Refine bus double-decker selection on bus boulevards (same as livery rules)
            if (_d.eAllowBus[eGuess] == 1 && k == 2) {
                var bx0:Number = _d.ePts[_d.eStart[eGuess] * 3];
                if (rnd() < 0.28 && bx0 > -1300 && bx0 < 300) k = 3;
            }
            _kind[i] = k;
            _halfLen[i] = (k >= 2) ? (k == 3 ? 5.9 : 5.75) : 2.31;
            var hl:Number = _halfLen[i];

            // Pick an (edge, s) lane position free of overlapping vehicles already placed
            var eBest:int = eGuess, sBest:Number = 0, found:Boolean = false;
            for (var t:int = 0; t < 16; t++) {
                var eC:int = _poolE[int(rnd() * _poolE.length)];
                var lnC:Number = _edgeLen[eC];
                var sC:Number = (hl + 3.0) + rnd() * Math.max(1.0, lnC - hl * 2.0 - 6.0);
                var okS:Boolean = true;
                for (var c:int = _edgeHead[eC]; c != -1; c = _edgeNext[c]) {
                    if (Math.abs(_s[c] - sC) < (hl + _halfLen[c] + 3.0)) { okS = false; break; }
                }
                if (okS) { eBest = eC; sBest = sC; found = true; break; }
            }
            if (!found) { eBest = _poolE[int(rnd() * _poolE.length)]; sBest = rnd() * _edgeLen[eBest]; }
            _edge[i] = eBest;
            _s[i] = sBest;
            _latCur[i] = targetLat(eBest, i);
            _speed[i] = 6 + rnd() * 8;
            _nextE[i] = -1;

            if (k == 1) {
                setPaint(i, TAXI_PAL[int(rnd() * TAXI_PAL.length)]);
                _greenPlate[i] = (_cr[i] > 0.01 && rnd() < 0.5) ? 1 : 0;
            } else if (k == 3) {
                setPaint(i, 0xb81c28);
            } else if (k == 2) {
                setPaint(i, BUS_PAL[int(rnd() * BUS_PAL.length)]);
                _greenPlate[i] = 1;
            } else {
                setPaint(i, PALETTE[int(rnd() * PALETTE.length)]);
                _greenPlate[i] = (rnd() < 0.38) ? 1 : 0;
            }
            _odo[i] = rnd() * 6.28;
        }

        public function setFocus(x:Number, z:Number):void
        {
            _focusX = x; _focusZ = z;
        }

        private function edgeLength(e:int):Number
        {
            var c:int = _d.eCnt[e];
            if (c < 2) return 1.0;
            var cum:Number = _d.eCum[_d.eStart[e] + c - 1];
            return cum > 0.1 ? cum : 1.0;
        }

        private function targetLat(e:int, i:int):Number
        {
            var st:Number = _edgeStep[e];
            if (st <= 0.0) return 0.0;
            return (_sub[i] - 1.5) * st;
        }

        private function computeCarPose(i:int):void
        {
            var e:int = _edge[i];
            var en:int = _d.eCnt[e];
            if (en < 2) { _wx[i] = 0; _wy[i] = -50; _wz[i] = 0; _wt[i] = 0; return; }
            var s:Number = _s[i];
            var base:int = _d.eStart[e];
            var maxCum:Number = _d.eCum[base + en - 1];
            if (s > maxCum) s = maxCum; else if (s < 0) s = 0;
            var kSeg:int = 0;
            while (kSeg < en - 2 && _d.eCum[base + kSeg + 1] < s) kSeg++;
            var c0:Number = _d.eCum[base + kSeg], c1:Number = _d.eCum[base + kSeg + 1];
            var u:Number = (c1 - c0) > 1e-5 ? (s - c0) / (c1 - c0) : 0;
            if (u < 0) u = 0; else if (u > 1) u = 1;
            var p0:int = (base + kSeg) * 3, p1:int = p0 + 3;
            _wx[i] = _d.ePts[p0] + (_d.ePts[p1] - _d.ePts[p0]) * u;
            _wy[i] = _d.ePts[p0 + 1] + (_d.ePts[p1 + 1] - _d.ePts[p0 + 1]) * u;
            _wz[i] = _d.ePts[p0 + 2] + (_d.ePts[p1 + 2] - _d.ePts[p0 + 2]) * u;
            var vx:Number = _d.ePts[p1] - _d.ePts[p0], vz:Number = _d.ePts[p1 + 2] - _d.ePts[p0 + 2];
            var th:Number = Math.atan2(vx, vz);
            _wt[i] = th;
            // Apply smooth per-car sub-lane lateral offset (rx = cos(theta), rz = -sin(theta))
            var lat:Number = _latCur[i];
            if (lat != 0.0) {
                _wx[i] += Math.cos(th) * lat;
                _wz[i] -= Math.sin(th) * lat;
            }
        }

        // Keep the fleet concentrated around the active camera: any car that wanders
        // beyond 880 m from focus is re-seeded on a real road lane 120..760 m away
        // (preserving its paint/vehicle class so streaming never pops colour).
        private function streamToFocus(i:int):void
        {
            if (_poolE.length == 0) return;
            var eNew:int = _edge[i];
            var sNew:Number = _s[i];
            var found:Boolean = false;
            var useHot:Boolean = _hotE.length > 0 && rnd() < 0.80;
            var src:Vector.<int> = useHot ? _hotE : _poolE;
            for (var t:int = 0; t < 30; t++) {
                var eCand:int = src[int(rnd() * src.length)];
                var enC:int = _d.eCnt[eCand];
                var midP:int = (_d.eStart[eCand] + (enC >> 1)) * 3;
                var dx:Number = _d.ePts[midP] - _focusX, dz:Number = _d.ePts[midP + 2] - _focusZ;
                var d2:Number = dx * dx + dz * dz;
                if (d2 < 105 * 105 || d2 > 540 * 540) continue;
                var sCand:Number = (0.14 + rnd() * 0.70) * _edgeLen[eCand];
                // Never drop a streamed car on top of an existing queue or just short of a red stop bar
                var clearSpot:Boolean = true;
                for (var c2:int = _edgeHead[eCand]; c2 !== -1; c2 = _edgeNext[c2]) {
                    if (Math.abs(_s[c2] - sCand) < (_halfLen[i] + _halfLen[c2] + 7.0)) { clearSpot = false; break; }
                }
                if (!clearSpot) continue;
                var sIdC:int = _sigOfEdge[eCand];
                if (sIdC >= 0 && signalLamp(sIdC, _phaseOfEdge[eCand]) != 2) {
                    var stLine:Number = _stopSOfEdge[eCand] - _halfLen[i];
                    if (sCand > stLine - 55.0 && sCand < stLine + 14.0) continue;
                }
                eNew = eCand; sNew = sCand; found = true; break;
            }
            if (!found) return;
            // Keep edge linked lists consistent immediately so later streams this frame see us
            var oldE:int = _edge[i];
            if (oldE >= 0 && oldE < _edgeHead.length) {
                var prevN:int = -1, curN:int = _edgeHead[oldE];
                while (curN != -1) {
                    if (curN == i) {
                        if (prevN == -1) _edgeHead[oldE] = _edgeNext[i];
                        else _edgeNext[prevN] = _edgeNext[i];
                        break;
                    }
                    prevN = curN; curN = _edgeNext[curN];
                }
            }
            _edge[i] = eNew;
            _edgeNext[i] = _edgeHead[eNew];
            _edgeHead[eNew] = i;
            _s[i] = sNew;
            _nextE[i] = -1;
            _latCur[i] = targetLat(eNew, i);
            _speed[i] = Math.min(13.0, Math.max(0.0, _speed[i]));
            computeCarPose(i);
        }

        public function setPlayerObstacle(active:Boolean, x:Number, z:Number, yaw:Number, speed:Number, isBike:Boolean):void
        {
            _poActive = active;
            _poX = x; _poZ = z; _poSpeed = Math.max(0, speed);
            _poHalfLen = isBike ? 0.95 : 2.31;
            _poLatTol = isBike ? 1.15 : 1.65;
        }

        private function buildEdgeLists():void
        {
            for (var e:int = 0; e < _edgeHead.length; e++) _edgeHead[e] = -1;
            for (var i:int = 0; i < _count; i++) {
                var ei:int = _edge[i];
                _edgeNext[i] = -1;
                if (ei >= 0 && ei < _edgeHead.length) {
                    _edgeNext[i] = _edgeHead[ei];
                    _edgeHead[ei] = i;
                }
            }
        }

        private function pickNextEdge(e:int):int
        {
            var outNode:int = _d.eTo[e];
            if (outNode < 0 || outNode >= _d.nGN) return e;
            var st:int = _d.gOutStart[outNode];
            var oc:int = _d.gOutCount[outNode];
            if (oc <= 0) return e;
            var bestE:int = -1, bestScore:Number = -1e9;
            for (var k:int = 0; k < oc && k < 12; k++) {
                var cand:int = st + k;
                if (cand < 0 || cand >= _d.nGE) continue;
                var sc:Number = rnd() * 4.0;
                var cs:Number = _d.eSpeed[cand];
                if (cs < 7.5 || cs > 16.5) sc -= 30;
                if (_edgeLen[cand] < 26.0) sc -= 25;
                if (_d.eTo[cand] == _d.eFrom[e]) sc -= 60; // real U-turn avoidance (node id vs node id)
                if (_d.eFrom[cand] != _d.eTo[e]) sc -= 20;
                if (sc > bestScore) { bestScore = sc; bestE = cand; }
            }
            if (bestE >= 0) return bestE;
            return st + int(rnd() * oc);
        }

        public function update(dt:Number, nightFactor:Number):void
        {
            if (_d.nGE == 0) return;
            if (dt > 0.1) dt = 0.1;
            _nightK = nightFactor;

            // 1) Advance 2-phase signal state machines (green 24s -> yellow 3.4s -> all-red 2s)
            for (var sTick:int = 0; sTick < _nSig; sTick++) {
                var stS:int = _sigState[sTick];
                var tm:Number = _sigTimer[sTick] + dt;
                var dur:Number = SIG_DUR[stS] as Number;
                while (tm >= dur) {
                    tm -= dur;
                    stS = (stS + 1) % 6;
                    dur = SIG_DUR[stS] as Number;
                }
                _sigTimer[sTick] = tm;
                _sigState[sTick] = stS;
            }

            // 2) Rebuild lane linked lists from current positions (no per-frame allocations)
            _frameStamp++;
            buildEdgeLists();

            var nStoppedRed:int = 0;
            for (var i:int = 0; i < _count; i++) {
                var e:int = _edge[i];
                if (e < 0 || e >= _d.nGE) continue;
                var len:Number = _edgeLen[e];
                var s:Number = _s[i];
                var v:Number = _speed[i];
                var halfL:Number = _halfLen[i];
                var kindI:int = _kind[i];
                var aAcc:Number = kindI >= 2 ? 1.65 : 2.35;
                var v0:Number = _d.eSpeed[e];
                if (v0 > 16.0) v0 = 16.0;
                if (v0 < 5.0) v0 = 5.0;
                if (kindI >= 2) v0 *= 0.82;

                var nextE:int = _nextE[i];
                if (nextE < 0 || nextE >= _d.nGE) { nextE = pickNextEdge(e); _nextE[i] = nextE; }

                var rv:Number = v / v0;
                if (rv > 1.4) rv = 1.4;
                var r4:Number = rv * rv * rv * rv;
                var acc:Number = aAcc * (1.0 - r4);

                // Smoothly ease lateral position toward this edge's sub-lane offset
                var tLat:Number = targetLat(e, i);
                _latCur[i] += (tLat - _latCur[i]) * Math.min(1.0, dt * 5.5);

                // Gentle corner slowdown on approach to junction if next edge turns sharply
                var rem:Number = len - s;
                if (rem < 22.0 && nextE != e) {
                    var h1:Number = _wt[i];
                    computeCarPose(i);
                    var h2:Number = _wt[i];
                    var turnA:Number = Math.abs(wrapFull(h2 - h1));
                    // Approximate turn sharpness via next edge first segment direction
                    var nS:int = _d.eStart[nextE], nP:int = (nS + Math.min(2, _d.eCnt[nextE] - 1)) * 3, nP0:int = nS * 3;
                    var hN:Number = Math.atan2(_d.ePts[nP] - _d.ePts[nP0], _d.ePts[nP + 2] - _d.ePts[nP0 + 2]);
                    var diffT:Number = Math.abs(wrapFull(hN - h1));
                    if (diffT > 0.55 && v > 8.5) acc = Math.min(acc, -2.0 * (v - 8.5) / Math.max(3.0, rem * 0.4));
                }

                // Nearest leader on same lane edge (linked list walk)
                var leadJ:int = -1, minGap:Number = 1e9, leadV:Number = 0;
                for (var j:int = _edgeHead[e]; j != -1; j = _edgeNext[j]) {
                    if (j == i) continue;
                    var dsL:Number = _s[j] - s;
                    if (dsL <= 0.05 || dsL > 75.0) continue;
                    if (Math.abs(_latCur[j] - _latCur[i]) > 1.65) continue; // parallel lane, not our leader
                    var gapL:Number = dsL - halfL - _halfLen[j];
                    if (gapL < minGap) { minGap = gapL; leadV = _speed[j]; leadJ = j; }
                    if (gapL < _minGapWin) _minGapWin = gapL;
                }
                if (leadJ >= 0) acc = Math.min(acc, idmAcc(minGap, leadV, v, aAcc, r4));

                // Cross-junction leader lookahead onto planned next edge near its start
                if (rem < 36.0 && nextE != e) {
                    var minGapN:Number = 1e9, leadVN:Number = 0, hasN:Boolean = false;
                    for (var jn:int = _edgeHead[nextE]; jn != -1; jn = _edgeNext[jn]) {
                        var sj:Number = _s[jn];
                        if (sj > 26.0) continue;
                        if (Math.abs(_latCur[jn] - tLat) > 1.65) continue;
                        var dsN:Number = rem + sj;
                        if (dsN <= 0.05) continue;
                        var gapN:Number = dsN - halfL - _halfLen[jn];
                        if (gapN < minGapN) { minGapN = gapN; leadVN = _speed[jn]; hasN = true; }
                    }
                    if (hasN) acc = Math.min(acc, idmAcc(minGapN, leadVN, v, aAcc, r4));
                }

                // Player car / bike as an obstacle ahead in our lane corridor
                if (_poActive) {
                    var thI:Number = _wt[i];
                    var fxP:Number = Math.sin(thI), fzP:Number = Math.cos(thI);
                    var dxP:Number = _poX - _wx[i], dzP:Number = _poZ - _wz[i];
                    var alongP:Number = dxP * fxP + dzP * fzP;
                    var latP:Number = Math.abs(dxpLat(dxP, dzP, fzP, fxP));
                    if (alongP > -0.5 && alongP < 48.0 && latP < _poLatTol) {
                        var gapP:Number = alongP - halfL - _poHalfLen;
                        acc = Math.min(acc, idmAcc(gapP, _poSpeed, v, aAcc, r4));
                    }
                }

                // Traffic signal stop-line constraint (ignored once bumper has crossed the stop bar)
                var mustStop:Boolean = false, sStop:Number = 0;
                var sId:int = _sigOfEdge[e];
                if (sId >= 0) {
                    sStop = _stopSOfEdge[e];
                    var dStop:Number = sStop - (s + halfL);
                    if (dStop > -0.8) {
                        var ls: int = signalLamp(sId, _phaseOfEdge[e]);
                        if (ls == 0) {
                            mustStop = true;
                        } else if (ls == 1) {
                            // Yellow: stop if we can brake comfortably, else clear intersection
                            mustStop = dStop > (v * v / 8.8 + 3.0);
                        }
                        if (mustStop) {
                            var gapS:Number = dStop - 0.55;
                            if (gapS < 0.2) gapS = 0.2;
                            acc = Math.min(acc, idmStopAcc(gapS, v, aAcc, r4));
                        }
                    }
                }

                // Do-not-block-the-box: brake smoothly before stop bar if next lane entry is jammed
                if (rem < 18.0 && nextE != e && s < len - 4.0) {
                    var sEnterH:Number = halfL * 0.5;
                    if (sEnterH < 1.2) sEnterH = 1.2;
                    var entryBusy:Boolean = false;
                    for (var jh:int = _edgeHead[nextE]; jh != -1; jh = _edgeNext[jh]) {
                        if (_edgeStep[nextE] > 0 && Math.abs(_latCur[jh] - tLat) > 1.65) continue;
                        if (Math.abs(_s[jh] - sEnterH) < (halfL + _halfLen[jh] + 1.8)) { entryBusy = true; break; }
                    }
                    if (entryBusy) {
                        var sHoldB:Number = (_sigOfEdge[e] >= 0) ? (_stopSOfEdge[e] - halfL - 0.35) : (len - 8.5 - halfL);
                        var gapB:Number = sHoldB - s;
                        if (gapB > 0.15) acc = Math.min(acc, idmStopAcc(gapB, v, aAcc, r4));
                    }
                }

                if (acc < -7.5) acc = -7.5;
                if (acc > 2.6) acc = 2.6;
                _accNow[i] = acc;

                var bumperWasBefore:Boolean = (s + halfL) <= (sStop + 0.05);
                var nv:Number = v + acc * dt;
                if (nv < 0) nv = 0;
                if (nv > 18.0) nv = 18.0;
                var sNew:Number = s + (v + nv) * 0.5 * dt;

                // Hard non-cross guarantees: never pass a leader's bumper or a red stop line
                if (leadJ >= 0) {
                    var maxSC:Number = _s[leadJ] - _halfLen[leadJ] - 0.4 - halfL;
                    if (sNew > maxSC) {
                        sNew = maxSC;
                        if (sNew < 0) sNew = 0;
                        if (nv > _speed[leadJ]) nv = _speed[leadJ];
                    }
                }
                if (mustStop) {
                    var maxStopS:Number = sStop - halfL - 0.25;
                    if (sNew > maxStopS) {
                        sNew = maxStopS;
                        if (sNew < 0) sNew = 0;
                        nv = 0;
                    }
                }

                if (mustStop && nv < 0.35) nStoppedRed++;
                if (sId >= 0 && bumperWasBefore && (sNew + halfL) > (sStop + 0.6)) {
                    if (signalLamp(sId, _phaseOfEdge[e]) == 0) redCrossTotal++;
                }
                _s[i] = sNew;
                _speed[i] = nv;

                if (sNew >= len) {
                    var sEnter:Number = sNew - len;
                    if (sEnter < halfL * 0.5) sEnter = halfL * 0.5;
                    var latN:Number = targetLat(nextE, i);
                    var stepN:Number = _edgeStep[nextE];
                    var mKey:int = nextE * 4 + (stepN > 0 ? _sub[i] : 0);
                    var mergeBlock:Boolean = (_edgeMergeStamp[mKey] == _frameStamp);
                    // Entry occupancy check in our sub-lane on next edge (same-frame merges counted via stamp)
                    if (!mergeBlock) {
                        for (var jm:int = _edgeHead[nextE]; jm != -1; jm = _edgeNext[jm]) {
                            if (stepN > 0 && Math.abs(_latCur[jm] - latN) > 1.65) continue;
                            if (Math.abs(_s[jm] - sEnter) < (halfL + _halfLen[jm] + 1.2)) { mergeBlock = true; break; }
                        }
                    }
                    if (!mergeBlock) {
                        _edgeMergeStamp[mKey] = _frameStamp;
                        _edge[i] = nextE;
                        _s[i] = sEnter;
                        _nextE[i] = -1;
                        if (_s[i] > _edgeLen[nextE] * 0.5) _s[i] = _edgeLen[nextE] * 0.5;
                    } else {
                        // Hold current position (never teleport forward into the crosswalk/box)
                        _s[i] = s;
                        _speed[i] = 0;
                        nv = 0;
                    }
                }
                var dsMove:Number = _s[i] - s;
                _odo[i] += (dsMove > 0 ? dsMove : 0) / 0.34;
                computeCarPose(i);
                var fdx:Number = _wx[i] - _focusX, fdz:Number = _wz[i] - _focusZ;
                if (fdx * fdx + fdz * fdz > 880 * 880) streamToFocus(i);
            }

            stoppedRedNow = nStoppedRed;
            _statFrames++;
            if (_statFrames >= 30) { minGapReport = _minGapWin; _minGapWin = 99; _statFrames = 0; }
            _busWinMat.emissiveIntensity = 0.03 + nightFactor * 1.05;
            drawVehicles();
            drawSignals();
        }

        private static function dxpLat(dx:Number, dz:Number, fz:Number, fx:Number):Number
        {
            return dx * fz - dz * fx;
        }

        private static function idmAcc(gapIn:Number, vLead:Number, v:Number, aAcc:Number, r4:Number):Number
        {
            var gap:Number = gapIn < 0.2 ? 0.2 : gapIn;
            var dv:Number = v - vLead;
            var sStar:Number = 1.5 + Math.max(0.0, v * 1.1 + v * dv / 5.8);
            var q:Number = sStar / gap;
            return aAcc * (1.0 - r4 - q * q);
        }

        private static function idmStopAcc(gapIn:Number, v:Number, aAcc:Number, r4:Number):Number
        {
            var gap:Number = gapIn < 0.2 ? 0.2 : gapIn;
            var sStar:Number = 0.25 + Math.max(0.0, v * 1.05 + v * v / 6.0);
            var q:Number = sStar / gap;
            return aAcc * (1.0 - r4 - q * q);
        }

        private function drawSignals():void
        {
            _bSigBox.reset();
            _bSigLamp.reset();
            var maxD2:Number = 420 * 420;
            for (var k:int = 0; k < _nArm; k++) {
                var ax:Number = _armX[k], ay:Number = _armY[k], az:Number = _armZ[k];
                var dxF:Number = ax - _focusX, dzF:Number = az - _focusZ;
                if (dxF * dxF + dzF * dzF > maxD2) continue;
                var fx:Number = _armFx[k], fz:Number = _armFz[k];
                var rx:Number = _armRx[k], rz:Number = _armRz[k];
                var yawH:Number = _armYaw[k]; // faces oncoming traffic (-fx, -fz)

                // Vertical pole (right roadside outside multi-lane approach car streams)
                var px:Number = ax + rx * 9.2, pz:Number = az + rz * 9.2;
                _bSigBox.pushE(px, ay + 3.35, pz, 0.24, 6.7, 0.24, yawH);
                _bSigBox.pushColor(1.0, 1.0, 1.0);

                // 17.5 m cantilever crossarm reaching over all sub-lane streams
                var cx:Number = px - rx * 6.0, cz:Number = pz - rz * 6.0;
                var beamYaw:Number = Math.atan2(-rx, -rz);
                _bSigBox.pushE(cx, ay + 6.28, cz, 0.20, 0.20, 17.5, beamYaw);
                _bSigBox.pushColor(1.0, 1.0, 1.0);

                var ls: int = signalLamp(_armSig[k], _armPh[k]);
                // Three signal heads hung directly over right, centre and left sub-lane streams
                for (var hIdx:int = 0; hIdx < 3; hIdx++) {
                    var offH:Number = (hIdx == 0) ? 5.2 : (hIdx == 1 ? 9.3 : 13.4);
                    var hx:Number = px - rx * offH, hz:Number = pz - rz * offH;
                    var hy:Number = ay + 5.42;
                    _bSigBox.pushE(hx, hy, hz, 0.62, 1.56, 0.36, yawH);
                    _bSigBox.pushColor(0.65, 0.65, 0.68);
                    // Hood / sun visor lip facing drivers
                    _bSigBox.pushE(hx - fx * 0.17, hy + 0.80, hz - fz * 0.17, 0.64, 0.06, 0.14, yawH);
                    _bSigBox.pushColor(0.5, 0.5, 0.52);

                    var lx:Number = hx - fx * 0.205, lz:Number = hz - fz * 0.205;
                    // Red top
                    _bSigLamp.pushE(lx, hy + 0.47, lz, 0.34, 0.34, 0.05, yawH);
                    if (ls == 0) _bSigLamp.pushColor(4.6, 0.14, 0.09);
                    else _bSigLamp.pushColor(0.16, 0.03, 0.03);
                    // Yellow mid
                    _bSigLamp.pushE(lx, hy, lz, 0.34, 0.34, 0.05, yawH);
                    if (ls == 1) _bSigLamp.pushColor(4.8, 2.9, 0.15);
                    else _bSigLamp.pushColor(0.16, 0.11, 0.03);
                    // Green bottom (cool traffic LED green-cyan)
                    _bSigLamp.pushE(lx, hy - 0.47, lz, 0.34, 0.34, 0.05, yawH);
                    if (ls == 2) _bSigLamp.pushColor(0.15, 4.2, 1.5);
                    else _bSigLamp.pushColor(0.03, 0.15, 0.07);
                }
            }
            _bSigBox.commit();
            _bSigLamp.commit();
        }

        private function drawVehicles():void
        {
            var all:Array = [_bBody, _bCabin, _bGlassBox, _bDark, _bWheel, _bHub,
                             _bFasciaF, _bFasciaR, _bPlateB, _bPlateG, _bTaxiDoor,
                             _bTaxiSign, _bBusWin, _bBusDest, _bLamp, _bShadow, _bPool];
            for (var m:int = 0; m < all.length; m++) (all[m] as DynMesh).reset();

            var used:int = 0, buses:int = 0;
            var nightLamp:Number = Math.max(0, Math.min(1, (_nightK - 0.15) / 0.6));
            var poolOn:Boolean = nightLamp > 0.05;

            for (var i:int = 0; i < _count; i++) {
                var px:Number = _wx[i], py:Number = _wy[i], pz:Number = _wz[i], theta:Number = _wt[i];
                if (py < -20) continue;
                var dx:Number = px - _focusX, dz:Number = pz - _focusZ;
                var d2:Number = dx * dx + dz * dz;
                if (d2 > 960 * 960) continue;
                var detail:int = (d2 < 265 * 265) ? 2 : (d2 < 580 * 580 ? 1 : 0);

                var fx:Number = Math.sin(theta), fz:Number = Math.cos(theta);
                var rx:Number = fz, rz:Number = -fx;
                var gy:Number = py;
                var kind:int = _kind[i];
                var roll:Number = _odo[i];

                if (detail == 2) _bShadow.pushE(px, py + 0.03, pz, kind >= 2 ? 3.5 : 2.55, 1, kind >= 2 ? 12.2 : 5.3, theta);

                if (kind >= 2) {
                    _drawBrake = (_accNow[i] < -0.85 || _speed[i] < 0.55);
                    drawBus(kind == 3, _cr[i], _cg[i], _cb[i], px, gy, pz, theta, fx, fz, rx, rz, roll, detail);
                    buses++;
                    used++;
                    continue;
                }

                var L:Number = 4.62, W:Number = 1.84;
                // Lower body + dark skirt + painted roof cap
                _bBody.pushE(px, gy + 0.62, pz, W, 0.68, L, theta, 0, 0);
                _bBody.pushColor(_cr[i], _cg[i], _cb[i]);
                if (detail >= 1) {
                    _bDark.pushE(px, gy + 0.27, pz, W * 0.93, 0.12, L * 0.95, theta, 0, 0);
                    _bBody.pushE(px - fx * 0.18, gy + 1.45, pz - fz * 0.18, W * 0.70, 0.08, L * 0.33, theta, 0, 0);
                    _bBody.pushColor(_cr[i], _cg[i], _cb[i]);
                }

                // Tinted glasshouse (taper = raked windshield & rear window)
                var cOff:Number = -0.18;
                _bCabin.pushE(px + fx * cOff, gy + 1.20, pz + fz * cOff, W * 0.90, 0.50, L * 0.55, theta, 0, 0);
                _bCabin.pushColor(0.30, 0.38, 0.46);

                // Bumpers (mid+) & grille / rear chrome face panels (near)
                if (detail >= 1) {
                    _bDark.pushE(px + fx * (L * 0.5 - 0.05), gy + 0.40, pz + fz * (L * 0.5 - 0.05), W * 0.99, 0.22, 0.16, theta, 0, 0);
                    _bDark.pushE(px - fx * (L * 0.5 - 0.05), gy + 0.40, pz - fz * (L * 0.5 - 0.05), W * 0.99, 0.22, 0.16, theta, 0, 0);
                }
                if (detail == 2) {
                    _bFasciaF.pushFace(px + fx * (L * 0.5 + 0.012), gy + 0.50, pz + fz * (L * 0.5 + 0.012), W * 0.88, 0.27, 0.04, fx, fz);
                    _bFasciaR.pushFace(px - fx * (L * 0.5 + 0.012), gy + 0.48, pz - fz * (L * 0.5 + 0.012), W * 0.88, 0.25, 0.04, -fx, -fz);
                }

                // License plates front + rear (near tier only)
                if (detail == 2 && _greenPlate[i] == 1) {
                    _bPlateG.pushFace(px + fx * (L * 0.5 + 0.032), gy + 0.34, pz + fz * (L * 0.5 + 0.032), 0.45, 0.15, 0.03, fx, fz);
                    _bPlateG.pushFace(px - fx * (L * 0.5 + 0.032), gy + 0.35, pz - fz * (L * 0.5 + 0.032), 0.45, 0.15, 0.03, -fx, -fz);
                } else if (detail == 2) {
                    _bPlateB.pushFace(px + fx * (L * 0.5 + 0.032), gy + 0.34, pz + fz * (L * 0.5 + 0.032), 0.45, 0.15, 0.03, fx, fz);
                    _bPlateB.pushFace(px - fx * (L * 0.5 + 0.032), gy + 0.35, pz - fz * (L * 0.5 + 0.032), 0.45, 0.15, 0.03, -fx, -fz);
                }

                // Side mirrors (body coloured, near tier)
                if (detail == 2) for (var ms:int = -1; ms <= 1; ms += 2) {
                    var mx:Number = px + fx * 0.44 + rx * ms * (W * 0.5 + 0.06);
                    var mz:Number = pz + fz * 0.44 + rz * ms * (W * 0.5 + 0.06);
                    _bBody.pushE(mx, gy + 1.00, mz, 0.14, 0.10, 0.17, theta, 0, 0);
                    _bBody.pushColor(_cr[i], _cg[i], _cb[i]);
                }

                // Four rolling wheels + alloy hubcaps (mid & near)
                if (detail >= 1) writeWheels(px, gy, pz, theta, fx, fz, rx, rz, L * 0.305, W * 0.5 - 0.10, 0.34, 0.22, roll);

                // Headlights (day DRL + night bright warm) & taillights (red)
                var hR:Number = 0.85 + nightLamp * 3.2, hG:Number = 0.88 + nightLamp * 2.9, hB:Number = 0.95 + nightLamp * 2.0;
                var braking:Boolean = (_accNow[i] < -0.85 || _speed[i] < 0.55);
                var tR:Number = braking ? (3.4 + nightLamp * 2.4) : (0.85 + nightLamp * 2.8);
                var tG:Number = 0.05 + nightLamp * 0.06, tB:Number = 0.04 + nightLamp * 0.04;
                for (var ls:int = -1; ls <= 1; ls += 2) {
                    var lx1:Number = px + fx * (L * 0.5) + rx * ls * (W * 0.33);
                    var lz1:Number = pz + fz * (L * 0.5) + rz * ls * (W * 0.33);
                    _bLamp.pushE(lx1, gy + 0.74, lz1, 0.34, 0.13, 0.08, theta, 0, 0);
                    _bLamp.pushColor(hR, hG, hB);
                    var lx2:Number = px - fx * (L * 0.5) + rx * ls * (W * 0.34);
                    var lz2:Number = pz - fz * (L * 0.5) + rz * ls * (W * 0.34);
                    _bLamp.pushE(lx2, gy + 0.80, lz2, 0.31, 0.12, 0.08, theta, 0, 0);
                    _bLamp.pushColor(tR, tG, tB);
                }

                if (kind == 1 && detail >= 1) {
                    // Taxi door badges on left & right doors (near) + lit roof sign front & back
                    if (detail == 2) {
                    _bTaxiDoor.pushFace(px + rx * (W * 0.5 + 0.015) - fx * 0.08, gy + 0.69, pz + rz * (W * 0.5 + 0.015) - fz * 0.08,
                                        0.64, 0.30, 0.03, rx, rz);
                    _bTaxiDoor.pushFace(px - rx * (W * 0.5 + 0.015) - fx * 0.08, gy + 0.69, pz - rz * (W * 0.5 + 0.015) - fz * 0.08,
                                        0.64, 0.30, 0.03, -rx, -rz);
                    }
                    _bBody.pushE(px - fx * 0.15, gy + 1.60, pz - fz * 0.15, 0.60, 0.24, 0.21, theta, 0, 0);
                    _bBody.pushColor(0.95, 0.92, 0.78);
                    _bTaxiSign.pushFace(px - fx * 0.15 + fx * 0.108, gy + 1.60, pz - fz * 0.15 + fz * 0.108,
                                        0.56, 0.22, 1, fx, fz);
                    _bTaxiSign.pushFace(px - fx * 0.15 - fx * 0.108, gy + 1.60, pz - fz * 0.15 - fz * 0.108,
                                        0.56, 0.22, 1, -fx, -fz);
                }

                if (poolOn && detail >= 1) {
                    _bPool.pushE(px + fx * (L * 0.5 + 4.3), py + 0.045, pz + fz * (L * 0.5 + 4.3), W * 2.1, 1, 10.5, theta, 0, 0);
                    _bPool.pushColor(0.22 * nightLamp, 0.20 * nightLamp, 0.13 * nightLamp);
                }
                used++;
            }
            _activeCars = used;
            _activeBuses = buses;
            commitAll();
            _bPool.mesh.visible = poolOn;
        }

        private function drawBus(doubleDeck:Boolean, cr:Number, cg:Number, cb:Number,
                                 px:Number, gy:Number, pz:Number, theta:Number,
                                 fx:Number, fz:Number, rx:Number, rz:Number, roll:Number, detail:int):void
        {
            var L:Number = doubleDeck ? 11.8 : 11.5;
            var W:Number = 2.5;
            drawBusColored(doubleDeck, L, W, px, gy, pz, theta, fx, fz, rx, rz, roll, cr, cg, cb, detail);
        }

        private function drawBusColored(dd:Boolean, L:Number, W:Number, px:Number, gy:Number, pz:Number,
                                       theta:Number, fx:Number, fz:Number, rx:Number, rz:Number, roll:Number,
                                       cr:Number, cg:Number, cb:Number, detail:int):void
        {
            var topY:Number = dd ? 4.32 : 3.34;
            // Skirt block (0.42..1.86) + window header (2.86..topY)
            _bBody.pushE(px, gy + 1.14, pz, W, 1.44, L, theta, 0, 0);
            _bBody.pushColor(cr, cg, cb);
            _bBody.pushE(px, gy + (topY + 2.88) * 0.5, pz, W, (topY - 2.88), L, theta, 0, 0);
            _bBody.pushColor(cr, cg, cb);
            // White/colour livery pinstripe along skirt top
            _bBody.pushE(px, gy + 1.82, pz, W + 0.02, 0.08, L * 0.99, theta, 0, 0);
            _bBody.pushColor(0.85, 0.88, 0.90);
            // Underbody shadow skirt + dark interior core behind window bands
            _bDark.pushE(px, gy + 0.36, pz, W * 0.94, 0.14, L * 0.96, theta, 0, 0);
            var winH1:Number = 1.00;
            _bDark.pushE(px, gy + 2.38, pz, W * 0.96, winH1, L * 0.97, theta, 0, 0);
            if (dd) _bDark.pushE(px, gy + 3.45, pz, W * 0.96, 1.06, L * 0.97, theta, 0, 0);

            // Lower side window bands on left & right (outward-facing UV, unmirrored)
            _bBusWin.pushFace(px + rx * (W * 0.5 + 0.005), gy + 2.38, pz + rz * (W * 0.5 + 0.005), L * 0.88, winH1, 0.05, rx, rz);
            _bBusWin.pushFace(px - rx * (W * 0.5 + 0.005), gy + 2.38, pz - rz * (W * 0.5 + 0.005), L * 0.88, winH1, 0.05, -rx, -rz);
            // Lower front & rear windshields
            _bGlassBox.pushE(px + fx * (L * 0.5 - 0.03), gy + 2.38, pz + fz * (L * 0.5 - 0.03), W * 0.91, winH1, 0.08, theta, 0, 0);
            _bGlassBox.pushColor(0.34, 0.42, 0.50);
            _bGlassBox.pushE(px - fx * (L * 0.5 - 0.03), gy + 2.38, pz - fz * (L * 0.5 - 0.03), W * 0.91, winH1, 0.08, theta, 0, 0);
            _bGlassBox.pushColor(0.30, 0.36, 0.44);

            if (dd) {
                // Upper deck window bands + front panoramic glass
                _bBusWin.pushFace(px + rx * (W * 0.5 + 0.005), gy + 3.45, pz + rz * (W * 0.5 + 0.005), L * 0.88, 1.06, 0.05, rx, rz);
                _bBusWin.pushFace(px - rx * (W * 0.5 + 0.005), gy + 3.45, pz - rz * (W * 0.5 + 0.005), L * 0.88, 1.06, 0.05, -rx, -rz);
                _bGlassBox.pushE(px + fx * (L * 0.5 - 0.03), gy + 3.45, pz + fz * (L * 0.5 - 0.03), W * 0.91, 1.06, 0.08, theta, 0, 0);
                _bGlassBox.pushColor(0.34, 0.42, 0.50);
            } else {
                // LED dot-matrix destination sign on front header
                _bBusDest.pushFace(px + fx * (L * 0.5 + 0.01), gy + (topY + 2.88) * 0.5, pz + fz * (L * 0.5 + 0.01), 1.95, 0.36, 0.05, fx, fz);
                _bBusDest.pushColor(1.25, 1.25, 1.25);
            }

            // Mirrors (wide bus arms)
            for (var ms:int = -1; ms <= 1; ms += 2) {
                _bDark.pushE(px + fx * (L * 0.47) + rx * ms * (W * 0.5 + 0.22), gy + 2.45, pz + fz * (L * 0.47) + rz * ms * (W * 0.5 + 0.22), 0.14, 0.34, 0.10, theta, 0, 0);
            }

            // Big bus tyres & flat alloy hubcap discs (mid & near)
            if (detail >= 1) {
                var wR:Number = 0.50, wW:Number = 0.30;
                var axleF:Number = L * 0.32, axleZ:Number = -L * 0.30;
                for (var a:int = 0; a < 4; a++) {
                    var fwd:Number = (a < 2) ? axleF : axleZ;
                    var side:Number = (a % 2 == 0) ? 1 : -1;
                    var wx:Number = px + fx * fwd + rx * side * (W * 0.5 - 0.13);
                    var wz:Number = pz + fz * fwd + rz * side * (W * 0.5 - 0.13);
                    pushTyreAndHub(wx, gy + wR, wz, theta, rx, rz, side, wW, wR, roll * 0.68);
                }
            }

            // Bus lamps (headlights, tall red tail bars, amber roof clearance dots)
            var nightLamp:Number = Math.max(0, Math.min(1, (_nightK - 0.15) / 0.6));
            for (var ls:int = -1; ls <= 1; ls += 2) {
                _bLamp.pushE(px + fx * (L * 0.5) + rx * ls * 0.86, gy + 0.86, pz + fz * (L * 0.5) + rz * ls * 0.86, 0.30, 0.22, 0.08, theta, 0, 0);
                _bLamp.pushColor(0.85 + nightLamp * 3.0, 0.88 + nightLamp * 2.7, 0.95 + nightLamp * 1.8);
                _bLamp.pushE(px - fx * (L * 0.5) + rx * ls * 1.0, gy + 1.15, pz - fz * (L * 0.5) + rz * ls * 1.0, 0.18, 0.46, 0.08, theta, 0, 0);
                if (_drawBrake) _bLamp.pushColor(3.8 + nightLamp * 2.4, 0.05, 0.04);
                else _bLamp.pushColor(0.90 + nightLamp * 2.8, 0.08, 0.06);
                _bLamp.pushE(px + fx * (L * 0.5) + rx * ls * 1.05, gy + topY - 0.10, pz + fz * (L * 0.5) + rz * ls * 1.05, 0.14, 0.10, 0.10, theta, 0, 0);
                _bLamp.pushColor(0.6 + nightLamp * 2.6, 0.35 + nightLamp * 1.2, 0.05);
            }
            // Front & rear bus plates (green NEV)
            _bPlateG.pushFace(px + fx * (L * 0.5 + 0.02), gy + 0.62, pz + fz * (L * 0.5 + 0.02), 0.46, 0.16, 0.04, fx, fz);
            _bPlateG.pushFace(px - fx * (L * 0.5 + 0.02), gy + 0.62, pz - fz * (L * 0.5 + 0.02), 0.46, 0.16, 0.04, -fx, -fz);

            // Headlight pool on asphalt
            if (nightLamp > 0.05) {
                _bPool.pushE(px + fx * (L * 0.5 + 4.8), gy + 0.045, pz + fz * (L * 0.5 + 4.8), W * 2.0, 1, 11.5, theta, 0, 0);
                _bPool.pushColor(0.22 * nightLamp, 0.20 * nightLamp, 0.13 * nightLamp);
            }
        }

        private function pushTyreAndHub(wx:Number, wy:Number, wz:Number, theta:Number,
                                       rx:Number, rz:Number, side:Number, wW:Number, wR:Number, rollAng:Number):void
        {
            _bWheel.pushE(wx, wy, wz, wW, wR * 2, wR * 2, theta, rollAng, 0);
            var ox:Number = wx + rx * side * (wW * 0.5 + 0.009);
            var oz:Number = wz + rz * side * (wW * 0.5 + 0.009);
            var yawOut:Number = Math.atan2(rx * side, rz * side);
            _bHub.pushE(ox, wy, oz, wR * 1.94, wR * 1.94, 1, yawOut, 0, side * rollAng);
        }

        private function writeWheels(px:Number, gy:Number, pz:Number, theta:Number,
                                     fx:Number, fz:Number, rx:Number, rz:Number,
                                     halfBase:Number, halfTrack:Number, wR:Number, wW:Number, roll:Number):void
        {
            for (var a:int = 0; a < 4; a++) {
                var fwd:Number = (a < 2) ? halfBase : -halfBase;
                var side:Number = (a % 2 == 0) ? 1 : -1;
                var wx:Number = px + fx * fwd + rx * side * halfTrack;
                var wz:Number = pz + fz * fwd + rz * side * halfTrack;
                pushTyreAndHub(wx, gy + wR, wz, theta, rx, rz, side, wW, wR, roll);
            }
        }

        private function commitAll():void
        {
            _bBody.commit(); _bCabin.commit(); _bGlassBox.commit(); _bDark.commit();
            _bWheel.commit(); _bHub.commit(); _bFasciaF.commit(); _bFasciaR.commit();
            _bPlateB.commit(); _bPlateG.commit(); _bTaxiDoor.commit(); _bTaxiSign.commit();
            _bBusWin.commit(); _bBusDest.commit(); _bLamp.commit();
            _bShadow.commit(); _bPool.commit();
        }
    }
}
