// Traffic -- the batch-23 vehicle fleet: 200 cars + 12 buses on the road graph.
//
// PORT OF: temp/refnew/slop/js/traffic.js (createTrafficSystem), with the
// constants of city-config.js (SIGNAL_TIMING), the fleet tables of cars.js
// (CAR_KINDS / BODY_SPECS / fleetStyles / FLEET_MIX) and the timing of
// vehicle-lights.js + the bus lamp/livery tables of bus.js. The sim runs on
// RoadNetwork (batch 23: lanes, stop lines, moves, cubic connectors).
//
// WHAT IS THE SAME AS THE REFERENCE:
//   * 200 cars (FLEET_MIX 20-slot cycle: 40 taxi, 54 sedan, 60 suv, 18 minivan,
//     10 pickup, 18 van; 4 NYPD cruisers i%50==6 || i%100==56, 8 green boro
//     cabs i%25==3) + 12 buses on avenues; v0 = 10 + (i%5)*0.9 / 8 + (i%3);
//   * CAR_DRIVER / BUS_DRIVER IDM (freeAcc / brake / stopAt), LOOKAHEAD 70,
//     bendSpeed = sqrt(aLat / curv), cautious cap 5 m/s at unsignalised
//     approaches and for police at a non-green light, accelerate()'s term
//     order (follow own lane, straddled lane, mayEnter stop line, target lane
//     through the junction, signal ahead, merging, yield pull-in, player,
//     spread), cap = sqrt(vt^2 + 5*max(0,d));
//   * mayEnter: signal red / amber-with-room-to-stop, box occupied by the
//     crossing group, lead vehicle yielding, bus tail swing, first-in-line
//     pull-in (yieldPoint on a two-way left turn, conn.len-3-half otherwise),
//     left turn against oncoming through/lefts, unsignalised right of way,
//     crosswalks (pedestrian checks are stubs until batch 24), room /
//     alongside / mergingAhead;
//   * MOBIL lane changes (changeLanes / laneSafe / laneAcc) on a laneTimer
//     of 0.4..0.7 s, straddle occupancy while dl > 0.5;
//   * occupancy: pooled {v, s} entries inserted sorted per lane, claim() into
//     the exit lane at the negative-relative position, node box[group] and
//     crossing[side] counters, edge through/lefts, touched lists cleared per
//     frame;
//   * steering (Stanley on the bend ahead plus the lateral offset, lock from
//     the lateral-acceleration limit, steer rate, slide clamp), body pitch and
//     roll springs (68 / 10.8), turn signals from dl/dlv and the planned turn;
//   * player avoidance: relateToPlayer / assess (2.2 s prediction at 0.1 s
//     steps, AVOID_MARGIN 0.5) / dodge (reach, clearTo, side bias) / react
//     (reaction 0.6..1.0 s, AVOID_HOLD 1.0 s);
//   * spawn / despawn: VEHICLE_RADIUS 380, NEAR_RADIUS 350, 4 respawn budget
//     per frame round-robin, 12 attempts, 100 m min radius (0 on a jump of
//     > 140 m), laneClear(v.half + 8), 25 m from an active player;
//   * lamp state: brake = acc < -0.8 || speed < 0.3, blink 0.8 s 50 % duty,
//     hazard while shaken; strobe timing fract(time*1.75 + phase*0.61803),
//     step(0.45, fract(t*6)).
//
// WHAT IS DIFFERENT (recorded in apps/nyc-m36/docs/threejs-gap.md §4):
//   * no dynamic lights: the 96 headlight SpotLights / 6 police PointLights
//     become emissive lamp boxes (TrafficRender), 90 m proxy LOD, contact-
//     shadow planes, sparks and the lofted bodies are not representable;
//   * no traffic-traffic or traffic-player rigid-body contacts: no swept SAT,
//     no shove / knock / spin, no crash hazard (the reference's collideTraffic
//     and collideWithPlayer). The player's drive-mode car stops on overlap;
//   * pedestrians: fallenGap / pedestrianOn / crosswalk occupancy are stubs
//     (batch 24 adds Crowd's walkers);
//   * lane change "room" uses the reference's own formula, mergingAhead and
//     alongside are ported; inOrder / pathClear are not needed on the grid;
//   * the reference's separate player entity is the drive-mode car here
//     (V key): one fleet vehicle is excluded from the pool while driven, and
//     endDrive() puts it back on the nearest lane.
package city
{
    import asaot.three.objects.Group;

    public class Traffic
    {
        public static const CAR_COUNT:int = 200;
        public static const BUS_COUNT:int = 12;

        // traffic.js:49-50
        public static const CAR_DRIVER:Object = { a: 2.0, b: 3.0, T: 1.2, s0: 2.0, aLat: 3.5, bMax: 8, grip: 8, lock: 0.6, steerRate: 0.3 };
        public static const BUS_DRIVER:Object = { a: 1.1, b: 2.5, T: 1.5, s0: 2.5, aLat: 2.0, bMax: 6, grip: 5, lock: 0.9, steerRate: 0.3 };

        // traffic.js:51-69
        private static const LOOKAHEAD:Number = 70;
        private static const AVOID_NOTICE:Number = 2.2;
        private static const AVOID_MARGIN:Number = 0.5;
        private static const AVOID_HOLD:Number = 1.0;
        private static const AVOID_STEP:Number = 0.1;
        private static const AVOID_REACH:Number = 3.6;
        private static const AVOID_SWITCH:Number = 1.0;
        private static const AVOID_TURN:Number = 1.2;
        private static const AVOID_BRAKE:Number = 1.5;
        private static const SPIN_FRICTION:Number = 6;
        private static const SHOVE_REACH:Number = 6;

        // traffic.js:84-86
        private static const VEHICLE_RADIUS:Number = 380;
        private static const NEAR_RADIUS:Number = 350;
        private static const VEHICLE_SPAWN_DISTANCE:Number = 250;

        // traffic.js:73-80 (CAR_KINDS)
        private static const CAR_KINDS:Object = {
            taxi:    { half: 2.25, halfWidth: 0.86, axle: 1.38, halfL: 2.18, mass: 1600 },
            sedan:   { half: 2.25, halfWidth: 0.86, axle: 1.38, halfL: 2.18, mass: 1600 },
            suv:     { half: 2.30, halfWidth: 0.92, axle: 1.40, halfL: 2.22, mass: 2100 },
            minivan: { half: 2.60, halfWidth: 0.92, axle: 1.52, halfL: 2.52, mass: 2000 },
            pickup:  { half: 2.86, halfWidth: 0.96, axle: 1.92, halfL: 2.78, mass: 2400 },
            van:     { half: 2.96, halfWidth: 0.95, axle: 1.80, halfL: 2.88, mass: 2700 }
        };

        // traffic.js:335-336
        private static const FLEET_MIX:Array = ["taxi", "sedan", "van", "sedan", "suv", "taxi", "suv", "minivan", "suv", "pickup",
                                                 "taxi", "sedan", "suv", "van", "suv", "taxi", "minivan", "sedan", "suv", "sedan"];

        private static const TAXI_YELLOW:uint = 0xffbe14;
        private static const BORO_GREEN:uint = 0x5cae3e;
        private static const POLICE_WHITE:uint = 0xf6f9fc;

        // Drive mode (V, batch 15 -- free roam of the player's own car). The
        // tuned bicycle-model constants are the demo's (not the reference's
        // controllers.js): they are kept so the V key behaves as before.
        private static const DRIVE_VMAX:Number = 24;
        private static const DRIVE_VREV:Number = -6;
        private static const DRIVE_ACCEL:Number = 4.6;
        private static const DRIVE_BRAKE:Number = 9.5;
        private static const DRIVE_COAST:Number = 2.0;
        private static const DRIVE_WHEELBASE:Number = 2.6;
        private static const DRIVE_STEER_MAX:Number = 0.55;
        private static const DRIVE_LAT_MAX:Number = 9.5;
        private static const DRIVE_STEER_RATE:Number = 3.2;
        private static const DRIVE_MARGIN:Number = 1.05;

        public var root:Group;

        // 0..1 of the fleet actually drawn this frame (the tail is trimmed).
        public var density:Number = 1;

        // Drive mode (V): one fleet car driven by the player.
        public var driveActive:Boolean = false;
        public var driveThrottle:Number = 0;
        public var driveSteer:Number = 0;
        private var _driveCar:int = -1;
        private var _driveV:Number = 0;
        private var _driveX:Number = 0;
        private var _driveZ:Number = 0;
        private var _driveHeading:Number = 0;
        private var _driveSteer:Number = 0;

        private var _data:CityData;
        private var _net:RoadNetwork;
        private var _render:TrafficRender;
        private var _vehs:Array = new Array();
        private var _cursor:int = 0;
        private var _rnd:uint = 0x9e3779b9;
        private var _clock:Number = 0;
        private var _avePhase:String = "green";
        private var _stPhase:String = "red";

        // focus + view
        private var _focusX:Number = 0;
        private var _focusZ:Number = 140;
        private var _lastFocusX:Number = 1e9;
        private var _lastFocusZ:Number = 1e9;
        private var _hasView:Boolean = false;
        private var _camX:Number = 0;
        private var _camY:Number = 10;
        private var _camZ:Number = 140;
        private var _camFx:Number = 0;
        private var _camFy:Number = 0;
        private var _camFz:Number = 1;
        private var _camRx:Number = -1;
        private var _camRy:Number = 0;
        private var _camRz:Number = 0;
        private var _camUx:Number = 0;
        private var _camUy:Number = 1;
        private var _camUz:Number = 0;
        private var _tanH:Number = 0.7;
        private var _tanV:Number = 0.5;

        private var _nearEdges:Array = new Array();
        private var _nearSignals:Array = new Array();

        // Batch 24: pedestrian-system hooks (reference traffic.js:527-598, 986-1035).
        public static const MOVER_RADIUS:Number = 80;
        public var crowd:Crowd = null;
        // Batch 27: audio collision listener (reference trafficSystem
        // .setCollisionListener): fired when the driven car hits a fleet car.
        public var onCollision:Function = null;
        private var _aveWalk:Boolean = true;
        private var _stWalk:Boolean = false;
        private var _movers:Array = new Array();
        private var _moverPool:Array = new Array();
        private var _playerMover:PedMover = null;
        private var _lastJump:Boolean = false;
        // Batch 25: the player entity is now the player-mode controller (person /
        // car / cyclist / helicopter), fed from NycM36 every frame instead of the
        // drive-mode fleet car.
        private var _extPlayer:Boolean = false;
        private var _nearX:Number = 1e9;
        private var _nearZ:Number = 1e9;

        // occupancy pool (traffic.js:646-660)
        private var _pool:Array = new Array();
        private var _poolUsed:int = 0;
        private var _filled:Array = new Array();
        private var _touchedNodes:Array = new Array();
        private var _touchedEdges:Array = new Array();

        // player entity as seen by the AI (drive-mode car)
        private var _playerActive:Boolean = false;
        private var _px:Number = 0;
        private var _pz:Number = 0;
        private var _pfx:Number = 0;
        private var _pfz:Number = 1;
        private var _pyawRate:Number = 0;
        private var _pvx:Number = 0;
        private var _pvz:Number = 0;
        private var _pSpeed:Number = 0;
        private var _lastPlayerHeading:Number = 0;
        private var _playerHasHeading:Boolean = false;
        private var _pHalfW:Number = 0.86;
        private var _pHalfL:Number = 2.18;

        // free-roam road rectangles (drive mode)
        private var _roadX0:Vector.<Number> = new Vector.<Number>();
        private var _roadX1:Vector.<Number> = new Vector.<Number>();
        private var _roadZ0:Vector.<Number> = new Vector.<Number>();
        private var _roadZ1:Vector.<Number> = new Vector.<Number>();

        // scratch
        private var _at:TPoint = new TPoint();
        private var _bendA:TPoint = new TPoint();
        private var _bendB:TPoint = new TPoint();
        private var _corner:TPoint = new TPoint();
        private var _course:TPoint = new TPoint();
        private var _weights:Array = new Array();
        private var _weapon:Object = null;

        // danger record (assess -> dodge)
        private var _dTime:Number = 1e9;
        private var _dFront:Boolean = true;
        private var _dCrossing:Boolean = false;
        private var _dLo:Number = 0;
        private var _dHi:Number = 0;

        // mergingAhead result
        private var _mergerV:TVeh = null;
        private var _mergerS:Number = 0;

        private static var _styles:Object = null;
        private static var _invSqrtABcar:Number = 1 / Math.sqrt(2.0 * 3.0);
        private static var _invSqrtABbus:Number = 1 / Math.sqrt(1.1 * 2.5);

        public function Traffic(data:CityData, signalNodes:Vector.<Number> = null)
        {
            _data = data;
            _net = new RoadNetwork(data, signalNodes);
            _render = new TrafficRender();
            root = _render.group;
            buildRoadRects();
            createFleet();
        }

        // ------------------------------------------------------------ fleet

        private static function srgbToLinear(c:Number):Number
        {
            return (c < 0.04045) ? c * 0.0773993808 : Math.pow((c + 0.055) / 1.055, 2.4);
        }

        // cars.js:1497-1500
        public static function carStyleCode(livery:int, metallic:int, trim:int, wheel:int, seed:int = 0):int
        {
            return (livery & 7) | ((metallic & 1) << 3) | ((trim & 3) << 4) | ((wheel & 3) << 6) | ((seed & 255) << 8);
        }

        // traffic.js:266-331 fleetStyles: [hex, style] per kind.
        private static function styles():Object
        {
            if (_styles != null) return _styles;
            var o:Object = {};
            o["sedan"] = [
                [0x12151a, carStyleCode(3, 0, 1, 1)], [0x161a20, carStyleCode(3, 1, 2, 2)],
                [0xf2f4f7, carStyleCode(0, 0, 0, 0)], [0xe6eaef, carStyleCode(4, 1, 2, 2)],
                [0xc8d0d8, carStyleCode(0, 1, 1, 0)], [0x9aa2ac, carStyleCode(0, 1, 0, 1)],
                [0x52575e, carStyleCode(0, 1, 0, 2)], [0x363b42, carStyleCode(0, 1, 2, 3)],
                [0x1c2026, carStyleCode(0, 1, 1, 0)], [0x1d3b6c, carStyleCode(0, 1, 1, 1)],
                [0x285086, carStyleCode(4, 1, 2, 2)], [0x741d22, carStyleCode(0, 1, 1, 0)]
            ];
            o["suv"] = [
                [0x101318, carStyleCode(3, 0, 1, 1)], [0x171b22, carStyleCode(3, 1, 2, 3)],
                [0xf0f3f7, carStyleCode(0, 1, 1, 0)], [0xe4e8ed, carStyleCode(4, 0, 2, 2)],
                [0x3a434d, carStyleCode(0, 1, 0, 2)], [0x5c636b, carStyleCode(0, 1, 1, 1)],
                [0xbec6cf, carStyleCode(0, 1, 1, 0)], [0x181c22, carStyleCode(0, 1, 0, 3)],
                [0x20385c, carStyleCode(0, 1, 1, 1)], [0x28382e, carStyleCode(0, 1, 0, 0)],
                [0x682024, carStyleCode(4, 1, 2, 2)], [0x787670, carStyleCode(0, 0, 2, 3)]
            ];
            o["minivan"] = [
                [0x111419, carStyleCode(3, 1, 1, 1)], [0xf0f2f5, carStyleCode(0, 1, 1, 0)],
                [0xaab2bb, carStyleCode(0, 1, 0, 1)], [0x4a5058, carStyleCode(0, 1, 0, 2)],
                [0x1a1d22, carStyleCode(0, 1, 2, 3)], [0x26354f, carStyleCode(0, 1, 1, 0)],
                [0xe9ecef, carStyleCode(0, 0, 0, 1)], [0x5a1f24, carStyleCode(0, 1, 1, 0)]
            ];
            o["pickup"] = [
                [0x14171b, carStyleCode(0, 1, 1, 1)], [0xf2f3f5, carStyleCode(0, 0, 1, 0)],
                [0x9da4ab, carStyleCode(0, 1, 0, 2)], [0x3d434a, carStyleCode(0, 1, 2, 3)],
                [0x1e2f4f, carStyleCode(0, 1, 1, 1)], [0x8f1a1d, carStyleCode(0, 0, 2, 3)],
                [0xf2f3f5, carStyleCode(0, 0, 2, 3)], [0x2c3a30, carStyleCode(0, 1, 0, 0)]
            ];
            o["van"] = [
                [0xf4f5f6, carStyleCode(0, 0, 2, 0)], [0xeef0f2, carStyleCode(0, 0, 2, 3)],
                [0xb9c0c7, carStyleCode(0, 1, 2, 0)], [0xf4f5f6, carStyleCode(0, 0, 0, 1)],
                [0x8e959c, carStyleCode(0, 0, 2, 3)], [0xf0f1f2, carStyleCode(0, 0, 2, 3)],
                [0x15181c, carStyleCode(0, 1, 2, 3)], [0xf4f5f6, carStyleCode(0, 0, 2, 0)],
                [0x1f3354, carStyleCode(0, 0, 2, 0)], [0xf4f5f6, carStyleCode(0, 0, 2, 1)],
                [0x9b1c1f, carStyleCode(0, 0, 2, 0)]
            ];
            _styles = o;
            return o;
        }

        private function nextRandom():Number
        {
            _rnd = (_rnd * 1664525 + 1013904223) >>> 0;
            return _rnd / 4294967296;
        }

        private function setLin3(v:TVeh, which:int, hex:uint):void
        {
            var r:Number = srgbToLinear(((hex >> 16) & 255) / 255);
            var g:Number = srgbToLinear(((hex >> 8) & 255) / 255);
            var b:Number = srgbToLinear((hex & 255) / 255);
            if (which == 0) { v.paintR = r; v.paintG = g; v.paintB = b; }
            else if (which == 1) { v.roofR = r; v.roofG = g; v.roofB = b; }
            else if (which == 2) { v.hubR = r; v.hubG = g; v.hubB = b; }
            else { v.glassR = r; v.glassG = g; v.glassB = b; }
        }

        private function applyPaint(v:TVeh, paintHex:uint, style:int, isPolice:Boolean):void
        {
            setLin3(v, 0, paintHex);
            var livery:int = style & 7;
            var trim:int = (style >> 4) & 3;
            var wheel:int = (style >> 6) & 3;
            var twoTone:Boolean = livery == 4 || trim == 3;
            setLin3(v, 1, twoTone ? 0x111418 : paintHex);
            var hubHex:uint = isPolice ? 0x181b1f : ((trim == 2 || wheel == 3) ? 0x4a5058 : 0xd8e0e8);
            setLin3(v, 2, hubHex);
            var privacy:Boolean = v.bodyType == "suv" || v.bodyType == "minivan";
            setLin3(v, 3, privacy ? 0x2b3138 : 0x46627a);
        }

        private function createFleet():void
        {
            var i:int;
            var counts:Object = { taxi: 0, sedan: 0, suv: 0, minivan: 0, pickup: 0, van: 0 };
            var st:Object = styles();
            var policeIdx:int = 0;
            for (i = 0; i < CAR_COUNT; i++)
            {
                var isPolice:Boolean = (i % 50) == 6 || (i % 100) == 56;
                var isBoro:Boolean = !isPolice && (i % 25) == 3;
                var bodyType:String = String(FLEET_MIX[i % FLEET_MIX.length]);
                if (isPolice) bodyType = (i % 100) == 56 ? "suv" : "sedan";
                else if (isBoro) bodyType = (i % 2) == 0 ? "suv" : "sedan";
                var paintHex:uint;
                var style:int;
                if (bodyType == "taxi")
                {
                    paintHex = TAXI_YELLOW;
                    style = carStyleCode(0, 0, 0, i % 2);
                }
                else if (isPolice)
                {
                    paintHex = POLICE_WHITE;
                    style = carStyleCode(1, 0, 2, 3);
                }
                else if (isBoro)
                {
                    paintHex = BORO_GREEN;
                    style = carStyleCode(2, 0, 0, 0);
                }
                else
                {
                    var pal:Array = st[bodyType] as Array;
                    var entry:Array = pal[(int(counts[bodyType]) % pal.length)] as Array;
                    paintHex = uint(entry[0]);
                    style = int(entry[1]);
                }
                counts[bodyType] = int(counts[bodyType]) + 1;

                var kind:Object = CAR_KINDS[bodyType] as Object;
                var v:TVeh = new TVeh();
                v.index = i;
                v.bus = false;
                v.half = Number(kind["half"]);
                v.halfWidth = Number(kind["halfWidth"]);
                v.axle = Number(kind["axle"]);
                v.halfL = Number(kind["halfL"]);
                v.mass = Number(kind["mass"]);
                v.driver = CAR_DRIVER;
                v.v0 = 10 + (i % 5) * 0.9;
                v.kind = bodyType;
                v.bodyType = bodyType;
                v.isPolice = isPolice;
                v.isBoro = isBoro;
                v.style = style;
                v.variant = isPolice ? policeIdx++ : 0;
                v.laneTimer = nextRandom() * 0.5;
                v.blinkPhase = nextRandom() * 0.8;
                v.reaction = 0.6 + nextRandom() * 0.4;
                v.wheelSpin = nextRandom() * Math.PI * 2;
                v.tz = 1;
                applyPaint(v, paintHex, style, isPolice);
                _vehs.push(v);
            }
            for (i = 0; i < BUS_COUNT; i++)
            {
                var b:TVeh = new TVeh();
                b.index = CAR_COUNT + i;
                b.bus = true;
                b.half = 6.1;
                b.halfWidth = 1.3;
                b.axle = 3.6;
                b.halfL = 5.72;
                b.mass = 12000;
                b.driver = BUS_DRIVER;
                b.v0 = 8 + (i % 3);
                b.kind = "bus";
                b.bodyType = "bus";
                b.variant = i;
                b.laneTimer = nextRandom() * 0.5;
                b.blinkPhase = nextRandom() * 0.8;
                b.reaction = 0.6 + nextRandom() * 0.4;
                b.wheelSpin = nextRandom() * Math.PI * 2;
                b.tz = 1;
                // bus.js liveries: slot = variant % 4 (0/2 MTA blue+gold, 1 SBS cyan, 3 legacy white+blue)
                var slot4:int = i % 4;
                var bodyHex:uint = 0x16358a;
                var accentHex:uint = 0xf0b21a;
                if (slot4 == 1) { bodyHex = 0x1a88e0; accentHex = 0x1fb8d0; }
                else if (slot4 == 3) { bodyHex = 0xedf1f6; accentHex = 0x0055b3; }
                setLin3(b, 0, bodyHex);
                setLin3(b, 1, accentHex);
                setLin3(b, 2, 0x181c22);
                setLin3(b, 3, 0x33414c);
                _vehs.push(b);
            }
        }

        // ------------------------------------------------------------ view / focus

        public function setFocus(x:Number, z:Number):void
        {
            _focusX = x;
            _focusZ = z;
        }

        // Camera pose for the view test (visible / nearView): position, look-at
        // target, vertical fov (radians) and aspect. Mirrors updateView()'s use.
        public function setCamera(x:Number, y:Number, z:Number, tx:Number, ty:Number, tz:Number,
                                  fovY:Number, aspect:Number):void
        {
            _hasView = true;
            _camX = x;
            _camY = y;
            _camZ = z;
            var fx:Number = tx - x;
            var fy:Number = ty - y;
            var fz:Number = tz - z;
            var l:Number = Math.sqrt(fx * fx + fy * fy + fz * fz);
            if (l < 1e-6) l = 1;
            fx /= l; fy /= l; fz /= l;
            _camFx = fx; _camFy = fy; _camFz = fz;
            // right = normalize(cross(up, f)) with up = (0,1,0) sign per three.js:
            // r = (-fz, 0, fx) normalized
            var rl:Number = Math.sqrt(fz * fz + fx * fx);
            if (rl < 1e-6) { _camRx = 1; _camRy = 0; _camRz = 0; }
            else { _camRx = -fz / rl; _camRy = 0; _camRz = fx / rl; }
            // up' = cross(r, f)
            _camUx = _camRy * fz - _camRz * fy;
            _camUy = _camRz * fx - _camRx * fz;
            _camUz = _camRx * fy - _camRy * fx;
            _tanV = Math.tan(fovY * 0.5);
            _tanH = _tanV * aspect;
        }

        // Side planes only (as the reference's visible()): behind the camera or
        // outside the cone cannot be seen.
        private function visible(x:Number, z:Number, r:Number):Boolean
        {
            if (!_hasView) return false;
            var dx:Number = x - _camX;
            var dy:Number = -_camY;
            var dz:Number = z - _camZ;
            var depth:Number = dx * _camFx + dy * _camFy + dz * _camFz;
            if (depth < -r) return false;
            var px:Number = dx * _camRx + dy * _camRy + dz * _camRz;
            var limH:Number = depth * _tanH + r;
            if (px > limH || px < -limH) return false;
            var py:Number = dx * _camUx + dy * _camUy + dz * _camUz;
            var limV:Number = depth * _tanV + r;
            if (py > limV || py < -limV) return false;
            return true;
        }

        private function nearView(x:Number, z:Number, radius:Number, distance:Number):Boolean
        {
            if (!_hasView) return false;
            var dx:Number = x - _camX;
            var dz:Number = z - _camZ;
            if (Math.sqrt(dx * dx + _camY * _camY + dz * dz) >= distance) return false;
            return visible(x, z, radius);
        }

        private function refreshNear():void
        {
            var dxn:Number = _focusX - _nearX;
            var dzn:Number = _focusZ - _nearZ;
            if (Math.sqrt(dxn * dxn + dzn * dzn) < 40) return;
            _nearX = _focusX;
            _nearZ = _focusZ;
            _nearEdges.length = 0;
            _nearSignals.length = 0;
            var i:int;
            var r2:Number = NEAR_RADIUS * NEAR_RADIUS;
            for (i = 0; i < _net.edges.length; i++)
            {
                var e:TRoadEdge = _net.edges[i] as TRoadEdge;
                var along:Number = (_focusX - e.sx) * e.dx + (_focusZ - e.sz) * e.dz;
                if (along < 0) along = 0;
                else if (along > e.len) along = e.len;
                var dx:Number = e.sx + e.dx * along - _focusX;
                var dz:Number = e.sz + e.dz * along - _focusZ;
                if (dx * dx + dz * dz < r2) _nearEdges.push(e);
            }
            for (i = 0; i < _net.nodes.length; i++)
            {
                var n:TRoadNode = _net.nodes[i] as TRoadNode;
                var ddx:Number = n.x - _focusX;
                var ddz:Number = n.z - _focusZ;
                if (n.signal && ddx * ddx + ddz * ddz < r2) _nearSignals.push(n);
            }
        }

        // ------------------------------------------------------------ occupancy

        private function touchNode(n:TRoadNode):TRoadNode
        {
            if (!n.touched)
            {
                n.touched = true;
                _touchedNodes.push(n);
            }
            return n;
        }

        private function touchEdge(e:TRoadEdge):TRoadEdge
        {
            if (!e.touched)
            {
                e.touched = true;
                _touchedEdges.push(e);
            }
            return e;
        }

        private function occupy(list:Array, v:TVeh, s:Number):void
        {
            var o:TOcc;
            if (_poolUsed < _pool.length) o = _pool[_poolUsed] as TOcc;
            else { o = new TOcc(); _pool.push(o); }
            _poolUsed++;
            o.v = v;
            o.s = s;
            if (list.length == 0) _filled.push(list);
            list.push(o);
            var k:int = list.length - 1;
            while (k > 0 && Number((list[k - 1] as TOcc).s) > s)
            {
                list[k] = list[k - 1];
                list[k - 1] = o;
                k--;
            }
        }

        private function straddle(v:TVeh):int
        {
            if (v.conn != null) return 0;
            if (v.dl > 0.5 && v.lane + 1 < v.edge.lanes.length) return 1;
            if (v.dl < -0.5 && v.lane > 0) return -1;
            return 0;
        }

        private function claim(v:TVeh):void
        {
            if (v.claimed) return;
            v.claimed = true;
            var e:TRoadEdge = v.edge;
            var f:TRoadEdge = v.move.to;
            var nd:TRoadNode = touchNode(e.to);
            nd.box[e.axisIndex] = int(nd.box[e.axisIndex]) + 1;
            if (v.conn == null || v.cs < v.half + 2.5) nd.crossing[e.inSide] = int(nd.crossing[e.inSide]) + 1;
            if (v.move.turn != "L") touchEdge(e).through++;
            if (!v.yielding) cross(v);
            var pos:Number;
            if (v.conn != null) pos = v.cs - v.conn.len;
            else pos = v.s - e.len - _net.connector(e, v.lane, f, v.out).len;
            occupy(f.occ[v.out] as Array, v, pos);
        }

        private function cross(v:TVeh):void
        {
            var e:TRoadEdge = v.edge;
            if (v.move.turn == "L") touchEdge(e).lefts++;
            var nd:TRoadNode = touchNode(e.to);
            nd.crossing[v.move.to.outSide] = int(nd.crossing[v.move.to.outSide]) + 1;
            v.yielding = false;
        }

        private function buildOccupancy():void
        {
            var i:int;
            for (i = 0; i < _filled.length; i++) (_filled[i] as Array).length = 0;
            _filled.length = 0;
            _poolUsed = 0;
            for (i = 0; i < _touchedNodes.length; i++)
            {
                var n:TRoadNode = _touchedNodes[i] as TRoadNode;
                n.box[0] = 0; n.box[1] = 0;
                n.crossing[0] = 0; n.crossing[1] = 0; n.crossing[2] = 0; n.crossing[3] = 0;
                n.touched = false;
            }
            _touchedNodes.length = 0;
            for (i = 0; i < _touchedEdges.length; i++)
            {
                var te:TRoadEdge = _touchedEdges[i] as TRoadEdge;
                te.through = 0;
                te.lefts = 0;
                te.touched = false;
            }
            _touchedEdges.length = 0;
            var vn:int = _vehs.length;
            for (i = 0; i < vn; i++)
            {
                var v:TVeh = _vehs[i] as TVeh;
                if (driveActive && i == _driveCar) { v.claimed = false; continue; }
                var e:TRoadEdge = v.edge;
                v.claimed = false;
                if (e == null) continue;
                if (v.conn == null)
                {
                    occupy(e.occ[v.lane] as Array, v, v.s);
                    var side:int = straddle(v);
                    if (side != 0) occupy(e.occ[v.lane + side] as Array, v, v.s);
                    if (v.commit == e.to && v.move != null) claim(v);
                    if (v.s < v.half)
                    {
                        var fromN:TRoadNode = touchNode(e.from);
                        fromN.crossing[e.outSide] = int(fromN.crossing[e.outSide]) + 1;
                    }
                }
                else
                {
                    claim(v);
                    occupy(e.occ[v.lane] as Array, v, e.len + v.cs);
                }
            }
        }

        private function ahead(list:Array, s:Number, v:TVeh):TOcc
        {
            var i:int;
            for (i = 0; i < list.length; i++)
            {
                var o:TOcc = list[i] as TOcc;
                if (o.s > s && o.v != v) return o;
            }
            return null;
        }

        private function leadOf(list:Array):TOcc
        {
            var k:int;
            for (k = list.length - 1; k >= 0; k--)
            {
                var o:TOcc = list[k] as TOcc;
                if (o.v.conn == null || o.s < 0) return o;
            }
            return null;
        }

        private function boxBusy(n:TRoadNode, g:int):Boolean
        {
            var k:int;
            for (k = 0; k < n.box.length; k++)
            {
                if (k != g && int(n.box[k]) > 0) return true;
            }
            return false;
        }

        private function phaseOf(e:TRoadEdge):String
        {
            return e.axisIndex == 0 ? _avePhase : _stPhase;
        }

        private function laneCoord(e:TRoadEdge, i:int):Number
        {
            return e.x0 * e.rx + e.z0 * e.rz + Number(e.lanes[i]);
        }

        // ------------------------------------------------------------ IDM

        private function freeAcc(v:TVeh):Number
        {
            var a:Number = Number(v.driver["a"]);
            var ratio:Number = v.speed / v.v0;
            return a * (1 - ratio * ratio * ratio * ratio);
        }

        private function brake(v:TVeh, gap:Number, speed:Number, s0:Number = -1, T:Number = -1):Number
        {
            var a:Number = Number(v.driver["a"]);
            var b:Number = Number(v.driver["b"]);
            if (s0 < 0) s0 = Number(v.driver["s0"]);
            if (T < 0) T = Number(v.driver["T"]);
            var desired:Number = s0 + Math.max(0, v.speed * T + (v.speed * (v.speed - speed)) / (2 * Math.sqrt(a * b)));
            var g:Number = gap < 0.1 ? 0.1 : gap;
            var r:Number = desired / g;
            return -a * r * r;
        }

        private function stopAt(v:TVeh, d:Number, s0:Number = 1):Number
        {
            return brake(v, d, 0, s0, 0);
        }

        private function follow(v:TVeh, list:Array, s:Number):Number
        {
            var o:TOcc = ahead(list, s, v);
            if (o == null) return 0;
            var gap:Number = o.s - o.v.half - s - v.half;
            if (gap > LOOKAHEAD) return 0;
            if (gap < v.gap)
            {
                v.gap = gap;
                v.leaderSpeed = o.v.speed;
            }
            return brake(v, gap, o.v.speed);
        }

        private function canStopBefore(v:TVeh, d:Number):Boolean
        {
            return freeAcc(v) + stopAt(v, d) > -Number(v.driver["b"]);
        }

        private function signalAhead(v:TVeh, f:TRoadEdge, d:Number):Number
        {
            if (v.isPolice || !f.to.signal || d > LOOKAHEAD) return 0;
            var phase:String = phaseOf(f);
            if (phase == "green" || (phase == "amber" && !canStopBefore(v, d))) return 0;
            return stopAt(v, d);
        }

        private function bendSpeed(v:TVeh, c:TRoadCurve):Number
        {
            var k:Number = c.curv > 1e-3 ? c.curv : 1e-3;
            return Math.sqrt(Number(v.driver["aLat"]) / k);
        }

        // ------------------------------------------------------------ moves / lanes

        private function nearestLane(m:TRoadMove, lane:int):int
        {
            var best:int = -1;
            var i:int;
            for (i = 0; i < m.out.length; i++)
            {
                if (int(m.out[i]) >= 0 && (best < 0 || Math.abs(i - lane) < Math.abs(best - lane))) best = i;
            }
            return best;
        }

        private function chooseMove(v:TVeh, fromLane:Boolean):TRoadMove
        {
            var e:TRoadEdge = v.edge;
            var moves:Array = e.moves;
            if (moves.length == 0) return null;
            var total:Number = 0;
            var k:int;
            for (k = 0; k < moves.length; k++)
            {
                var m:TRoadMove = moves[k] as TRoadMove;
                var w:Number = m.turn == "S" ? (v.bus ? 8 : 3) : 1;
                if (v.bus && m.turn != "S" && m.to.lanes.length < 2) w *= 0.05;
                if (fromLane)
                {
                    if (int(m.out[v.lane]) < 0) w = 0;
                }
                else if (Math.abs(nearestLane(m, v.lane) - v.lane) * 22 > e.len - v.s)
                {
                    w *= 0.02;
                }
                _weights[k] = w;
                total += w;
            }
            var r:Number = nextRandom() * total;
            var pick:TRoadMove = null;
            for (k = 0; k < moves.length; k++)
            {
                if (Number(_weights[k]) <= 0) continue;
                pick = moves[k] as TRoadMove;
                r -= Number(_weights[k]);
                if (r < 0) break;
            }
            if (pick == null && fromLane) return chooseMove(v, false);
            return pick != null ? pick : (moves[0] as TRoadMove);
        }

        // ------------------------------------------------------------ right of way

        private function canStop(o:TOcc, a:TRoadEdge, impatient:Boolean):Boolean
        {
            var sp:Number = o.v.speed;
            if (sp < 0.5) return true;
            var d:Number = a.len - o.s - o.v.half;
            return impatient ? canStopBefore(o.v, d) : d > (sp * sp) / 5 + sp + 3;
        }

        private function yieldOncoming(o:TRoadEdge, impatient:Boolean, v:TVeh):Boolean
        {
            if (o == null) return false;
            if (o.through > 0) return true;
            var red:Boolean = o.to.signal && phaseOf(o) == "red";
            var li:int;
            for (li = 0; li < o.occ.length; li++)
            {
                var lead:TOcc = leadOf(o.occ[li] as Array);
                if (lead == null) continue;
                if (lead.v.edge == o && lead.v.move != null && lead.v.move.turn == "L") continue;
                if (red && !lead.v.isPolice) continue;
                if (!canStop(lead, o, impatient)) return true;
                var u:TVeh = lead.v;
                var j:int = -1;
                if (u.edge == o && u.move != null) j = int(u.move.out[u.lane]);
                if (v != null && v.wait > 0 && u.wait > v.wait && j >= 0 && o.len - lead.s - u.half < 2 && room(u.move.to, j, u)) return true;
            }
            return false;
        }

        private function yieldPoint(v:TVeh, c:TRoadCurve, e:TRoadEdge):Number
        {
            var cs:Number = 0;
            while (cs < c.len)
            {
                RoadNetwork.curvePoint(c, cs + v.half, _corner);
                var x:Number = _corner.x + _corner.dz * v.halfWidth;
                var z:Number = _corner.z - _corner.dx * v.halfWidth;
                if ((x - e.x0) * e.rx + (z - e.z0) * e.rz < 0.3) break;
                cs += 0.5;
            }
            return cs - 0.5;
        }

        private function yieldToCrossTraffic(v:TVeh, n:TRoadNode):Boolean
        {
            var ai:int;
            for (ai = 0; ai < n.inEdges.length; ai++)
            {
                var a:TRoadEdge = n.inEdges[ai] as TRoadEdge;
                if (n.signal ? a.axisIndex == v.edge.axisIndex : a.axisIndex != 0) continue;
                var li:int;
                for (li = 0; li < a.occ.length; li++)
                {
                    var lead:TOcc = leadOf(a.occ[li] as Array);
                    if (lead != null && !canStop(lead, a, !n.signal && v.wait > 8)) return true;
                }
            }
            return false;
        }

        private function timeTo(v:TVeh, dist:Number):Number
        {
            var sp:Number = Math.sqrt(Number(v.driver["a"]) * dist / 2);
            var m:Number = v.speed > sp ? v.speed : sp;
            if (m < 0.1) m = 0.1;
            return dist / m;
        }

        // Batch 24 (traffic.js:986-1035): the walk signal, mayCross, and the
        // pedestrian-on-crosswalk test used by mayEnter / pedsOut. The walker lists
        // are maintained by Crowd on every TRoadNode (n.walkers / n.curb).
        public function walkOn(side:int):Boolean
        {
            return side >= 2 ? _stWalk : _aveWalk;
        }

        // Reference traffic.js:992-1005.
        public function mayCross(p:Ped):Boolean
        {
            var n:TRoadNode = p.node;
            if (n == null) return false;
            if (!walkOn(p.side) || int(n.crossing[p.side]) > 0) return false;
            var e:TRoadEdge = n.approach[p.side] as TRoadEdge;
            if (e == null) return true;
            var li:int;
            for (li = 0; li < e.occ.length; li++)
            {
                var lead:TOcc = leadOf(e.occ[li] as Array);
                if (lead != null && !canStop(lead, e, true)) return false;
            }
            return true;
        }

        // Reference traffic.js:1015-1029.
        private function pedestrianOn(n:TRoadNode, side:int, coord:Number, t0:Number, t1:Number, onIt:Boolean = false):Boolean
        {
            if (n == null || n.walkers == null || n.walkers.length == 0) return false;
            var list:Array = n.walkers;
            var i:int;
            for (i = 0; i < list.length; i++)
            {
                var p:Ped = list[i] as Ped;
                if (p.side != side || (onIt && p.waiting)) continue;
                var toGo:Number = (coord - p.coord) * p.dir;
                var avoiding:Boolean = _clock < p.avoidUntil;
                var avSpeed:Number = avoiding ? p.avoidSpeed : 0;
                var fast:Number = Math.max(p.speed, Math.max(p.v, avSpeed));
                var slow:Number = avoiding ? Math.min(p.speed, Math.min(p.v, p.avoidSpeed)) : p.speed;
                if (slow < 0.1) slow = 0.1;
                if (p.waiting || ((toGo + 2.6) / slow > t0 && (toGo - 2.6) / fast < t1)) return true;
            }
            return false;
        }

        // Reference traffic.js:1034.
        private function pedsOut(v:TVeh, d:Number):Boolean
        {
            if (d <= 0) return false;
            return pedestrianOn(v.edge.to, v.move.to.outSide, laneCoord(v.move.to, v.out), timeTo(v, d),
                                timeTo(v, d + 3 + 2 * v.half), !v.yielding);
        }

        // Gap to anyone knocked down ahead in v's way (traffic.js:1039-1053).
        private function fallenGap(v:TVeh):Number
        {
            var gap:Number = 1e9;
            if (crowd == null) return gap;
            var list:Array = crowd.fallen;
            var n:int = list.length;
            if (n == 0) return gap;
            var fx:Number = Math.sin(v.yaw);
            var fz:Number = Math.cos(v.yaw);
            var i:int;
            for (i = 0; i < n; i++)
            {
                var fp:Ped = list[i] as Ped;
                var dx:Number = fp.x - v.x;
                var dz:Number = fp.z - v.z;
                var ahead:Number = dx * fx + dz * fz;
                if (ahead < 0 || ahead > LOOKAHEAD) continue;
                var side:Number = dz * fx - dx * fz;
                if (side < 0) side = -side;
                if (side > v.halfWidth + 1.1) continue;
                var g:Number = ahead - v.half - 1.1;
                if (g < gap) gap = g;
            }
            return gap;
        }

        private function holdsOn(v:TVeh, peds:Boolean):Boolean
        {
            return peds || (v.move.turn == "L" && yieldOncoming(v.edge.opposite, false, null));
        }

        private function precedence(u:TVeh, s:Number):Number
        {
            return s + u.half;
        }

        private function room(f:TRoadEdge, j:int, v:TVeh):Boolean
        {
            var free:Number = f.len - 1;
            var list:Array = f.occ[j] as Array;
            var k:int;
            for (k = 0; k < list.length; k++)
            {
                var o:TOcc = list[k] as TOcc;
                if (o.v == v) continue;
                if (o.s - o.v.half < f.len) free -= 2 * o.v.half + Number(o.v.driver["s0"]);
            }
            var ins:Array = f.from.inEdges;
            var ai:int;
            for (ai = 0; ai < ins.length; ai++)
            {
                var a:TRoadEdge = ins[ai] as TRoadEdge;
                var la:int;
                for (la = 0; la < a.occ.length; la++)
                {
                    var oo:TOcc = leadOf(a.occ[la] as Array);
                    if (oo == null) continue;
                    var u:TVeh = oo.v;
                    if (u.claimed || u.move == null) continue;
                    if (u.move.to != f || int(u.move.out[u.lane]) != j) continue;
                    var aheadIt:Boolean;
                    if (a == v.edge) aheadIt = precedence(u, oo.s) > precedence(v, v.s);
                    else aheadIt = u.wait > v.wait;
                    if (aheadIt) free -= 2 * u.half + Number(u.driver["s0"]);
                }
            }
            var need:Number = 2 * v.half + 0.5;
            var cap:Number = f.len - 1;
            if (need > cap) need = cap;
            return free >= need;
        }

        private function alongside(f:TRoadEdge, j:int, v:TVeh, vs:Number, turn:Boolean):Boolean
        {
            var kmin:int = j - 1;
            if (kmin < 0) kmin = 0;
            var kmax:int = j + 1;
            if (kmax > f.lanes.length - 1) kmax = f.lanes.length - 1;
            var k:int;
            for (k = kmin; k <= kmax; k++)
            {
                var list:Array = f.occ[k] as Array;
                var oi:int;
                for (oi = 0; oi < list.length; oi++)
                {
                    var o:TOcc = list[oi] as TOcc;
                    var swing:Boolean = turn && (v.bus || o.v.bus);
                    if (o.v == v || (k != j && !swing)) continue;
                    var lo:Number = o.s - vs;
                    var hi:Number = lo;
                    if (swing && o.v.edge == v.edge)
                    {
                        var atLine:Number = (o.v.conn != null ? v.edge.len + o.v.cs : o.v.s) - v.s;
                        if (atLine < lo) lo = atLine;
                        if (atLine > hi) hi = atLine;
                    }
                    var closing:Number = 0;
                    if (hi < 0) closing = o.v.speed - v.speed;
                    else if (lo > 0 && k != j) closing = v.speed - o.v.speed;
                    if (closing < 0) closing = 0;
                    var w:Number = o.v.half + v.half + 1 + 2 * closing;
                    if (lo < w && hi > -w) return true;
                }
            }
            return false;
        }

        private function besideTail(v:TVeh):Boolean
        {
            var e:TRoadEdge = v.edge;
            var k:int = v.lane + (v.move.turn == "R" ? -1 : 1);
            if (v.move.turn == "S" || k < 0 || k >= e.lanes.length) return false;
            var o:TOcc = leadOf(e.occ[k] as Array);
            if (o == null) return false;
            return o.v.bus && o.v != v && e.len - o.s - o.v.half < 2;
        }

        private function mergingAhead(v:TVeh, f:TRoadEdge, j:int):Boolean
        {
            var e:TRoadEdge = v.edge;
            _mergerV = null;
            _mergerS = 0;
            var i:int;
            for (i = 0; i < e.lanes.length; i++)
            {
                var o:TOcc = null;
                if (i != v.lane) o = leadOf(e.occ[i] as Array);
                if (o == null || o.v == v || o.v.claimed || o.v.move == null) continue;
                if (o.v.move.to != f) continue;
                if (precedence(o.v, o.s) <= precedence(v, v.s)) continue;
                if (o.v.bus && besideTail(o.v)) continue;
                var oj:int = int(o.v.move.out[o.v.lane]);
                if (oj < 0) continue;
                if (oj != j && !(Math.abs(oj - j) == 1 && v.move.turn != "S" && (v.bus || o.v.bus))) continue;
                var s:Number = o.s - e.len - _net.connector(e, o.v.lane, f, oj).len;
                if (_mergerV == null || s < _mergerS)
                {
                    _mergerV = o.v;
                    _mergerS = s;
                }
            }
            return _mergerV != null;
        }

        // ------------------------------------------------------------ mayEnter

        private function mayEnter(v:TVeh, d:Number):Boolean
        {
            var e:TRoadEdge = v.edge;
            var n:TRoadNode = e.to;
            var phase:String = n.signal ? phaseOf(e) : "green";
            var stoppable:Boolean = canStopBefore(v, d) || (phase != "green" && v.speed * v.speed < 2 * Number(v.driver["b"]) * d);
            if (stoppable) v.commit = null;
            if (v.commit == n) return true;
            if (v.move == null) { v.move = chooseMove(v, false); if (v.move == null) return false; }
            if (int(v.move.out[v.lane]) < 0)
            {
                if (d > 12) return false;
                v.move = chooseMove(v, true);
                if (v.move == null) return false;
            }
            var m:TRoadMove = v.move;
            var f:TRoadEdge = m.to;
            var j:int = int(m.out[v.lane]);
            if (!(j >= 0 && j < f.lanes.length)) return false;
            if (!v.isPolice && (phase == "red" || (phase == "amber" && stoppable))) return false;
            if (boxBusy(n, e.axisIndex)) return false;
            var lead:TOcc = ahead(e.occ[v.lane] as Array, v.s, v);
            if (lead != null && lead.v.yielding) return false;
            if (v.bus && besideTail(v)) return false;
            var c:TRoadCurve = _net.connector(e, v.lane, f, j);
            var first:Boolean = n.signal && (!v.isPolice || phase == "green") && m.turn != "S" && lead == null;
            var across:Boolean = m.turn == "L" && e.opposite != null;
            var wait:Number = -1;
            if (first) wait = across ? yieldPoint(v, c, e) : c.len - 3 - v.half;
            if (m.turn == "L")
            {
                if (across && wait < 0 && yieldOncoming(e.opposite, v.wait > 8, v)) return false;
            }
            else if (e.opposite != null && e.opposite.lefts > 0) return false;
            if ((n.signal ? v.isPolice && phase != "green" : e.axisIndex != 0) && yieldToCrossTraffic(v, n)) return false;
            if (pedestrianOn(n, e.inSide, laneCoord(e, v.lane), 0, timeTo(v, d + 2.5 + 2 * v.half))) return false;
            if (wait < 0 && pedestrianOn(n, f.outSide, laneCoord(f, j), timeTo(v, d + c.len - 3), timeTo(v, d + c.len + 2 * v.half))) return false;
            var vs:Number = v.s - e.len - c.len;
            if (!room(f, j, v) || alongside(f, j, v, vs, m.turn != "S") || mergingAhead(v, f, j)) return false;
            v.out = j;
            v.yielding = wait >= 0;
            v.yieldAt = wait;
            if (!stoppable)
            {
                v.commit = n;
                claim(v);
            }
            return true;
        }

        // ------------------------------------------------------------ lane change

        private function changeLanes(v:TVeh):void
        {
            var e:TRoadEdge = v.edge;
            if (v.conn != null || v.commit != null || v.panic || v.move == null) return;
            if (Math.abs(v.dl) > 0.5 || v.s < v.half || e.len - v.s - v.half < 12) return;
            var target:int = -1;
            if (int(v.move.out[v.lane]) < 0)
            {
                var step:int = nearestLane(v.move, v.lane) - v.lane;
                step = step > 0 ? 1 : (step < 0 ? -1 : 0);
                var t0:int = v.lane + step;
                if (t0 >= 0 && t0 < e.lanes.length && laneSafe(v, t0, -4)) target = t0;
            }
            else if (v.speed > 2)
            {
                var best:Number = laneAcc(v, v.lane) + 0.6;
                var t:int = v.lane - 1;
                while (t <= v.lane + 1)
                {
                    if (t >= 0 && t < e.lanes.length && int(v.move.out[t]) >= 0 && laneSafe(v, t, -3))
                    {
                        var acc:Number = laneAcc(v, t);
                        if (acc > best)
                        {
                            best = acc;
                            target = t;
                        }
                    }
                    t += 2;
                }
            }
            if (target < 0) return;
            v.dl += Number(e.lanes[v.lane]) - Number(e.lanes[target]);
            v.lane = target;
            v.trail = null;
        }

        private function laneSafe(v:TVeh, t:int, bSafe:Number):Boolean
        {
            var list:Array = v.edge.occ[t] as Array;
            var lead:TOcc = null;
            var back:TOcc = null;
            var i:int;
            for (i = 0; i < list.length; i++)
            {
                var o:TOcc = list[i] as TOcc;
                if (o.v == v) continue;
                if (o.s > v.s) { lead = o; break; }
                back = o;
            }
            if (lead != null)
            {
                var gap:Number = lead.s - lead.v.half - v.s - v.half;
                if (gap < 1.5 || freeAcc(v) + brake(v, gap, lead.v.speed) < bSafe) return false;
            }
            if (back != null)
            {
                var fv:TVeh = back.v;
                var bgap:Number = v.s - v.half - back.s - fv.half;
                if (bgap < 1.5 || freeAcc(fv) + brake(fv, bgap, v.speed) < bSafe) return false;
            }
            var off:Number = Number(v.edge.lanes[t]) - Number(v.edge.lanes[v.lane]) - v.dl;
            var reach:Number = v.half + _pHalfL + 6;
            if (Math.abs(v.pRight - off) < v.halfWidth + _pHalfW + 0.4 && v.pAhead > -reach && v.pAhead < reach) return false;
            return true;
        }

        private function laneAcc(v:TVeh, t:int):Number
        {
            var o:TOcc = ahead(v.edge.occ[t] as Array, v.s, v);
            var worst:Number = o != null ? brake(v, o.s - o.v.half - v.s - v.half, o.v.speed) : 0;
            var pg:Number = playerGap(v, Number(v.edge.lanes[t]) - Number(v.edge.lanes[v.lane]) - v.dl);
            if (pg < LOOKAHEAD) worst = Math.min(worst, brake(v, pg, v.pSpeed));
            return freeAcc(v) + worst;
        }

        // ------------------------------------------------------------ accelerate

        private function accelerate(v:TVeh):void
        {
            var e:TRoadEdge = v.edge;
            var worst:Number = 0;
            var cap:Number = 1e9;
            v.gap = 1e9;
            if (v.conn == null)
            {
                if (v.move == null) { v.move = chooseMove(v, false); }
                worst = follow(v, e.occ[v.lane] as Array, v.s);
                var side:int = straddle(v);
                if (side != 0) worst = Math.min(worst, follow(v, e.occ[v.lane + side] as Array, v.s));
                var d:Number = e.len - v.s - v.half;
                if (d < LOOKAHEAD)
                {
                    var go:Boolean = mayEnter(v, d);
                    if (v.move == null) { worst = Math.min(worst, stopAt(v, d)); cap = 0; }
                    else
                    {
                        var f:TRoadEdge = v.move.to;
                        var j:int = int(v.move.out[v.lane]);
                        var c:TRoadCurve = j < 0 ? null : _net.connector(e, v.lane, f, j);
                        var vs:Number = c != null ? v.s - e.len - c.len : 0;
                        if (!go || j < 0 || c == null)
                        {
                            worst = Math.min(worst, stopAt(v, d));
                        }
                        else
                        {
                            worst = Math.min(worst, follow(v, f.occ[j] as Array, vs), signalAhead(v, f, f.len - vs - v.half));
                            if (v.yielding && holdsOn(v, pedsOut(v, d + c.len - 3)))
                            {
                                worst = Math.min(worst, stopAt(v, d + v.half + v.yieldAt, 0.5));
                            }
                        }
                        if (c != null && !v.claimed && mergingAhead(v, f, j))
                        {
                            var mb:Number = brake(v, _mergerS - _mergerV.half - vs - v.half, _mergerV.speed);
                            if (mb < -Number(v.driver["b"])) mb = -Number(v.driver["b"]);
                            worst = Math.min(worst, mb);
                        }
                        var vt:Number = c != null ? bendSpeed(v, c) : 1e9;
                        var cautious:Boolean;
                        if (e.to.signal) cautious = v.isPolice && phaseOf(e) != "green";
                        else cautious = e.axisIndex != 0;
                        if (cautious) vt = Math.min(vt, 5);
                        var dd:Number = d > 0 ? d : 0;
                        cap = vt >= 1e8 ? 1e9 : Math.sqrt(vt * vt + 5 * dd);
                    }
                }
            }
            else
            {
                var f2:TRoadEdge = v.move.to;
                var vs2:Number = v.cs - v.conn.len;
                worst = Math.min(follow(v, f2.occ[v.out] as Array, vs2),
                                 follow(v, e.occ[v.lane] as Array, e.len + v.cs),
                                 signalAhead(v, f2, f2.len - vs2 - v.half));
                var d2:Number = v.conn.len - 3 - v.cs - v.half;
                var peds:Boolean = pedsOut(v, d2);
                if (v.yielding && v.cs < v.yieldAt && holdsOn(v, peds))
                {
                    worst = Math.min(worst, stopAt(v, v.yieldAt - v.cs, 0.5));
                }
                else
                {
                    if (v.yielding) cross(v);
                    if (peds) worst = Math.min(worst, stopAt(v, d2, 0.5));
                }
                cap = bendSpeed(v, v.conn);
            }
            var pg:Number = (v.panic && v.evadeSide != 0) ? 1e9 : playerGap(v, 0);
            if (pg > 0 && pg < LOOKAHEAD)
            {
                worst = Math.min(worst, brake(v, pg, v.pSpeed));
                if (pg < v.gap)
                {
                    v.gap = pg;
                    v.leaderSpeed = v.pSpeed;
                }
            }
            // fallen pedestrian gap (traffic.js:2272-2280): brake for anyone down in the lane
            var fg:Number = fallenGap(v);
            if (fg < LOOKAHEAD)
            {
                var fgBrake:Number = brake(v, fg > 0 ? fg : 0, 0);
                if (fgBrake < worst) worst = fgBrake;
                if (fg < v.gap)
                {
                    v.gap = fg > 0 ? fg : 0;
                    v.leaderSpeed = 0;
                }
            }
            var acc:Number = Math.min(freeAcc(v) + worst, (cap - v.speed) * 2);
            v.acc = acc < -9 ? -9 : (acc > Number(v.driver["a"]) ? Number(v.driver["a"]) : acc);
            if (v.panic && v.panicAcc < 0) v.acc = Math.min(v.acc, v.panicAcc);
            else if (v.panic && v.panicAcc > 0 && v.acc > -Number(v.driver["b"]) && v.speed < 1.5 * v.v0) v.acc = Math.max(v.acc, v.panicAcc);
        }

        // ------------------------------------------------------------ player relate

        private function relateToPlayer(v:TVeh):void
        {
            v.pAhead = 1e9;
            if (!_playerActive) return;
            var dx:Number = _px - v.x;
            var dz:Number = _pz - v.z;
            if (Math.abs(dx) > LOOKAHEAD + 10 || Math.abs(dz) > LOOKAHEAD + 10) return;
            var fx:Number = Math.sin(v.yaw);
            var fz:Number = Math.cos(v.yaw);
            v.pAhead = dx * fx + dz * fz;
            v.pRight = dz * fx - dx * fz;
            v.pSpeed = Math.max(0, _pvx * fx + _pvz * fz);
        }

        private function playerGap(v:TVeh, off:Number):Number
        {
            if (v.pAhead < 0 || v.pAhead > LOOKAHEAD) return 1e9;
            if (Math.abs(v.pRight - off) > v.halfWidth + _pHalfW + 0.4) return 1e9;
            return v.pAhead - v.half - _pHalfL;
        }

        // ------------------------------------------------------------ avoidance

        private function calm(v:TVeh):void
        {
            v.panic = false;
            v.warning = false;
            v.evade = 0;
            v.evadeSide = 0;
            v.panicAcc = 0;
            v.alarm = 0;
        }

        private function predictPlayer(t:Number, out:TPoint):void
        {
            var w:Number = _pyawRate;
            if (w > AVOID_TURN) w = AVOID_TURN;
            else if (w < -AVOID_TURN) w = -AVOID_TURN;
            var a:Number = w * t;
            var sn:Number = Math.sin(a);
            var cs:Number = Math.cos(a);
            if (Math.abs(a) < 1e-4)
            {
                out.x = _px + _pvx * t;
                out.z = _pz + _pvz * t;
            }
            else
            {
                out.x = _px + (_pvx * sn + _pvz * (1 - cs)) / w;
                out.z = _pz + (_pvx * (cs - 1) + _pvz * sn) / w;
            }
            out.dx = _pfx * cs + _pfz * sn;
            out.dz = _pfz * cs - _pfx * sn;
        }

        private function spread(v:TVeh):Number
        {
            return v.halfWidth * Math.cos(v.nose) + v.half * Math.abs(Math.sin(v.nose));
        }

        // assess(): fills the _d* danger record; returns its time.
        private function assess(v:TVeh):Number
        {
            _dTime = 1e9;
            if (!_playerActive || Math.abs(_px - v.x) > 90 || Math.abs(_pz - v.z) > 90) return _dTime;
            var ox:Number = v.x + v.tz * v.dl;
            var oz:Number = v.z - v.tx * v.dl;
            var lo:Number = 1e9;
            var hi:Number = -1e9;
            var k:int = 0;
            while (k * AVOID_STEP <= AVOID_NOTICE + 1e-6)
            {
                var t:Number = k * AVOID_STEP;
                predictPlayer(t, _course);
                var rx:Number = _course.x - ox;
                var rz:Number = _course.z - oz;
                var along:Number = rx * v.tx + rz * v.tz - v.speed * t;
                var across:Number = rz * v.tx - rx * v.tz;
                var c:Number = Math.abs(_course.dx * v.tx + _course.dz * v.tz);
                var s:Number = Math.abs(_course.dz * v.tx - _course.dx * v.tz);
                if (Math.abs(along) <= v.half + _pHalfL * c + _pHalfW * s + AVOID_MARGIN)
                {
                    var half:Number = _pHalfL * s + _pHalfW * c;
                    if (across - half < lo) lo = across - half;
                    if (across + half > hi) hi = across + half;
                    if (_dTime == 1e9 && Math.abs(across - v.dl) < half + spread(v) + AVOID_MARGIN)
                    {
                        _dTime = t;
                        _dFront = _pvx * v.tx + _pvz * v.tz < v.speed;
                        _dCrossing = Math.abs(_pvz * v.tx - _pvx * v.tz) > Math.abs(_pvx * v.tx + _pvz * v.tz);
                    }
                }
                k++;
            }
            _dLo = lo;
            _dHi = hi;
            return _dTime;
        }

        private function clearTo(v:TVeh, target:Number, t:Number):Boolean
        {
            var ox:Number = v.x + v.tz * v.dl;
            var oz:Number = v.z - v.tx * v.dl;
            var dir:Number = target - v.dl;
            if (dir == 0) dir = 1;
            var outer:Number = target + (dir > 0 ? 1 : -1) * (v.halfWidth + 0.4);
            var ai:int;
            for (ai = 0; ai < 3; ai++)
            {
                var a:Number = ai == 0 ? 0 : (ai == 1 ? v.half : v.half + v.speed * t);
                var px:Number = ox + v.tx * a - v.tz * outer;
                var pz:Number = oz + v.tz * a + v.tx * outer;
                if (!_net.isRoadClear(px, pz, 0.2)) return false;
            }
            var i:int;
            var vn:int = _vehs.length;
            for (i = 0; i < vn; i++)
            {
                var o:TVeh = _vehs[i] as TVeh;
                if (o == v || o.edge == null) continue;
                if (driveActive && i == _driveCar) continue;
                var rx:Number = o.x - ox;
                var rz:Number = o.z - oz;
                if (Math.abs(rx) > 60 || Math.abs(rz) > 60) continue;
                var heading:Number = o.yaw + o.yawOffset;
                var fx:Number = Math.sin(heading);
                var fz:Number = Math.cos(heading);
                var c:Number = Math.abs(fx * v.tx + fz * v.tz);
                var s:Number = Math.abs(fz * v.tx - fx * v.tz);
                var ti:int;
                for (ti = 0; ti < 3; ti++)
                {
                    var tt:Number = ti == 0 ? 0 : (ti == 1 ? t * 0.5 : t);
                    var x:Number = rx + (fx * o.speed + o.vx) * tt;
                    var z:Number = rz + (fz * o.speed + o.vz) * tt;
                    var along:Number = x * v.tx + z * v.tz - v.speed * tt;
                    var across:Number = z * v.tx - x * v.tz;
                    if (Math.abs(along) < v.half + o.half * c + o.halfWidth * s
                        && Math.abs(across - target) < v.halfWidth + o.halfWidth * c + o.half * s + 0.3) return false;
                }
            }
            return true;
        }

        private function dodge(v:TVeh, tDanger:Number):void
        {
            var need:Number = v.halfWidth + AVOID_MARGIN;
            var right:Number = _dHi + need;
            var left:Number = _dLo - need;
            var t:Number = tDanger > 0.5 ? tDanger : 0.5;
            var steering:Number = t - 0.3;
            if (steering < 0) steering = 0;
            var reach:Number = Math.min(0.35 * Number(v.driver["grip"]) * steering * steering, 0.45 * v.speed * steering);
            var middle:Number = (_dLo + _dHi) * 0.5;
            var side:int = 0;
            var move:Number = 0;
            var roomBest:Number = 0;
            var best:Number = 1e9;
            var si:int;
            for (si = 0; si < 2; si++)
            {
                var sgn:int = si == 0 ? 1 : -1;
                var m:Number = sgn > 0 ? Math.max(0, right - v.dl) : Math.max(0, v.dl - left);
                if ((middle - v.dl) * sgn > 0.4 && m >= reach) continue;
                var r:Number = 0;
                var f:Number = 1;
                var fi:int;
                for (fi = 0; fi < 4; fi++)
                {
                    if (m * f < AVOID_REACH && clearTo(v, v.dl + sgn * m * f, t))
                    {
                        r = m * f;
                        break;
                    }
                    if (fi == 0) f = 0.75;
                    else if (fi == 1) f = 0.5;
                    else f = 0.25;
                }
                if (r == 0 && m > 0) continue;
                var bias:Number = v.evadeSide == sgn ? AVOID_SWITCH : (v.evadeSide == 0 && sgn > 0 ? 0.5 : 0);
                var cost:Number = 3 * (m - r) + m + Math.max(0, m - reach) - bias;
                if (cost < best)
                {
                    best = cost;
                    side = sgn;
                    move = m;
                    roomBest = r;
                }
            }
            v.evadeSide = side;
            var clear:Boolean = side != 0 && roomBest >= move;
            if (!clear)
            {
                v.evade = v.dl + side * roomBest;
            }
            else
            {
                var goal:Number = side > 0 ? right : left;
                var further:Number = goal + side * AVOID_MARGIN;
                var aim:Number = (Math.abs(further - v.dl) < AVOID_REACH && clearTo(v, further, t)) ? further : goal;
                if (side > 0) v.evade = Math.max(v.dl, aim);
                else v.evade = Math.min(v.dl, aim);
            }
            if (!_dFront) v.panicAcc = 1.5 * Number(v.driver["a"]);
            else v.panicAcc = (clear && !_dCrossing) ? -AVOID_BRAKE : -Number(v.driver["bMax"]);
        }

        private function react(v:TVeh, dt:Number):void
        {
            if (!_playerActive || v.impactTime > 0 || _clock < v.shaken)
            {
                calm(v);
                return;
            }
            var d:Number = assess(v);
            if (d < AVOID_NOTICE) v.lastDanger = _clock;
            if (!v.panic)
            {
                if (d >= AVOID_NOTICE)
                {
                    v.alarm = 0;
                    return;
                }
                v.alarm += dt;
                if (v.alarm < v.reaction) return;
                v.panic = true;
                v.warning = true;
            }
            else if (_clock - v.lastDanger > AVOID_HOLD)
            {
                calm(v);
                return;
            }
            if (d < AVOID_NOTICE) dodge(v, d);
        }

        // ------------------------------------------------------------ path

        private function lanePoint(e:TRoadEdge, i:int, s:Number, out:TPoint):TPoint
        {
            var off:Number = Number(e.lanes[i]);
            out.x = e.sx + e.dx * s + e.rx * off;
            out.z = e.sz + e.dz * s + e.rz * off;
            out.dx = e.dx;
            out.dz = e.dz;
            return out;
        }

        private function pathPoint(v:TVeh, c:Number, out:TPoint):TPoint
        {
            var e:TRoadEdge = v.edge;
            if (v.conn != null)
            {
                if (c < 0) return lanePoint(e, v.lane, e.len + c, out);
                if (c > v.conn.len) return lanePoint(v.move.to, v.out, c - v.conn.len, out);
                return RoadNetwork.curvePoint(v.conn, c, out);
            }
            if (c < 0 && v.trail != null) return RoadNetwork.curvePoint(v.trail, v.trail.len + c, out);
            return lanePoint(e, v.lane, c, out);
        }

        private function previewPoint(v:TVeh, c:Number, out:TPoint):TPoint
        {
            var e:TRoadEdge = v.edge;
            var j:int = -1;
            if (v.conn == null && c > e.len && v.move != null) j = int(v.move.out[v.lane]);
            if (j < 0) return pathPoint(v, c, out);
            var k:TRoadCurve = _net.connector(e, v.lane, v.move.to, j);
            if (c - e.len <= k.len) return RoadNetwork.curvePoint(k, c - e.len, out);
            return lanePoint(v.move.to, j, c - e.len - k.len, out);
        }

        private function locate(v:TVeh):void
        {
            pathPoint(v, v.conn != null ? v.cs : v.s, _at);
            v.tx = _at.dx;
            v.tz = _at.dz;
            v.x = _at.x - _at.dz * v.dl;
            v.z = _at.z + _at.dx * v.dl;
            var nose:Number = Math.atan2(_at.dx, _at.dz) - v.yaw;
            nose -= Math.round(nose / (Math.PI * 2)) * Math.PI * 2;
            v.nose = nose;
        }

        // ------------------------------------------------------------ drive

        private function enter(v:TVeh):void
        {
            var e:TRoadEdge = v.edge;
            if (!mayEnter(v, 0))
            {
                var jj:int = v.move != null ? int(v.move.out[v.lane]) : -1;
                if (v.speed < 4 || jj < 0)
                {
                    v.s = e.len - v.half;
                    v.speed = 0;
                    return;
                }
                v.out = jj;
                v.yielding = false;
            }
            v.cs = v.s - e.len;
            v.conn = _net.connector(e, v.lane, v.move.to, v.out);
            claim(v);
        }

        private function leave(v:TVeh):void
        {
            v.s = v.cs - v.conn.len;
            v.edge = v.move.to;
            v.lane = v.out;
            v.trail = v.conn;
            v.conn = null;
            v.commit = null;
            v.move = chooseMove(v, false);
        }

        private function drive(v:TVeh, dt:Number):void
        {
            v.laneTimer -= dt;
            if (v.laneTimer <= 0)
            {
                v.laneTimer = 0.4 + nextRandom() * 0.3;
                changeLanes(v);
            }
            accelerate(v);
            v.impactTime = Math.max(0, v.impactTime - dt);
            if (v.impactTime > 0) v.acc = Math.min(0, v.acc);
            if (_clock < v.shaken) v.acc = Math.min(v.acc, -0.75 * Number(v.driver["bMax"]));
            var speed:Number = v.speed;
            v.speed = Math.max(0, v.speed + v.acc * dt);
            var ds:Number = v.speed * Math.cos(v.nose) * dt;
            if (v.impactTime == 0 && ds > v.gap - 0.3)
            {
                ds = Math.max(0, v.gap - 0.3);
                v.speed = Math.min(v.speed, v.leaderSpeed);
            }
            if (dt > 0) v.acc = Math.max(-9, (v.speed - speed) / dt);
            v.wait = v.speed < 0.5 ? v.wait + dt : 0;
            if (v.conn == null)
            {
                v.s += ds;
                if (v.s + v.half >= v.edge.len) enter(v);
            }
            else
            {
                v.cs += ds;
                if (v.cs >= v.conn.len) leave(v);
            }
            steer(v, dt);
        }

        private function steer(v:TVeh, dt:Number):void
        {
            var panic:Boolean = v.evade != 0;
            var wheelbase:Number = 2 * v.axle;
            var c:Number = v.conn != null ? v.cs : v.s;
            var aheadD:Number = v.axle + 0.5 * v.speed;
            previewPoint(v, c + aheadD, _bendA);
            previewPoint(v, c + aheadD + 2, _bendB);
            var bend:Number = Math.atan2(_bendB.dx, _bendB.dz) - Math.atan2(_bendA.dx, _bendA.dz);
            bend -= Math.round(bend / (Math.PI * 2)) * Math.PI * 2;
            var off:Number = v.dl - (v.evade != 0 ? v.evade : 0);
            var want:Number = Math.atan((wheelbase * bend) / 2) + v.nose
                            + Math.atan(((panic ? 3 : 1.2) * off) / (1 + v.speed));
            var lateral:Number = panic ? Number(v.driver["grip"]) : 1.3 * Number(v.driver["aLat"]);
            var sp2:Number = v.speed * v.speed;
            if (sp2 < 1e-3) sp2 = 1e-3;
            var lock:Number = Number(v.driver["lock"]);
            var most:Number = Math.min(lock, Math.atan((lateral * wheelbase) / sp2));
            var spd:Number = 8 / (v.speed > 1 ? v.speed : 1);
            if (spd < 1) spd = 1;
            else if (spd > 3) spd = 3;
            var rate:Number = Number(v.driver["steerRate"]) * (panic ? 3.5 : spd) * dt;
            var target:Number = want;
            if (target > most) target = most;
            else if (target < -most) target = -most;
            var dd:Number = target - v.delta;
            if (dd > rate) dd = rate;
            else if (dd < -rate) dd = -rate;
            v.delta += dd;
            var sp1:Number = v.speed > 0.1 ? v.speed : 0.1;
            var slide:Number = Number(v.driver["grip"]) / sp1;
            var yr:Number = (v.speed * Math.tan(v.delta)) / wheelbase;
            if (yr > slide) yr = slide;
            else if (yr < -slide) yr = -slide;
            v.yawRate = yr;
            v.yaw += (v.yawRate + v.yawVel) * dt;
            v.yaw -= Math.round(v.yaw / (Math.PI * 2)) * Math.PI * 2;
            if (v.yawVel > 0) v.yawVel -= Math.min(v.yawVel, SPIN_FRICTION * dt);
            else if (v.yawVel < 0) v.yawVel += Math.min(-v.yawVel, SPIN_FRICTION * dt);
            var nose:Number = Math.atan2(v.tx, v.tz) - v.yaw;
            nose -= Math.round(nose / (Math.PI * 2)) * Math.PI * 2;
            v.dlv = v.speed * Math.sin(nose);
            v.dl += v.dlv * dt;
        }

        private function pose(v:TVeh, dt:Number):void
        {
            v.steer = v.delta;
            var turn:String = v.move != null ? v.move.turn : "S";
            if (v.evade != 0) v.blink = 0;
            else if (Math.abs(v.dl) > 0.3 && Math.abs(v.dlv) > 0.05) v.blink = v.dl > 0 ? -1 : 1;
            else if (turn != "S" && (v.conn != null || v.edge.len - v.s < 35)) v.blink = turn == "R" ? 1 : -1;
            else v.blink = 0;
            v.pitchVel += ((-0.008 * v.acc - v.pitch) * 68.0 - v.pitchVel * 10.8) * dt;
            v.pitch += v.pitchVel * dt;
            if (v.pitch > 0.22) v.pitch = 0.22;
            else if (v.pitch < -0.22) v.pitch = -0.22;
            v.rollVel += ((0.01 * v.speed * v.yawRate - v.roll) * 68.0 - v.rollVel * 10.8) * dt;
            v.roll += v.rollVel * dt;
            if (v.roll > 0.26) v.roll = 0.26;
            else if (v.roll < -0.26) v.roll = -0.26;
        }

        // ------------------------------------------------------------ placing

        private function laneClear(list:Array, s:Number, margin:Number):Boolean
        {
            var i:int;
            for (i = 0; i < list.length; i++)
            {
                var o:TOcc = list[i] as TOcc;
                var d:Number = o.s - s;
                if (d < 0) d = -d;
                if (d < o.v.half + margin + (o.s < s ? 2 * o.v.speed : 0)) return false;
            }
            return true;
        }

        private function place(v:TVeh, e:TRoadEdge, lane:int, s:Number):void
        {
            v.edge = e;
            v.lane = lane;
            v.s = s;
            v.conn = null;
            v.trail = null;
            v.commit = null;
            v.yielding = false;
            v.wait = 0;
            v.speed = v.v0 * 0.5;
            v.acc = 0;
            v.impactTime = 0;
            v.dl = 0;
            v.dlv = 0;
            calm(v);
            v.shaken = 0;
            v.vx = 0; v.vz = 0; v.yawOffset = 0; v.yawVel = 0;
            v.pitch = 0; v.pitchVel = 0; v.roll = 0; v.rollVel = 0;
            locate(v);
            v.prevX = v.x;
            v.prevZ = v.z;
            v.yaw = Math.atan2(v.tx, v.tz);
            v.nose = 0; v.yawRate = 0; v.steer = 0; v.delta = 0;
            v.move = chooseMove(v, false);
            occupy(e.occ[lane] as Array, v, s);
        }

        private function spawnVehicle(v:TVeh, rMin:Number, rMax:Number, protectView:Boolean):Boolean
        {
            var attempt:int = 0;
            while (attempt < 12)
            {
                attempt++;
                if (_nearEdges.length == 0) return false;
                var e:TRoadEdge = _nearEdges[int(Math.floor(nextRandom() * _nearEdges.length))] as TRoadEdge;
                if (e == null) continue;
                if (v.bus && e.axis != "ave") continue;
                if (e.len < 2 * v.half + 10) continue;
                var lane:int = int(Math.floor(nextRandom() * e.lanes.length));
                var along:Number = (_focusX - e.sx) * e.dx + (_focusZ - e.sz) * e.dz;
                var minS:Number = Math.max(v.half + 5, along - rMax);
                var maxS:Number = Math.min(e.len - v.half - 5, along + rMax);
                if (minS > maxS) continue;
                var s:Number = minS + nextRandom() * (maxS - minS);
                var off:Number = Number(e.lanes[lane]);
                var x:Number = e.sx + e.dx * s + e.rx * off;
                var z:Number = e.sz + e.dz * s + e.rz * off;
                var dx:Number = x - _focusX;
                var dz:Number = z - _focusZ;
                var d:Number = Math.sqrt(dx * dx + dz * dz);
                if (d < rMin || d > rMax) continue;
                if (protectView && nearView(x, z, v.half + 4, VEHICLE_SPAWN_DISTANCE)) continue;
                if (_playerActive)
                {
                    var pdx:Number = x - _px;
                    var pdz:Number = z - _pz;
                    if (Math.sqrt(pdx * pdx + pdz * pdz) < 25) continue;
                }
                if (!laneClear(e.occ[lane] as Array, s, v.half + 8)) continue;
                place(v, e, lane, s);
                return true;
            }
            return false;
        }

        // ------------------------------------------------------------ player car

        // Batch 25: the host writes the active player entity (reference traffic.js
        // reads getActiveEntity()). Values are the entity position, heading unit
        // vector, world velocity, yaw rate and the half extents of its collision box.
        public function setPlayerEntity(active:Boolean, x:Number, z:Number, fx:Number, fz:Number,
                                        vx:Number, vz:Number, yawRate:Number, halfW:Number, halfL:Number):void
        {
            _extPlayer = active;
            if (!active) return;
            _playerActive = true;
            _px = x;
            _pz = z;
            _pfx = fx;
            _pfz = fz;
            _pvx = vx;
            _pvz = vz;
            _pyawRate = yawRate;
            _pHalfW = halfW;
            _pHalfL = halfL;
            _pSpeed = Math.sqrt(vx * vx + vz * vz);
        }

        private function updatePlayerEntity(dt:Number):void
        {
            if (_extPlayer) { _playerActive = true; return; }
            if (!driveActive || _driveCar < 0 || _driveCar >= _vehs.length)
            {
                _playerActive = false;
                _playerHasHeading = false;
                return;
            }
            _playerActive = true;
            _px = _driveX;
            _pz = _driveZ;
            _pfx = Math.sin(_driveHeading);
            _pfz = Math.cos(_driveHeading);
            _pvx = _pfx * _driveV;
            _pvz = _pfz * _driveV;
            _pSpeed = _driveV;
            _pHalfW = 0.86;
            _pHalfL = 2.18;
            if (_playerHasHeading && dt > 0)
            {
                var turned:Number = _driveHeading - _lastPlayerHeading;
                turned -= Math.round(turned / (Math.PI * 2)) * Math.PI * 2;
                _pyawRate = turned / dt;
            }
            else _pyawRate = 0;
            _lastPlayerHeading = _driveHeading;
            _playerHasHeading = true;
        }

        private function drivePlayerCar(v:TVeh, dt:Number):void
        {
            var cap:Number = dt;
            var sp:Number = _driveV;
            if (driveThrottle > 0) sp += DRIVE_ACCEL * driveThrottle * cap;
            else if (driveThrottle < 0)
            {
                if (sp > 0.2) sp -= DRIVE_BRAKE * cap;
                else sp += DRIVE_ACCEL * 0.6 * driveThrottle * cap;
            }
            else
            {
                if (sp > 0) { sp -= DRIVE_COAST * cap; if (sp < 0) sp = 0; }
                else if (sp < 0) { sp += DRIVE_COAST * cap; if (sp > 0) sp = 0; }
            }
            if (sp > DRIVE_VMAX) sp = DRIVE_VMAX;
            if (sp < DRIVE_VREV) sp = DRIVE_VREV;
            var ds:Number = DRIVE_STEER_RATE * cap;
            if (driveSteer > _driveSteer + ds) _driveSteer += ds;
            else if (driveSteer < _driveSteer - ds) _driveSteer -= ds;
            else _driveSteer = driveSteer;
            if (_driveSteer != 0 && sp != 0)
            {
                var yr:Number = (sp / DRIVE_WHEELBASE) * Math.tan(_driveSteer * DRIVE_STEER_MAX);
                var la:Number = sp * yr;
                if (la < 0) la = -la;
                if (la > DRIVE_LAT_MAX) yr *= DRIVE_LAT_MAX / la;
                _driveHeading += yr * cap;
                if (_driveHeading > Math.PI) _driveHeading -= Math.PI * 2;
                else if (_driveHeading < -Math.PI) _driveHeading += Math.PI * 2;
            }
            var fx:Number = Math.sin(_driveHeading);
            var fz:Number = Math.cos(_driveHeading);
            var nx:Number = _driveX + fx * sp * cap;
            var nz:Number = _driveZ + fz * sp * cap;
            if (sp != 0 && hitTraffic(nx, nz, v.index, _vehs.length))
            {
                nx = _driveX;
                nz = _driveZ;
                sp = 0;
                if (onCollision != null)
                {
                    onCollision({ kind: "vehicle", x: nx, z: nz, speed: _driveV });
                }
            }
            if (onRoad(nx, nz))
            {
                _driveX = nx;
                _driveZ = nz;
                _driveV = sp;
            }
            else if (onRoad(nx, _driveZ))
            {
                _driveX = nx;
                _driveV = sp * (1 - 1.5 * cap);
            }
            else if (onRoad(_driveX, nz))
            {
                _driveZ = nz;
                _driveV = sp * (1 - 1.5 * cap);
            }
            else _driveV = 0;
            v.x = _driveX;
            v.z = _driveZ;
            v.yaw = _driveHeading;
            v.tx = fx;
            v.tz = fz;
            v.speed = _driveV < 0 ? -_driveV : _driveV;
            v.acc = 0;
            v.steer = _driveSteer * DRIVE_STEER_MAX;
            v.delta = v.steer;
            v.blink = 0;
            v.pitch = 0;
            v.roll = 0;
            v.vx = fx * _driveV;
            v.vz = fz * _driveV;
            v.nose = 0;
        }

        // Player car vs the fleet: oriented-box overlap against each AI vehicle
        // near the player. The reference's SAT contacts push and spin the car;
        // here an overlap simply stops the player (the pre-batch-23 rule).
        private function hitTraffic(x:Number, z:Number, self:int, n:int):Boolean
        {
            var i:int;
            for (i = 0; i < n; i++)
            {
                if (i == self) continue;
                var o:TVeh = _vehs[i] as TVeh;
                if (o.edge == null) continue;
                var dx:Number = o.x - x;
                var dz:Number = o.z - z;
                if (dx > 9 || dx < -9 || dz > 9 || dz < -9) continue;
                var sy:Number = Math.sin(o.yaw + o.yawOffset);
                var cy:Number = Math.cos(o.yaw + o.yawOffset);
                var along:Number = dx * sy + dz * cy;
                var lat:Number = dx * cy - dz * sy;
                if (Math.abs(along) < o.half + 2.18 - 0.3 && Math.abs(lat) < o.halfWidth + 0.86 - 0.2) return true;
            }
            return false;
        }

        // ------------------------------------------------------------ road rects

        private function buildRoadRects():void
        {
            var i:int;
            var j:int;
            var m:Number = DRIVE_MARGIN;
            for (i = 0; i < _data.avenues.length; i++)
            {
                var av:Object = _data.avenues[i];
                var ax:Number = Number(av["x"]);
                if (ax < -1100 || ax > 1100) continue;
                var segs:Array = av["segs"] as Array;
                for (j = 0; j < segs.length; j++)
                {
                    var s:Array = segs[j] as Array;
                    var hw:Number = Number(s[2]) * 0.5 - m;
                    if (hw < 1.2) continue;
                    var z0:Number = Math.min(Number(s[0]), Number(s[1]));
                    var z1:Number = Math.max(Number(s[0]), Number(s[1]));
                    _roadX0.push(ax - hw);
                    _roadX1.push(ax + hw);
                    _roadZ0.push(z0);
                    _roadZ1.push(z1);
                }
            }
            for (i = 0; i < _data.streets.length; i++)
            {
                var st:Object = _data.streets[i];
                var sz:Number = Number(st["z"]);
                var runs:Array = st["segs"] as Array;
                for (j = 0; j < runs.length; j++)
                {
                    var r:Array = runs[j] as Array;
                    var hh:Number = Number(r[3]) * 0.5 - m;
                    if (hh < 1.2) continue;
                    var x0:Number = Math.min(Number(r[0]), Number(r[1]));
                    var x1:Number = Math.max(Number(r[0]), Number(r[1]));
                    _roadX0.push(x0);
                    _roadX1.push(x1);
                    _roadZ0.push(sz - hh);
                    _roadZ1.push(sz + hh);
                }
            }
        }

        private function onRoad(x:Number, z:Number):Boolean
        {
            var n:int = _roadX0.length;
            var i:int;
            for (i = 0; i < n; i++)
            {
                if (x >= _roadX0[i] && x <= _roadX1[i] && z >= _roadZ0[i] && z <= _roadZ1[i]) return true;
            }
            return false;
        }

        // ------------------------------------------------------------ frame

        public function update(dt:Number):void
        {
            if (dt < 0) dt = 0;
            if (dt > 0.05) dt = 0.05;
            _clock += dt;
            _avePhase = CitySignals.signalPhase(_clock, true);
            _stPhase = CitySignals.signalPhase(_clock, false);
            _aveWalk = CitySignals.walkSignal(_clock, true);
            _stWalk = CitySignals.walkSignal(_clock, false);

            var jx:Number = _focusX - _lastFocusX;
            var jz:Number = _focusZ - _lastFocusZ;
            var jump:Boolean = Math.sqrt(jx * jx + jz * jz) > 140;
            _lastJump = jump;
            _lastFocusX = _focusX;
            _lastFocusZ = _focusZ;
            refreshNear();
            updatePlayerEntity(dt);

            // respawn / recycle (traffic.js:2185-2193)
            var budget:int = jump ? _vehs.length : 4;
            var scanned:int = 0;
            var vn:int = _vehs.length;
            while (scanned < vn && budget > 0)
            {
                var ci:int = _cursor;
                _cursor = (_cursor + 1) % vn;
                scanned++;
                if (driveActive && ci == _driveCar) continue;
                var cv:TVeh = _vehs[ci] as TVeh;
                var d:Number;
                if (cv.edge != null)
                {
                    var dx:Number = cv.x - _focusX;
                    var dz:Number = cv.z - _focusZ;
                    d = Math.sqrt(dx * dx + dz * dz);
                }
                else d = 1e9;
                if (d <= (jump ? NEAR_RADIUS : VEHICLE_RADIUS)) continue;
                budget--;
                spawnVehicle(cv, jump ? 0 : 100, NEAR_RADIUS, !jump);
            }

            buildOccupancy();

            var i:int;
            if (dt > 0)
            {
                for (i = 0; i < vn; i++)
                {
                    var v:TVeh = _vehs[i] as TVeh;
                    if (v.edge == null) continue;
                    v.prevX = v.x;
                    v.prevZ = v.z;
                    if (driveActive && i == _driveCar)
                    {
                        drivePlayerCar(v, dt);
                        continue;
                    }
                    relateToPlayer(v);
                    react(v, dt);
                    drive(v, dt);
                    locate(v);
                    pose(v, dt);
                }
            }

            var frac:Number = density < 0 ? 0 : (density > 1 ? 1 : density);
            var nd:int = int(vn * frac);
            if (driveActive && _driveCar + 1 > nd) nd = _driveCar + 1;
            if (nd > vn) nd = vn;
            _render.setDrawn(nd);
            _render.write(_vehs, _clock);
        }

        // ------------------------------------------------------------ pedestrian host

        // Accessors the batch-24 pedestrian system reads (the reference passes them
        // as the createPedestrianSystem host contract, pedestrian-system.js:68).
        public function net():RoadNetwork { return _net; }
        // Batch 27: the audio layer reads every vehicle state (position,
        // speed, kind, police flag, warning edge) from this list.
        public function vehicles():Array { return _vehs; }
        public function edgesNear():Array { return _nearEdges; }
        public function signalsNear():Array { return _nearSignals; }
        public function visibleAt(x:Number, z:Number, r:Number):Boolean { return visible(x, z, r); }
        public function nearViewAt(x:Number, z:Number, radius:Number, distance:Number):Boolean { return nearView(x, z, radius, distance); }
        public function focusX():Number { return _focusX; }
        public function focusZ():Number { return _focusZ; }
        public function hasView():Boolean { return _hasView; }
        public function lastJump():Boolean { return _lastJump; }
        public function playerActive():Boolean { return _playerActive; }
        public function playerX():Number { return _px; }
        public function playerZ():Number { return _pz; }
        public function playerVx():Number { return _pvx; }
        public function playerVz():Number { return _pvz; }
        public function playerFx():Number { return _pfx; }
        public function playerFz():Number { return _pfz; }
        public function playerYawRate():Number { return _pyawRate; }
        public function playerHalfW():Number { return _pHalfW; }
        public function playerHalfL():Number { return _pHalfL; }
        public function activeMode():String { return driveActive ? "car" : "person"; }

        public function movers():Array { return _movers; }

        private function takeMover(i:int, dt:Number):PedMover
        {
            var m:PedMover = _moverPool[i] as PedMover;
            if (m == null)
            {
                m = new PedMover();
                _moverPool.push(m);
            }
            m.jx = 0;
            m.jy = 0;
            m.jz = 0;
            m.wheelHits = 0;
            m.dt = dt;
            return m;
        }

        // Reference traffic.js:527-568: the player's taxi (drive mode only) plus every
        // vehicle within MOVER_RADIUS 80 m of the focus, as PedMover records for the
        // ragdoll to collide with.
        public function gatherMovers(dt:Number):void
        {
            var n:int = 0;
            _playerMover = null;
            if (_playerActive && (driveActive || _extPlayer))
            {
                var pm:PedMover = takeMover(n, dt);
                n++;
                _playerMover = pm;
                pm.x = _px;
                pm.z = _pz;
                pm.y = 0;
                pm.heading = Math.atan2(_pfx, _pfz);
                pm.vx = _pvx;
                pm.vz = _pvz;
                pm.yawRate = _pyawRate;
                pm.pitch = 0;
                pm.roll = 0;
                pm.shape = TrafficRender.shapeFor("taxi");
                pm.mass = 1700;
                pm.ref = null;
                pm.knocks = true;
            }
            var i:int;
            var vn:int = _vehs.length;
            for (i = 0; i < vn; i++)
            {
                var v:TVeh = _vehs[i] as TVeh;
                if (v.edge == null) continue;
                if (Math.abs(v.x - _focusX) > MOVER_RADIUS || Math.abs(v.z - _focusZ) > MOVER_RADIUS) continue;
                var m:PedMover = takeMover(n, dt);
                n++;
                var heading:Number = v.yaw + v.yawOffset;
                m.x = v.x;
                m.z = v.z;
                m.y = 0;
                m.heading = heading;
                m.vx = Math.sin(heading) * v.speed + v.vx;
                m.vz = Math.cos(heading) * v.speed + v.vz;
                m.yawRate = v.yawRate + v.yawVel;
                m.pitch = v.bus ? 0 : v.pitch;
                m.roll = v.bus ? 0 : v.roll;
                m.shape = TrafficRender.shapeFor(v.bus ? "bus" : v.bodyType);
                m.mass = v.mass;
                m.ref = v;
                m.knocks = v.speed > 3;
            }
            _movers.length = n;
            for (i = 0; i < n; i++) _movers[i] = _moverPool[i];
        }

        // The people the player's car knocks down push back on it (traffic.js feelFallen):
        // only the along-track impulse is applied (the drive-mode car has no lateral
        // velocity or suspension springs) -- recorded in threejs-gap.md §4.
        public function feelFallen():void
        {
            var m:PedMover = _playerMover;
            if (m == null || !driveActive) return;
            // Batch 25: an external player entity has no _driveV to push back on.
            if (m.jx == 0 && m.jz == 0 && m.jy == 0) return;
            var sn:Number = Math.sin(m.heading);
            var cs:Number = Math.cos(m.heading);
            var along:Number = (m.jx * sn + m.jz * cs) / m.mass;
            _driveV += along;
            if (_driveV < 0) _driveV = 0;
        }

        // ------------------------------------------------------------ API

        // Same ramp the lamps used before batch 23: 0 = day, 1 = midnight.
        public function setNight(value:Number):void
        {
            _render.setNight(value);
        }

        public function carCount():int
        {
            return _vehs.length;
        }

        public function visibleCount():int
        {
            var d:Number = density < 0 ? 0 : (density > 1 ? 1 : density);
            return int(_vehs.length * d);
        }

        public function carX(i:int):Number
        {
            if (driveActive && i == _driveCar) return _driveX;
            return (_vehs[i] as TVeh).x;
        }

        public function carZ(i:int):Number
        {
            if (driveActive && i == _driveCar) return _driveZ;
            return (_vehs[i] as TVeh).z;
        }

        public function carDir(i:int):Number
        {
            if (driveActive && i == _driveCar) return Math.cos(_driveHeading) >= 0 ? 1 : -1;
            return (_vehs[i] as TVeh).tz >= 0 ? 1 : -1;
        }

        public function carHeading(i:int):Number
        {
            if (driveActive && i == _driveCar) return _driveHeading;
            var v:TVeh = _vehs[i] as TVeh;
            return v.yaw + v.yawOffset;
        }

        public function carSpeed(i:int):Number
        {
            if (driveActive && i == _driveCar) return _driveV < 0 ? -_driveV : _driveV;
            return (_vehs[i] as TVeh).speed;
        }

        public function drivenCar():int
        {
            return driveActive ? _driveCar : -1;
        }

        // Signed m/s: negative while reversing.
        public function driveSpeed():Number
        {
            return _driveV;
        }

        public function nearestCar(x:Number, z:Number):int
        {
            var n:int = visibleCount();
            var best:int = -1;
            var bestD:Number = 1e9;
            var i:int;
            for (i = 0; i < n; i++)
            {
                var v:TVeh = _vehs[i] as TVeh;
                if (v.edge == null) continue;
                var dx:Number = v.x - x;
                var dz:Number = v.z - z;
                var d:Number = dx * dx + dz * dz;
                if (d < bestD) { bestD = d; best = i; }
            }
            return best;
        }

        public function beginDrive(i:int):Boolean
        {
            if (i < 0 || i >= _vehs.length) return false;
            var v:TVeh = _vehs[i] as TVeh;
            if (v.edge == null || v.bus) return false;
            _driveCar = i;
            _driveX = v.x;
            _driveZ = v.z;
            _driveV = v.speed;
            _driveHeading = v.yaw;
            _driveSteer = 0;
            driveThrottle = 0;
            driveSteer = 0;
            calm(v);
            driveActive = true;
            return true;
        }

        public function endDrive():void
        {
            if (!driveActive) return;
            driveActive = false;
            driveThrottle = 0;
            driveSteer = 0;
            var i:int = _driveCar;
            if (i >= 0 && i < _vehs.length)
            {
                var v:TVeh = _vehs[i] as TVeh;
                // back onto the nearest lane of the graph
                var bestE:TRoadEdge = null;
                var bestLane:int = 0;
                var bestS:Number = 0;
                var bestD:Number = 1e9;
                var k:int;
                for (k = 0; k < _net.edges.length; k++)
                {
                    var e:TRoadEdge = _net.edges[k] as TRoadEdge;
                    var along:Number = (_driveX - e.sx) * e.dx + (_driveZ - e.sz) * e.dz;
                    if (along < v.half + 5) along = v.half + 5;
                    else if (along > e.len - v.half - 5) along = e.len - v.half - 5;
                    if (along < 0) continue;
                    var lat:Number = (_driveX - e.sx) * e.rx + (_driveZ - e.sz) * e.rz;
                    var li:int;
                    for (li = 0; li < e.lanes.length; li++)
                    {
                        var dl:Number = lat - Number(e.lanes[li]);
                        var dd:Number = dl * dl;
                        if (dd < bestD)
                        {
                            bestD = dd;
                            bestE = e;
                            bestLane = li;
                            bestS = along;
                        }
                    }
                }
                if (bestE != null) place(v, bestE, bestLane, bestS);
            }
            _driveCar = -1;
        }
    }
}
