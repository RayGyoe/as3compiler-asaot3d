// Crowd -- the batch-24 pedestrian system: the reference's crowd simulation
// (temp/refnew/slop/js/pedestrian-system.js, 1225 lines) ported whole. The
// reference's instanced renderer is NOT ported here: every rig is handed to
// PedRender (begin / add(rig, distance) / end), which owns the meshes attached
// to `root`.
//
// The reference is a factory of module-level `let`s and inner functions; this
// is the same state as fields of one object, the same functions as private
// methods, in the reference's own order. Host inputs (focus, camera, signals,
// the player, the movers) come from Traffic's accessors; the walker / curb
// lists and the neighbour grid live on Ped / TRoadNode.
//
// PORTED (reference line ranges):
//   10-17     NUM_PEDS .. PED_AVOID_INTERVAL, clamp
//   17-58     HOTSPOTS, crowdDensity
//   60        roadBusyness
//   62-66     KNOCK_SPEED, LIE_MIN / LIE_MAX / LIE_LIMIT, RAGDOLL_RANGE
//   68-82     the system's state and the walkers / curb lists on every node
//   84-146    the 480 Ped records and their rigs
//   148-165   KERB, the track scratch, sidewalkTrack / crosswalkTrack
//   167-196   QUEUE_GAP, curbNodes, curbProgress, nextCrossingLeg, atCurb, gatherCurbs
//   198-247   spawnWeights / edgePeak / pedTarget, refreshSpawnWeights, spawnEdge, densityAccepts
//   249-262   crowdAt
//   264-327   spawnPed
//   329-337   PED_ACCEL .. PED_LOOKAHEAD
//   339-354   escapeRoom
//   356-392   playerContactTime
//   394-401   turnPed
//   403-463   avoidPlayer
//   465-484   GRID, GRID_N, gridHead / gridNext, gridCol / gridRow, gridAdd, rebuildGrid
//   486-534   BODY .. laneFree, shiftFits, sameQueue
//   535-677   steer
//   679-694   queuePenalty
//   696-706   playerComing
//   708-878   walkedNodes, walk
//   880-946   endConversation, meetingCells, meet
//   948-957   SIDEWALK_Y / CROSSWALK_Y (our kerb heights), pedGround
//   959-989   renderPed
//   991-1063  update
//   1065-1075 the fall world, fallen, _points / _bind / _local, worldGround, onHit
//   1078-1133 struck, knockDown
//   1135-1195 updateFall
//   1197-1215 startRise, smoothstep
//
// DEVIATIONS (all of them; TODO-B24 marks the ones that leave something out):
//   * Kerb heights: the reference's SIDEWALK_Y 0.22 / CROSSWALK_Y 0.012 are its
//     own; ours are the drawn geometry's 0.15 / 0.012 (City.SIDEWALK_Y), and
//     PedNav.sidewalkY / roadY are set from them so the ragdoll's ground query
//     matches what is on screen (PedNav's header asks the crowd to do this).
//   * Host inputs: the reference closes over a `player` object, a `movers` array
//     and Traffic's callbacks. Here they are Traffic's accessors, read once per
//     update into `_player` (an Object rebuilt field by field, never
//     re-allocated), `_movers`, `_nearEdges`, `_nearSignals`, `_focusX` .. `_mode`.
//     Dot access on an Object is as_dyn_get / as_dyn_set; the hot paths
//     (playerContactTime, avoidPlayer, steer's player block) read it into typed
//     locals first.
//   * `clock = elapsed` -> `_clock += dt`: Crowd.update(dt) has the old Crowd's
//     signature (NycM36 calls `_crowd.update(dt)`), so the system keeps its own
//     monotonic clock. dt < 0 -> 0, dt > 0.1 -> 0.1, `_traffic.gatherMovers(dt)`
//     runs first, then `_clock += dt`, then the reference's update() body.
//     dt == 0 (NycM36's startup call) still runs the 6-pedestrian spawn pass,
//     and nothing in the frame divides by dt.
//   * `player.entity.position.y > -1` in pedRange -> true whenever
//     playerActive(): this app's player has no vertical entity state.
//   * refreshSpawnWeights' cache check keeps the reference's "length + first and
//     last element identity", plus two extra triggers (TODO-B24(spawncache)):
//     the focus moved more than 20 m since the last refresh, or the near-signal
//     count changed. Traffic rebuilds _nearEdges IN PLACE (Traffic.refreshNear),
//     so its elements can all change while the length and both ends stay put.
//   * `density` (the panel slider, 0..1) is the ONE change to the reference's
//     behaviour: the reference's own target derivation is kept in
//     `_pedTargetBase` and the live target is that scaled by the slider,
//     `_pedTarget = Math.round(_pedTargetBase * clamp01(density))`. density 1
//     reproduces the reference exactly.
//   * roadBusyness: the reference's `e.general` (its centreline-only edge flag)
//     has no counterpart on our graph (see PedRoutes' header), so the test is
//     `e.axis == "ave"`.
//   * Maps keyed by object identity -> Objects keyed by string: `edgePeak` by
//     String(e.id), the meeting cells by the reference's own
//     `(ix + 16384) * 32768 + (iz + 16384)` as a key string.
//   * routes.next()'s queuePenalty callback: PedRoutes.next has no penalty
//     parameter, so nextPath() reproduces its scoring from routes.links() plus
//     `- queuePenalty(path)` (same shape of Math.random() call order).
//   * routes.canDodge(ax, az, ux, uz, t, offset) takes expanded numbers instead
//     of the reference's probe object, and PedRoutes.canDodge measures the
//     corner clear from the ON-LINE point (ax + ux*t), not from the walker's
//     currently shifted position the reference's probe.x / probe.z carried.
//     TODO-B24(dodge): pass a from-x / from-z if a shifted probe ever matters;
//     the difference is at most LINE_SHIFT (1.3 m) at the sidewalk edge.
//   * Object.assign(p, track) -> assignTrack(p, track): a field-by-field copy of
//     ax / az / ux / uz / len / node / side / line plus p.route = track. The
//     route record keeps its own edge / from / to / block / before / after, and
//     the ped code still reads them through p.route["edge"], p.route["block"].
//   * Language subset: Math.hypot -> hyp(); Math.sign -> an inline ternary;
//     steer's NaN sentinel for "no passing side chosen" -> a Boolean
//     `haveTarget`; every closed-over helper closure (yieldToLine, the
//     [right, left] and [1, 0.6, 0.3] loops, the trail loops) became a private
//     method or an explicit loop; `for (const x of a)` -> indexed loops;
//     typed locals throughout; Float64Array / Int32Array scratch ->
//     Vector.<Number> / Vector.<int> fields.
//   * ragdoll.contact.includes(2) -> contactHas(contact, 2), a 17-element scan.
//   * ragdoll.pelvisX / pelvisZ / prone are METHODS on Ragdoll (not getters) and
//     are called as such; PRONE_RISE / SUPINE_RISE are Objects whose "duration"
//     and "forward" are read by key; rig.ragdollBind(out) fills the scratch
//     buffer (void) instead of returning a fresh one.
//   * The fall world: world.ground(x, z) -> _nav.groundAt(x, z). The reference's
//     world.colliders / world.contact / setWorld are gone -- Ragdoll.as has no
//     wall pass (see its header). worldGround is a static function over the
//     static _navStatic, which is set by the constructor (one Crowd per app).
//   * TODO-B24(onHit): the reference's setHitListener (a collision report for
//     whoever was knocked down, fed to its spark system) has no consumer here:
//     this app has no spark / collision-report system (see Traffic.as header).
//   * `p.type = 'pedestrian'` from the reference's record literal has no reader
//     anywhere in the reference, and Ped has no such field.
//   * `wrapAngle`, `frameYX` and friends are not used; `Math.random()` is used
//     exactly as the reference does (unseeded), while the per-person constants
//     are the reference's deterministic prand(i, k) rolls.
//   * Allocations: the neighbour grid, the steering band tables, the meeting
//     cell lists and the spawn weights are reused, and the reference's shared
//     `track` / `probe` scratch objects are fields. Two small per-frame
//     allocations remain: the meeting-cell map is re-created once a second
//     (Map.clear()), and the `pedGround` / worldGround Function values handed
//     to PedRig.update are built per call -- a static method used as a value is
//     a fresh as_fn closure in the generated C (one ~32 B GC object per
//     pedestrian per frame). TODO-B24(groundfn): cache both in Function fields
//     if that shows up in a profile; the call form here is the one the rest of
//     the batch assumes.
package city
{
    import asaot.three.objects.Group;

    public class Crowd
    {
        // ------------------------------------------------------- the population
        public static const PED_COUNT:int = 480;       // the pool (reference NUM_PEDS)
        public static const NUM_PEDS:int = 480;
        public static const PED_BASE:int = 340;        // people out around an ordinary block
        public static const PED_RADIUS:Number = 320;   // the radius people are kept inside
        public static const NEAR_RADIUS:Number = 350;  // ... and the one spawn weights are sampled in
        public static const PED_SPAWN_DISTANCE:Number = 150;
        public static const PED_AVOID_INTERVAL:Number = 0.12;

        // Our kerb heights (the reference's own were 0.22 / 0.012).
        public static const SIDEWALK_Y:Number = 0.15;
        public static const CROSSWALK_Y:Number = 0.012;

        // ------------------------------------------------------- walking constants
        private static const KERB:Number = 1.6;          // m along a crosswalk track pedestrians wait to cross
        private static const QUEUE_GAP:Number = 0.62;    // m from one person standing in a queue to the next
        private static const PED_ACCEL:Number = 1.3;     // m/s^2 setting off
        private static const PED_BRAKE:Number = 1.6;     // m/s^2 easing to a stop
        private static const TURN_TIME:Number = 0.85;    // s turning round at the end of the track
        private static const PED_ESCAPE_SPEED:Number = 5;
        private static const PED_ESCAPE_ACCEL:Number = 9;
        private static const PED_ESCAPE_BRAKE:Number = 6;
        private static const PED_LOOKAHEAD:Number = 1.5;

        // ------------------------------------------------------- steering constants
        private static const GRID:Number = 5;            // m per neighbour-grid cell
        private static const GRID_N:int = 150;           // cells a side
        private static const BODY:Number = 0.62;         // centre to centre, two people passing each other
        private static const SHIFT_RATE:Number = 0.75;   // m/s stepping sideways while walking
        private static const LINE_SHIFT:Number = 1.3;    // how far a walker strays from its line on a sidewalk
        private static const STRIPE_SHIFT:Number = 0.8;  // ... within the stripes of a crosswalk
        private static const ROUND_CAR:Number = 3.8;     // ... on a crosswalk, walking round a car
        private static const SLOW_PLAYER:Number = 1.5;   // m/s: a player vehicle slower than this is walked round
        private static const BLOCKED_TURN:Number = 3;    // s waiting behind someone standing still before turning back
        private static const MAX_NEAR:Number = 48;       // people looked at once in the walker's own frame

        // ------------------------------------------------------- fall constants
        private static const KNOCK_SPEED:Number = 1.8;
        private static const LIE_MIN:Number = 1.2;
        private static const LIE_MAX:Number = 6;
        private static const LIE_LIMIT:Number = 14;
        private static const RAGDOLL_RANGE:Number = 160; // m from the focus: beyond it a body is just left lying

        // How busy the sidewalks are around (x, z) relative to an ordinary midtown block (5th Ave is x = 0,
        // 42nd St z = 0, north is -z): [x0, z0, x1, z1, reach (m), weight]. The reference's const array.
        private static const HOTSPOTS:Array = [
            [-532, 0, -630, -402, 140, 3.2],      // Times Square & Duffy Square, 42nd to 47th St
            [-357, 556, -288, 726, 150, 2.2],     // Herald Square
            [-760, 700, -700, 860, 140, 1.9],     // Penn Station & Madison Square Garden
            [311, -67, 311, -67, 200, 1.9],       // Grand Central
            [-310, 82, -83, 82, 140, 1.5],        // Bryant Park & the Library
            [0, -560, 0, -1180, 90, 1.8],         // Fifth Avenue's shops
            [-300, -560, -130, -640, 140, 1.6],   // Rockefeller Center
            [-860, -1375, -860, -1375, 160, 1.4], // Columbus Circle
            [-1135, 0, 470, 0, 45, 1.3],          // 42nd St
            [-860, 641, 155, 641, 45, 1.3],       // 34th St
            [180, 1990, 300, 2210, 170, 1.9],     // Union Square
            [29, 1566, 29, 1566, 170, 1.3],       // Madison Square & the Flatiron
            [-20, 2870, -20, 2870, 170, 1.4],     // Washington Square
            [345, 3300, 305, 3950, 90, 1.7],      // Broadway through SoHo
            [-100, 3550, 400, 3700, 220, 1.3],    // SoHo
            [-100, 4080, 1050, 4225, 60, 1.4],    // Canal St
            [650, 4250, 650, 4250, 220, 1.5],     // Chinatown
            [300, 5300, 300, 5300, 200, 1.3],     // Fulton St & the Oculus
            [-204, 5255, -204, 5255, 180, 1.3],   // the World Trade Center
            [265, 5753, 265, 5753, 220, 1.4],     // Wall St
            [-900, -6723, 470, -6723, 50, 1.5]    // 125th St
        ];

        // The reference's `[1, 0.6, 0.3]` shift attempts in steer().
        private static const SHIFT_PARTS:Array = [1, 0.6, 0.3];

        // ------------------------------------------------------- public surface
        public var root:Group;
        // The panel's slider (0..1); scales the live target (see refreshSpawnWeights).
        public var density:Number = 1;
        public var peds:Array = new Array();     // 480 Ped
        public var fallen:Array = new Array();   // who is down (or getting up, or walking back) this frame
        // Batch 27: audio collision listener (reference controllerManager
        // .setCollisionListener): fired once per pedestrian knockdown.
        public var onCollision:Function = null;

        // ------------------------------------------------------- host
        private var _traffic:Traffic;
        private var _nav:PedNav;
        private var _routes:PedRoutes;
        private var _render:PedRender;
        private var _clock:Number = 0;
        private var _focusX:Number = 0;
        private var _focusZ:Number = 140;
        private var _hasView:Boolean = false;
        private var _pedRange:Number = 0;
        private var _pedCursor:int = 0;
        private var _mode:String = '';
        private var _frame:int = 0;
        private var _nearEdges:Array = null;
        private var _nearSignals:Array = null;
        private var _movers:Array = null;

        // The reference's `player`: filled in by the constructor with one record and
        // refilled every update (it is never re-allocated).
        private var _player:Object = null;

        // ------------------------------------------------------- neighbour grid
        private var _gridHead:Vector.<int> = null;   // first person in each cell, -1 for none
        private var _gridNext:Vector.<int> = null;   // the next person in the same cell
        private var _gridX0:Number = 0;
        private var _gridZ0:Number = 0;

        // ------------------------------------------------------- steering scratch
        private var _nearL0:Vector.<Number> = null;
        private var _nearL1:Vector.<Number> = null;
        private var _nearF0:Vector.<Number> = null;
        private var _nearF1:Vector.<Number> = null;
        private var _nearCount:int = 0;
        private var _steerRoom:Number = Infinity;    // room & speed limit the last steer() found
        private var _steerCap:Number = Infinity;

        // ------------------------------------------------------- spawn weights
        private var _spawnWeights:Array = new Array();
        private var _edgePeak:Object = null;         // edge id -> the busiest density sampled along it
        private var _spawnTotal:Number = 0;
        private var _spawnCount:int = -1;
        private var _spawnFirst:TRoadEdge = null;
        private var _spawnLast:TRoadEdge = null;
        private var _spawnX:Number = 1e9;            // focus at the last refresh (see the header)
        private var _spawnZ:Number = 1e9;
        private var _spawnSigCount:int = -1;
        private var _pedTargetBase:int = PED_BASE;   // the reference's derived target
        private var _pedTarget:int = PED_BASE;       // ... scaled by `density`

        // ------------------------------------------------------- per-frame lists
        private var _walkedNodes:Array = new Array();
        private var _curbNodes:Array = new Array();

        // ------------------------------------------------------- meeting cells
        private var _meetingCells:Object = null;     // key -> Array of Ped
        private var _usedMeetingCells:Array = new Array();
        private var _meetingCellPool:Array = new Array();
        private var _nextMeeting:Number = 0;

        // ------------------------------------------------------- fall scratch
        private var _points:Vector.<Number> = null;  // 17 x 3
        private var _bind:Vector.<Number> = null;    // 17 x 3
        private var _local:Vector.<Number> = null;   // 3
        private var _trackPick:Object = null;        // the reference's shared `track`

        // The nav worldGround() reads: one Crowd per app (the reference's world closure).
        private static var _navStatic:PedNav = null;

        // ============================================================= helpers
        private static function clamp(x:Number, lo:Number, hi:Number):Number
        {
            return Math.max(lo, Math.min(hi, x));
        }

        private static function clamp01(x:Number):Number
        {
            return x < 0 ? 0 : x > 1 ? 1 : x;
        }

        // Math.hypot is not in the compiler subset.
        private static function hyp(x:Number, y:Number):Number
        {
            return Math.sqrt(x * x + y * y);
        }

        // random.js prand(x, z, k) with k = 0: a deterministic hash in [0, 1).
        private static function prand(x:Number, z:Number):Number
        {
            var s:Number = Math.sin(x * 12.9898 + z * 78.233) * 43758.5453;
            return s - Math.floor(s);
        }

        private static function smoothstep(t:Number):Number
        {
            return t <= 0 ? 0 : t >= 1 ? 1 : t * t * (3 - 2 * t);
        }

        // How busy the sidewalks are around (x, z), relative to an ordinary midtown block.
        private static function crowdDensity(x:Number, z:Number):Number
        {
            var level:Number = z < -5300 ? 0.7 : z < -1300 ? 0.75 : z > 750 ? 0.95 : 1.15; // Harlem, uptown, downtown
            if (x < -1250 || x > 900) level *= 0.85; // out towards the rivers
            var boost:Number = 0;
            var i:int;
            for (i = 0; i < HOTSPOTS.length; i++)
            {
                var h:Array = HOTSPOTS[i] as Array;
                var x0:Number = Number(h[0]), z0:Number = Number(h[1]);
                var x1:Number = Number(h[2]), z1:Number = Number(h[3]);
                var reach:Number = Number(h[4]), weight:Number = Number(h[5]);
                var sx:Number = x1 - x0, sz:Number = z1 - z0;
                var t:Number = (sx != 0 || sz != 0) ? clamp(((x - x0) * sx + (z - z0) * sz) / (sx * sx + sz * sz), 0, 1) : 0;
                var dx:Number = x - x0 - sx * t, dz:Number = z - z0 - sz * t;
                var u:Number = 1 - (dx * dx + dz * dz) / (reach * reach);
                if (u > 0)
                {
                    var w:Number = (weight - 1) * u * u;
                    if (w > boost) boost = w;
                }
            }
            return level * (1 + boost);
        }

        // Avenues are busier than side streets (the reference's `e.general` has no
        // counterpart on our graph -- see the header).
        private static function roadBusyness(e:TRoadEdge):Number
        {
            return e.axis == 'ave' ? 1.3 : e.half >= 7 ? 1.15 : 0.8;
        }

        // The walking surface around a pedestrian: our sidewalks are SIDEWALK_Y
        // above the road, and crosswalk tracks start and end with 2 m of sidewalk
        // (the rig steps down and up the kerbs).
        private static function pedGround(owner:Object, x:Number, z:Number):Number
        {
            var p:Ped = owner as Ped;
            if (p == null || p.node == null) return SIDEWALK_Y;
            var t:Number = (x - p.ax) * p.ux + (z - p.az) * p.uz;
            return (t > 2 && t < p.len - 2) ? CROSSWALK_Y : SIDEWALK_Y;
        }

        // The reference's worldGround: the same nav query the ragdoll lands on.
        private static function worldGround(owner:Object, x:Number, z:Number):Number
        {
            return _navStatic.groundAt(x, z);
        }

        // ragdoll.contact.includes(kind), 17 points.
        private static function contactHas(contact:Vector.<int>, kind:int):Boolean
        {
            var i:int;
            for (i = 0; i < contact.length; i++)
            {
                if (contact[i] == kind) return true;
            }
            return false;
        }

        // The 2 m meeting cell key: the reference packs the pair into one number.
        private static function meetingKey(ix:int, iz:int):String
        {
            return String((ix + 16384) * 32768 + (iz + 16384));
        }

        // ============================================================= construction
        public function Crowd(data:CityData, traffic:Traffic)
        {
            _traffic = traffic;
            root = new Group();
            root.name = 'crowd';
            _nav = new PedNav(data);
            _nav.sidewalkY = SIDEWALK_Y;
            _nav.roadY = CROSSWALK_Y;
            _navStatic = _nav;
            _routes = new PedRoutes(traffic.net(), _nav);
            _render = new PedRender(root);

            _gridHead = new Vector.<int>(GRID_N * GRID_N, true);
            _gridNext = new Vector.<int>(NUM_PEDS, true);
            _nearL0 = new Vector.<Number>(48, true);
            _nearL1 = new Vector.<Number>(48, true);
            _nearF0 = new Vector.<Number>(48, true);
            _nearF1 = new Vector.<Number>(48, true);
            _points = new Vector.<Number>(Ragdoll.COUNT * 3, true);
            _bind = new Vector.<Number>(Ragdoll.COUNT * 3, true);
            _local = new Vector.<Number>(3, true);
            _edgePeak = {};
            _meetingCells = {};
            _trackPick = {};
            _player = { active: false, x: 0, z: 0, vx: 0, vz: 0, fx: 0, fz: 0,
                yawRate: 0, halfW: 0, halfL: 0 };
            var gi:int;
            for (gi = 0; gi < GRID_N * GRID_N; gi++) _gridHead[gi] = -1;

            // The curb queue and the walker list live on every node (reference L77-80).
            var nodes:Array = traffic.net().nodes;
            var i:int;
            for (i = 0; i < nodes.length; i++)
            {
                var n:TRoadNode = nodes[i] as TRoadNode;
                n.walkers = new Array();
                n.curb = new Array();
            }

            // One rig per pedestrian, with its own build, height, sex, hair and gait
            // (reference L85-146, same deterministic rolls).
            for (i = 0; i < NUM_PEDS; i++)
            {
                var female:Boolean = prand(i, 1) < 0.48;
                var hairRoll:Number = prand(i, 2);
                var p:Ped = new Ped();
                p.placed = false;
                p.crossesStreets = i % 6 == 0;
                p.x = 0;
                p.z = 0;
                p.ax = 0;
                p.az = 0;
                p.ux = 0;
                p.uz = 1;
                p.len = 1;
                p.t = 0;
                p.dir = 1;
                p.node = null;
                p.side = 0;
                p.coord = 0;
                p.line = 0;
                p.waiting = false;
                p.walkDelay = 0.2 + prand(i, 8) * 1.3;
                p.walkAt = -1;
                p.speed = 1.22 + (i % 5) * 0.1 + prand(i, 3) * 0.08;
                p.v = 0;
                p.pause = 0;
                p.route = null;
                p.nextRoute = null;
                p.nextLeg = 0;
                p.goalX = 0;
                p.goalZ = 0;
                p.goalTime = 0;
                p.restTime = 0;
                p.socialTime = 0;
                p.conversation = null;
                p.avoidUntil = 0;
                p.avoidCheck = 0;
                p.avoidSpeed = 0;
                p.avoidT = 0;
                p.resumeDir = 0;
                p.shift = 0;
                p.shiftTarget = 0;
                p.blocked = 0;
                p.steerAt = 0;
                p.steerRoom = Infinity;
                p.steerCap = Infinity;
                p.busy = 1;
                p.index = i;
                p.fall = null;
                p.fallState = null;
                p.ragdoll = null;
                p.female = female;
                p.hairRoll = hairRoll;
                p.curbNode = null;
                p.rig = new PedRig(i * 1.6180339 + 0.13,
                    (female ? 0.91 : 0.97) + prand(i, 4) * 0.1,
                    female,
                    0.9 + prand(i, 5) * 0.24,
                    female ? (hairRoll < 0.68 ? 1 : 0.3 + hairRoll * 0.25)
                           : hairRoll < 0.08 ? 1 : hairRoll * 0.35,
                    0.75 + prand(i, 6) * 0.5,
                    0.94 + prand(i, 7) * 0.12);
                peds.push(p);
            }

            traffic.crowd = this;
        }

        // ============================================================= tracks
        // Picks a random sidewalk track along edge e into `_trackPick` (the
        // reference's shared `track` object).
        private function sidewalkTrack(e:TRoadEdge):Boolean
        {
            var choices:Array = _routes.along(e);
            var n:int = choices.length;
            if (n == 0) return false;
            _trackPick = choices[int(Math.floor(Math.random() * n))] as Object;
            return true;
        }

        private function crosswalkTrack(n:TRoadNode):Boolean
        {
            var choices:Array = _routes.across(n);
            var c:int = choices.length;
            if (c == 0) return false;
            _trackPick = choices[int(Math.floor(Math.random() * c))] as Object;
            return true;
        }

        // Object.assign(p, track) + p.route = track: the ped copies the walking
        // line it now follows; the record keeps edge/block/before/after.
        private function assignTrack(p:Ped, tr:Object):void
        {
            p.ax = Number(tr['ax']);
            p.az = Number(tr['az']);
            p.ux = Number(tr['ux']);
            p.uz = Number(tr['uz']);
            p.len = Number(tr['len']);
            p.node = tr['node'] as TRoadNode;
            p.side = int(tr['side']);
            p.line = Number(tr['line']);
            p.route = tr;
        }

        // ============================================================= curbs
        // m along its way over (the curb it waits at is KERB)
        private function curbProgress(p:Ped):Number
        {
            return p.dir > 0 ? p.t : p.len - p.t;
        }

        private function nextCrossingLeg(p:Ped):Object
        {
            var route:Array = p.nextRoute;
            if (route == null) return null;
            var i:int;
            for (i = p.nextLeg; i < route.length; i++)
            {
                var leg:Object = route[i] as Object;
                var tr:Object = leg['track'] as Object;
                if (tr['node'] != null) return leg;
            }
            return null;
        }

        // Who is at (or just past) the curbs of each intersection's crosswalks, for
        // whoever comes up behind to queue.
        private function atCurb(p:Ped):void
        {
            var crossing:Object = p.node != null ? null : nextCrossingLeg(p);
            var n:TRoadNode = p.node;
            if (n == null && crossing != null) n = (crossing['track'] as Object)['node'] as TRoadNode;
            if (n == null || p.fall != null || (p.node != null && curbProgress(p) > KERB + 0.5) || p.curbNode == n) return;
            var curb:Array = n.curb;
            if (curb.length == 0) _curbNodes.push(n);
            curb.push(p);
            p.curbNode = n;
        }

        private function gatherCurbs():void
        {
            var i:int;
            for (i = 0; i < _curbNodes.length; i++)
            {
                var n:TRoadNode = _curbNodes[i] as TRoadNode;
                var list:Array = n.curb;
                var j:int;
                for (j = 0; j < list.length; j++) (list[j] as Ped).curbNode = null;
                list.length = 0;
            }
            _curbNodes.length = 0;
            for (i = 0; i < peds.length; i++)
            {
                var p:Ped = peds[i] as Ped;
                if (p.placed) atCurb(p);
            }
        }

        // ============================================================= spawn weights
        // Sidewalks to spawn on (and walk to) are picked by how much of them lies
        // around the focus (each road once, as both edges of a two-way road share
        // its sidewalks) and how busy they are: the busiest stretch of each (sampled
        // every 40 m) for the road, then a spot along it in proportion to how busy
        // that is (densityAccepts).
        private function refreshSpawnWeights():void
        {
            var ne:Array = _nearEdges;
            var need:Boolean = ne.length != _spawnCount;
            if (!need && ne.length > 0)
            {
                if ((ne[0] as TRoadEdge) != _spawnFirst || (ne[ne.length - 1] as TRoadEdge) != _spawnLast) need = true;
            }
            // Extra triggers (see the header): the reference's own check only sees a
            // rebuilt array when its length or its ends change, and Traffic rebuilds
            // it in place.
            var fdx:Number = _focusX - _spawnX, fdz:Number = _focusZ - _spawnZ;
            if (fdx * fdx + fdz * fdz > 400) need = true;
            if (_nearSignals.length != _spawnSigCount) need = true;
            if (!need) return;

            _spawnCount = ne.length;
            _spawnFirst = ne.length > 0 ? ne[0] as TRoadEdge : null;
            _spawnLast = ne.length > 0 ? ne[ne.length - 1] as TRoadEdge : null;
            _spawnX = _focusX;
            _spawnZ = _focusZ;
            _spawnSigCount = _nearSignals.length;
            _spawnWeights.length = 0;
            _spawnTotal = 0;
            var sidewalk:Number = 0;
            var i:int;
            for (i = 0; i < ne.length; i++)
            {
                var e:TRoadEdge = ne[i] as TRoadEdge;
                // the stretch of e within NEAR_RADIUS of the focus, and its busiest point
                var s:Number = (_focusX - e.sx) * e.dx + (_focusZ - e.sz) * e.dz;
                var ox:Number = e.sx + e.dx * s - _focusX;
                var oz:Number = e.sz + e.dz * s - _focusZ;
                var half:Number = Math.sqrt(Math.max(0, NEAR_RADIUS * NEAR_RADIUS - ox * ox - oz * oz));
                var s0:Number = Math.max(0, s - half);
                var s1:Number = Math.min(e.len, s + half);
                var peak:Number = 0;
                var samples:Number = Math.max(1, Math.ceil((s1 - s0) / 40));
                var k:int;
                for (k = 0; k <= samples; k++)
                {
                    var sk:Number = s0 + ((s1 - s0) * k) / samples;
                    var d:Number = crowdDensity(e.sx + e.dx * sk, e.sz + e.dz * sk);
                    if (d > peak) peak = d;
                }
                _edgePeak[String(e.id)] = peak;
                var sh:Number = _routes.share(e);
                var span:Number = Math.max(0, s1 - s0);
                _spawnTotal += span * sh * peak * roadBusyness(e);
                _spawnWeights.push(_spawnTotal);
                sidewalk += span * sh;
            }
            _pedTargetBase = int(Math.round(PED_BASE * clamp(_spawnTotal / Math.max(sidewalk, 1) / 1.2, 0.65, NUM_PEDS / PED_BASE)));
            // `density` (the panel slider) is the only change to the reference: the
            // reference's derived target is kept in _pedTargetBase and the live one
            // is that scaled.
            _pedTarget = int(Math.round(_pedTargetBase * clamp01(density)));
        }

        private function spawnEdge():TRoadEdge
        {
            refreshSpawnWeights();
            var r:Number = Math.random() * _spawnTotal;
            var lo:int = 0, hi:int = _spawnWeights.length - 1;
            while (lo < hi)
            {
                var mid:int = (lo + hi) >> 1;
                if (Number(_spawnWeights[mid]) < r) lo = mid + 1;
                else hi = mid;
            }
            if (lo < 0 || lo >= _nearEdges.length) return null;
            return _nearEdges[lo] as TRoadEdge;
        }

        // Keep a spot on edge e in proportion to how busy it is against the busiest of the edge.
        private function densityAccepts(e:TRoadEdge, x:Number, z:Number):Boolean
        {
            var pk:Number = Number(_edgePeak[String(e.id)]);   // the reference's `edgePeak.get(e) || 1`
            if (!(pk > 0)) pk = 1;
            return Math.random() * pk <= crowdDensity(x, z);
        }

        // People within r of (x, z) (from the neighbour grid).
        private function crowdAt(x:Number, z:Number, r:Number):int
        {
            var count:int = 0;
            var cx:int = gridCol(x), cz:int = gridRow(z);
            var gz0:int = cz - 1 < 0 ? 0 : cz - 1;
            var gz1:int = cz + 1 > GRID_N - 1 ? GRID_N - 1 : cz + 1;
            var gx0:int = cx - 1 < 0 ? 0 : cx - 1;
            var gx1:int = cx + 1 > GRID_N - 1 ? GRID_N - 1 : cx + 1;
            var r2:Number = r * r;
            var gz:int, gx:int;
            for (gz = gz0; gz <= gz1; gz++)
            {
                for (gx = gx0; gx <= gx1; gx++)
                {
                    var k:int = _gridHead[gz * GRID_N + gx];
                    while (k >= 0)
                    {
                        var q:Ped = peds[k] as Ped;
                        var dx:Number = q.x - x, dz:Number = q.z - z;
                        if (dx * dx + dz * dz < r2) count++;
                        k = _gridNext[k];
                    }
                }
            }
            return count;
        }

        // Try crosswalks first for crossing pedestrians, then fall back to sidewalks
        // if no suitable crossing fits.
        private function spawnPed(p:Ped, rMin:Number, rMax:Number, protectView:Boolean):Boolean
        {
            var rMinSq:Number = rMin * rMin;
            var rMaxSq:Number = rMax * rMax;
            var gapSq:Number = QUEUE_GAP * QUEUE_GAP;
            var attempt:int;
            for (attempt = 0; attempt < 10; attempt++)
            {
                var crosswalk:Boolean = p.crossesStreets && _nearSignals.length > 0 && attempt < 5;
                var edge:TRoadEdge = null;
                var ok:Boolean = false;
                if (crosswalk)
                {
                    ok = crosswalkTrack(_nearSignals[int(Math.floor(Math.random() * _nearSignals.length))] as TRoadNode);
                }
                else if (_nearEdges.length > 0)
                {
                    edge = spawnEdge();
                    if (edge != null) ok = sidewalkTrack(edge);
                }
                if (!ok) continue;
                var tr:Object = _trackPick;
                var tAx:Number = Number(tr['ax']);
                var tAz:Number = Number(tr['az']);
                var tUx:Number = Number(tr['ux']);
                var tUz:Number = Number(tr['uz']);
                var tLen:Number = Number(tr['len']);
                var along:Number = (_focusX - tAx) * tUx + (_focusZ - tAz) * tUz;
                var minT:Number = Math.max(0, along - rMax);
                var maxT:Number = Math.min(tLen, along + rMax);
                if (minT > maxT) continue;
                var t:Number = crosswalk
                    ? (Math.random() < 0.5 ? Math.random() * KERB : tLen - Math.random() * KERB)
                    : minT + Math.random() * (maxT - minT);
                var x:Number = tAx + tUx * t;
                var z:Number = tAz + tUz * t;
                var dx:Number = x - _focusX, dz:Number = z - _focusZ;
                var d2:Number = dx * dx + dz * dz;
                if (d2 < rMinSq || d2 > rMaxSq || (protectView && _traffic.nearViewAt(x, z, 2, PED_SPAWN_DISTANCE))) continue;
                var plx:Number = Number(_player.x);
                var plz:Number = Number(_player.z);
                if (Boolean(_player.active) && (x - plx) * (x - plx) + (z - plz) * (z - plz) < 100) continue;
                if (!crosswalk && (!densityAccepts(edge, x, z) || crowdAt(x, z, 4) >= 2)) continue;
                if (crosswalk)
                {
                    var crowded:Boolean = false;
                    var curb:Array = (tr['node'] as TRoadNode).curb;
                    var ci:int;
                    for (ci = 0; ci < curb.length; ci++)
                    {
                        var q:Ped = curb[ci] as Ped;
                        var qdx:Number = q.x - x, qdz:Number = q.z - z;
                        if (qdx * qdx + qdz * qdz < gapSq) { crowded = true; break; }
                    }
                    if (crowded) continue;
                }
                if (p.conversation != null) endConversation(p.conversation);
                assignTrack(p, tr);
                p.t = t;
                p.dir = t < tLen * 0.5 ? 1 : -1;
                p.x = x;
                p.z = z;
                p.v = crosswalk ? 0 : p.speed;
                p.pause = 0;
                p.waiting = false;
                p.walkAt = -1;
                p.avoidUntil = 0;
                p.resumeDir = 0;
                p.shift = 0;
                p.shiftTarget = 0;
                p.blocked = 0;
                p.steerAt = 0;
                p.steerRoom = Infinity;
                p.steerCap = Infinity;
                p.fall = null;
                p.avoidCheck = _clock + Math.random() * PED_AVOID_INTERVAL;
                p.nextRoute = null;
                p.nextLeg = 0;
                p.goalTime = 0;
                p.busy = crowdDensity(x, z);
                p.restTime = _clock + (25 + Math.random() * 45) / p.busy;
                p.socialTime = _clock + 5 + Math.random() * 15;
                p.curbNode = null;
                p.rig.placed = false;   // stands afresh where it now is
                p.placed = true;
                gridAdd(p);             // later spawns this frame must see it
                if (crosswalk) atCurb(p);
                return true;
            }
            return false;
        }

        // ============================================================= escaping the player
        // Limit an escape to the current validated track, respecting curbs and people
        // in either direction. Only threatened pedestrians do this local scan.
        private function escapeRoom(p:Ped, dir:int):Number
        {
            var room:Number = dir > 0 ? p.len - p.t : p.t;
            var s:Number = dir > 0 ? p.t : p.len - p.t;
            if (p.node != null && s <= KERB + 1e-6 && !_traffic.mayCross(p)) room = Math.min(room, Math.max(0, KERB - s));
            var i:int;
            for (i = 0; i < peds.length; i++)
            {
                var q:Ped = peds[i] as Ped;
                if (q == p || !q.placed) continue;
                var dx:Number = q.x - p.x, dz:Number = q.z - p.z;
                var forward:Number = (dx * p.ux + dz * p.uz) * dir;
                if (forward <= 0 || forward > Math.min(room + QUEUE_GAP, 6)) continue;
                var side:Number = dx * p.uz - dz * p.ux;
                if (Math.abs(side) < QUEUE_GAP)
                {
                    room = Math.min(room, Math.max(0, forward - Math.sqrt(QUEUE_GAP * QUEUE_GAP - side * side)));
                }
            }
            return room;
        }

        // Sweep the pedestrian against the player's oriented footprint. Short linear
        // segments account for braking, acceleration and track ends without missing
        // fast vehicles between samples or allocating temporary vectors.
        private function playerContactTime(p:Ped, speed:Number, room:Number, emergency:Boolean):Number
        {
            var dir:int = speed < 0 ? -1 : speed > 0 ? 1 : p.dir;
            var v:Number = dir == p.dir ? p.v * p.dir : 0;
            var moved:Number = 0;
            var plx:Number = Number(_player.x);
            var plz:Number = Number(_player.z);
            var plfx:Number = Number(_player.fx);
            var plfz:Number = Number(_player.fz);
            var plvx:Number = Number(_player.vx);
            var plvz:Number = Number(_player.vz);
            var dx:Number = p.x - plx, dz:Number = p.z - plz;
            var x:Number = dx * plfz - dz * plfx;
            var z:Number = dx * plfx + dz * plfz;
            var ux:Number = p.ux * plfz - p.uz * plfx;
            var uz:Number = p.ux * plfx + p.uz * plfz;
            var vx:Number = plvx * plfz - plvz * plfx;
            var vz:Number = plvx * plfx + plvz * plfz;
            var halfW:Number = Number(_player.halfW) + 0.45;
            var halfL:Number = Number(_player.halfL) + 0.45;
            var acceleration:Number = emergency ? PED_ESCAPE_ACCEL : PED_ACCEL;
            var braking:Number = emergency ? PED_ESCAPE_BRAKE : 2 * PED_BRAKE;
            var step:Number = 0.25;
            var time:Number = 0;
            while (time < PED_LOOKAHEAD)
            {
                var rate:Number = Math.abs(speed) > Math.abs(v) ? acceleration : braking;
                var nextV:Number = v + clamp(speed - v, -rate * step, rate * step);
                var distance:Number = Math.min(room - moved, Math.abs((v + nextV) * 0.5 * step));
                moved += distance;
                var sx:Number = ux * dir * distance - vx * step;
                var sz:Number = uz * dir * distance - vz * step;
                var enter:Number = 0, exit:Number = 1;
                var axis:int;
                for (axis = 0; axis < 2; axis++)
                {
                    var pos:Number = axis != 0 ? z : x;
                    var delta:Number = axis != 0 ? sz : sx;
                    var extent:Number = axis != 0 ? halfL : halfW;
                    if (Math.abs(delta) < 1e-6)
                    {
                        if (Math.abs(pos) > extent) { exit = -1; break; }
                    }
                    else
                    {
                        var a:Number = (-extent - pos) / delta;
                        var b:Number = (extent - pos) / delta;
                        enter = Math.max(enter, Math.min(a, b));
                        exit = Math.min(exit, Math.max(a, b));
                    }
                }
                if (enter <= exit) return time + enter * step;
                x += sx;
                z += sz;
                v = nextV;
                time += step;
            }
            return Infinity;
        }

        private function turnPed(p:Ped, dir:int):void
        {
            p.walkAt = -1;
            p.dir = dir;
            p.v = 0;
            p.nextRoute = null;
            p.nextLeg = 0;
            p.waiting = false;
        }

        private function avoidPlayer(p:Ped):void
        {
            // A retreat is temporary: once clear, turn back toward the original
            // destination instead of walking into the people behind.
            if (p.resumeDir != 0 && (_clock >= p.avoidUntil || _pedRange == 0))
            {
                if (p.dir != p.resumeDir)
                {
                    turnPed(p, p.resumeDir);
                    p.pause = TURN_TIME;
                }
                p.resumeDir = 0;
                p.avoidCheck = 0;
            }
            if (_pedRange == 0) { p.avoidUntil = 0; return; }
            var dx:Number = p.x - Number(_player.x), dz:Number = p.z - Number(_player.z);
            if (dx * dx + dz * dz > _pedRange * _pedRange || _clock < p.avoidCheck) return;
            p.avoidCheck = _clock + PED_AVOID_INTERVAL;
            // A standing or creeping vehicle is walked round (steer), not run from
            var pvx:Number = Number(_player.vx), pvz:Number = Number(_player.vz);
            if (_clock >= p.avoidUntil && pvx * pvx + pvz * pvz < SLOW_PLAYER * SLOW_PLAYER) return;
            var ahead:Number = p.dir > 0 ? p.len - p.t : p.t;
            var normalSpeed:Number = p.pause > 0 || p.conversation != null || p.waiting ? 0 : p.speed;
            var normalRoom:Number = p.node != null && curbProgress(p) <= KERB + 1e-6 && !_traffic.mayCross(p)
                ? Math.max(0, KERB - curbProgress(p)) : ahead;
            var avoiding:Boolean = _clock < p.avoidUntil;
            var escapeAhead:Number = Math.max(0, Math.min(ahead, (p.avoidT - p.t) * p.dir));
            if (playerContactTime(p, p.dir * normalSpeed, normalRoom, false) == Infinity
                && (!avoiding || playerContactTime(p, p.dir * p.avoidSpeed, escapeAhead, true) == Infinity)) return;

            var forward:Number = escapeRoom(p, p.dir);
            var stop:Number = playerContactTime(p, 0, forward, true);
            var inRoad:Boolean = p.node != null && p.t > 2 && p.t < p.len - 2;
            var dir:int = p.dir, speed:Number = 0, room:Number = forward;
            if ((inRoad && pvx * pvx + pvz * pvz > 1) || stop != Infinity)
            {
                speed = PED_ESCAPE_SPEED;
                var best:Number = playerContactTime(p, dir * speed, forward, true);
                // Corner connectors need their pending route; only full sidewalk /
                // crosswalk tracks can turn around.
                if (p.node != null || (p.route != null && p.route['edge'] != null))
                {
                    var back:Number = escapeRoom(p, -dir);
                    var retreat:Number = playerContactTime(p, -dir * speed, back, true);
                    if (retreat > best + (avoiding ? 0.2 : 0)
                        || (!avoiding && retreat == Infinity && inRoad && ahead > p.len * 0.5))
                    {
                        dir = -dir;
                        room = back;
                        best = retreat;
                    }
                }
                if (stop > best) { dir = p.dir; speed = 0; room = forward; }
            }
            if (p.conversation != null) endConversation(p.conversation);
            if (p.resumeDir == 0) p.resumeDir = p.dir;
            if (dir != p.dir) turnPed(p, dir);
            p.pause = 0;
            p.avoidSpeed = speed;
            p.avoidT = p.t + dir * room;
            p.avoidUntil = _clock + 0.6;
            p.restTime = Math.max(p.restTime, _clock + 5);
            p.socialTime = Math.max(p.socialTime, _clock + 5);
        }

        // ============================================================= keeping out of each other's way
        private function gridCol(x:Number):int
        {
            return int(Math.floor((x - _gridX0) / GRID));
        }

        private function gridRow(z:Number):int
        {
            return int(Math.floor((z - _gridZ0) / GRID));
        }

        private function gridAdd(p:Ped):void
        {
            var cx:int = gridCol(p.x), cz:int = gridRow(p.z);
            if (cx < 0 || cz < 0 || cx >= GRID_N || cz >= GRID_N) return;
            var c:int = cz * GRID_N + cx;
            _gridNext[p.index] = _gridHead[c];
            _gridHead[c] = p.index;
        }

        private function rebuildGrid():void
        {
            _gridX0 = _focusX - GRID_N * GRID * 0.5;
            _gridZ0 = _focusZ - GRID_N * GRID * 0.5;
            var i:int;
            for (i = 0; i < GRID_N * GRID_N; i++) _gridHead[i] = -1;
            for (i = 0; i < peds.length; i++)
            {
                var p:Ped = peds[i] as Ped;
                if (p.placed) gridAdd(p);
            }
        }

        // Is lateral position l (to the walker's right) clear of everyone but `skip`
        // from f0 to f1 ahead, and on the way there?
        private function laneFree(l:Number, f0:Number, f1:Number, skip:int):Boolean
        {
            var k:int;
            for (k = 0; k < _nearCount; k++)
            {
                if (k == skip || _nearF1[k] < f0 || _nearF0[k] > f1) continue;
                var lo:Number = _nearL0[k], hi:Number = _nearL1[k];
                if (l > lo && l < hi) return false;
                // stepping across to l: nobody beside the walker in between
                if (_nearF0[k] < 0.8 && _nearF1[k] > -0.6 && Math.min(0, l) < hi && Math.max(0, l) > lo) return false;
            }
            return true;
        }

        // May the walker stand at offset `shift` (track units) about `ahead` metres
        // on? Within its bounds, and on the sidewalk (the crosswalk's road surface
        // is open). TODO-B24(dodge): PedRoutes.canDodge measures the corner clear
        // from the unshifted line point -- see the header.
        private function shiftFits(p:Ped, shift:Number, ahead:Number, wide:Boolean):Boolean
        {
            var limit:Number = p.node != null ? (wide ? ROUND_CAR : STRIPE_SHIFT) : wide ? 2.6 : LINE_SHIFT;
            if (Math.abs(shift) > limit) return false;
            if (p.node != null) return true;
            var t:Number = clamp(p.t + p.dir * ahead, 0, p.len);
            return _routes.canDodge(p.ax, p.az, p.ux, p.uz, t, shift);
        }

        // Are p & q bound for the same crosswalk, the same way? (q, standing, is then
        // queuing ahead of p, not in its way)
        private function sameQueue(p:Ped, q:Ped):Boolean
        {
            if (q.curbNode == null || q.curbNode != p.curbNode) return false;
            var a:Object = p.node != null ? null : nextCrossingLeg(p);
            var b:Object = q.node != null ? null : nextCrossingLeg(q);
            var taSide:int = 0, taDir:int = 0, tbSide:int = 0, tbDir:int = 0;
            if (p.node != null) { taSide = p.side; taDir = p.dir; }
            else if (a != null)
            {
                var at:Object = a['track'] as Object;
                taSide = int(at['side']);
                taDir = int(a['dir']);
            }
            else return false;
            if (q.node != null) { tbSide = q.side; tbDir = q.dir; }
            else if (b != null)
            {
                var bt:Object = b['track'] as Object;
                tbSide = int(bt['side']);
                tbDir = int(b['dir']);
            }
            else return false;
            return taSide == tbSide && taDir == tbDir;
        }

        // Everyone placed sits in a 5 m grid around the focus (linked lists in typed
        // arrays), rebuilt every frame. A walker looks a few metres ahead along its
        // track for whoever is in its path and passes on whichever side is clear.
        private function steer(p:Ped, dt:Number, ahead:Number):void
        {
            _steerRoom = Infinity;
            _steerCap = Infinity;
            var fx:Number = p.ux * p.dir, fz:Number = p.uz * p.dir;
            var rx:Number = -fz, rz:Number = fx;
            var look:Number = Math.min(GRID, 3 + p.speed * 1.4); // (within the 3 x 3 grid cells around)
            _nearCount = 0;
            // The first one in the way: its entry, how far ahead (centre to centre; a
            // footprint counts from its face), how fast it moves the walker's way, and
            // what it is (0 a walker, 1 someone queuing ahead of it, 2 the player, 3
            // someone waiting to cross elsewhere, who lets it through)
            var block:int = -1;
            var blockF:Number = Infinity;
            var blockV:Number = 0;
            var blockKind:int = 0;
            var blockFacing:Boolean = false;
            var cx:int = gridCol(p.x), cz:int = gridRow(p.z);
            var gz0:int = cz - 1 < 0 ? 0 : cz - 1;
            var gz1:int = cz + 1 > GRID_N - 1 ? GRID_N - 1 : cz + 1;
            var gx0:int = cx - 1 < 0 ? 0 : cx - 1;
            var gx1:int = cx + 1 > GRID_N - 1 ? GRID_N - 1 : cx + 1;
            var gz:int, gx:int;
            for (gz = gz0; gz <= gz1; gz++)
            {
                for (gx = gx0; gx <= gx1; gx++)
                {
                    var k:int = _gridHead[gz * GRID_N + gx];
                    while (k >= 0 && _nearCount < MAX_NEAR)
                    {
                        var q:Ped = peds[k] as Ped;
                        k = _gridNext[k];
                        if (q == p) continue;
                        var ox:Number = q.x - p.x, oz:Number = q.z - p.z;
                        var f:Number = ox * fx + oz * fz;
                        if (f < -1.2 || f > look) continue;
                        var l:Number = ox * rx + oz * rz;
                        if (l > 2.8 || l < -2.8) continue;
                        var i:int = _nearCount;
                        _nearCount++;
                        _nearL0[i] = l - BODY;
                        _nearL1[i] = l + BODY;
                        _nearF0[i] = f - 0.3;
                        _nearF1[i] = f + 0.3;
                        if (f > 0 && l > -BODY && l < BODY && f < blockF)
                        {
                            block = i;
                            blockF = f;
                            var heading:Number = q.dir * (q.ux * fx + q.uz * fz);
                            blockV = q.v * heading;
                            // coming the other way, or stopped facing the walker but about
                            // to (not resting, talking or queuing)
                            blockFacing = heading < -0.5 && !(q.pause > 0) && q.conversation == null && !q.waiting;
                            if (q.v >= 0.3) blockKind = 0;
                            else if (sameQueue(p, q)) blockKind = 1;
                            else if (q.waiting || (q.node != null && curbProgress(q) <= KERB + 0.5)) blockKind = 3;
                            else blockKind = 0;
                        }
                    }
                }
            }
            // The player: on foot like anyone else; a standing or creeping vehicle as
            // its footprint
            var plvx:Number = Number(_player.vx), plvz:Number = Number(_player.vz);
            if (Boolean(_player.active) && _nearCount < MAX_NEAR
                && (_mode == 'person' || plvx * plvx + plvz * plvz < SLOW_PLAYER * SLOW_PLAYER))
            {
                var plx:Number = Number(_player.x), plz:Number = Number(_player.z);
                var plfx:Number = Number(_player.fx), plfz:Number = Number(_player.fz);
                var plhW:Number = Number(_player.halfW), plhL:Number = Number(_player.halfL);
                var pox:Number = plx - p.x, poz:Number = plz - p.z;
                var pf:Number = pox * fx + poz * fz;
                var pl:Number = pox * rx + poz * rz;
                // the footprint's half extents in the walker's frame (its forward & right
                // half vectors projected), plus the walker's own half width
                var hfx:Number = plfx * plhL, hfz:Number = plfz * plhL;
                var hrx:Number = -plfz * plhW, hrz:Number = plfx * plhW;
                var ef:Number = Math.abs(hfx * fx + hfz * fz) + Math.abs(hrx * fx + hrz * fz);
                var el:Number = Math.abs(hfx * rx + hfz * rz) + Math.abs(hrx * rx + hrz * rz) + 0.35;
                if (pf + ef > -1.2 && pf - ef < look && Math.abs(pl) < el + 2.8)
                {
                    var pi:int = _nearCount;
                    _nearCount++;
                    _nearL0[pi] = pl - el;
                    _nearL1[pi] = pl + el;
                    _nearF0[pi] = pf - ef - 0.3;
                    _nearF1[pi] = pf + ef + 0.3;
                    var face:Number = pf - ef + 0.3; // as far as a person would be, standing against the face
                    if (pf + ef > 0 && pl > -el && pl < el && face < blockF)
                    {
                        block = pi;
                        blockF = Math.max(0.3, face);
                        blockKind = 2;
                        blockFacing = false;
                        blockV = plvx * fx + plvz * fz;
                    }
                }
            }

            // Nobody in the way: drift back onto the walking line once it is clear (and
            // before the end of the track, to round the corner on it)
            if (block < 0)
            {
                p.blocked = 0;
                if (p.shiftTarget != 0 && (ahead < 2.5 || laneFree(p.shift * p.dir, -0.6, 2.5, -1))) p.shiftTarget = 0;
                return;
            }
            var oncoming:Boolean = blockKind == 0 && (blockV < -0.3 || blockFacing);
            // Queuing at the kerb, or following a walker going (nearly) as fast
            if (blockKind == 1 || (blockKind == 0 && blockV > p.speed * 0.8))
            {
                p.blocked = 0;
                _steerRoom = Math.max(0, blockF - QUEUE_GAP);
                if (blockKind == 0) _steerCap = blockV;
                return;
            }
            // Pass. Keep the side already chosen while it stays clear, else choose one,
            // at most every 0.4 s as the sidewalk has to be checked
            var lo:Number = _nearL0[block], hi:Number = _nearL1[block], centre:Number = (lo + hi) * 0.5;
            var target:Number = (p.shiftTarget - p.shift) * -p.dir; // where it is stepping to, to its right
            var haveTarget:Boolean = (target <= lo || target >= hi) && laneFree(target, 0, blockF + 1.2, block);
            if (!haveTarget)
            {
                if (oncoming)
                {
                    // Meeting: each makes half the room, on the side both agree on as each
                    // sees the other at the same distance to its right: keep to the right
                    // unless already passing the other way. Never switch sides.
                    var want:Number = centre < 0.05 ? (centre + BODY) * 0.5 + 0.05 : (centre - BODY) * 0.5 - 0.05;
                    if (_clock >= p.steerAt)
                    {
                        p.steerAt = _clock + 0.4;
                        var step:Number = 0;
                        var pa:int;
                        for (pa = 0; pa < SHIFT_PARTS.length; pa++)
                        {
                            var part:Number = Number(SHIFT_PARTS[pa]);
                            if (shiftFits(p, p.shift - p.dir * want * part, Math.min(blockF, 2), false))
                            {
                                step = want * part;
                                break;
                            }
                        }
                        p.shiftTarget = p.shift - p.dir * step;
                    }
                    // close in only as fast as the two of them stepping aside make the room
                    p.blocked = 0;
                    var clearIn:Number = Math.max(0.05, (BODY - Math.abs(centre)) / (2 * SHIFT_RATE));
                    _steerCap = Math.max(p.speed * 0.3, (blockF - 0.3) / clearIn + blockV);
                    return;
                }
                // Overtaking or going round someone standing: on whichever side is
                // nearer and clear, the left if about even
                var right:Number = hi + 0.05, left:Number = lo - 0.05;
                if (_clock >= p.steerAt)
                {
                    p.steerAt = _clock + 0.4;
                    var wide:Boolean = blockKind == 2 && _mode != 'person';
                    var first:Number = left, second:Number = right;
                    if (right < -left - 0.3) { first = right; second = left; }
                    var ci:int;
                    for (ci = 0; ci < 2; ci++)
                    {
                        var sl:Number = ci == 0 ? first : second;
                        var shift:Number = p.shift - p.dir * sl;
                        if (laneFree(sl, 0, blockF + 1.2, block) && shiftFits(p, shift, Math.min(blockF, 2), wide))
                        {
                            target = sl;
                            p.shiftTarget = shift;
                            haveTarget = true;
                            break;
                        }
                    }
                }
                if (!haveTarget && blockKind == 3)
                {
                    // people waiting to cross elsewhere let a walker through: it edges by
                    // them, as far right as it may
                    var limit:Number = p.node != null ? STRIPE_SHIFT : LINE_SHIFT * 0.5;
                    p.shiftTarget = clamp(p.shift - p.dir * right, -limit, limit);
                    _steerCap = p.speed * 0.5;
                    p.blocked = 0;
                    return;
                }
            }
            if (haveTarget)
            {
                // Passing: close in only as fast as the step aside clears them (an
                // oncoming walker steps aside as well)
                p.blocked = 0;
                var exitD:Number = target > 0 ? hi : -lo;
                var clearIn2:Number = exitD / (oncoming ? 2 * SHIFT_RATE : SHIFT_RATE);
                _steerCap = Math.max(0, (blockF - 0.45) / Math.max(clearIn2, 0.05) + blockV);
                return;
            }
            // Stuck behind them: a slower walker is followed; someone (or something)
            // standing is waited for, then turned from
            _steerRoom = Math.max(0, blockF - 0.75);
            if (blockV > 0.2)
            {
                p.blocked = 0;
                _steerCap = blockV;
                return;
            }
            p.blocked += dt;
            var canTurn:Boolean = p.node != null ? curbProgress(p) <= KERB + 0.2
                : (p.route != null && p.route['edge'] != null);
            if (p.blocked > BLOCKED_TURN && canTurn)
            {
                p.blocked = 0;
                p.shiftTarget = 0;
                turnPed(p, -p.dir);
                p.pause = TURN_TIME;
                _steerRoom = 0;
            }
        }

        // A crossing with a long queue at its kerb puts people off: they take another
        // way if there is one.
        private function queuePenalty(path:Array):Number
        {
            var i:int;
            for (i = 0; i < path.length; i++)
            {
                var leg:Object = path[i] as Object;
                var track:Object = leg['track'] as Object;
                var node:TRoadNode = track['node'] as TRoadNode;
                if (node == null) continue;
                var queued:int = 0;
                var curb:Array = node.curb;
                var ci:int;
                for (ci = 0; ci < curb.length; ci++)
                {
                    var q:Ped = curb[ci] as Ped;
                    var qleg:Object = q.node != null ? null : nextCrossingLeg(q);
                    if (q.node == null && qleg == null) continue;
                    var qSide:int = 0, qDir:int = 0;
                    if (q.node != null) { qSide = q.side; qDir = q.dir; }
                    else
                    {
                        var qt:Object = qleg['track'] as Object;
                        qSide = int(qt['side']);
                        qDir = int(qleg['dir']);
                    }
                    if (qSide == int(track['side']) && qDir == int(leg['dir'])) queued++;
                }
                return queued > 4 ? (queued - 4) * 0.6 : 0;
            }
            return 0;
        }

        // PedRoutes.next(track, dir, goalX, goalZ) with the reference's queuePenalty:
        // PedRoutes.next has no penalty parameter, so its scoring is reproduced here
        // over routes.links(), in the same order (one Math.random() per path).
        private function nextPath(track:Object, dir:int, goalX:Number, goalZ:Number):Array
        {
            var best:Array = null;
            var bestScore:Number = -1e18;
            var end:int = dir > 0 ? 1 : 0;
            var ax:Number = Number(track['ax']) + Number(track['ux']) * Number(track['len']) * end;
            var az:Number = Number(track['az']) + Number(track['uz']) * Number(track['len']) * end;
            var gx:Number = goalX - ax, gz:Number = goalZ - az;
            var distance:Number = Math.sqrt(gx * gx + gz * gz);
            if (distance < 1e-9) distance = 1;
            var tux:Number = Number(track['ux']) * dir;
            var tuz:Number = Number(track['uz']) * dir;
            var plist:Array = _routes.links(track, dir);
            var i:int;
            for (i = 0; i < plist.length; i++)
            {
                var path:Array = plist[i] as Array;
                if (path.length == 0) continue;
                var last:Object = path[path.length - 1] as Object;
                var target:Object = last['track'] as Object;
                var ux:Number = Number(target['ux']) * int(last['dir']);
                var uz:Number = Number(target['uz']) * int(last['dir']);
                var back:Boolean = ux * tux + uz * tuz < -0.8;
                var score:Number = (ux * gx + uz * gz) / distance + Math.random() * 0.7 - (back ? 2 : 0) - queuePenalty(path);
                if (score > bestScore)
                {
                    best = path;
                    bestScore = score;
                }
            }
            return best;
        }

        // Is the player's vehicle about to drive over p's crosswalk? Nobody steps off
        // in front of it, even on the WALK.
        private function playerComing(p:Ped):Boolean
        {
            if (_pedRange == 0) return false;
            var vx:Number = Number(_player.vx), vz:Number = Number(_player.vz);
            if (vx * vx + vz * vz < 4) return false;
            var denom:Number = vx * p.uz - vz * p.ux;
            if (Math.abs(denom) < 1e-6) return false;
            var plx:Number = Number(_player.x), plz:Number = Number(_player.z);
            var ox:Number = p.ax - plx, oz:Number = p.az - plz;
            var time:Number = (ox * p.uz - oz * p.ux) / denom;    // when the vehicle reaches the crosswalk's line
            var along:Number = (ox * vz - vx * oz) / denom;       // where along the track it crosses it
            var halfL:Number = Number(_player.halfL);
            return time > -0.5 && time < 4 && along > -halfL - 1 && along < p.len + halfL + 1;
        }

        // ============================================================= walking
        // Continue through validated sidewalk corners. Crossing tracks retain their
        // kerb queues and right of way; only a dead end needs a turnaround. Goals
        // guide local choices without a city-wide path search.
        private function walk(p:Ped, dt:Number):void
        {
            var avoiding:Boolean = _clock < p.avoidUntil;
            var brake:Number = avoiding ? PED_ESCAPE_BRAKE : PED_BRAKE;
            if (p.pause > 0) p.pause = Math.max(0, p.pause - dt);
            var ahead:Number = p.dir > 0 ? p.len - p.t : p.t;
            var gdx:Number = p.x - p.goalX, gdz:Number = p.z - p.goalZ;
            if (_clock >= p.goalTime || gdx * gdx + gdz * gdz < 625)
            {
                p.busy = crowdDensity(p.x, p.z);
                p.goalTime = _clock + 120 + Math.random() * 180;
                // Where it's busy, people mostly mill about: somewhere else as busy
                // within a block or two. Otherwise anywhere around, busy places more
                // likely (a few tries at a spot the density map keeps)
                var found:Boolean = false;
                if (p.busy > 1.4 && Math.random() > 1.2 / p.busy)
                {
                    var k:int;
                    for (k = 0; k < 4 && !found; k++)
                    {
                        p.goalX = p.x + (Math.random() - 0.5) * 240;
                        p.goalZ = p.z + (Math.random() - 0.5) * 240;
                        found = Math.random() * p.busy <= crowdDensity(p.goalX, p.goalZ);
                    }
                }
                var destination:TRoadEdge = null;
                if (!found && _nearEdges.length > 0) destination = spawnEdge();
                var k2:int;
                for (k2 = 0; destination != null && k2 < 4; k2++)
                {
                    var ds:Number = Math.random() * destination.len;
                    p.goalX = destination.sx + destination.dx * ds;
                    p.goalZ = destination.sz + destination.dz * ds;
                    if (densityAccepts(destination, p.goalX, p.goalZ)) break;
                }
                if (!found && destination == null) { p.goalX = p.x; p.goalZ = p.z; }
            }
            if (p.nextRoute == null && p.route != null && ahead < 4)
            {
                p.nextRoute = nextPath(p.route, p.dir, p.goalX, p.goalZ);
                p.nextLeg = 0;
                if (p.node == null && p.nextRoute != null) atCurb(p);
            }
            // (stopping for a moment on its walking line, away from anyone)
            if (p.node == null && p.route != null && p.route['edge'] != null && p.t > 6 && p.t < p.len - 6
                && _clock >= p.restTime && p.shift == 0 && p.shiftTarget == 0 && crowdAt(p.x, p.z, 1.2) <= 1)
            {
                // (more often, and longer, where it's busy: looking about, waiting)
                p.busy = crowdDensity(p.x, p.z);
                p.pause = (1.5 + Math.random() * 3) * Math.sqrt(p.busy);
                p.restTime = _clock + (35 + Math.random() * 55) / p.busy;
            }
            // (an easier pace where it's busy)
            var vMax:Number = avoiding ? p.avoidSpeed
                : p.pause > 0 || p.conversation != null ? 0
                : p.speed * clamp(1.12 - 0.1 * p.busy, 0.72, 1);
            if (p.nextRoute == null) vMax = Math.min(vMax, Math.sqrt(2 * brake * ahead));
            var room:Number = Infinity;
            if (p.node == null && p.nextRoute != null)
            {
                // A queue can reach back onto the sidewalk. Keep clear before entering
                // its track, including short corner segments.
                var crossing:Object = nextCrossingLeg(p);
                if (crossing != null)
                {
                    var ct:Object = crossing['track'] as Object;
                    var cdir:int = int(crossing['dir']);
                    var cn:TRoadNode = ct['node'] as TRoadNode;
                    var cSide:int = int(ct['side']);
                    var cLine:Number = Number(ct['line']);
                    var ctUx:Number = Number(ct['ux']), ctUz:Number = Number(ct['uz']), ctLen:Number = Number(ct['len']);
                    var entranceX:Number = Number(ct['ax']) + (cdir < 0 ? ctUx * ctLen : 0);
                    var entranceZ:Number = Number(ct['az']) + (cdir < 0 ? ctUz * ctLen : 0);
                    var leader:Ped = null;
                    var nearestSq:Number = Infinity;
                    var curb:Array = cn.curb;
                    var ci:int;
                    for (ci = 0; ci < curb.length; ci++)
                    {
                        var q:Ped = curb[ci] as Ped;
                        var qleg:Object = q.node != null ? null : nextCrossingLeg(q);
                        var qNode:TRoadNode = null;
                        var qSide:int = 0;
                        var qLine:Number = 0;
                        var qDir:int = 0;
                        if (q.node != null)
                        {
                            qNode = q.node;
                            qSide = q.side;
                            qLine = q.line;
                            qDir = q.dir;
                        }
                        else if (qleg != null)
                        {
                            var qt:Object = qleg['track'] as Object;
                            qNode = qt['node'] as TRoadNode;
                            qSide = int(qt['side']);
                            qLine = Number(qt['line']);
                            qDir = int(qleg['dir']);
                        }
                        else continue;
                        if (qNode != cn || qSide != cSide || qDir != cdir || Math.abs(qLine - cLine) > 0.55) continue;
                        var edx:Number = q.x - entranceX, edz:Number = q.z - entranceZ;
                        var distSq:Number = edx * edx + edz * edz;
                        if (q.node == null && distSq < nearestSq) { leader = q; nearestSq = distSq; }
                        if (q == p) continue;
                        var qdx:Number = q.x - p.x, qdz:Number = q.z - p.z;
                        var forward:Number = (qdx * p.ux + qdz * p.uz) * p.dir;
                        var lateral2:Number = Math.max(0, qdx * qdx + qdz * qdz - forward * forward);
                        if (forward >= 0 && lateral2 < QUEUE_GAP * QUEUE_GAP)
                        {
                            room = Math.min(room, Math.max(0, forward - Math.sqrt(QUEUE_GAP * QUEUE_GAP - lateral2)));
                        }
                    }
                    if (leader != null && leader != p)
                    {
                        // The closest arrival merges first. Keep other approaches outside
                        // its remaining walking lines.
                        room = yieldRoom(p, leader.ax, leader.az, leader.ux, leader.uz, room);
                        var nrl:Array = leader.nextRoute;
                        if (nrl != null)
                        {
                            var li:int;
                            for (li = leader.nextLeg; li < nrl.length; li++)
                            {
                                var lt:Object = (nrl[li] as Object)['track'] as Object;
                                room = yieldRoom(p, Number(lt['ax']), Number(lt['az']),
                                    Number(lt['ux']), Number(lt['uz']), room);
                                if (lt['node'] != null) break;
                            }
                        }
                    }
                }
            }
            var canCross:Boolean = true;
            if (p.node != null)
            {
                // room to walk before standing: up to the kerb unless p may cross, and
                // up to the back of whoever is ahead
                var cs:Number = curbProgress(p);
                if (cs <= KERB + 1e-6)
                {
                    var wo:Boolean = _traffic.walkOn(p.side);
                    if (!wo) p.walkAt = -1;
                    else if (p.walkAt < 0) p.walkAt = _clock + p.walkDelay;
                    // React to WALK independently of the queue or vehicles still
                    // clearing the crossing.
                    canCross = wo && (avoiding || _clock >= p.walkAt) && _traffic.mayCross(p) && !playerComing(p);
                }
                room = cs <= KERB + 1e-6 && !canCross ? Math.max(0, KERB - cs) : Infinity;
                var curb2:Array = p.node.curb;
                var qi:int;
                for (qi = 0; qi < curb2.length; qi++)
                {
                    var qq:Ped = curb2[qi] as Ped;
                    if (qq == p || qq.node != p.node || qq.side != p.side || qq.dir != p.dir
                        || Math.abs(qq.line - p.line) > 0.55) continue;
                    var gap:Number = curbProgress(qq) - cs;
                    if (gap > 0) room = Math.min(room, Math.max(0, gap - QUEUE_GAP));
                }
            }
            if (avoiding) room = Math.min(room, Math.max(0, (p.avoidT - p.t) * p.dir));
            // Keep out of other people's way (and the player's), except escaping a
            // vehicle or queuing at the kerb (the queue keeps its own spacing)
            if (!avoiding && vMax > 0 && !(p.node != null && curbProgress(p) <= KERB + 0.5))
            {
                // (beyond 70 m, a third of them a frame, holding the room they found,
                // less the ground covered since)
                var fdx:Number = p.x - _focusX, fdz:Number = p.z - _focusZ;
                if (fdx * fdx + fdz * fdz < 4900 || (_frame + p.index) % 3 == 0)
                {
                    steer(p, dt, ahead);
                    p.steerRoom = _steerRoom;
                    p.steerCap = _steerCap;
                }
                else
                {
                    p.steerRoom = Math.max(0, p.steerRoom - p.v * dt);
                }
                room = Math.min(room, p.steerRoom);
                vMax = Math.min(vMax, p.steerCap);
            }
            else
            {
                p.steerRoom = Infinity;
                p.steerCap = Infinity;
                if (vMax == 0) p.blocked = 0;
            }
            vMax = Math.min(vMax, Math.sqrt(2 * brake * room));
            p.v += clamp(vMax - p.v, -(avoiding ? brake : 2 * brake) * dt, (avoiding ? PED_ESCAPE_ACCEL : PED_ACCEL) * dt);
            var movement:Number = Math.min(p.v * dt, room);
            if (p.v * dt > room) p.v = 0;
            var t:Number = p.t + p.dir * movement;
            var reachesCurb:Boolean = p.node != null && curbProgress(p) <= KERB + 1e-6
                && (p.dir > 0 ? t : p.len - t) >= KERB - 1e-6;
            p.waiting = reachesCurb && !canCross;
            if (p.waiting)
            {
                t = p.dir > 0 ? Math.min(t, KERB) : Math.max(t, p.len - KERB);
                p.v = 0;
            }
            if (p.dir > 0 ? t >= p.len : t <= 0)
            {
                t = p.dir > 0 ? p.len : 0;
                if (p.nextRoute != null)
                {
                    p.avoidUntil = 0;
                    p.resumeDir = 0;
                    p.avoidCheck = 0;
                    var leg:Object = p.nextRoute[p.nextLeg] as Object;
                    p.nextLeg++;
                    var legTrack:Object = leg['track'] as Object;
                    // stay where it is sideways: the part of its offset that lies across
                    // the new track
                    if (p.shift != 0)
                    {
                        p.shift *= p.uz * Number(legTrack['uz']) + p.ux * Number(legTrack['ux']);
                        p.shiftTarget = p.shift;
                    }
                    assignTrack(p, legTrack);
                    p.walkAt = -1;
                    p.dir = int(leg['dir']);
                    t = p.dir > 0 ? 0 : p.len;
                    p.t = t;
                    if (p.node != null) atCurb(p);   // later arrivals this frame must see the entrance
                    if (p.nextLeg == p.nextRoute.length) p.nextRoute = null;
                }
                else if (!avoiding)
                {
                    p.dir = -p.dir;
                    p.walkAt = -1;
                    p.v = 0;
                    p.pause = TURN_TIME;
                }
            }
            p.t = t;
            var shiftStep:Number = (p.v > 0.2 ? SHIFT_RATE : 0.4) * dt;
            p.shift += clamp(p.shiftTarget - p.shift, -shiftStep, shiftStep);
            p.x = p.ax + p.ux * t + p.uz * p.shift;
            p.z = p.az + p.uz * t - p.ux * p.shift;
            if (p.node != null && ((t > KERB && t < p.len - KERB) || (p.waiting && _traffic.walkOn(p.side))))
            {
                p.coord = p.side >= 2 ? p.x : p.z;
                if (p.node.walkers.length == 0) _walkedNodes.push(p.node);
                p.node.walkers.push(p);
            }
        }

        // The reference's yieldToLine closure: keep an approach outside the walking
        // line (ax, az, ux, uz) it is about to merge into.
        private function yieldRoom(p:Ped, lax:Number, laz:Number, lux:Number, luz:Number, room:Number):Number
        {
            var side:Number = (p.x - lax) * luz - (p.z - laz) * lux;
            var toward:Number = (p.ux * luz - p.uz * lux) * p.dir;
            if (side * toward < 0)
            {
                return Math.min(room, Math.max(0, (Math.abs(side) - QUEUE_GAP - 0.01) / Math.abs(toward)));
            }
            return room;
        }

        // ============================================================= conversations
        private function endConversation(conversation:Object):void
        {
            var a:Ped = conversation['a'] as Ped;
            a.conversation = null;
            a.socialTime = _clock + 30 + Math.random() * 60;
            var b:Ped = conversation['b'] as Ped;
            b.conversation = null;
            b.socialTime = _clock + 30 + Math.random() * 60;
            conversation['remaining'] = 0;
        }

        // Two people on the same block who pass within 0.75-2 m of each other stop
        // for a few seconds (2 m cells, 9-cell neighbourhood, 15% chance).
        private function meet(dt:Number):void
        {
            var i:int;
            for (i = 0; i < peds.length; i++)
            {
                var p:Ped = peds[i] as Ped;
                var conv:Object = p.conversation;
                if (conv == null || (conv['a'] as Ped) != p) continue;
                var remaining:Number = Number(conv['remaining']) - dt;
                conv['remaining'] = remaining;
                if (remaining <= 0) endConversation(conv);
            }
            if (_clock < _nextMeeting) return;
            _nextMeeting = _clock + 1;
            for (i = 0; i < _usedMeetingCells.length; i++)
            {
                var used:Array = _usedMeetingCells[i] as Array;
                used.length = 0;
                _meetingCellPool.push(used);
            }
            _usedMeetingCells.length = 0;
            _meetingCells = {};   // meetingCells.clear()
            for (i = 0; i < peds.length; i++)
            {
                var p2:Ped = peds[i] as Ped;
                if (!p2.placed || p2.fall != null || p2.node != null || p2.conversation != null
                    || p2.route == null || p2.route['edge'] == null) continue;
                if (_clock < p2.socialTime || p2.t < 6 || p2.t > p2.len - 6) continue;
                var ix:int = int(Math.floor(p2.x * 0.5)), iz:int = int(Math.floor(p2.z * 0.5));
                var pBlock:int = int(p2.route['block']);
                var partner:Ped = null;
                var dx:int, dz:int;
                for (dx = -1; dx <= 1 && partner == null; dx++)
                {
                    for (dz = -1; dz <= 1 && partner == null; dz++)
                    {
                        var list:Array = _meetingCells[meetingKey(ix + dx, iz + dz)] as Array;
                        if (list == null) continue;
                        var k:int;
                        for (k = 0; k < list.length; k++)
                        {
                            var q:Ped = list[k] as Ped;
                            if (q.conversation != null || q.route == null || int(q.route['block']) != pBlock) continue;
                            var mdx:Number = p2.x - q.x, mdz:Number = p2.z - q.z;
                            var distSq:Number = mdx * mdx + mdz * mdz;
                            if (distSq < 0.5625 || distSq > 4 || Math.random() > 0.15) continue;
                            partner = q;
                            break;
                        }
                    }
                }
                if (partner != null)
                {
                    var c:Object = { a: p2, b: partner, remaining: 6 + Math.random() * 6 };
                    p2.conversation = c;
                    partner.conversation = c;
                    p2.v = 0;
                    partner.v = 0;
                }
                else
                {
                    var key:String = meetingKey(ix, iz);
                    var bucket:Array = _meetingCells[key] as Array;
                    if (bucket == null)
                    {
                        if (_meetingCellPool.length > 0) bucket = _meetingCellPool.pop() as Array;
                        else bucket = new Array();
                        _meetingCells[key] = bucket;
                        _usedMeetingCells.push(bucket);
                    }
                    bucket.push(p2);
                }
            }
        }

        // ============================================================= rendering
        // Visible people (and hidden ones within footstep / turn range) advance their
        // gait; only those the camera may see are drawn, the far ones with the light
        // LOD. Walkers begin turning towards the next leg of their route over its
        // last metre so the body rounds corners instead of swinging about on the spot.
        private function renderPed(p:Ped, dt:Number):void
        {
            var draw:Boolean = !_hasView || _traffic.visibleAt(p.x, p.z, 7);
            var dx:Number = p.x - _focusX, dz:Number = p.z - _focusZ;
            var distSq:Number = dx * dx + dz * dz;
            if (!draw && distSq > 2500)
            {
                p.rig.placed = false;
                return;
            }
            var partner:Ped = null;
            if (p.conversation != null)
            {
                var c:Object = p.conversation;
                var ca:Ped = c['a'] as Ped;
                partner = ca == p ? c['b'] as Ped : ca;
            }
            var fx:Number = p.ux * p.dir, fz:Number = p.uz * p.dir;
            var ahead:Number = p.dir > 0 ? p.len - p.t : p.t;
            var leg:Object = null;
            if (p.nextRoute != null && p.nextLeg < p.nextRoute.length) leg = p.nextRoute[p.nextLeg] as Object;
            if (leg != null && ahead < 1 && p.v >= 0.3)
            {
                var lt:Object = leg['track'] as Object;
                var ld:int = int(leg['dir']);
                var nx:Number = Number(lt['ux']) * ld, nz:Number = Number(lt['uz']) * ld;
                if (fx * nx + fz * nz >= -0.9)
                {
                    var w:Number = 0.5 * (1 - ahead);
                    fx += (nx - fx) * w;
                    fz += (nz - fz) * w;
                }
            }
            var passing:Number = p.shiftTarget - p.shift;
            if (p.v > 0.3 && Math.abs(passing) > 0.02)
            {
                // stepping aside while walking: face along the way it moves
                var lateral:Number = (passing > 0 ? 1 : passing < 0 ? -1 : 0) * SHIFT_RATE / p.v;
                fx += p.uz * lateral;
                fz -= p.ux * lateral;
            }
            var heading:Number = partner != null ? Math.atan2(partner.x - p.x, partner.z - p.z) : Math.atan2(fx, fz);
            p.rig.update(dt, p.x, p.z, heading, pedGround, p, 0, draw);
            if (!draw) return;
            _render.add(p.rig, Math.sqrt(distSq));
        }

        // ============================================================= the frame
        public function update(dt:Number):void
        {
            if (dt < 0) dt = 0;
            if (dt > 0.1) dt = 0.1;
            // The reference's traffic.js order: gatherMovers, then the crowd, then
            // the player's feel of whoever it knocked down.
            _traffic.gatherMovers(dt);
            _clock += dt;

            // host inputs
            _focusX = _traffic.focusX();
            _focusZ = _traffic.focusZ();
            _hasView = _traffic.hasView();
            _mode = _traffic.activeMode();
            var jump:Boolean = _traffic.lastJump();
            _nearEdges = _traffic.edgesNear();
            _nearSignals = _traffic.signalsNear();
            _movers = _traffic.movers();
            var active:Boolean = _traffic.playerActive();
            _player.active = active;
            _player.x = _traffic.playerX();
            _player.z = _traffic.playerZ();
            _player.vx = _traffic.playerVx();
            _player.vz = _traffic.playerVz();
            _player.fx = _traffic.playerFx();
            _player.fz = _traffic.playerFz();
            _player.yawRate = _traffic.playerYawRate();
            _player.halfW = _traffic.playerHalfW();
            _player.halfL = _traffic.playerHalfL();

            _frame++;
            var pvx:Number = Number(_player.vx), pvz:Number = Number(_player.vz);
            _pedRange = active && (_mode == 'car' || _mode == 'cyclist')
                ? Math.sqrt(pvx * pvx + pvz * pvz) * PED_LOOKAHEAD + Number(_player.halfL) + 6 : 0;
            rebuildGrid();

            var i:int;
            for (i = 0; i < _walkedNodes.length; i++) (_walkedNodes[i] as TRoadNode).walkers.length = 0;
            _walkedNodes.length = 0;
            var pedBudget:int = jump ? NUM_PEDS : 6;
            var keepRadius:Number = jump ? NEAR_RADIUS : PED_RADIUS;
            var keepRadiusSq:Number = keepRadius * keepRadius;
            refreshSpawnWeights();
            // `density` scales the live target (see the header); when it has not
            // changed this is the reference's own pedTarget.
            _pedTarget = int(Math.round(_pedTargetBase * clamp01(density)));
            var scanned:int = 0;
            while (scanned < NUM_PEDS && pedBudget > 0)
            {
                var p:Ped = peds[_pedCursor] as Ped;
                _pedCursor = (_pedCursor + 1) % NUM_PEDS;
                scanned++;
                if (p.index >= _pedTarget)
                {
                    // a quieter area has fewer people out: the spares leave where
                    // nobody sees them go
                    if (p.placed)
                    {
                        var dx:Number = p.x - _focusX, dz:Number = p.z - _focusZ;
                        if (jump || dx * dx + dz * dz > PED_SPAWN_DISTANCE * PED_SPAWN_DISTANCE
                            || (_hasView && !_traffic.visibleAt(p.x, p.z, 7)))
                        {
                            if (p.conversation != null) endConversation(p.conversation);
                            p.placed = false;
                            p.rig.placed = false;
                        }
                    }
                    continue;
                }
                if (p.placed)
                {
                    var kdx:Number = p.x - _focusX, kdz:Number = p.z - _focusZ;
                    if (kdx * kdx + kdz * kdz <= keepRadiusSq) continue;
                }
                pedBudget--;
                spawnPed(p, jump ? 0 : 60, jump ? NEAR_RADIUS : 280, !jump);
            }
            fallen.length = 0;
            for (i = 0; i < NUM_PEDS; i++)
            {
                var f:Ped = peds[i] as Ped;
                if (!f.placed) continue;
                if (f.fall != null) fallen.push(f);
                else avoidPlayer(f);
            }
            var m:int;
            for (m = 0; m < _movers.length; m++) (_movers[m] as PedMover).dt = dt;
            meet(dt);
            gatherCurbs();
            _render.begin();
            for (i = 0; i < NUM_PEDS; i++)
            {
                var q:Ped = peds[i] as Ped;
                if (!q.placed) continue;
                if (q.fall != null)
                {
                    updateFall(q, dt);
                    continue;
                }
                walk(q, dt);
                var hit:PedMover = _movers.length > 0 ? struck(q) : null;
                if (hit != null)
                {
                    knockDown(q, hit);
                    updateFall(q, dt);
                    continue;
                }
                renderPed(q, dt);
            }
            _render.end();
            _traffic.feelFallen();
        }

        // ============================================================= falls
        // The vehicle (if any) driving into p hard enough to knock it down: one of
        // its joints inside the vehicle's body.
        private function struck(p:Ped):PedMover
        {
            var rig:PedRig = p.rig;
            if (!rig.placed) return null;
            var posed:Boolean = false;
            var m:int;
            for (m = 0; m < _movers.length; m++)
            {
                var mv:PedMover = _movers[m] as PedMover;
                if (!mv.knocks) continue;
                var dx:Number = p.x - mv.x, dz:Number = p.z - mv.z;
                var reach:Number = mv.shape.reach + 0.6;
                if (dx * dx + dz * dz > reach * reach) continue;
                // within arm's reach of its footprint
                PedMover.local(mv, 1, p.x, 1, p.z, _local);
                var shape:VehShape = mv.shape;
                if (Math.abs(_local[0]) > shape.xHalf + 0.9 || _local[2] > shape.zFront + 0.9
                    || _local[2] < shape.zRear - 0.9) continue;
                var rvx:Number = mv.vx + mv.yawRate * dz - rig.vx;
                var rvz:Number = mv.vz - mv.yawRate * dx - rig.vz;
                if (rvx * rvx + rvz * rvz < KNOCK_SPEED * KNOCK_SPEED) continue;
                if (!posed)
                {
                    // the pose is the last one drawn: one out of view (still stepping
                    // its feet) is posed now
                    if (_hasView && !_traffic.visibleAt(p.x, p.z, 7))
                    {
                        if (p.fall != null) return null;
                        rig.solve();
                    }
                    rig.ragdollPoints(_points);
                    posed = true;
                }
                var k:int;
                for (k = 0; k < Ragdoll.COUNT; k++)
                {
                    PedMover.local(mv, 1, _points[k * 3], _points[k * 3 + 1], _points[k * 3 + 2], _local);
                    if (shape.inside(_local[0], _local[1], _local[2], k == Ragdoll.HEAD ? 0.1 : 0.06)) return mv;
                }
            }
            return null;
        }

        // p goes limp where it stands (or gets up), as it moves; the vehicle does the rest.
        private function knockDown(p:Ped, mover:PedMover):void
        {
            if (onCollision != null && (p.fall == null || String(p.fall["mode"]) != "tumble"))
            {
                var mv:Number = Math.sqrt(mover.vx * mover.vx + mover.vz * mover.vz);
                onCollision({ kind: "pedestrian", x: p.x, z: p.z, speed: mv });
            }
            if (p.conversation != null) endConversation(p.conversation);
            var rig:PedRig = p.rig;
            var ragdoll:Ragdoll = p.ragdoll;
            if (ragdoll == null)
            {
                ragdoll = new Ragdoll();
                p.ragdoll = ragdoll;
            }
            if (p.fall == null || String(p.fall['mode']) != 'tumble')
            {
                rig.ragdollPoints(_points);
                var vx:Number = p.fall != null ? 0 : rig.vx;
                var vz:Number = p.fall != null ? 0 : rig.vz;
                rig.ragdollBind(_bind);
                ragdoll.start(_points, _bind, rig.s, vx, 0, vz);
                // the blow flings the limbs: legs swept along, arms thrown back
                var kx:Number = mover.vx - vx, kz:Number = mover.vz - vz;
                ragdoll.kick(kx, kz, hyp(kx, kz));
            }
            ragdoll.wake();
            var f:Object = p.fall;
            if (f == null)
            {
                f = p.fallState;
                if (f == null)
                {
                    f = { mode: '', time: 0, lie: 0, start: 0, x: 0, z: 0, yaw: 0, ground: 0, rise: null, pose: null };
                    p.fallState = f;
                }
                p.fall = f;
            }
            f['mode'] = 'tumble';
            f['time'] = 0;
            f['lie'] = 0;
            p.v = 0;
            p.pause = 0;
            p.waiting = false;
            p.walkAt = -1;
            p.shift = 0;
            p.shiftTarget = 0;
            // TODO-B24(onHit): the reference reports the hit to its listener here (a
            // collision spark); this app has no such consumer.
        }

        private function updateFall(p:Ped, dt:Number):void
        {
            if (String(p.fall['mode']) != 'tumble' && _movers.length > 0)
            {
                // getting up, or on its way back: it can be knocked down again
                var hit:PedMover = struck(p);
                if (hit != null) knockDown(p, hit);
            }
            var f:Object = p.fall;
            var rig:PedRig = p.rig;
            var ragdoll:Ragdoll = p.ragdoll;
            var dx:Number = p.x - _focusX, dz:Number = p.z - _focusZ;
            var distSq:Number = dx * dx + dz * dz;
            var draw:Boolean = !_hasView || _traffic.visibleAt(p.x, p.z, 7);
            var time:Number = Number(f['time']) + dt;
            f['time'] = time;
            var mode:String = String(f['mode']);
            if (mode == 'tumble')
            {
                if (distSq < RAGDOLL_RANGE * RAGDOLL_RANGE) ragdoll.step(dt, _nav, _movers);
                p.x = ragdoll.pelvisX();
                p.z = ragdoll.pelvisZ();
                if (draw) rig.fromRagdoll(ragdoll.x);
                // lie still a while (not on top of a car, nor under one), then get up
                var lie:Number = ragdoll.asleep ? Number(f['lie']) + dt : 0;
                f['lie'] = lie;
                var wait:Number = Math.min(LIE_MAX, LIE_MIN + ragdoll.impact * 0.22);
                if ((lie > wait || time > LIE_LIMIT) && !contactHas(ragdoll.contact, 2) && !ragdoll.covered(_movers))
                {
                    startRise(p);
                }
            }
            else if (mode == 'rise')
            {
                var t:Number = _clock - Number(f['start']);
                var rise:Object = f['rise'] as Object;
                if (t >= Number(rise['duration']))
                {
                    // standing: where it got up, a little ahead of where it lay
                    var ahead:Number = Number(rise['forward']) * rig.s;
                    var yaw:Number = Number(f['yaw']);
                    var rfx:Number = Number(f['x']), rfz:Number = Number(f['z']);
                    p.x = rfx + Math.sin(yaw) * ahead;
                    p.z = rfz + Math.cos(yaw) * ahead;
                    f['mode'] = 'return';
                    f['time'] = 0;
                    rig.update(dt, p.x, p.z, yaw, worldGround, p, 0, draw);
                }
                else
                {
                    rig.rise(t, Number(f['x']), Number(f['z']), Number(f['yaw']), Number(f['ground']), rise);
                    if (t < PedRig.RISE_BLEND)
                    {
                        rig.blendPose(f['pose'] as Vector.<Number>, 1 - smoothstep(t / PedRig.RISE_BLEND));
                    }
                }
            }
            else
            {
                // back to the nearest point of its way, then on along it
                var rt:Number = clamp((p.x - p.ax) * p.ux + (p.z - p.az) * p.uz, 0, p.len);
                var tx:Number = p.ax + p.ux * rt, tz:Number = p.az + p.uz * rt;
                var ox:Number = tx - p.x, oz:Number = tz - p.z;
                var d:Number = Math.sqrt(ox * ox + oz * oz);
                var step:Number = Math.min(d, p.speed * 0.8 * Math.min(1, time / 0.6) * dt);
                if (d < 0.05 || time > 20)
                {
                    p.x = tx;
                    p.z = tz;
                    p.t = rt;
                    p.fall = null;
                    p.v = 0;
                    p.pause = 0.4;
                    p.avoidUntil = 0;
                    p.resumeDir = 0;
                    p.blocked = 0;
                }
                else
                {
                    p.x += (ox / d) * step;
                    p.z += (oz / d) * step;
                }
                var hd:Number = d > 0.05 ? Math.atan2(ox, oz) : Math.atan2(p.ux * p.dir, p.uz * p.dir);
                rig.update(dt, p.x, p.z, hd, p.fall != null ? worldGround : pedGround, p, 0, draw);
            }
            if (draw) _render.add(rig, Math.sqrt(distSq));
        }

        // From however the ragdoll lies: face down, pushing up off the ground (head
        // first); face up, sitting up (feet first).
        private function startRise(p:Ped):void
        {
            var f:Object = p.fall;
            var rig:PedRig = p.rig;
            var ragdoll:Ragdoll = p.ragdoll;
            rig.fromRagdoll(ragdoll.x);
            var pose:Vector.<Number> = f['pose'] as Vector.<Number>;
            if (pose == null)
            {
                pose = new Vector.<Number>(rig.pose.length, true);
                f['pose'] = pose;
            }
            var i:int;
            for (i = 0; i < pose.length; i++) pose[i] = rig.pose[i];
            var prone:Boolean = ragdoll.prone();
            var n:int = Ragdoll.NECK * 3;
            var fx2:Number = ragdoll.pelvisX();
            var fz2:Number = ragdoll.pelvisZ();
            f['x'] = fx2;
            f['z'] = fz2;
            var hx:Number = ragdoll.x[n] - fx2, hz:Number = ragdoll.x[n + 2] - fz2;
            f['yaw'] = prone ? Math.atan2(hx, hz) : Math.atan2(-hx, -hz);
            f['ground'] = _nav.groundAt(fx2, fz2);
            f['rise'] = prone ? PedRig.PRONE_RISE : PedRig.SUPINE_RISE;
            f['mode'] = 'rise';
            f['start'] = _clock;
            f['time'] = 0;
        }
    }
}
