// Ragdoll -- the 17-point position-based ragdoll of batch 24, ported from the
// reference slop-newyork ragdoll.js (temp/refnew/slop/js/ragdoll.js, 975 lines):
// the bodies knocked down by vehicles. The body is the 17 joints a PersonRig
// poses (HIP_L .. TOE_R, COUNT), held together by its rigid segments and by
// joint limits, stepped with position-based dynamics in small substeps. It lands
// on the ground (stepping off curbs, stopped by them), slides to a stop, bounces
// off the vehicles around it, and pushes back on the vehicle that hit it (and on
// any that drive over it).
//
// PORTED (reference lines):
//   ragdoll.js:7-19     RAGDOLL_POINTS -> the HIP_L..TOE_R / COUNT constants
//   :13-35              MASS, RADIUS, RIGID, RANGE
//   :36-62              GRAVITY .. MAX_MUSCLE_TURN (friction, restitution,
//                       LIMIT_STIFFNESS, JOINT/GROUND_DAMPING, MAX_FLAIL,
//                       SLEEP_*, SETTLE_*, NEAR_MARGIN, TONE .. MAX_MUSCLE_TURN)
//   :65-74              NONE / JOINT -> the JOINT_* spec tables
//   :78-119             rotatePoint, rotateGroup (+ _before, UPPER, LEG/SHIN/TOE)
//   :122-175            frameYX, clampLimb, limbAngles, limbDirection
//   :177-211            wrapAngle, muscle, pelvisFrame, flipY
//   :213-223            HEAD_ONLY, ARM, FOREARM and the module scratch buffers
//   :226-259            class state + constructor
//   :261-331            start, kick, pelvisX / pelvisY / pelvisZ, prone, wake
//   :335-397            step, touches, covered
//   :400-474            substep
//   :476-533            muscles, joints, joint
//   :535-553            solveSegments, fit
//   :555-652            solveLimits
//   :654-725            collide
//
// NOT PORTED HERE (they already exist in this app, see PedMover.as / VehShape.as):
//   ragdoll.js:738-843  createMover / moverLocal / moverWorld / moverVelocity /
//                       pushOutOfMover -> PedMover.local / world / velocity /
//                       pushOut (static PedMover.wheelHit for the reference's
//                       _wheel.hit)
//   ragdoll.js:849-972  vehicleShape (mesh height field) -> VehShape
//
// DEVIATIONS:
//   * Static colliders: the reference's world.colliders(x, z, r) returns null in
//     this app (bodies have no building / street-furniture colliders to bounce
//     off), so step() gathers no walls, there is no `walls` field, and collide()'s
//     collider pass (world.contact) is dropped. The curb pass is kept and still
//     records contact kind 3, so the contact-kind encoding is unchanged
//     (0 none, 1 ground, 2 vehicle, 3 wall/curb).
//     TODO-B24(walls): if bodies should ever bounce off buildings / street
//     furniture, add a collider list and reinstate the reference's loop over
//     `walls` in collide() (contact kind 3, cv zeroed, cm cleared).
//   * Ground query: world.ground(x, z) -> nav.groundAt(x, z) (PedNav).
//   * Math.hypot(a, b[, c]) -> Math.sqrt(a*a + b*b [+ c*c]) (hypot3 / segLen):
//     the compiler subset has no Math.hypot. Same value for every quantity this
//     file holds; unlike V8's Math.hypot it does not rescale to dodge overflow,
//     which no ragdoll quantity reaches.
//     TODO-B24(hypot): revisit only if a bit-exact diff against a reference run
//     is ever required.
//   * JS `(reach + 1.2) ** 2` -> `reach * reach` (AS3 has no ** operator); the
//     reference's `sqrt(...) || 1` -> an explicit `if (!(l > 0)) l = 1;` (catches
//     both 0 and NaN, as `|| 1` does).
//   * The module-level helpers (rotatePoint, rotateGroup, frameYX, clampLimb,
//     limbAngles, limbDirection, wrapAngle, muscle, pelvisFrame, flipY) are
//     private INSTANCE methods: they read the class's static const tables, and
//     "static method -> same-class static const unqualified" is the one
//     combination no file in this repo exercises. They touch no instance state
//     beyond the shared static scratch buffers.
//     TODO-B24(static): if that pattern is confirmed working, these can become
//     private static functions again (the reference's module-level functions).
//   * Default parameters are made explicit at the call sites: rotatePoint's
//     k = LIMIT_STIFFNESS, rotateGroup's share = LIMIT_STIFFNESS (joint() passes
//     1, solveLimits() passes LIMIT_STIFFNESS), kick's random = Math.random (kick
//     calls Math.random() directly).
//   * kick()'s inner add(i, sx, sy, sz) closure -> kickAdd() plus the static
//     accumulators _kx / _ky / _kz (no closures in the subset).
//   * solveLimits()'s `for (const i of [ELBOW_L, ELBOW_R, WRIST_L, WRIST_R])` ->
//     a loop over the TORSO_ARMS table; its unused locals SL / SR are dropped.
//   * settle is NOT reset inside start() -- the reference's own quirk, kept.
//   * Float64Array / Uint8Array -> Vector.<Number> / Vector.<int> (fixed length).
//     The point / segment tables stay plain Arrays (array literals with the point
//     indices spelled out); every scratch buffer is a static field, and nothing
//     is allocated per frame.
//   * `movers` is an Array of PedMover whose `shape` is non-null (the reference
//     dereferences mv.shape the same way).
package city
{
    public class Ragdoll
    {
        // ------------------------------------------------------------------
        // RAGDOLL_POINTS (ragdoll.js:7-11)
        // ------------------------------------------------------------------
        public static const HIP_L:int = 0;
        public static const HIP_R:int = 1;
        public static const SPINE:int = 2;
        public static const NECK:int = 3;
        public static const HEAD:int = 4;
        public static const SHOULDER_L:int = 5;
        public static const SHOULDER_R:int = 6;
        public static const ELBOW_L:int = 7;
        public static const ELBOW_R:int = 8;
        public static const WRIST_L:int = 9;
        public static const WRIST_R:int = 10;
        public static const KNEE_L:int = 11;
        public static const KNEE_R:int = 12;
        public static const ANKLE_L:int = 13;
        public static const ANKLE_R:int = 14;
        public static const TOE_L:int = 15;
        public static const TOE_R:int = 16;
        public static const COUNT:int = 17;

        // kg (for a 75 kg person) and m (for a 1.75 m one) -- ragdoll.js:13-14
        private static const MASS:Array = [11, 11, 14, 3, 5, 4, 4, 2, 2, 1, 1, 5, 5, 2.5, 2.5, 0.6, 0.6];
        private static const RADIUS:Array = [0.1, 0.1, 0.12, 0.06, 0.1, 0.065, 0.065, 0.045, 0.045, 0.04, 0.04,
                                             0.055, 0.055, 0.045, 0.045, 0.03, 0.03];

        // Segments that keep their length: the pelvis and chest as rigid frames, the head, arms, legs and feet
        // (ragdoll.js:17-25). Point indices are spelled out because a static const initializer must not reference
        // other static consts in this compiler subset; the names are in the comments.
        private static const RIGID:Array = [
            [0, 1],      // HIP_L - HIP_R
            [0, 2],      // HIP_L - SPINE
            [1, 2],      // HIP_R - SPINE
            [2, 3],      // SPINE - NECK
            [2, 5],      // SPINE - SHOULDER_L
            [2, 6],      // SPINE - SHOULDER_R
            [3, 5],      // NECK - SHOULDER_L
            [3, 6],      // NECK - SHOULDER_R
            [5, 6],      // SHOULDER_L - SHOULDER_R
            [3, 4],      // NECK - HEAD
            [5, 7],      // SHOULDER_L - ELBOW_L
            [7, 9],      // ELBOW_L - WRIST_L
            [6, 8],      // SHOULDER_R - ELBOW_R
            [8, 10],     // ELBOW_R - WRIST_R
            [0, 11],     // HIP_L - KNEE_L
            [11, 13],    // KNEE_L - ANKLE_L
            [1, 12],     // HIP_R - KNEE_R
            [12, 14],    // KNEE_R - ANKLE_R
            [13, 15],    // ANKLE_L - TOE_L
            [14, 16]     // ANKLE_R - TOE_R
        ];

        // Distances kept within [min, max] of their standing length: the spine's bend & twist, how far elbows and
        // knees fold, the ankles' range, the head's tilt, and legs kept from passing through each other
        // (ragdoll.js:27-34): [a, b, lo, hi].
        private static const RANGE:Array = [
            [0, 5, 0.8, 1.06],     // HIP_L - SHOULDER_L
            [1, 6, 0.8, 1.06],     // HIP_R - SHOULDER_R
            [0, 6, 0.84, 1.06],    // HIP_L - SHOULDER_R
            [1, 5, 0.84, 1.06],    // HIP_R - SHOULDER_L
            [5, 9, 0.3, 1],        // SHOULDER_L - WRIST_L
            [6, 10, 0.3, 1],       // SHOULDER_R - WRIST_R
            [0, 13, 0.42, 1],      // HIP_L - ANKLE_L
            [1, 14, 0.42, 1],      // HIP_R - ANKLE_R
            [11, 15, 0.86, 1.1],   // KNEE_L - TOE_L
            [12, 16, 0.86, 1.1],   // KNEE_R - TOE_R
            [2, 4, 0.86, 1.02],    // SPINE - HEAD
            [5, 4, 0.78, 1.15],    // SHOULDER_L - HEAD
            [6, 4, 0.78, 1.15],    // SHOULDER_R - HEAD
            [11, 12, 0.6, 4],      // KNEE_L - KNEE_R
            [13, 14, 0.5, 6]       // ANKLE_L - ANKLE_R
        ];

        // ragdoll.js:36-51
        private static const GRAVITY:Number = 9.81;
        private static const SUBSTEP:Number = 1 / 120;
        private static const ITERATIONS:int = 4;
        private static const GROUND_FRICTION:Number = 0.7;
        private static const VEHICLE_FRICTION:Number = 0.45;
        private static const RESTITUTION:Number = 0.15;
        private static const LIMIT_STIFFNESS:Number = 0.5;   // share of a joint limit's overshoot taken back each iteration
        private static const JOINT_DAMPING:Number = 2.5;     // 1/s: the joints' friction (motion against the body's own)
        private static const GROUND_DAMPING:Number = 9;      // ...and lying on the ground
        private static const MAX_FLAIL:Number = 14;          // m/s
        private static const SLEEP_SPEED:Number = 0.12;      // m/s: below this for SLEEP_TIME, it stops simulating
        private static const SLEEP_TIME:Number = 0.6;
        private static const SETTLE_DISTANCE:Number = 0.05;  // ...as it does once pelvis and head moved less than this
        private static const SETTLE_TIME:Number = 0.8;
        // m: how far a body's points can be from its pelvis during a frame (reach, plus a frame's motion and pushes)
        private static const NEAR_MARGIN:Number = 4;

        // Muscles (ragdoll.js:53-62): even limp, a body's joints don't swing freely between hard stops. Each is pulled
        // gently towards the neutral body posture, too gently to lift a limb against its own weight; and within
        // SOFT_ZONE of a joint's limit its ligaments and tendons stretch, stiffening and soaking up its motion
        private static const TONE:Number = 14;            // 1/s^2 per radian off the relaxed pose
        private static const TONE_DAMPING:Number = 3;     // 1/s: the muscles' resistance to the joints' motion
        private static const SOFT_ZONE:Number = 0.3;      // rad
        private static const SOFT_STIFFNESS:Number = 1600; // 1/s^2 at a limit, from 0 where its zone starts
        private static const SOFT_DAMPING:Number = 45;    // 1/s at a limit, from 0 where its zone starts
        private static const MAX_MUSCLE_TURN:Number = 0.2; // rad a substep

        // Each joint's relaxed [flex, abduction] and the [min, max] it can't pass of each (solveLimits'; -Inf/+Inf
        // where it has no limit), in the joint's frame (see joints) -- the reference's JOINT table (ragdoll.js:65-74),
        // whose NONE = [-Infinity, Infinity] is spelled out inline for the same reason RIGID's indices are.
        private static const JOINT_SPINE:Array = [0.12, 0, [-0.35, 1.15], [-0.45, 0.45]];
        private static const JOINT_NECK:Array = [0.4, 0, [-Infinity, Infinity], [-Infinity, Infinity]];
        private static const JOINT_SHOULDER:Array = [0.63, 0.42, [-Infinity, Infinity], [-Infinity, Infinity]];
        private static const JOINT_ELBOW:Array = [1.4, 0, [-Infinity, Infinity], [-Infinity, Infinity]];
        private static const JOINT_HIP:Array = [0.9, 0.12, [-0.35, 2.0], [-0.25, 0.85]];
        private static const JOINT_KNEE:Array = [-0.82, 0, [-2.27, 0], [-0.36, 0.36]];
        private static const JOINT_ANKLE:Array = [0.78, 0, [-0.18, 1.47], [-0.3, 0.3]];

        // The limb point groups the joints turn (ragdoll.js:116-119, 213-215): UPPER, LEG, SHIN, TOE, HEAD_ONLY, ARM,
        // FOREARM, plus the arms kept out of the torso in solveLimits.
        private static const UPPER:Array = [3, 4, 5, 6, 7, 8, 9, 10];      // NECK, HEAD, SHOULDER_L/R, ELBOW_L/R, WRIST_L/R
        private static const LEG:Array = [[11, 13, 15], [12, 14, 16]];     // KNEE, ANKLE, TOE per side
        private static const SHIN:Array = [[13, 15], [14, 16]];            // ANKLE, TOE
        private static const TOE:Array = [[15], [16]];                     // TOE
        private static const HEAD_ONLY:Array = [4];                        // HEAD
        private static const ARM:Array = [[7, 9], [8, 10]];                // ELBOW, WRIST
        private static const FOREARM:Array = [[9], [10]];                  // WRIST
        private static const TORSO_ARMS:Array = [7, 8, 9, 10];             // ELBOW_L, ELBOW_R, WRIST_L, WRIST_R

        // Module scratch buffers, the reference's `const _before/_f/_g/_n/_local/_pelvis/_chest/_limb/_ang` plus the
        // momentum accumulators kick()'s closure used (sizes are COUNT * 3 / COUNT / 9 / 3 / 2 spelled out).
        private static var _before:Vector.<Number> = new Vector.<Number>(51, true);
        private static var _f:Vector.<Number> = new Vector.<Number>(9, true);
        private static var _g:Vector.<Number> = new Vector.<Number>(9, true);
        private static var _n:Vector.<Number> = new Vector.<Number>(3, true);
        private static var _local:Vector.<Number> = new Vector.<Number>(3, true);
        private static var _pelvis:Vector.<Number> = new Vector.<Number>(9, true);
        private static var _chest:Vector.<Number> = new Vector.<Number>(9, true);
        private static var _limb:Vector.<Number> = new Vector.<Number>(9, true);
        private static var _ang:Vector.<Number> = new Vector.<Number>(2, true);
        private static var _kx:Number = 0;
        private static var _ky:Number = 0;
        private static var _kz:Number = 0;

        // ------------------------------------------------------------------
        // State (ragdoll.js:227-258)
        // ------------------------------------------------------------------
        public var x:Vector.<Number>;        // positions
        public var v:Vector.<Number>;        // velocities
        public var impact:Number = 0;        // the hardest hit it took (m/s)
        public var asleep:Boolean = false;
        public var still:Number = 0;         // seconds it has barely moved
        public var time:Number = 0;
        public var speed:Number = 0;         // its fastest point's speed (m/s)
        public var mass:Number = 75;
        // contacts this substep: 0 none, 1 ground, 2 vehicle, 3 wall/curb
        public var contact:Vector.<int>;
        public var touched:Vector.<int>;     // ...and last substep
        public var gravity:Number = GRAVITY;

        private var p:Vector.<Number>;       // positions at the start of the substep
        private var w:Vector.<Number>;       // inverse masses
        private var r:Vector.<Number>;       // radii
        private var rest:Vector.<Number>;    // rigid segment lengths
        private var lo:Vector.<Number>;      // range minima
        private var hi:Vector.<Number>;      // range maxima
        private var ground:Vector.<Number>;  // ground height under each point at the start of the substep
        private var cn:Vector.<Number>;      // contact normal per point
        private var cv:Vector.<Number>;      // the surface's velocity per point
        private var cm:Array;                // the vehicle touched (PedMover or null) per point
        private var near:Array;              // the movers close enough to touch it this frame
        private var settle:Vector.<Number>;  // pelvis & head where it last checked if it had settled
        private var settleTime:Number = 0;
        private var angles:Vector.<Number>;  // each joint's [flex, abduction] last substep (see joints)
        private var anglesValid:Boolean = false;

        public function Ragdoll()
        {
            x = new Vector.<Number>(51, true);
            v = new Vector.<Number>(51, true);
            p = new Vector.<Number>(51, true);
            w = new Vector.<Number>(17, true);
            r = new Vector.<Number>(17, true);
            rest = new Vector.<Number>(RIGID.length, true);
            lo = new Vector.<Number>(RANGE.length, true);
            hi = new Vector.<Number>(RANGE.length, true);
            ground = new Vector.<Number>(17, true);
            contact = new Vector.<int>(17, true);
            touched = new Vector.<int>(17, true);
            cn = new Vector.<Number>(51, true);
            cv = new Vector.<Number>(51, true);
            cm = new Array();
            var i:int;
            for (i = 0; i < 17; i++) cm.push(null);
            mass = 75;
            asleep = false;
            still = 0;
            time = 0;
            impact = 0;
            speed = 0;
            near = new Array();
            settle = new Vector.<Number>(6, true);
            settleTime = 0;
            gravity = GRAVITY;
            angles = new Vector.<Number>(24, true);   // 2 * 12 joints
            anglesValid = false;
        }

        // ------------------------------------------------------------------
        // Module helpers (ragdoll.js:78-223)
        // ------------------------------------------------------------------

        // Math.hypot(x, y, z) spelled out (see the header: the subset has no Math.hypot).
        private function hypot3(ax:Number, ay:Number, az:Number):Number
        {
            return Math.sqrt(ax * ax + ay * ay + az * az);
        }

        // The reference's dist(a, b, x): the distance between points a and b of pos.
        private function segLen(pos:Vector.<Number>, a:int, b:int):Number
        {
            var oa:int = a * 3;
            var ob:int = b * 3;
            var dx:Number = pos[oa] - pos[ob];
            var dy:Number = pos[oa + 1] - pos[ob + 1];
            var dz:Number = pos[oa + 2] - pos[ob + 2];
            return Math.sqrt(dx * dx + dy * dy + dz * dz);
        }

        // Rotate point i about centre c so that unit direction a turns towards unit direction b (by share k of the
        // angle; Rodrigues) -- ragdoll.js:78-94. `k` is the reference's default LIMIT_STIFFNESS at its call sites.
        private function rotatePoint(pos:Vector.<Number>, i:int, c:int,
                                     ax:Number, ay:Number, az:Number,
                                     bx:Number, by:Number, bz:Number, k:Number):void
        {
            bx = ax + (bx - ax) * k; by = ay + (by - ay) * k; bz = az + (bz - az) * k;
            var bl:Number = Math.sqrt(bx * bx + by * by + bz * bz);
            if (bl < 1e-9) return;
            bx /= bl; by /= bl; bz /= bl;
            var kx:Number = ay * bz - az * by, ky:Number = az * bx - ax * bz, kz:Number = ax * by - ay * bx;
            var sn:Number = Math.sqrt(kx * kx + ky * ky + kz * kz);
            if (sn < 1e-7) return;
            kx /= sn; ky /= sn; kz /= sn;
            var cs:Number = ax * bx + ay * by + az * bz;
            var o:int = i * 3;
            var oc:int = c * 3;
            var vx:Number = pos[o] - pos[oc];
            var vy:Number = pos[o + 1] - pos[oc + 1];
            var vz:Number = pos[o + 2] - pos[oc + 2];
            var dot:Number = (kx * vx + ky * vy + kz * vz) * (1 - cs);
            pos[o] = pos[oc] + vx * cs + (ky * vz - kz * vy) * sn + kx * dot;
            pos[o + 1] = pos[oc + 1] + vy * cs + (kz * vx - kx * vz) * sn + ky * dot;
            pos[o + 2] = pos[oc + 2] + vz * cs + (kx * vy - ky * vx) * sn + kz * dot;
        }

        // Turn a limb (points `group`) about its joint (point c) from direction a towards b (by `share` of the angle,
        // rotatePoint), keeping their momentum: the limb and the joint then shift back together by what the turn moved
        // them, mass-weighted -- ragdoll.js:100-115.
        private function rotateGroup(pos:Vector.<Number>, inv:Vector.<Number>, group:Array, c:int,
                                     ax:Number, ay:Number, az:Number,
                                     bx:Number, by:Number, bz:Number, share:Number):void
        {
            var px:Number = 0, py:Number = 0, pz:Number = 0, total:Number = 1 / inv[c];
            var k:int, gi:int, o:int;
            var m:Number;
            for (k = 0; k < group.length; k++)
            {
                gi = int(group[k]);
                o = gi * 3;
                _before[o] = pos[o]; _before[o + 1] = pos[o + 1]; _before[o + 2] = pos[o + 2];
                rotatePoint(pos, gi, c, ax, ay, az, bx, by, bz, share);
                m = 1 / inv[gi];
                px += (pos[o] - _before[o]) * m;
                py += (pos[o + 1] - _before[o + 1]) * m;
                pz += (pos[o + 2] - _before[o + 2]) * m;
                total += m;
            }
            px /= total; py /= total; pz /= total;
            for (k = 0; k <= group.length; k++)
            {
                o = (k < group.length ? int(group[k]) : c) * 3;
                pos[o] -= px; pos[o + 1] -= py; pos[o + 2] -= pz;
            }
        }

        // An orthonormal frame (x, y, z axes in a 9-float Vector) from a primary y axis and a hint for x
        // -- ragdoll.js:122-138.
        private function frameYX(out:Vector.<Number>, yx:Number, yy:Number, yz:Number,
                                 hx:Number, hy:Number, hz:Number):void
        {
            var l:Number = Math.sqrt(yx * yx + yy * yy + yz * yz);
            if (!(l > 0)) l = 1;      // the reference's `Math.sqrt(...) || 1`
            yx /= l; yy /= l; yz /= l;
            var d:Number = hx * yx + hy * yy + hz * yz;
            hx -= yx * d; hy -= yy * d; hz -= yz * d;
            l = Math.sqrt(hx * hx + hy * hy + hz * hz);
            if (l < 1e-8)
            {
                // any axis across y
                if (Math.abs(yx) < 0.9) { hx = 1 - yx * yx; hy = -yx * yy; hz = -yx * yz; }
                else { hx = -yy * yx; hy = 1 - yy * yy; hz = -yy * yz; }
                l = Math.sqrt(hx * hx + hy * hy + hz * hz);
            }
            hx /= l; hy /= l; hz /= l;
            out[0] = hx; out[1] = hy; out[2] = hz;
            out[3] = yx; out[4] = yy; out[5] = yz;
            out[6] = hy * yz - hz * yy; out[7] = hz * yx - hx * yz; out[8] = hx * yy - hy * yx;
        }

        // Direction d (unit) clamped to a cone around frame f's -y (flex about x towards +z, abduction towards `side`
        // x), written to out; returns true if it moved -- ragdoll.js:142-156.
        private function clampLimb(f:Vector.<Number>, dx:Number, dy:Number, dz:Number, side:Number,
                                   flexMin:Number, flexMax:Number, abdMin:Number, abdMax:Number,
                                   out:Vector.<Number>):Boolean
        {
            var lx:Number = (dx * f[0] + dy * f[1] + dz * f[2]) * side;
            var ly:Number = dx * f[3] + dy * f[4] + dz * f[5];
            var lz:Number = dx * f[6] + dy * f[7] + dz * f[8];
            var flex:Number = Math.atan2(lz, -ly);
            var abd:Number = Math.asin(Math.max(-1, Math.min(1, lx)));
            var cf:Number = Math.max(flexMin, Math.min(flexMax, flex));
            var ca:Number = Math.max(abdMin, Math.min(abdMax, abd));
            if (cf == flex && ca == abd) return false;
            var nx:Number = Math.sin(ca) * side;
            var ny:Number = -Math.cos(ca) * Math.cos(cf);
            var nz:Number = Math.cos(ca) * Math.sin(cf);
            out[0] = nx * f[0] + ny * f[3] + nz * f[6];
            out[1] = nx * f[1] + ny * f[4] + nz * f[7];
            out[2] = nx * f[2] + ny * f[5] + nz * f[8];
            return true;
        }

        // Direction d (unit) as clampLimb's angles in frame f, [flex, abduction] (out) -- ragdoll.js:159-166.
        private function limbAngles(f:Vector.<Number>, dx:Number, dy:Number, dz:Number, side:Number,
                                    out:Vector.<Number>):void
        {
            var lx:Number = (dx * f[0] + dy * f[1] + dz * f[2]) * side;
            var ly:Number = dx * f[3] + dy * f[4] + dz * f[5];
            var lz:Number = dx * f[6] + dy * f[7] + dz * f[8];
            out[0] = Math.atan2(lz, -ly);
            out[1] = Math.asin(Math.max(-1, Math.min(1, lx)));
        }

        // ...and back: the direction at those angles in frame f -- ragdoll.js:169-175.
        private function limbDirection(f:Vector.<Number>, side:Number, flex:Number, abd:Number,
                                       out:Vector.<Number>):void
        {
            var nx:Number = Math.sin(abd) * side;
            var ny:Number = -Math.cos(abd) * Math.cos(flex);
            var nz:Number = Math.cos(abd) * Math.sin(flex);
            out[0] = nx * f[0] + ny * f[3] + nz * f[6];
            out[1] = nx * f[1] + ny * f[4] + nz * f[7];
            out[2] = nx * f[2] + ny * f[5] + nz * f[8];
        }

        // ragdoll.js:177
        private function wrapAngle(a:Number):Number
        {
            return a - Math.round(a / (Math.PI * 2)) * Math.PI * 2;
        }

        // The muscles' change to a joint angle a this substep of h seconds, as it moved by `rate` since the last: the
        // tone's pull towards its relaxed angle, against its motion, and within SOFT_ZONE of a limit (lo or hi) a
        // spring stiffening up to it and damping that soaks up the motion into it -- ragdoll.js:182-196.
        private function muscle(a:Number, rate:Number, relaxed:Number, loD:Number, hiD:Number, h:Number):Number
        {
            var d:Number = (wrapAngle(relaxed - a) * TONE * h - rate * TONE_DAMPING) * h;
            var zone:Number = Math.min(SOFT_ZONE, (hiD - loD) / 3);
            var over:Number = a - (hiD - zone);
            if (over > 0)
            {
                var t:Number = Math.min(1, over / zone);
                d -= over * t * SOFT_STIFFNESS * h * h + Math.max(0, rate) * Math.min(1, t * SOFT_DAMPING * h);
            }
            var under:Number = loD + zone - a;
            if (under > 0)
            {
                var t2:Number = Math.min(1, under / zone);
                d += under * t2 * SOFT_STIFFNESS * h * h - Math.min(0, rate) * Math.min(1, t2 * SOFT_DAMPING * h);
            }
            return Math.max(-MAX_MUSCLE_TURN, Math.min(MAX_MUSCLE_TURN, d));
        }

        // The pelvis' frame in positions pos: x to the left, y up the spine, z forward -- ragdoll.js:199-203.
        private function pelvisFrame(out:Vector.<Number>, pos:Vector.<Number>):void
        {
            var L:int = HIP_L * 3;
            var R:int = HIP_R * 3;
            var S:int = SPINE * 3;
            frameYX(out, pos[S] - (pos[L] + pos[R]) * 0.5, pos[S + 1] - (pos[L + 1] + pos[R + 1]) * 0.5,
                pos[S + 2] - (pos[L + 2] + pos[R + 2]) * 0.5,
                pos[L] - pos[R], pos[L + 1] - pos[R + 1], pos[L + 2] - pos[R + 2]);
        }

        // A frame's x & z kept and y flipped: a cone around its +y for clampLimb & limbAngles (the spine's, the
        // neck's) -- ragdoll.js:206-211.
        private function flipY(out:Vector.<Number>, f:Vector.<Number>):void
        {
            out[0] = f[0]; out[1] = f[1]; out[2] = f[2];
            out[3] = -f[3]; out[4] = -f[4]; out[5] = -f[5];
            out[6] = f[6]; out[7] = f[7]; out[8] = f[8];
        }

        // ------------------------------------------------------------------
        // Ragdoll (ragdoll.js:261-725)
        // ------------------------------------------------------------------

        // Start from world positions `points` (COUNT x 3) of a body whose standing joints are `bind` (same layout, for
        // its segment lengths), all moving at (vx, vy, vz); `scale` is the person's height / 1.75 m. Note the
        // reference's quirk, kept: `settle` is not reset here.
        public function start(points:Vector.<Number>, bind:Vector.<Number>, scale:Number,
                              vx:Number = 0, vy:Number = 0, vz:Number = 0):void
        {
            var m:Number = 75 * scale * scale * scale;
            var total:Number = 0;
            var i:int;
            var k:int;
            for (i = 0; i < COUNT; i++) total += Number(MASS[i]);
            for (i = 0; i < COUNT; i++)
            {
                w[i] = total / (Number(MASS[i]) * m);
                r[i] = Number(RADIUS[i]) * scale;
                for (k = 0; k < 3; k++) x[i * 3 + k] = points[i * 3 + k];
                v[i * 3] = vx; v[i * 3 + 1] = vy; v[i * 3 + 2] = vz;
            }
            var pair:Array;
            for (k = 0; k < RIGID.length; k++)
            {
                pair = RIGID[k] as Array;
                rest[k] = segLen(bind, int(pair[0]), int(pair[1]));
            }
            var d:Number;
            for (k = 0; k < RANGE.length; k++)
            {
                pair = RANGE[k] as Array;
                d = segLen(bind, int(pair[0]), int(pair[1]));
                lo[k] = d * Number(pair[2]);
                hi[k] = d * Number(pair[3]);
            }
            mass = m;
            asleep = false;
            still = 0;
            settleTime = 0;
            time = 0;
            impact = 0;
            anglesValid = false;
        }

        // Fling the limbs as a blow low on the body (a vehicle's bumper) throws it along (dx, dz) at `speed` m/s: the
        // legs are swept along with it, the arms flung back against it and up, each limb a little differently
        // (Math.random() in [0, 1)). The body's momentum doesn't change -- ragdoll.js:288-311.
        public function kick(dx:Number, dz:Number, speed:Number):void
        {
            var l:Number = Math.sqrt(dx * dx + dz * dz);
            if (l < 1e-6 || !(speed > 0)) return;
            dx /= l; dz /= l;
            _kx = 0; _ky = 0; _kz = 0;
            var side:int;
            var arm:Number, leg:Number;
            var elb:int, wri:int, kne:int, ank:int, toe:int;
            for (side = 0; side < 2; side++)
            {
                arm = speed * 0.35 * (0.5 + Math.random() * 0.8);
                leg = speed * 0.3 * (0.6 + Math.random() * 0.6);
                elb = side != 0 ? ELBOW_R : ELBOW_L;
                wri = side != 0 ? WRIST_R : WRIST_L;
                kne = side != 0 ? KNEE_R : KNEE_L;
                ank = side != 0 ? ANKLE_R : ANKLE_L;
                toe = side != 0 ? TOE_R : TOE_L;
                kickAdd(elb, -dx * arm * 0.5, arm * 0.4, -dz * arm * 0.5);
                kickAdd(wri, -dx * arm, arm * 0.8, -dz * arm);
                kickAdd(kne, dx * leg * 0.5, 0, dz * leg * 0.5);
                kickAdd(ank, dx * leg, leg * 0.2, dz * leg);
                kickAdd(toe, dx * leg, leg * 0.2, dz * leg);
            }
            // ...and the momentum that took back from the whole body, so that it only turns the limbs
            var total:Number = 0;
            var i:int;
            for (i = 0; i < COUNT; i++) total += 1 / w[i];
            _kx /= total; _ky /= total; _kz /= total;
            for (i = 0; i < COUNT; i++)
            {
                v[i * 3] -= _kx; v[i * 3 + 1] -= _ky; v[i * 3 + 2] -= _kz;
            }
            wake();
        }

        // The reference's kick() closure add(i, sx, sy, sz): shove point i and gather its mass-weighted momentum in the
        // static accumulators (no closures in the subset).
        private function kickAdd(i:int, sx:Number, sy:Number, sz:Number):void
        {
            var o:int = i * 3;
            var m:Number = 1 / w[i];
            v[o] += sx; v[o + 1] += sy; v[o + 2] += sz;
            _kx += sx * m; _ky += sy * m; _kz += sz * m;
        }

        public function pelvisX():Number { return (x[0] + x[3]) * 0.5; }
        public function pelvisY():Number { return (x[1] + x[4]) * 0.5; }
        public function pelvisZ():Number { return (x[2] + x[5]) * 0.5; }

        // Lying face down? (the chest's front points at the ground) -- ragdoll.js:319-323.
        public function prone():Boolean
        {
            var S:int = SPINE * 3, N:int = NECK * 3, L:int = SHOULDER_L * 3, R:int = SHOULDER_R * 3;
            frameYX(_f, x[N] - x[S], x[N + 1] - x[S + 1], x[N + 2] - x[S + 2],
                x[L] - x[R], x[L + 1] - x[R + 1], x[L + 2] - x[R + 2]);
            return _f[7] < 0;
        }

        public function wake():void
        {
            if (asleep) anglesValid = false;
            asleep = false;
            still = 0;
        }

        // Advance dt seconds against the street (`nav`, the reference's world.ground) and the vehicles in `movers`
        // (PedMover, each with a shape); the reference's world.colliders pass is skipped -- see the header.
        // ragdoll.js:335-373.
        public function step(dt:Number, nav:PedNav, movers:Array):void
        {
            time += dt;
            var m:int;
            if (asleep)
            {
                // woken by a vehicle reaching it
                for (m = 0; m < movers.length; m++)
                {
                    if (touches(movers[m] as PedMover))
                    {
                        wake();
                        break;
                    }
                }
                if (asleep) return;
            }
            // vehicles around it, gathered once a frame
            var cx:Number = pelvisX();
            var cz:Number = pelvisZ();
            near.length = 0;
            for (m = 0; m < movers.length; m++)
            {
                var mv:PedMover = movers[m] as PedMover;
                var dx:Number = cx - mv.x;
                var dz:Number = cz - mv.z;
                var d:Number = Math.sqrt(mv.shape.reach * mv.shape.reach + 4) + NEAR_MARGIN;
                if (dx * dx + dz * dz <= d * d) near.push(mv);
            }
            var stepsNum:Number = Math.ceil(dt / SUBSTEP - 1e-6);
            if (stepsNum < 1) stepsNum = 1;
            var steps:int = int(stepsNum);
            var h:Number = dt / steps;
            var fastest:Number = 0;
            var s:int;
            for (s = 0; s < steps; s++) fastest = substep(h, nav, near, s / steps, (s + 1) / steps);
            speed = fastest;
            still = fastest < SLEEP_SPEED ? still + dt : 0;
            // settled: pelvis and head about where they were a moment ago (a limb may still be twitching)
            settleTime += dt;
            if (settleTime >= SETTLE_TIME)
            {
                var c:Vector.<Number> = settle;
                var H:int = HEAD * 3;
                var px:Number = pelvisX();
                var py:Number = pelvisY();
                var pz:Number = pelvisZ();
                var moved:Number = Math.max(hypot3(px - c[0], py - c[1], pz - c[2]),
                    hypot3(x[H] - c[3], x[H + 1] - c[4], x[H + 2] - c[5]));
                c[0] = px; c[1] = py; c[2] = pz; c[3] = x[H]; c[4] = x[H + 1]; c[5] = x[H + 2];
                if (moved < SETTLE_DISTANCE && time > SETTLE_TIME * 2) still = SLEEP_TIME + 1;
                settleTime = 0;
            }
            if (still > SLEEP_TIME)
            {
                asleep = true;
                var z:int;
                for (z = 0; z < 51; z++) v[z] = 0;   // the reference's v.fill(0)
            }
        }

        // Is any of its points inside mover m, or under one of its wheels (as it is at the end of this frame)?
        // ragdoll.js:376-386.
        public function touches(m:PedMover):Boolean
        {
            var dx:Number = pelvisX() - m.x;
            var dz:Number = pelvisZ() - m.z;
            var reach:Number = m.shape.reach + 1.2;
            if (dx * dx + dz * dz > reach * reach) return false;
            var i:int;
            for (i = 0; i < COUNT; i++)
            {
                var o:int = i * 3;
                var rad:Number = r[i];
                PedMover.local(m, 1, x[o], x[o + 1], x[o + 2], _local);
                if (m.shape.inside(_local[0], _local[1], _local[2], rad)) return true;
                if (_local[1] < 0.35 && m.shape.underWheel(_local[0], _local[2], rad)
                    && m.vx * m.vx + m.vz * m.vz > 0.25) return true;
            }
            return false;
        }

        // Is a vehicle over it (its pelvis under one's body)? It doesn't get up there -- ragdoll.js:389-397.
        public function covered(movers:Array):Boolean
        {
            var m:int;
            for (m = 0; m < movers.length; m++)
            {
                var mv:PedMover = movers[m] as PedMover;
                PedMover.local(mv, 1, pelvisX(), pelvisY(), pelvisZ(), _local);
                var shape:VehShape = mv.shape;
                if (Math.abs(_local[0]) < shape.halfAt(_local[2]) + 0.3
                    && _local[2] < shape.frontAt(_local[0]) + 0.3
                    && _local[2] > shape.rearAt(_local[0]) - 0.3) return true;
            }
            return false;
        }

        // One PBD substep of h seconds, a0..a1 the fraction of this frame it spans (for the movers' motion);
        // returns the speed of the fastest point -- ragdoll.js:400-474.
        private function substep(h:Number, nav:PedNav, movers:Array, a0:Number, a1:Number):Number
        {
            var i:int;
            var o:int;
            for (i = 0; i < COUNT; i++)
            {
                o = i * 3;
                v[o] *= 0.999; v[o + 2] *= 0.999;
                v[o + 1] -= gravity * h;
                p[o] = x[o]; p[o + 1] = x[o + 1]; p[o + 2] = x[o + 2];
                ground[i] = nav.groundAt(p[o], p[o + 2]);
                x[o] += v[o] * h; x[o + 1] += v[o + 1] * h; x[o + 2] += v[o + 2] * h;
                touched[i] = contact[i];
                contact[i] = 0;
            }
            muscles(h);
            var it:int;
            for (it = 0; it < ITERATIONS; it++)
            {
                solveSegments();
                solveLimits();
                collide(nav, movers, a0, a1, it == ITERATIONS - 1);
            }
            // velocities from the motion, then friction and bounce at the contacts
            var fastest:Number = 0;
            for (i = 0; i < COUNT; i++)
            {
                o = i * 3;
                var ox:Number = v[o], oy:Number = v[o + 1], oz:Number = v[o + 2];
                v[o] = (x[o] - p[o]) / h; v[o + 1] = (x[o + 1] - p[o + 1]) / h; v[o + 2] = (x[o + 2] - p[o + 2]) / h;
                if (contact[i] != 0)
                {
                    var nx:Number = cn[o], ny:Number = cn[o + 1], nz:Number = cn[o + 2];
                    var sx:Number = cv[o], sy:Number = cv[o + 1], sz:Number = cv[o + 2];
                    // relative velocity before (approaching: < 0) and after the push out
                    var before:Number = (ox - sx) * nx + (oy - sy) * ny + (oz - sz) * nz;
                    var rx:Number = v[o] - sx, ry:Number = v[o + 1] - sy, rz:Number = v[o + 2] - sz;
                    // leaving the surface no faster than it came (a push out of it is not a kick), bouncing a little
                    // off what it hit hard (not off the ground it lies on)
                    var vn:Number = rx * nx + ry * ny + rz * nz;
                    var tn:Number = Math.min(vn, before < -1.5 ? -before * RESTITUTION : Math.max(0, before));
                    var tx:Number = rx - nx * vn, ty:Number = ry - ny * vn, tz:Number = rz - nz * vn;
                    // Coulomb friction against the surface, bounded by the change in normal velocity it took
                    var tl:Number = Math.sqrt(tx * tx + ty * ty + tz * tz);
                    var mu:Number = contact[i] == 2 ? VEHICLE_FRICTION : GROUND_FRICTION;
                    var keep:Number = tl > 1e-6 ? Math.max(0, 1 - (mu * Math.max(0, tn - before)) / tl) : 0;
                    v[o] = sx + nx * tn + tx * keep;
                    v[o + 1] = sy + ny * tn + ty * keep;
                    v[o + 2] = sz + nz * tn + tz * keep;
                    var cmv:PedMover = cm[i] as PedMover;
                    if (cmv != null)
                    {
                        // the vehicle takes the opposite of the momentum it gave the point
                        var mi:Number = 1 / w[i];
                        cmv.jx -= mi * (v[o] - ox);
                        cmv.jy -= mi * (v[o + 1] - oy);
                        cmv.jz -= mi * (v[o + 2] - oz);
                    }
                }
            }
            // joint friction: each point's motion against the body's own fades (faster lying on the ground)
            var mvx:Number = 0, mvy:Number = 0, mvz:Number = 0, massSum:Number = 0;
            var grounded:int = 0;
            for (i = 0; i < COUNT; i++)
            {
                o = i * 3;
                var mi2:Number = 1 / w[i];
                mvx += v[o] * mi2; mvy += v[o + 1] * mi2; mvz += v[o + 2] * mi2; massSum += mi2;
                if (contact[i] == 1) grounded++;
            }
            mvx /= massSum; mvy /= massSum; mvz /= massSum;
            var keepAll:Number = Math.max(0, 1 - (grounded >= 8 ? GROUND_DAMPING : JOINT_DAMPING) * h);
            for (i = 0; i < COUNT; i++)
            {
                o = i * 3;
                var k:Number = keepAll;
                // no limb flails faster than MAX_FLAIL against the body (unless a vehicle is carrying it)
                if (contact[i] != 2)
                {
                    var rel:Number = hypot3(v[o] - mvx, v[o + 1] - mvy, v[o + 2] - mvz) * keepAll;
                    if (rel > MAX_FLAIL) k *= MAX_FLAIL / rel;
                }
                v[o] = mvx + (v[o] - mvx) * k;
                v[o + 1] = mvy + (v[o + 1] - mvy) * k;
                v[o + 2] = mvz + (v[o + 2] - mvz) * k;
                var sp:Number = v[o] * v[o] + v[o + 1] * v[o + 1] + v[o + 2] * v[o + 2];
                if (sp > fastest) fastest = sp;
            }
            return Math.sqrt(fastest);
        }

        // The muscles (see TONE), once a substep: each joint's limb turned in turn, from the spine out, by muscle()'s
        // change to its angles (which moved since the last substep by the change in angles) -- ragdoll.js:476-480.
        private function muscles(h:Number):void
        {
            joints(x, angles, anglesValid ? h : 0);
            anglesValid = true;
        }

        // Every joint's angles in positions pos, into ang (replacing last substep's), and with h each joint's limb
        // turned by the muscles: the spine & neck, then each shoulder & elbow, then each hip, knee & ankle (not a foot
        // on the ground) -- ragdoll.js:483-516.
        private function joints(pos:Vector.<Number>, ang:Vector.<Number>, h:Number):void
        {
            var S:int = SPINE * 3, N:int = NECK * 3, SL:int = SHOULDER_L * 3, SR:int = SHOULDER_R * 3;
            var j:int = 0;
            pelvisFrame(_pelvis, pos);
            flipY(_g, _pelvis);
            joint(pos, _g, 1, SPINE, NECK, UPPER, j, ang, h, JOINT_SPINE);
            j++;
            // chest frame (the pelvis' axes), flipped for the neck's
            frameYX(_chest, pos[N] - pos[S], pos[N + 1] - pos[S + 1], pos[N + 2] - pos[S + 2],
                pos[SL] - pos[SR], pos[SL + 1] - pos[SR + 1], pos[SL + 2] - pos[SR + 2]);
            flipY(_g, _chest);
            joint(pos, _g, 1, NECK, HEAD, HEAD_ONLY, j, ang, h, JOINT_NECK);
            j++;
            var side:int;
            var sign:Number;
            var shoulder:int, elbow:int, wrist:int;
            var os:int, oe:int;
            var hip:int, knee:int, ankle:int, toe:int;
            var oh:int, ok:int, oa:int;
            var footDown:Boolean;
            for (side = 0; side < 2; side++)
            {
                sign = side != 0 ? -1 : 1;
                shoulder = side != 0 ? SHOULDER_R : SHOULDER_L;
                elbow = side != 0 ? ELBOW_R : ELBOW_L;
                wrist = side != 0 ? WRIST_R : WRIST_L;
                joint(pos, _chest, sign, shoulder, elbow, ARM[side] as Array, j, ang, h, JOINT_SHOULDER);
                j++;
                // the elbow's frame: y up the upper arm, x the chest's
                os = shoulder * 3; oe = elbow * 3;
                frameYX(_limb, pos[os] - pos[oe], pos[os + 1] - pos[oe + 1], pos[os + 2] - pos[oe + 2],
                    _chest[0], _chest[1], _chest[2]);
                joint(pos, _limb, sign, elbow, wrist, FOREARM[side] as Array, j, ang, h, JOINT_ELBOW);
                j++;
            }
            pelvisFrame(_pelvis, pos);
            for (side = 0; side < 2; side++)
            {
                sign = side != 0 ? -1 : 1;
                hip = side != 0 ? HIP_R : HIP_L;
                knee = side != 0 ? KNEE_R : KNEE_L;
                ankle = side != 0 ? ANKLE_R : ANKLE_L;
                toe = side != 0 ? TOE_R : TOE_L;
                joint(pos, _pelvis, sign, hip, knee, LEG[side] as Array, j, ang, h, JOINT_HIP);
                j++;
                // the knee's frame: y up the thigh, x the pelvis'; the ankle's: y up the shin, x the knee's
                oh = hip * 3; ok = knee * 3; oa = ankle * 3;
                frameYX(_limb, pos[oh] - pos[ok], pos[oh + 1] - pos[ok + 1], pos[oh + 2] - pos[ok + 2],
                    _pelvis[0], _pelvis[1], _pelvis[2]);
                joint(pos, _limb, sign, knee, ankle, SHIN[side] as Array, j, ang, h, JOINT_KNEE);
                j++;
                frameYX(_limb, pos[ok] - pos[oa], pos[ok + 1] - pos[oa + 1], pos[ok + 2] - pos[oa + 2],
                    _limb[0], _limb[1], _limb[2]);
                footDown = touched[toe] == 1 || touched[ankle] == 1;
                joint(pos, _limb, sign, ankle, toe, TOE[side] as Array, j, ang, footDown ? 0 : h, JOINT_ANKLE);
                j++;
            }
        }

        // Joint j of joints(): limb a -> b's angles in frame f (`side`, as clampLimb's) into ang (whose last ones give
        // their rate), and with h the limb (points `group`) turned about a by the muscles' change to them, for the
        // joint's `spec` (see JOINT_*) -- ragdoll.js:518-533.
        private function joint(pos:Vector.<Number>, f:Vector.<Number>, side:Number, a:int, b:int, group:Array,
                               j:int, ang:Vector.<Number>, h:Number, spec:Array):void
        {
            var oa:int = a * 3;
            var ob:int = b * 3;
            var dx:Number = pos[ob] - pos[oa];
            var dy:Number = pos[ob + 1] - pos[oa + 1];
            var dz:Number = pos[ob + 2] - pos[oa + 2];
            var l:Number = Math.sqrt(dx * dx + dy * dy + dz * dz);
            if (!(l > 0)) l = 1;
            dx /= l; dy /= l; dz /= l;
            limbAngles(f, dx, dy, dz, side, _ang);
            var flex:Number = _ang[0];
            var abd:Number = _ang[1];
            var lastFlex:Number = ang[j * 2];
            var lastAbd:Number = ang[j * 2 + 1];
            ang[j * 2] = flex; ang[j * 2 + 1] = abd;
            if (h == 0) return;
            var flexLimits:Array = spec[2] as Array;
            var abdLimits:Array = spec[3] as Array;
            var toFlex:Number = flex + muscle(flex, wrapAngle(flex - lastFlex), Number(spec[0]),
                Number(flexLimits[0]), Number(flexLimits[1]), h);
            var toAbd:Number = abd + muscle(abd, abd - lastAbd, Number(spec[1]),
                Number(abdLimits[0]), Number(abdLimits[1]), h);
            limbDirection(f, side, toFlex, toAbd, _n);
            rotateGroup(pos, w, group, a, dx, dy, dz, _n[0], _n[1], _n[2], 1);
        }

        private function solveSegments():void
        {
            var k:int;
            var pair:Array;
            for (k = 0; k < RIGID.length; k++)
            {
                pair = RIGID[k] as Array;
                fit(int(pair[0]), int(pair[1]), rest[k], rest[k], x, w);
            }
            for (k = 0; k < RANGE.length; k++)
            {
                pair = RANGE[k] as Array;
                fit(int(pair[0]), int(pair[1]), lo[k], hi[k], x, w);
            }
        }

        // Hold the distance between points a and b of pos within [loD, hiD], mass-weighted -- ragdoll.js:541-553.
        private function fit(a:int, b:int, loD:Number, hiD:Number,
                             pos:Vector.<Number>, inv:Vector.<Number>):void
        {
            var oa:int = a * 3;
            var ob:int = b * 3;
            var dx:Number = pos[ob] - pos[oa];
            var dy:Number = pos[ob + 1] - pos[oa + 1];
            var dz:Number = pos[ob + 2] - pos[oa + 2];
            var d:Number = Math.sqrt(dx * dx + dy * dy + dz * dz);
            if (d < 1e-9) return;
            var target:Number = d < loD ? loD : (d > hiD ? hiD : d);
            if (target == d) return;
            var s:Number = (d - target) / (d * (inv[a] + inv[b]));
            pos[oa] += dx * s * inv[a]; pos[oa + 1] += dy * s * inv[a]; pos[oa + 2] += dz * s * inv[a];
            pos[ob] -= dx * s * inv[b]; pos[ob + 1] -= dy * s * inv[b]; pos[ob + 2] -= dz * s * inv[b];
        }

        // Joint limits as rotations of the limb beyond them: the spine's bend, the hips' cones, the knees' hinges, the
        // neck's tilt and the ankles' range -- ragdoll.js:555-652.
        private function solveLimits():void
        {
            var HL:int = HIP_L * 3, HR:int = HIP_R * 3, S:int = SPINE * 3, N:int = NECK * 3;
            var mx:Number = (x[HL] + x[HR]) * 0.5;
            var my:Number = (x[HL + 1] + x[HR + 1]) * 0.5;
            var mz:Number = (x[HL + 2] + x[HR + 2]) * 0.5;
            // pelvis frame: x to the left, y up the spine, z forward
            frameYX(_f, x[S] - mx, x[S + 1] - my, x[S + 2] - mz,
                x[HL] - x[HR], x[HL + 1] - x[HR + 1], x[HL + 2] - x[HR + 2]);
            // spine: bend forward to ~65 degrees, back ~20, sideways ~25 (the chest turns about the spine point)
            var dx:Number = x[N] - x[S];
            var dy:Number = x[N + 1] - x[S + 1];
            var dz:Number = x[N + 2] - x[S + 2];
            var l:Number = Math.sqrt(dx * dx + dy * dy + dz * dz);
            if (!(l > 0)) l = 1;
            // as a cone around the pelvis' +y: reuse clampLimb on the flipped frame
            flipY(_g, _f);
            if (clampLimb(_g, dx / l, dy / l, dz / l, 1, -0.35, 1.15, -0.45, 0.45, _n))
            {
                var ax:Number = dx / l, ay:Number = dy / l, az:Number = dz / l;
                rotateGroup(x, w, UPPER, SPINE, ax, ay, az, _n[0], _n[1], _n[2], LIMIT_STIFFNESS);
            }
            // hips and knees
            var side:int;
            var sign:Number;
            var hip:int, knee:int, ankle:int, toe:int;
            var oh:int, ok:int, oa:int, ot:int;
            var sx:Number, sy:Number, sz:Number;
            var fx:Number, fy:Number, fz:Number;
            for (side = 0; side < 2; side++)
            {
                sign = side == 0 ? 1 : -1;
                hip = side == 0 ? HIP_L : HIP_R;
                knee = side == 0 ? KNEE_L : KNEE_R;
                ankle = side == 0 ? ANKLE_L : ANKLE_R;
                toe = side == 0 ? TOE_L : TOE_R;
                oh = hip * 3; ok = knee * 3; oa = ankle * 3; ot = toe * 3;
                dx = x[ok] - x[oh]; dy = x[ok + 1] - x[oh + 1]; dz = x[ok + 2] - x[oh + 2];
                l = Math.sqrt(dx * dx + dy * dy + dz * dz);
                if (!(l > 0)) l = 1;
                dx /= l; dy /= l; dz /= l;
                // the thigh: forward to ~115 degrees, back ~20, out ~50, in ~15
                if (clampLimb(_f, dx, dy, dz, sign, -0.35, 2.0, -0.25, 0.85, _n))
                {
                    rotateGroup(x, w, LEG[side] as Array, hip, dx, dy, dz, _n[0], _n[1], _n[2], LIMIT_STIFFNESS);
                    dx = x[ok] - x[oh]; dy = x[ok + 1] - x[oh + 1]; dz = x[ok + 2] - x[oh + 2];
                    l = Math.sqrt(dx * dx + dy * dy + dz * dz);
                    if (!(l > 0)) l = 1;
                    dx /= l; dy /= l; dz /= l;
                }
                // the knee bends backwards only, about the thigh's own crosswise axis (the pelvis' x, square to the thigh)
                frameYX(_g, -dx, -dy, -dz, _f[0], _f[1], _f[2]);
                sx = x[oa] - x[ok]; sy = x[oa + 1] - x[ok + 1]; sz = x[oa + 2] - x[ok + 2];
                l = Math.sqrt(sx * sx + sy * sy + sz * sz);
                if (!(l > 0)) l = 1;
                sx /= l; sy /= l; sz /= l;
                var across:Number = sx * _g[0] + sy * _g[1] + sz * _g[2];
                var along:Number = sx * _g[3] + sy * _g[4] + sz * _g[5];
                var front:Number = sx * _g[6] + sy * _g[7] + sz * _g[8];
                // (and only so far sideways: the thigh's own twist isn't known)
                if (Math.abs(across) > 0.35 || front > 0)
                {
                    var nf:Number = Math.min(front, 0);
                    var na:Number = Math.max(-0.35, Math.min(0.35, across));
                    var nx:Number = _g[0] * na + _g[3] * along + _g[6] * nf;
                    var ny:Number = _g[1] * na + _g[4] * along + _g[7] * nf;
                    var nz:Number = _g[2] * na + _g[5] * along + _g[8] * nf;
                    var nl:Number = Math.sqrt(nx * nx + ny * ny + nz * nz);
                    if (nl > 1e-6)
                    {
                        nx /= nl; ny /= nl; nz /= nl;
                        rotateGroup(x, w, SHIN[side] as Array, knee, sx, sy, sz, nx, ny, nz, LIMIT_STIFFNESS);
                        sx = x[oa] - x[ok]; sy = x[oa + 1] - x[ok + 1]; sz = x[oa + 2] - x[ok + 2];
                        l = Math.sqrt(sx * sx + sy * sy + sz * sz);
                        if (!(l > 0)) l = 1;
                        sx /= l; sy /= l; sz /= l;
                    }
                }
                // the foot: from ~20 degrees up to ~75 down of its standing angle, in line with the shin's hinge
                frameYX(_g, -sx, -sy, -sz, _g[0], _g[1], _g[2]);
                fx = x[ot] - x[oa]; fy = x[ot + 1] - x[oa + 1]; fz = x[ot + 2] - x[oa + 2];
                l = Math.sqrt(fx * fx + fy * fy + fz * fz);
                if (!(l > 0)) l = 1;
                fx /= l; fy /= l; fz /= l;
                // as a limb hanging off the shin's back (-y is the foot's standing direction rotated up 66 degrees)
                var fa:Number = fx * _g[0] + fy * _g[1] + fz * _g[2];
                var fu:Number = fx * _g[3] + fy * _g[4] + fz * _g[5];
                var ff:Number = fx * _g[6] + fy * _g[7] + fz * _g[8];
                var pitch:Number = Math.atan2(-fu, ff); // 0.42 standing (toes a little down of square to the shin)
                var cp:Number = Math.max(0.1, Math.min(1.75, pitch));
                var ca:Number = Math.max(-0.3, Math.min(0.3, fa));
                // (not with the foot on the ground, which sets its angle then)
                var footDown:Boolean = contact[toe] == 1 || contact[ankle] == 1
                    || touched[toe] == 1 || touched[ankle] == 1;
                if ((cp != pitch || ca != fa) && !footDown)
                {
                    var cc:Number = Math.sqrt(1 - ca * ca);
                    var tx:Number = _g[0] * ca + (-_g[3] * Math.sin(cp) + _g[6] * Math.cos(cp)) * cc;
                    var ty:Number = _g[1] * ca + (-_g[4] * Math.sin(cp) + _g[7] * Math.cos(cp)) * cc;
                    var tz:Number = _g[2] * ca + (-_g[5] * Math.sin(cp) + _g[8] * Math.cos(cp)) * cc;
                    rotateGroup(x, w, TOE[side] as Array, ankle, fx, fy, fz, tx, ty, tz, LIMIT_STIFFNESS);
                }
            }
            // arms stay out of the torso (a capsule from the hips to the neck)
            var tr:Number = 0.13 / 0.12 * r[SPINE];
            var ai:int, i:int, o:int;
            for (ai = 0; ai < TORSO_ARMS.length; ai++)
            {
                i = int(TORSO_ARMS[ai]);
                o = i * 3;
                var cax:Number = x[N] - mx, cay:Number = x[N + 1] - my, caz:Number = x[N + 2] - mz;
                var t:Number = ((x[o] - mx) * cax + (x[o + 1] - my) * cay + (x[o + 2] - mz) * caz)
                    / (cax * cax + cay * cay + caz * caz);
                t = Math.max(0, Math.min(1, t));
                var qx:Number = x[o] - mx - cax * t;
                var qy:Number = x[o + 1] - my - cay * t;
                var qz:Number = x[o + 2] - mz - caz * t;
                var dq:Number = Math.sqrt(qx * qx + qy * qy + qz * qz);
                var rr:Number = tr + r[i];
                if (dq < rr && dq > 1e-6)
                {
                    var sq:Number = (rr - dq) / dq;
                    x[o] += qx * sq; x[o + 1] += qy * sq; x[o + 2] += qz * sq;
                }
            }
        }

        // Vehicles and the ground, once an iteration; the walls pass is gone (see the header) -- ragdoll.js:654-725.
        private function collide(nav:PedNav, movers:Array, a0:Number, a1:Number, last:Boolean):void
        {
            var i:int;
            var o:int;
            var rad:Number;
            var m:int;
            for (i = 0; i < COUNT; i++)
            {
                o = i * 3;
                rad = r[i];
                // vehicles: out through the face it came in by (as each was at the start and end of this substep)
                for (m = 0; m < movers.length; m++)
                {
                    var mv:PedMover = movers[m] as PedMover;
                    var dx:Number = x[o] - mv.x;
                    var dz:Number = x[o + 2] - mv.z;
                    if (dx * dx + dz * dz > mv.shape.reach * mv.shape.reach + 4) continue;
                    PedMover.wheelHit = false;   // the reference's _wheel.hit
                    if (!PedMover.pushOut(mv, a0, a1, p[o], p[o + 1], p[o + 2], x, o, rad, _n, 0))
                    {
                        // rolled over by a tyre: dragged along a little (and the vehicle bumps over it)
                        if (PedMover.wheelHit && last && contact[i] != 2)
                        {
                            mv.wheelHits++;
                            contact[i] = 2;
                            cn[o] = 0; cn[o + 1] = 1; cn[o + 2] = 0;
                            PedMover.velocity(mv, x[o], x[o + 2], cv, o);
                            cv[o] *= 0.3; cv[o + 2] *= 0.3;
                            cm[i] = mv;
                        }
                    }
                    else
                    {
                        contact[i] = 2;
                        cn[o] = _n[0]; cn[o + 1] = _n[1]; cn[o + 2] = _n[2];
                        PedMover.velocity(mv, x[o], x[o + 2], cv, o);
                        cm[i] = mv;
                        if (last)
                        {
                            // how hard it was hit: the vehicle's speed where it struck (against the body's own)
                            var rel:Number = hypot3(cv[o] - v[o], 0, cv[o + 2] - v[o + 2]);
                            var vspeed:Number = hypot3(cv[o], 0, cv[o + 2]);
                            if (rel > impact && vspeed > 1) impact = Math.min(rel, vspeed);
                        }
                    }
                }
                // the ground; a curb it meets below its top stops it like a wall
                var g:Number = nav.groundAt(x[o], x[o + 2]);
                var g0:Number = ground[i];   // where it was at the start of the substep
                if (g > g0 + 0.05 && p[o + 1] - rad < g - 0.02)
                {
                    var ddx:Number = x[o] - p[o];
                    var ddz:Number = x[o + 2] - p[o + 2];
                    var dl:Number = Math.sqrt(ddx * ddx + ddz * ddz);
                    x[o] = p[o]; x[o + 2] = p[o + 2];
                    g = g0;
                    if (dl > 1e-6 && contact[i] != 2)
                    {
                        contact[i] = 3;
                        cn[o] = -ddx / dl; cn[o + 1] = 0; cn[o + 2] = -ddz / dl;
                        cv[o] = 0; cv[o + 1] = 0; cv[o + 2] = 0;
                        cm[i] = null;
                    }
                }
                if (x[o + 1] - rad < g)
                {
                    x[o + 1] = g + rad;
                    if (contact[i] != 2)
                    {
                        contact[i] = 1;
                        cn[o] = 0; cn[o + 1] = 1; cn[o + 2] = 0;
                        cv[o] = 0; cv[o + 1] = 0; cv[o + 2] = 0;
                        cm[i] = null;
                    }
                }
            }
        }
    }
}
