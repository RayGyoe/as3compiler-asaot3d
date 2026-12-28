// Traffic -- cars driving the avenue lane network, as two merged dynamic meshes.
//
// The reference spawns instanced vehicles with a spline-following system and
// per-vehicle materials; neither is available here. What IS available is one
// vertex buffer that the CPU rewrites every frame (DynMesh), so the whole fleet
// costs FOUR draws: three body palettes plus the shared dark glass. That split
// is not cosmetic -- a merged batch can only carry one material, and
// MeshStandardMaterial has no vertex colour in this kit, so "different coloured
// cars" has to mean "different meshes".
//
// Lanes come straight from the fixture: every avenue segment is
// [z0, z1, width, lanes, dir], so a lane is a fixed x with a z range and a sign.
// Cars wrap at the segment ends, which is the correct illusion for a demo: the
// block grid is 2.5 km long and nobody watches one car for 200 m.
package city
{
    import asaot.three.materials.MeshStandardMaterial;
    import asaot.three.math.Vector3;
    import asaot.three.objects.Group;

    public class Traffic
    {
        // Fleet size, and the palette split. Manhattan is mostly yellow cabs and
        // the two greys every other sedan is.
        // The count is a DENSITY decision, not an aesthetic one. Avenue lanes in
        // this window are ~108 km long in total, so 54 cars put one car per 2 km of
        // lane and a 120 m street shot showed literally none. 900 gave ~1 per 120 m,
        // which still left a mid-block street view empty; 2100 is ~1 per 51 m, i.e.
        // the density a Manhattan avenue actually looks like from the curb. A car is
        // 24 vertices in one merged rewrite buffer, so this costs rewrite time, not
        // draw calls (31 calls at any count).
        public static const CAR_COUNT:int = 2100;
        // The dark body used to be 0x2b3038 and rendered as one black slab: with no
        // environment map a metallic surface has neither diffuse nor reflection, so
        // the palette is dielectric and lifted to values that still show a shape
        // against asphalt.
        // Batch 14: 0xf0b402 rendered as a mustard/olive cab in open shade; the
        // reference fleet is closer to a clean school-bus yellow (0xf6c018 at a
        // slightly lower roughness so the sun side reads bright).
        private static const PALETTE:Array = [0xf6c018, 0xe8e9ea, 0x3d4a58];
        private static const PALETTE_SPLIT:Array = [700, 700, 700];

        private static const LANE_INSET:Number = 0.78;   // keep off the curb
        private static const CAR_L:Number = 4.55;
        private static const CAR_W:Number = 1.86;

        // Drive mode (V, batch 15 -- free roam). Longitudinal tuning is the same
        // as batch 13 (an avenue is a 25 mph street: 24 m/s = 86 km/h top, the
        // brake bites harder than the throttle); steering is a BICYCLE MODEL now
        // instead of a lateral slide, so the car has a heading and can turn.
        private static const DRIVE_VMAX:Number = 24;
        private static const DRIVE_VREV:Number = -6;
        private static const DRIVE_ACCEL:Number = 4.6;
        private static const DRIVE_BRAKE:Number = 9.5;
        private static const DRIVE_COAST:Number = 2.0;
        private static const DRIVE_WHEELBASE:Number = 2.6;      // axles at +1.20 / -1.30
        private static const DRIVE_STEER_MAX:Number = 0.55;     // rad of road-wheel lock
        private static const DRIVE_LAT_MAX:Number = 9.5;        // m/s^2 lateral cap (R >= v^2/a)
        private static const DRIVE_STEER_RATE:Number = 3.2;     // steering input units per second
        private static const DRIVE_MARGIN:Number = 1.05;        // m from the kerb (half width 0.93)

        // Batch 16 -- car following (AI only). A car never gets closer than AI_GAP
        // metres (centre to centre: one car length 4.55 m + a 0.65 m bumper gap) to
        // whatever is ahead of it in its own lane -- the player's car OR the next AI
        // car. Its allowed speed is (gap - AI_GAP) / AI_HEAD, a constant time-headway
        // law: deceleration is v / AI_HEAD, and a stopped leader leaves the follower
        // creeping up to AI_GAP without overshooting (the bound is continuous in the
        // gap, so no per-car braking state is needed).
        private static const AI_GAP:Number = 5.2;
        private static const AI_HEAD:Number = 1.5;       // s
        private static const AI_SIDE_X:Number = 2.2;     // m lateral slack for the player

        public var root:Group;

        // 0..1 of the fleet actually drawn this frame. Cars are never created or
        // destroyed -- the slot count is fixed so the index buffer never changes --
        // so "fewer cars" means the tail of the fleet is written as degenerate
        // boxes, which DynMesh.commit() already does for unused slots.
        public var density:Number = 1;

        // Drive mode (V): the player takes over ONE car. driveThrottle is -1/0/+1
        // (brake / coast / throttle), driveSteer -1/0/+1; the physics run in
        // update() so the mesh, the chase camera and the speedometer all read one
        // state. Since batch 15 the car drives FREELY on the street network: it
        // has a heading (bicycle model) and is kept on the road rectangles by a
        // kerb collision test (see buildRoadRects).
        public var driveActive:Boolean = false;
        public var driveThrottle:Number = 0;
        public var driveSteer:Number = 0;
        private var _driveCar:int = -1;
        private var _driveV:Number = 0;
        private var _driveX:Number = 0;
        private var _driveZ:Number = 0;
        private var _driveHeading:Number = 0;   // rad; forward = (sin, cos)
        private var _driveSteer:Number = 0;     // eased steering input, -1..1

        private var _data:CityData;

        // Lane table (parallel arrays; a lane is 5 numbers, not an object).
        private var _laneX:Vector.<Number> = new Vector.<Number>();
        private var _laneZ0:Vector.<Number> = new Vector.<Number>();
        private var _laneZ1:Vector.<Number> = new Vector.<Number>();
        private var _laneDir:Vector.<Number> = new Vector.<Number>();
        // Free-roam drive set (batch 15): every carriageway rectangle (avenue
        // segs along z, street segs along x) shrunk by DRIVE_MARGIN. The union is
        // the drivable area; the overlap at an intersection is what lets the car
        // turn a corner (a point that leaves one rectangle is inside the other).
        private var _roadX0:Vector.<Number> = new Vector.<Number>();
        private var _roadX1:Vector.<Number> = new Vector.<Number>();
        private var _roadZ0:Vector.<Number> = new Vector.<Number>();
        private var _roadZ1:Vector.<Number> = new Vector.<Number>();

        // Fleet state.
        private var _vehLane:Vector.<int> = new Vector.<int>();
        private var _vehPos:Vector.<Number> = new Vector.<Number>();
        private var _vehSpeed:Vector.<Number> = new Vector.<Number>();
        private var _vehSlot:Vector.<int> = new Vector.<int>();
        private var _vehPal:Vector.<int> = new Vector.<int>();
        // Slots used per palette batch, so palette k's car n lands in batch k slot n.
        private var _palUsed:Array = [0, 0, 0];

        // Batch 16: lane -> car index buckets (counting sort, O(n), no allocation)
        // and the per-car gap to the next car in its lane. buildFollowing() writes
        // both each frame; the main loop only reads _gapAhead[i].
        private var _laneHead:Vector.<int> = new Vector.<int>();
        private var _laneCnt:Vector.<int> = new Vector.<int>();
        private var _laneCur:Vector.<int> = new Vector.<int>();
        private var _laneOrder:Vector.<int> = new Vector.<int>();
        private var _gapAhead:Vector.<Number> = new Vector.<Number>();

        private var _bodies:Vector.<DynMesh> = new Vector.<DynMesh>();
        private var _glass:DynMesh;          // glasshouse: trapezoid prism (raked windshield)
        private var _wheels:DynMesh;         // two axles per car, 8-sided prisms
        private var _hubs:DynMesh;           // one light hub disc per axle end
        private var _signs:DynMesh;          // taxi roof lamps (yellow-cab palette only)
        private var _signMat:MeshStandardMaterial;
        private var _under:DynMesh;
        private var _tail:DynMesh;
        private var _tailMat:MeshStandardMaterial;
        // Front light bar. Added with the look pass (README item 5): the reference
        // has white head-lamp points on the oncoming lanes and, on the wet road,
        // their reflection -- the mirror pass picks an emissive bar up for free,
        // which is why this needs no blending or road decal.
        private var _head:DynMesh;
        private var _headMat:MeshStandardMaterial;

        private var _rnd:uint = 0x9e3779b9;

        public function Traffic(data:CityData)
        {
            _data = data;
            root = new Group();
            root.name = "traffic";
            buildLanes();
            buildRoadRects();
            buildMeshes();
            spawnFleet();
            initFollow();
        }

        // ---------------------------------------------------------------- lanes

        private function buildLanes():void
        {
            var i:int;
            var j:int;
            var lanes:Array = _data.avenues;
            for (i = 0; i < lanes.length; i++)
            {
                var avenue:Object = _data.avenues[i];
                var ax:Number = Number(avenue["x"]);
                // A venue 1.6 km east of the window is still in the fixture (the
                // clip is per-segment); spawning cars there is pure waste.
                if (ax < -1100 || ax > 1100) continue;
                var segs:Array = avenue["segs"] as Array;
                for (j = 0; j < segs.length; j++)
                {
                    var seg:Array = segs[j] as Array;
                    var z0:Number = Number(seg[0]);
                    var z1:Number = Number(seg[1]);
                    var width:Number = Number(seg[2]);
                    var count:int = int(seg[3]);
                    if (count < 1) count = 1;
                    if (count > 4) count = 4;
                    var dir:int = int(seg[4]);
                    var k:int;
                    for (k = 0; k < count; k++)
                    {
                        var t:Number = (k + 0.5) / count - 0.5;
                        _laneX.push(ax + t * width * LANE_INSET);
                        _laneZ0.push(Math.min(z0, z1));
                        _laneZ1.push(Math.max(z0, z1));
                        // dir 0 = two-way: alternate lanes so oncoming traffic is
                        // actually oncoming.
                        var sign:Number = (dir == 0) ? ((k % 2 == 0) ? 1 : -1) : (dir > 0 ? 1 : -1);
                        _laneDir.push(sign);
                    }
                }
            }
        }

        // ---------------------------------------------------------- road rects
        // The drivable set for free-roam driving: the union of every carriageway
        // rectangle, shrunk by DRIVE_MARGIN so the car centre stays a half-width
        // plus a hand's breadth inside the kerb line. Avenue segs are
        // [z0, z1, width, lanes, dir] (run along z at a fixed x); street segs are
        // [x0, x1, dir, width] (run along x at a fixed z). 59 rectangles (18 avenue
        // + 41 street), so a point test is a linear scan of compares -- one or two
        // run per driven frame in update().
        private function buildRoadRects():void
        {
            var i:int;
            var j:int;
            var m:Number = DRIVE_MARGIN;
            for (i = 0; i < _data.avenues.length; i++)
            {
                var av:Object = _data.avenues[i];
                var ax:Number = Number(av["x"]);
                var segs:Array = av["segs"] as Array;
                for (j = 0; j < segs.length; j++)
                {
                    var s:Array = segs[j] as Array;
                    var hw:Number = Number(s[2]) * 0.5 - m;
                    if (hw < 1.2) continue;
                    this.pushRect(ax - hw, ax + hw,
                                  Math.min(Number(s[0]), Number(s[1])),
                                  Math.max(Number(s[0]), Number(s[1])));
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
                    this.pushRect(Math.min(Number(r[0]), Number(r[1])),
                                  Math.max(Number(r[0]), Number(r[1])),
                                  sz - hh, sz + hh);
                }
            }
        }

        private function pushRect(x0:Number, x1:Number, z0:Number, z1:Number):void
        {
            _roadX0.push(x0);
            _roadX1.push(x1);
            _roadZ0.push(z0);
            _roadZ1.push(z1);
        }

        // Point-in-drivable-set: inside any road rectangle.
        private function onRoad(x:Number, z:Number):Boolean
        {
            var n:int = _roadX0.length;
            var i:int;
            for (i = 0; i < n; i++)
            {
                if (x >= _roadX0[i] && x <= _roadX1[i] && z >= _roadZ0[i] && z <= _roadZ1[i])
                {
                    return true;
                }
            }
            return false;
        }

        // ----------------------------------------------------------- car following
        private function initFollow():void
        {
            var L:int = _laneX.length;
            var l:int;
            _laneHead.length = L;
            _laneCnt.length = L;
            _laneCur.length = L;
            for (l = 0; l < L; l++)
            {
                _laneHead[l] = 0;
                _laneCnt[l] = 0;
                _laneCur[l] = 0;
            }
            var m:int = _vehPos.length;
            _laneOrder.length = m;
            _gapAhead.length = m;
            for (l = 0; l < m; l++)
            {
                _laneOrder[l] = 0;
                _gapAhead[l] = 1e9;
            }
        }

        // Per-frame following pre-pass (batch 16): bucket the first n cars by lane
        // (counting sort, O(n)), order each bucket along its direction of travel
        // (insertion sort -- the order is stable over time because nothing can
        // overtake any more, so this is ~n compares), then write _gapAhead[i]:
        // the distance to the next car in the same lane, or 1e9 for the leader.
        // Reading a precomputed gap keeps the main loop O(1) per car; a per-car
        // rescan of its own lane would be sum(n_lane^2) = 108 k compares for the
        // 2100-car fleet in 41 lanes (51 cars a lane).
        private function buildFollowing(n:int):void
        {
            var L:int = _laneX.length;
            var l:int;
            for (l = 0; l < L; l++) _laneCnt[l] = 0;
            // The player-driven car is left OUT of the buckets: its _vehPos is
            // stale while driving (the driven position lives in _driveX/_driveZ and
            // the AI branch tests it explicitly), and a follower measuring its gap
            // to that stale slot stopped 4 m behind where the car really is.
            var skip:int = driveActive ? _driveCar : -1;
            for (l = 0; l < n; l++)
            {
                if (l == skip) continue;
                _laneCnt[_vehLane[l]]++;
            }
            var acc:int = 0;
            for (l = 0; l < L; l++)
            {
                _laneHead[l] = acc;
                _laneCur[l] = acc;
                acc += _laneCnt[l];
            }
            for (l = 0; l < n; l++)
            {
                if (l == skip) continue;
                var ln:int = _vehLane[l];
                var at:int = _laneCur[ln];
                _laneOrder[at] = l;
                _laneCur[ln] = at + 1;
            }
            for (l = 0; l < L; l++)
            {
                var first:int = _laneHead[l];
                var last:int = first + _laneCnt[l] - 1;
                if (last < first) continue;
                var dir0:Number = _laneDir[l];
                var q:int;
                for (q = first + 1; q <= last; q++)
                {
                    var car:int = _laneOrder[q];
                    var u:Number = _vehPos[car] * dir0;
                    var r:int = q - 1;
                    while (r >= first && _vehPos[_laneOrder[r]] * dir0 > u)
                    {
                        _laneOrder[r + 1] = _laneOrder[r];
                        r--;
                    }
                    _laneOrder[r + 1] = car;
                }
                for (q = first; q < last; q++)
                {
                    var a:int = _laneOrder[q];
                    _gapAhead[a] = dir0 * (_vehPos[_laneOrder[q + 1]] - _vehPos[a]);
                }
                _gapAhead[_laneOrder[last]] = 1e9;
            }
        }

        // Player-vs-traffic test: the other cars are solid world-axis boxes, 1.75 m
        // either side of their lane x and 4.1 m ahead/behind. Only the drivable
        // head of the fleet (n) is scanned, and the x test skips almost every car
        // at once, so this is a handful of compares per driven frame.
        private function hitTraffic(x:Number, z:Number, self:int, n:int):Boolean
        {
            var j:int;
            for (j = 0; j < n; j++)
            {
                if (j == self) continue;
                var dx:Number = _laneX[_vehLane[j]] - x;
                if (dx > 1.75 || dx < -1.75) continue;
                var dz:Number = _vehPos[j] - z;
                if (dz > 4.1 || dz < -4.1) continue;
                return true;
            }
            return false;
        }

        private function buildMeshes():void
        {
            var i:int;
            for (i = 0; i < PALETTE.length; i++)
            {
                var material:MeshStandardMaterial = new MeshStandardMaterial();
                material.color.setHex(PALETTE[i]);
                material.roughness = (i == 0) ? 0.32 : 0.5;
                material.metalness = 0.0;
                // TWO slots per car in the palette batch: the body AND the roof
                // slab that caps the glass band. A slot count of PALETTE_SPLIT[i]*2
                // is 1400 slots = 33.6 k vertices, still inside the 16-bit index.
                var mesh:DynMesh = new DynMesh(PALETTE_SPLIT[i] * 2, material, "cars" + i);
                _bodies.push(mesh);
                root.add(mesh.mesh);
            }

            // Cabin glass: a dielectric with a low roughness. metalness 0.6 here
            // meant "90% of the light that hits it is thrown away" -- no env map to
            // mirror, no diffuse to keep -- so every cabin rendered pure black.
            var glass:MeshStandardMaterial = new MeshStandardMaterial();
            // 0x3b5468 at 0.28 read as a flat dark band on a grey box. Lifted and
            // smoother (README item 2, "玻璃反光"): the sky probe is a single sample,
            // so the sheen has to come from a lower roughness + a lighter base.
            glass.color.setHex(0x46627a);
            glass.roughness = 0.20;
            glass.metalness = 0.0;
            // P0-B: the glasshouse is a TRAPEZOID prism (DynMesh.SHAPE_TAPER) --
            // the top is 0.78x the width and 0.62x the length of the base, so the
            // sides tumblehome and the front/rear faces rake like a windshield and
            // a rear window. Under instancing this costs one more 2100-instance
            // draw, not more per-frame vertex data.
            _glass = new DynMesh(CAR_COUNT, glass, "car-glass", DynMesh.SHAPE_TAPER);
            _glass.mesh.castShadow = false;
            root.add(_glass.mesh);

            // Wheels/underbody: one dark box per car, from the road up to the body.
            // Not decoration -- the body box sits 0.25 m off the asphalt and with
            // the shadow map inert on D3D12 that gap read as "the cars float".
            // Standing in for four wheels this way costs 12 triangles a car instead
            // of 48, and at street distance the eye reads it as the shadowed sill.
            var under:MeshStandardMaterial = new MeshStandardMaterial();
            under.color.setHex(0x14171c);
            under.roughness = 0.9;
            under.metalness = 0.0;
            _under = new DynMesh(CAR_COUNT, under, "car-under");
            _under.mesh.castShadow = false;
            root.add(_under.mesh);

            // Tail lights: one horizontal bar across the back of every car. It is
            // deliberately ONE box, not two lamps: DynMesh is indexed 16-bit, so a
            // second slot per car would double the vertex count for a detail that
            // reads as a single red band at street distance anyway. Emissive is the
            // only thing that survives a night frame -- a lit tail light is a light
            // source, not a red surface -- so Traffic.setNight() drives the intensity
            // the same way City.setNight() drives the signal lenses.
            _tailMat = new MeshStandardMaterial();
            _tailMat.color.setHex(0x2a0605);
            _tailMat.emissive.setHex(0xff2612);
            _tailMat.emissiveIntensity = 0.25;
            _tailMat.roughness = 0.45;
            _tailMat.metalness = 0.0;
            _tail = new DynMesh(CAR_COUNT, _tailMat, "car-tail");
            _tail.mesh.castShadow = false;
            root.add(_tail.mesh);

            // Headlights: the front mirror of the tail bar, warm white. By day it is
            // a pale strip (0.15); at night it is the brightest thing on the car.
            _headMat = new MeshStandardMaterial();
            _headMat.color.setHex(0x3a3a30);
            _headMat.emissive.setHex(0xfff0d0);
            _headMat.emissiveIntensity = 0.15;
            _headMat.roughness = 0.4;
            _headMat.metalness = 0.0;
            _head = new DynMesh(CAR_COUNT, _headMat, "car-head");
            _head.mesh.castShadow = false;
            root.add(_head.mesh);

            // P0-B wheels: two axles per car, each an 8-sided prism along x, slightly
            // wider than the body so the round discs sit proud of the side panel
            // (a cylinder flush with the body would z-fight its side face). The
            // tread is hidden inside the body; what reads is the dark wheel disc at
            // each corner, which is what the box-shaped cars were missing.
            var wheelMat:MeshStandardMaterial = new MeshStandardMaterial();
            wheelMat.color.setHex(0x0e1014);
            wheelMat.roughness = 0.88;
            wheelMat.metalness = 0.0;
            _wheels = new DynMesh(CAR_COUNT * 2, wheelMat, "car-wheels", DynMesh.SHAPE_CYL_X);
            _wheels.mesh.castShadow = false;
            root.add(_wheels.mesh);

            // Batch 14: a hub disc in the middle of every tyre. The 0.66 m wheel
            // prism was solid black -- from the side a car looked like it stood on
            // four holes. 0.34 m light grey prism, 9 mm wider than the tyre so
            // both end caps show as metal rims.
            var hubMat:MeshStandardMaterial = new MeshStandardMaterial();
            hubMat.color.setHex(0xb9bfc6);
            hubMat.roughness = 0.32;
            hubMat.metalness = 0.0;
            _hubs = new DynMesh(CAR_COUNT * 2, hubMat, "car-hubs", DynMesh.SHAPE_CYL_X);
            _hubs.mesh.castShadow = false;
            root.add(_hubs.mesh);

            // Taxi roof lamp (palette 0 = yellow cab): a small pale box on the roof
            // cap, lit at night. Other palettes leave their slot degenerate.
            _signMat = new MeshStandardMaterial();
            _signMat.color.setHex(0xf2e6b4);
            _signMat.emissive.setHex(0xfff0c0);
            _signMat.emissiveIntensity = 0.12;
            _signMat.roughness = 0.5;
            _signMat.metalness = 0.0;
            _signs = new DynMesh(CAR_COUNT, _signMat, "car-signs");
            _signs.mesh.castShadow = false;
            root.add(_signs.mesh);
        }

        // Same ramp as City's signal lenses: readable by day, unmistakable at night.
        public function setNight(value:Number):void
        {
            if (_tailMat != null) _tailMat.emissiveIntensity = 0.25 + value * 2.35;
            if (_headMat != null) _headMat.emissiveIntensity = 0.15 + value * 3.0;
            if (_signMat != null) _signMat.emissiveIntensity = 0.12 + value * 1.8;
        }

        // ------------------------------------------------------------ chase feed
        // Read-only view for the chase camera (NycM36, C key): lane x, z, heading
        // and speed of one car, plus the nearest DRAWN car to a world point. Kept
        // here so nothing outside Traffic reads the fleet vectors directly.
        public function carCount():int
        {
            return _vehPos.length;
        }

        // Cars actually drawn this frame (density trims the tail, as in update()).
        public function visibleCount():int
        {
            var d:Number = density < 0 ? 0 : (density > 1 ? 1 : density);
            return int(_vehPos.length * d);
        }

        public function carX(i:int):Number
        {
            if (driveActive && i == _driveCar) return _driveX;
            return _laneX[_vehLane[i]];
        }

        public function carZ(i:int):Number
        {
            if (driveActive && i == _driveCar) return _driveZ;
            return _vehPos[i];
        }

        public function carDir(i:int):Number
        {
            return _laneDir[_vehLane[i]];
        }

        public function carSpeed(i:int):Number
        {
            if (driveActive && i == _driveCar) return _driveV < 0 ? -_driveV : _driveV;
            return _vehSpeed[i];
        }

        // ------------------------------------------------------------- drive mode
        // V hands the player ONE car and it drives FREELY on the street network
        // (batch 15): the car keeps a heading, steering turns it (bicycle model in
        // update()), and the kerb collision test keeps the body on the road -- a
        // corner turn is possible because the avenue and the cross street overlap
        // at the intersection. It starts on the lane it was taken from, facing
        // that lane's direction.
        public function beginDrive(i:int):Boolean
        {
            if (i < 0 || i >= _vehPos.length) return false;
            var lane:int = _vehLane[i];
            _driveCar = i;
            _driveX = _laneX[lane];
            _driveZ = _vehPos[i];
            _driveV = _vehSpeed[i];
            _driveHeading = _laneDir[lane] > 0 ? 0 : Math.PI;
            _driveSteer = 0;
            driveThrottle = 0;
            driveSteer = 0;
            driveActive = true;
            return true;
        }

        public function endDrive():void
        {
            if (!driveActive) return;
            driveActive = false;
            driveThrottle = 0;
            driveSteer = 0;
            // Hand the car back to the NEAREST avenue lane. The player may be on a
            // cross street several blocks away now, so the old lane is wrong: the
            // AI only drives avenue lanes, so the car resumes on the lane whose
            // (x, clamped z) is closest, and that lane's z range clamps the
            // position. Resuming on the old lane teleported the car back.
            var i:int = _driveCar;
            if (i >= 0 && i < _vehPos.length && _laneX.length > 0)
            {
                var best:int = 0;
                var bestD:Number = Number.MAX_VALUE;
                var k:int;
                var n:int = _laneX.length;
                for (k = 0; k < n; k++)
                {
                    var dx:Number = _laneX[k] - _driveX;
                    var zc:Number = _driveZ;
                    if (zc < _laneZ0[k]) zc = _laneZ0[k];
                    else if (zc > _laneZ1[k]) zc = _laneZ1[k];
                    var dz:Number = zc - _driveZ;
                    var d:Number = dx * dx + dz * dz;
                    if (d < bestD) { bestD = d; best = k; }
                }
                _vehLane[i] = best;
                var z0:Number = _laneZ0[best];
                var z1:Number = _laneZ1[best];
                if (_driveZ < z0) _vehPos[i] = z0;
                else if (_driveZ > z1) _vehPos[i] = z1;
                else _vehPos[i] = _driveZ;
            }
            _driveCar = -1;
        }

        // Heading in radians (forward = (sin, cos)): the lane direction for an AI
        // car, the integrated heading while driving. The chase camera reads this,
        // so it swings round behind the car when the player turns.
        public function carHeading(i:int):Number
        {
            if (driveActive && i == _driveCar) return _driveHeading;
            return _laneDir[_vehLane[i]] > 0 ? 0 : Math.PI;
        }

        public function drivenCar():int
        {
            return driveActive ? _driveCar : -1;
        }

        // Signed m/s: negative while reversing (the speedometer shows the gear).
        public function driveSpeed():Number
        {
            return _driveV;
        }

        public function nearestCar(x:Number, z:Number):int
        {
            var n:int = visibleCount();
            var best:int = -1;
            var bestD:Number = Number.MAX_VALUE;
            var i:int;
            for (i = 0; i < n; i++)
            {
                var dx:Number = _laneX[_vehLane[i]] - x;
                var dz:Number = _vehPos[i] - z;
                var d:Number = dx * dx + dz * dz;
                if (d < bestD) { bestD = d; best = i; }
            }
            return best;
        }

        private function nextRandom():Number
        {
            _rnd = (_rnd * 1664525 + 1013904223) >>> 0;
            return _rnd / 4294967296;
        }

        private function spawnFleet():void
        {
            var laneCount:int = _laneX.length;
            if (laneCount == 0) return;

            // Even spacing along the CONCATENATED lane list, not a uniform random
            // draw per lane. A random draw is what produced the empty avenue: with
            // 54 lanes and 54 cars the odds that any two land inside one 120 m view
            // are tiny, and a run of empty street is indistinguishable from "the
            // traffic system is not running". Deterministic spacing also means the
            // density does not change when CAR_COUNT does -- only the gap does.
            var totalLen:Number = 0;
            var k:int;
            for (k = 0; k < _palUsed.length; k++) _palUsed[k] = 0;
            for (k = 0; k < laneCount; k++) totalLen += (_laneZ1[k] - _laneZ0[k]);
            if (totalLen <= 0) return;

            var step:Number = totalLen / CAR_COUNT;
            var cursor:Number = 0;      // distance travelled along the lane list
            var target:Number = step * 0.5;
            var lane:int = 0;
            var i:int;
            for (i = 0; i < CAR_COUNT; i++)
            {
                while (lane < laneCount)
                {
                    var len:Number = _laneZ1[lane] - _laneZ0[lane];
                    if (cursor + len >= target) break;
                    cursor += len;
                    lane++;
                }
                if (lane >= laneCount) break;

                var pal:int = i % PALETTE.length;      // exact mix, no sampling
                _vehPal.push(pal);
                _vehSlot.push(_palUsed[pal] as int);
                _palUsed[pal] = (_palUsed[pal] as int) + 1;

                _vehLane.push(lane);
                var z0:Number = _laneZ0[lane];
                var z1:Number = _laneZ1[lane];
                // +-25% of the gap, so the row reads as traffic and not as a train.
                var jitter:Number = (nextRandom() - 0.5) * step * 0.5;
                var z:Number = z0 + (target - cursor) + jitter;
                if (z < z0) z = z0;
                if (z > z1) z = z1;
                _vehPos.push(z);
                // 8..14 m/s: a Manhattan avenue between a green light and the next
                // red one, not a highway.
                _vehSpeed.push(8 + nextRandom() * 6);

                target += step;
            }
        }

        // ----------------------------------------------------------------- frame

        public function update(dt:Number):void
        {
            var i:int;
            for (i = 0; i < _bodies.length; i++) _bodies[i].reset();
            _glass.reset();
            _under.reset();
            _tail.reset();
            _head.reset();
            _wheels.reset();
            _hubs.reset();
            _signs.reset();

            var cap:Number = dt > 0.25 ? 0.25 : dt;   // a stalled frame must not launch cars
            var n:int = int(_vehPos.length * (density < 0 ? 0 : (density > 1 ? 1 : density)));
            // The player-driven car must be drawn even when the density slider trims
            // the tail of the fleet (it is otherwise just slot `_driveCar`).
            if (driveActive && _driveCar >= n && _driveCar < _vehPos.length) n = _driveCar + 1;
            buildFollowing(n);
            for (i = 0; i < n; i++)
            {
                var lane:int = _vehLane[i];
                var x:Number;
                var z:Number;
                var heading:Number;
                if (driveActive && i == _driveCar)
                {
                    // Drive mode (V): the whole car state integrates HERE, not in
                    // NycM36, so the mesh, the chase camera and the speedometer
                    // read one state (same rule as batch 13).
                    var v:Number = _driveV;
                    if (driveThrottle > 0) v += DRIVE_ACCEL * driveThrottle * cap;
                    else if (driveThrottle < 0)
                    {
                        if (v > 0.2) v -= DRIVE_BRAKE * cap;
                        else v += DRIVE_ACCEL * 0.6 * driveThrottle * cap;   // reverse
                    }
                    else
                    {
                        // coasting: friction toward zero, never crossing it
                        if (v > 0) { v -= DRIVE_COAST * cap; if (v < 0) v = 0; }
                        else if (v < 0) { v += DRIVE_COAST * cap; if (v > 0) v = 0; }
                    }
                    if (v > DRIVE_VMAX) v = DRIVE_VMAX;
                    if (v < DRIVE_VREV) v = DRIVE_VREV;
                    // Steering input eases toward the key (a keyboard has no wheel):
                    // full lock in ~0.3 s, re-centres when the key is released.
                    var ds:Number = DRIVE_STEER_RATE * cap;
                    if (driveSteer > _driveSteer + ds) _driveSteer += ds;
                    else if (driveSteer < _driveSteer - ds) _driveSteer -= ds;
                    else _driveSteer = driveSteer;
                    // Bicycle model: yaw rate = v / L * tan(lock), capped by a
                    // lateral-acceleration limit so full lock at 24 m/s is a lane
                    // change and not a 90-degree snap (turn radius >= v^2 / a).
                    // Reversing flips the sign with v, as a real car does.
                    if (_driveSteer != 0 && v != 0)
                    {
                        var yr:Number = (v / DRIVE_WHEELBASE) * Math.tan(_driveSteer * DRIVE_STEER_MAX);
                        var la:Number = v * yr;
                        if (la < 0) la = -la;
                        if (la > DRIVE_LAT_MAX) yr *= DRIVE_LAT_MAX / la;
                        _driveHeading += yr * cap;
                        if (_driveHeading > Math.PI) _driveHeading -= Math.PI * 2;
                        else if (_driveHeading < -Math.PI) _driveHeading += Math.PI * 2;
                    }
                    var fx:Number = Math.sin(_driveHeading);
                    var fz:Number = Math.cos(_driveHeading);
                    var nx:Number = _driveX + fx * v * cap;
                    var nz:Number = _driveZ + fz * v * cap;
                    if (v != 0 && hitTraffic(nx, nz, i, n))
                    {
                        // Other traffic is solid: stop against the car in the way
                        // rather than driving through it. (AI cars do not brake for
                        // the player, so one may still pass through from behind.)
                        nx = _driveX;
                        nz = _driveZ;
                        v = 0;
                    }
                    if (onRoad(nx, nz))
                    {
                        _driveX = nx;
                        _driveZ = nz;
                        _driveV = v;
                    }
                    else if (onRoad(nx, _driveZ))
                    {
                        // The kerb blocks z: slide along it and bleed speed until the
                        // heading is parallel to the road again.
                        _driveX = nx;
                        _driveV = v * (1 - 1.5 * cap);
                    }
                    else if (onRoad(_driveX, nz))
                    {
                        _driveZ = nz;
                        _driveV = v * (1 - 1.5 * cap);
                    }
                    else
                    {
                        _driveV = 0;            // head-on into the kerb: stop
                    }
                    x = _driveX;
                    z = _driveZ;
                    heading = _driveHeading;
                }
                else
                {
                    var dir:Number = _laneDir[lane];
                    x = _laneX[lane];
                    // Batch 16: yield to the nearest thing ahead in this lane -- the
                    // next AI car (_gapAhead, written by buildFollowing) or the
                    // player's car (measured right here). Allowed speed is the
                    // constant time-headway bound, capped by the car's cruise speed;
                    // a clear lane (1e9) leaves the cruise untouched.
                    var sp:Number = _vehSpeed[i];
                    var ahead:Number = _gapAhead[i];
                    if (driveActive)
                    {
                        // the player's car, if it is within AI_SIDE_X of this lane
                        var pdx:Number = _driveX - x;
                        if (pdx <= AI_SIDE_X && pdx >= -AI_SIDE_X)
                        {
                            var pg:Number = dir * (_driveZ - _vehPos[i]);
                            if (pg > 0 && pg < ahead) ahead = pg;
                        }
                    }
                    if (ahead < 1e8)
                    {
                        var allow:Number = (ahead - AI_GAP) / AI_HEAD;
                        if (allow < 0) allow = 0;
                        if (allow < sp) sp = allow;
                    }
                    z = _vehPos[i] + dir * sp * cap;
                    var z0:Number = _laneZ0[lane];
                    var z1:Number = _laneZ1[lane];
                    if (z > z1) z = z0 + (z - z1);
                    else if (z < z0) z = z1 - (z0 - z);
                    _vehPos[i] = z;
                    heading = (dir > 0) ? 0 : Math.PI;
                }
                var yaw:Number = heading;
                // Forward unit vector: the lane sign for an AI car, the car's own
                // heading while driving. Every part hangs off it instead of off
                // the old +/-z lane direction (batch 15: a turned car has to be
                // drawn turned, tail-then-wheels along the heading).
                var hfx:Number = Math.sin(heading);
                var hfz:Number = Math.cos(heading);
                // Body and cabin are written into DIFFERENT meshes at the same
                // slot index, so car k's cabin always lands on car k's body even
                // though the bodies are grouped by palette.
                var body:DynMesh = _bodies[_vehPal[i]];
                var bslot:int = (_vehSlot[i] as int) * 2;
                // P0-B silhouette, bottom to top: wheels -> dark sill -> body slab ->
                // tapered glasshouse -> roof cap (the glasshouse sits toward the rear
                // by 0.30 m, so the hood is longer than the deck -- a sedan's stance).
                var cx:Number = x - hfx * 0.30;
                var cz:Number = z - hfz * 0.30;
                body.boxAt(bslot, x, 0.60, z, CAR_W, 0.66, CAR_L, yaw);
                // Roof cap matches the cabin's TOP (0.78 x CAR_W-0.14 wide, 0.62 x
                // CAR_L*0.56 long) instead of hovering as a separate slab.
                body.boxAt(bslot + 1, cx, 1.455, cz, CAR_W - 0.52, 0.075, CAR_L * 0.345, yaw);
                _glass.boxAt(i, cx, 1.16, cz, CAR_W - 0.14, 0.54, CAR_L * 0.56, yaw);
                _under.boxAt(i, x, 0.30, z, CAR_W - 0.18, 0.36, CAR_L * 0.84, yaw);
                // The tail is behind the car in the direction it is NOT travelling.
                _tail.boxAt(i, x - hfx * (CAR_L * 0.5), 0.74, z - hfz * (CAR_L * 0.5), CAR_W * 0.78, 0.13, 0.05, yaw);
                _head.boxAt(i, x + hfx * (CAR_L * 0.5), 0.70, z + hfz * (CAR_L * 0.5), CAR_W * 0.72, 0.12, 0.05, yaw);
                // Axles: 1.20 m ahead of centre, 1.30 behind (wheelbase 2.5 m). The
                // prism runs along local x, so iSize = (width, diameter, diameter)
                // and its width is 12 mm over the body to keep the discs visible.
                _wheels.boxAt(i * 2, x + hfx * 1.20, 0.33, z + hfz * 1.20, CAR_W + 0.012, 0.66, 0.66, yaw);
                _wheels.boxAt(i * 2 + 1, x - hfx * 1.30, 0.33, z - hfz * 1.30, CAR_W + 0.012, 0.66, 0.66, yaw);
                _hubs.boxAt(i * 2, x + hfx * 1.20, 0.33, z + hfz * 1.20, CAR_W + 0.030, 0.34, 0.34, yaw);
                _hubs.boxAt(i * 2 + 1, x - hfx * 1.30, 0.33, z - hfz * 1.30, CAR_W + 0.030, 0.34, 0.34, yaw);
                if (_vehPal[i] == 0) _signs.boxAt(i, cx, 1.57, cz, 0.52, 0.15, 0.26, yaw);
            }

            for (i = 0; i < _bodies.length; i++) _bodies[i].commit();
            _glass.commit();
            _under.commit();
            _tail.commit();
            _head.commit();
            _wheels.commit();
            _hubs.commit();
            _signs.commit();
        }
    }
}