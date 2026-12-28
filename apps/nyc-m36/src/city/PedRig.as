// PedRig -- the reference human gait rig, ported to pure AS3 math.
//
// Source: temp/refnew/slop/js/pedestrians.js (the "slop" reference renderer)
//    43-  141  BONE table, THIGH/SHIN/ANKLE_H/HIP_X/UPPER_ARM/FOREARM/
//               ARM_BIND_ABDUCTION/PELVIS_Y/HIP_Y/SIDES, shoulderJoint,
//               bindJoints, ragdollBindPoints, RAGDOLL_BIND
//   757-  848  colour palettes, packColor/unpackColor's packing, TOP,
//               SLEEVE_END, personAppearance (outfit code/flags)
//  1386- 2743  GAIT, IDLE, HEEL, TOE_JOINT, ease cache / syncEase, smin,
//               reachTop, makeFoot, ankleAt, PersonRig (reset, update,
//               updateAirborne, updateLean, updateGait, stanceFoot, swingFoot,
//               IK, solve, blendPose, ragdollPoints/Bind, fromRagdoll, rise),
//               ragdollFrames, PRONE_RISE / SUPINE_RISE / RISE_BLEND
//
// Deliberately NOT ported (other files' job, or not in the app):
//   - 142-751 and 850-1385: the lofted body geometry and the TSL GPU-skinning
//     material (nyc-m36 draws bone poses with its own meshes).
//   - ride(): bicycle posing, which the reference calls from the cyclist paths.
//
// Deliberate deviations from the reference, all shape-only:
//   - THREE.Vector3 / Quaternion / Matrix4 are replaced by the static scratch
//     buffers below plus explicit math (qmul4 / qslerp / basisQ ...). The
//     reference's own scratch-variable aliasing is preserved one for one.
//   - The two feet live in ONE flat Vector.<Number> (FOOT_STRIDE fields each)
//     instead of per-foot objects: per-frame field access on a dynamic object
//     boxes through the runtime, and this rig runs for every pedestrian.
//     Field offsets are the F_* constants; side is index-derived (0 left).
//   - `pose` is a Vector.<Number> (136, matching the reference's 34 vec4 slots)
//     instead of a Float32Array, and the appearance block is written
//     element-wise instead of through TypedArray.set.
//   - `legLength` is a method, not a getter; `female` is a Boolean field (the
//     reference stores 0/1 in a number field).
//   - prand() (random.js:24) is inlined here, and the 17 ragdoll point indices
//     were taken from ragdoll.js:8 (RAGDOLL_POINTS) -- the only two things
//     this file needs from the reference's neighbouring modules.
//   - PRONE_RISE / SUPINE_RISE are Objects carrying {poses, keys, kneePole,
//     duration, forward}; `poses` and `keys` are the same array (so either name
//     works), and the last row's [0] / [13] are exposed again as the statics
//     PRONE_RISE_DURATION / PRONE_RISE_FORWARD / SUPINE_RISE_*.
package city
{
    public class PedRig
    {
        // ------------------------------------------------------------- skeleton
        // (pedestrians.js 43-63: 15 bones, 34 vec4 slots per pose)

        public static const BONE_COUNT:int = 15;
        public static const BONE_PELVIS:int = 0;
        public static const BONE_CHEST:int = 1;
        public static const BONE_HEAD:int = 2;
        public static const BONE_UPPER_ARM_L:int = 3;
        public static const BONE_FOREARM_L:int = 4;
        public static const BONE_UPPER_ARM_R:int = 5;
        public static const BONE_FOREARM_R:int = 6;
        public static const BONE_THIGH_L:int = 7;
        public static const BONE_SHIN_L:int = 8;
        public static const BONE_FOOT_L:int = 9;
        public static const BONE_TOE_L:int = 10;
        public static const BONE_THIGH_R:int = 11;
        public static const BONE_SHIN_R:int = 12;
        public static const BONE_FOOT_R:int = 13;
        public static const BONE_TOE_R:int = 14;

        // vec4s per person: 2 per bone, then the appearance (3) and
        // (seed, female, girth, hair). Literals, not BONE_COUNT * 2 / + 4: a
        // static const initializer here must not lean on another static const.
        public static const APPEARANCE:int = 30;
        public static const STRIDE:int = 34;

        // Bind pose, metres: a 1.75 m person standing at the origin facing +Z,
        // +X on their left; legs straight down, arms 8 degrees out
        public static const THIGH:Number = 0.42;
        public static const SHIN:Number = 0.42;
        public static const ANKLE_H:Number = 0.08;
        public static const HIP_X:Number = 0.09;
        public static const UPPER_ARM:Number = 0.3;
        public static const FOREARM:Number = 0.255;
        public static const ARM_BIND_ABDUCTION:Number = 0.14;
        public static const PELVIS_Y:Number = 0.96;
        public static const HIP_Y:Number = 0.92;   // ANKLE_H + SHIN + THIGH

        // Heel contact and the toe joint (ball of the foot), from the ankle
        private static const HEEL_Y:Number = -ANKLE_H;
        private static const HEEL_Z:Number = -0.07;
        private static const TOE_JOINT_Y:Number = 0.02 - ANKLE_H;
        private static const TOE_JOINT_Z:Number = 0.135;

        // ------------------------------------------------------------ gait tune
        // (pedestrians.js 1386-1414, values verbatim)

        // share of the gait cycle each foot spends on the ground (a walk
        // always has a foot down) ...
        public static const GAIT_DUTY_WALK:Number = 0.6;
        // ... and jogging/running (both feet off the ground in flight)
        public static const GAIT_DUTY_RUN:Number = 0.35;
        // gait cycles per second stepping on the spot or settling to rest
        public static const GAIT_MIN_CADENCE:Number = 1.05;
        public static const GAIT_START_CADENCE:Number = 0.74;
        // rad/s standing, turning on the spot ...
        public static const GAIT_TURN_RATE:Number = 3.4;
        // ... and walking (the body faces where it goes within a step)
        public static const GAIT_WALK_TURN_RATE:Number = 7;
        // each foot's distance from the line of travel
        public static const GAIT_SPREAD:Number = 0.074;
        public static const GAIT_TOE_OUT:Number = 0.08;
        // foot pitch at heel strike (toes up) and toe-off (heel up)
        public static const GAIT_HEEL_STRIKE:Number = -0.28;
        public static const GAIT_TOE_OFF_WALK:Number = 0.72;
        public static const GAIT_TOE_OFF_RUN:Number = 0.98;
        // share of the stance spent rolling onto the sole, and when the heel
        // comes up
        public static const GAIT_HEEL_ROLL:Number = 0.14;
        public static const GAIT_HEEL_OFF_WALK:Number = 0.44;
        public static const GAIT_HEEL_OFF_RUN:Number = 0.34;
        // feet land this share of the stance's travel ahead of the hips
        public static const GAIT_LAND_LEAD_WALK:Number = 0.36;
        public static const GAIT_LAND_LEAD_RUN:Number = 0.35;
        // walking pelvis dip after each heel strike at a 0.72 m step (m, for a
        // 1.75 m person)
        public static const GAIT_BOB:Number = 0.025;
        // planted feet never pull the pelvis lower than this below standing
        // height (the foot slips instead)
        public static const GAIT_MAX_DROP:Number = 0.12;
        // s the arm swing trails the legs
        public static const GAIT_ARM_LAG:Number = 0.06;
        // turning: quicker, shorter steps the sharper the turn; hurried steps
        // when a planted foot is left out of reach; feet stay on their own side
        // of each other; a lean into the turn
        public static const GAIT_TURN_QUICKEN:Number = 0.4;
        public static const GAIT_TURN_SHORTEN:Number = 0.45;
        // closest the ankles pass side by side (m)
        public static const GAIT_FOOT_GAP:Number = 0.1;
        public static const GAIT_MAX_BANK:Number = 0.1;

        // Standing: weight rests on one leg for a while (hips shifted over it
        // and tilted up on its side, the other knee loose), then moves to the
        // other or settles on both
        private static const IDLE_SHIFT:Number = 0.045;
        private static const IDLE_ROLL:Number = 0.055;
        private static const IDLE_DROP:Number = 0.008;
        private static const IDLE_MIN_HOLD:Number = 3.5;
        private static const IDLE_MAX_HOLD:Number = 11;

        // ------------------------------------------------------- outfit tables
        // (pedestrians.js 757-848)

        private static const COAT_COLORS:Array = [0x2b3a52, 0x33332f, 0x8a6a44, 0x5a2f2f, 0x4f5238, 0x6a6a66, 0x222024, 0x7d3f22];
        private static const COAT_COLORS_F:Array = [0x7a2630, 0xb89a72, 0x2e3e5c, 0x1f1d22, 0xc9c1b2, 0x5b6b4a, 0x8c5a7a, 0x3c3c40];
        private static const TEE_COLORS:Array = [0xe6e4de, 0x1d1d1f, 0x8b8e94, 0x2b3651, 0x5c6849, 0x9a3434, 0x9db4cf, 0xd3c3a2];
        private static const KNIT_COLORS:Array = [0x5f666f, 0x252a3b, 0x6a2c33, 0xd3cbba, 0x31463a, 0x1e1e21, 0x8f7253, 0x4b5a77];
        private static const SHIRT_COLORS:Array = [0xe8e6e0, 0xb8c4d8, 0xcfc8b8, 0x9aa7b8];
        private static const ACCENT_COLORS:Array = [0xeae8e2, 0x1b1b1d, 0xb03a32, 0x2f4b7c, 0xd6b045, 0x6f8f5a];
        private static const TIE_COLORS:Array = [0x1e2b4c, 0x6b1f2a, 0x2b2b30, 0x3f5c7d, 0x5a4a2a];
        private static const LEG_COLORS:Array = [0x22242c, 0x35485b, 0x51473d, 0x7c7160, 0x252526];
        private static const LEG_COLORS_F:Array = [0x1c1c22, 0x2f4a6e, 0x46413b, 0xcfc8bb, 0x5a2a2e];
        private static const DENIM_COLORS:Array = [0x232b3b, 0x34435c, 0x5f7088, 0x28292c, 0x2b374d];
        private static const SHORTS_COLORS:Array = [0xb3a282, 0x3d4b62, 0x2a2a2d, 0x6b7158, 0x8d8f93];
        private static const SKIN_COLORS:Array = [0xe0b090, 0xc68863, 0xa96f4c, 0x8a5535, 0x6b3d24, 0xd9a077, 0x4c2c1c];
        private static const HAIR_COLORS:Array = [0x1a1512, 0x3a2a1a, 0x584022, 0x6e6862, 0x2a2624, 0x8f6d43, 0x5e3020];
        private static const LEATHER_COLORS:Array = [0x201e1c, 0x2e231a, 0x3b2b1f, 0x4a3524];
        private static const SOCK_COLORS:Array = [0xe4e2dc, 0x26262a];
        private static const EYE_COLORS:Array = [0x2c1c12, 0x4a5e6c];

        // top: 0 tailored jacket over a shirt, 1 casual zip jacket, 2 T-shirt
        // (bare forearms), 3 sweater
        public static const TOP_TAILORED:int = 0;
        public static const TOP_ZIP:int = 1;
        public static const TOP_TEE:int = 2;
        public static const TOP_KNIT:int = 3;
        // u along the sleeve loft where the cuff (or the bare forearm) starts
        public static const SLEEVE_END_TEE:Number = 0.33;
        public static const SLEEVE_END_LONG:Number = 0.93;

        // ---------------------------------------------------- ragdoll point ids
        // (ragdoll.js 8; the reference imports these as RAGDOLL_POINTS)

        private static const R_HIP_L:int = 0;
        private static const R_HIP_R:int = 1;
        private static const R_SPINE:int = 2;
        private static const R_NECK:int = 3;
        private static const R_HEAD:int = 4;
        private static const R_SHOULDER_L:int = 5;
        private static const R_SHOULDER_R:int = 6;
        private static const R_ELBOW_L:int = 7;
        private static const R_ELBOW_R:int = 8;
        private static const R_WRIST_L:int = 9;
        private static const R_WRIST_R:int = 10;
        private static const R_KNEE_L:int = 11;
        private static const R_KNEE_R:int = 12;
        private static const R_ANKLE_L:int = 13;
        private static const R_ANKLE_R:int = 14;
        private static const R_TOE_L:int = 15;
        private static const R_TOE_R:int = 16;
        private static const RAGDOLL_COUNT:int = 17;

        // ---------------------------------------------------------- foot layout
        // One foot's state, as offsets into `feet` (makeFoot's fields; `side`
        // is derived from the index instead of stored, 0 = left).

        private static const FOOT_STRIDE:int = 32;
        private static const F_SWING:int = 0;       // 0 planted .. 1 in the air
        private static const F_PX:int = 1;          // planted ground point
        private static const F_PY:int = 2;
        private static const F_PZ:int = 3;
        private static const F_YAW:int = 4;         // planted heading
        private static const F_AX:int = 5;          // current ankle
        private static const F_AY:int = 6;
        private static const F_AZ:int = 7;
        private static const F_PITCH:int = 8;       // foot pitch (+ heel up)
        private static const F_TOE:int = 9;         // toe bend (relative)
        private static const F_SWING_YAW:int = 10;  // heading while swinging
        private static const F_CONTACT:int = 11;    // ground contact 0..1
        private static const F_STANCE:int = 12;     // 0 at the ends, 1 mid-stance
        private static const F_W:int = 13;          // swing progress
        private static const F_W0:int = 14;         // lift-off swing offset
        private static const F_LX:int = 15;         // ankle at lift-off
        private static const F_LY:int = 16;
        private static const F_LZ:int = 17;
        private static const F_RX:int = 18;         // body-relative ankle
        private static const F_RY:int = 19;
        private static const F_RZ:int = 20;
        private static const F_LYAW:int = 21;       // lift-off state
        private static const F_LPITCH:int = 22;
        private static const F_LTOE:int = 23;
        private static const F_LGROUND:int = 24;    // ground under the lift-off
        private static const F_TX:int = 25;         // landing target
        private static const F_TY:int = 26;
        private static const F_TZ:int = 27;
        private static const F_TYAW:int = 28;
        private static const F_EX:int = 29;         // ankle at touchdown
        private static const F_EY:int = 30;
        private static const F_EZ:int = 31;

        // ------------------------------------------------------ scratch buffers
        // (the reference's module-level _v/_q/... temporaries; the aliasing
        // between callers is identical, which is what keeps the results equal)

        private static var _v:Vector.<Number> = new Vector.<Number>(3, true);
        private static var _v2:Vector.<Number> = new Vector.<Number>(3, true);
        private static var _dir:Vector.<Number> = new Vector.<Number>(3, true);
        private static var _pelvis:Vector.<Number> = new Vector.<Number>(3, true);
        private static var _chest:Vector.<Number> = new Vector.<Number>(3, true);
        private static var _shoulder:Vector.<Number> = new Vector.<Number>(3, true);
        private static var _hip:Vector.<Number> = new Vector.<Number>(3, true);
        private static var _knee:Vector.<Number> = new Vector.<Number>(3, true);
        private static var _ankle:Vector.<Number> = new Vector.<Number>(3, true);
        private static var _target:Vector.<Number> = new Vector.<Number>(3, true);
        private static var _pole:Vector.<Number> = new Vector.<Number>(3, true);
        private static var _bend:Vector.<Number> = new Vector.<Number>(3, true);
        private static var _front:Vector.<Number> = new Vector.<Number>(3, true);
        private static var _fwd:Vector.<Number> = new Vector.<Number>(3, true);
        private static var _bx:Vector.<Number> = new Vector.<Number>(3, true);
        private static var _by:Vector.<Number> = new Vector.<Number>(3, true);
        private static var _bz:Vector.<Number> = new Vector.<Number>(3, true);
        private static var _ux:Vector.<Number> = new Vector.<Number>(3, true);
        private static var _ra:Vector.<Number> = new Vector.<Number>(3, true);
        private static var _rb:Vector.<Number> = new Vector.<Number>(3, true);
        private static var _rc:Vector.<Number> = new Vector.<Number>(3, true);
        private static var _rd:Vector.<Number> = new Vector.<Number>(3, true);
        private static var _jt:Vector.<Number> = new Vector.<Number>(3, true);

        private static var _q:Vector.<Number> = new Vector.<Number>(4, true);
        private static var _q2:Vector.<Number> = new Vector.<Number>(4, true);
        private static var _qa:Vector.<Number> = new Vector.<Number>(4, true);
        private static var _qPelvis:Vector.<Number> = new Vector.<Number>(4, true);
        private static var _qChest:Vector.<Number> = new Vector.<Number>(4, true);
        private static var _qUpper:Vector.<Number> = new Vector.<Number>(4, true);
        private static var _qRoot:Vector.<Number> = new Vector.<Number>(4, true);

        // A rise keyframe row resolved to numbers (13 or 14 columns)
        private static var _kv:Vector.<Number> = new Vector.<Number>(14, true);

        // Caches, built on first use: the bind joints, the ragdoll bind points
        // and the ragdoll's bind-pose bone frames, per sex (0 male, 1 female)
        private static var _bindM:Vector.<Number> = null;
        private static var _bindF:Vector.<Number> = null;
        private static var _bindPtsM:Vector.<Number> = null;
        private static var _bindPtsF:Vector.<Number> = null;
        private static var _ragFramesM:Object = null;
        private static var _ragFramesF:Object = null;

        // --------------------------------------------------- ease cache (static)
        // syncEase(dt) keeps one dt's worth of first-order lags; the rig calls
        // it once per update, so the exponentials are computed once per frame

        private static var _easeDt:Number = -1;
        private static var _e03:Number = 0;
        private static var _e045:Number = 0;
        private static var _e07:Number = 0;
        private static var _e10:Number = 0;
        private static var _e12:Number = 0;
        private static var _e15:Number = 0;
        private static var _e22:Number = 0;
        private static var _e35:Number = 0;

        // ------------------------------------------------------------ rig state

        public var pose:Vector.<Number>;
        public var seed:Number;
        public var s:Number;
        public var female:Boolean;
        public var girth:Number;
        public var hair:Number;
        public var armSwing:Number;
        public var stride:Number;
        public var placed:Boolean;
        public var x:Number;
        public var z:Number;
        public var yaw:Number;
        public var vx:Number;
        public var vz:Number;
        // velocity as footsteps plan with it: it follows the path round corners
        public var tvx:Number;
        public var tvz:Number;
        public var speed:Number;
        // how much of the walking motion shows (0 standing .. 1 walking)
        public var gait:Number;
        public var run:Number;
        public var sprint:Number;
        // gait cycle: the left heel strikes at 0, the right at 0.5
        public var phase:Number;
        public var pelvisY:Number;
        public var basePelvisY:Number;
        // pelvis height standing straight on the ground under the feet
        public var standY:Number;
        public var pelvisYaw:Number;
        public var pelvisRoll:Number;
        public var pelvisTilt:Number;
        // pelvis shift to the left of the line of travel
        public var sway:Number;
        // how far the left foot is ahead of the right (per metre of height)
        public var spreadF:Number;
        // actual solved knee/ankle split driving contralateral arm & pelvis counter-rotation
        public var thighSplit:Number;
        // smoothed contralateral arm drive
        public var arm:Number;
        // smoothed body turn rate (rad/s)
        public var yawRate:Number;
        // backward motion blend (0 forward .. 1 backward)
        public var back:Number;
        public var time:Number;
        // standing weight: +1 on the left leg .. -1 on the right
        public var lean:Number;
        // lying or getting up, off the gait: the next walking update stands it afresh
        public var posed:Boolean;

        // ... and the jump / turn / weight-shift state the reference keeps too
        public var wasAirborne:Boolean;
        public var airBlend:Number;
        public var prevAir:Number;
        public var airVel:Number;
        public var airPelvisOff:Number;
        public var jumpPrep:Number;
        public var jumpLead:Number;
        public var landDrop:Number;
        public var landVel:Number;
        public var landRoll:Number;
        public var headTurn:Number;
        public var bank:Number;
        public var leanTarget:Number;
        public var leanCount:int;
        public var leanAt:Number;

        // The two feet (FOOT_STRIDE fields each, see F_*) and this person's
        // bind-pose joints (BONE_COUNT * 3 numbers)
        private var feet:Vector.<Number>;
        private var bind:Vector.<Number>;

        public function PedRig(seed:Number = 0, scale:Number = 1, female:Boolean = false,
                               girth:Number = 1, hair:Number = 0.2, armSwing:Number = 1, stride:Number = 1)
        {
            var i:int;
            this.seed = seed;
            this.s = scale;
            this.female = female;
            this.girth = girth;
            this.hair = hair;
            this.armSwing = armSwing;
            this.stride = stride;
            bind = bindOf(female);
            placed = false;
            x = 0;
            z = 0;
            yaw = 0;
            vx = 0;
            vz = 0;
            tvx = 0;
            tvz = 0;
            speed = 0;
            gait = 0;
            run = 0;
            sprint = 0;
            phase = 0;
            pelvisY = 0;
            basePelvisY = 0;
            standY = 0;
            pelvisYaw = 0;
            pelvisRoll = 0;
            pelvisTilt = 0.035;
            sway = 0;
            spreadF = 0;
            thighSplit = 0;
            arm = 0;
            yawRate = 0;
            back = 0;
            wasAirborne = false;
            airBlend = 0;
            prevAir = 0;
            airVel = 0;
            airPelvisOff = 0;
            jumpPrep = 0;
            jumpLead = 1;
            landDrop = 0;
            landVel = 0;
            landRoll = 0;
            headTurn = 0;
            bank = 0;
            lean = 0;
            leanTarget = 0;
            leanCount = 0;
            time = seed * 7.3;
            leanAt = time + IDLE_MIN_HOLD * prand(seed + 0.5);
            posed = false;
            feet = new Vector.<Number>(FOOT_STRIDE * 2, true);
            for (i = 0; i < 2; i++) feet[i * FOOT_STRIDE + F_CONTACT] = 1;
            pose = new Vector.<Number>(STRIDE * 4, true);
            var ap:Vector.<Number> = personAppearance(seed, female);
            for (i = 0; i < 12; i++) pose[APPEARANCE * 4 + i] = ap[i];
            var base:int = (STRIDE - 1) * 4;
            pose[base] = seed;
            pose[base + 1] = female ? 1 : 0;
            pose[base + 2] = girth;
            pose[base + 3] = hair;
        }

        // length of one leg: hip to ankle
        public function legLength():Number
        {
            return (THIGH + SHIN) * s;
        }

        // Pelvis height standing straight over feet at ground height y
        public function standingHeight(y:Number):Number
        {
            return y + ANKLE_H * s + legLength() * 0.997 + (PELVIS_Y - HIP_Y) * s;
        }

        // Standing still at (x, z) facing yaw, feet side by side on the ground
        public function reset(x:Number, z:Number, yaw:Number, ground:Function, owner:Object = null):void
        {
            this.x = x;
            this.z = z;
            this.yaw = yaw;
            vx = 0;
            vz = 0;
            tvx = 0;
            tvz = 0;
            speed = 0;
            gait = 0;
            run = 0;
            sprint = 0;
            sway = 0;
            wasAirborne = false;
            yawRate = 0;
            back = 0;
            airBlend = 0;
            prevAir = 0;
            airVel = 0;
            airPelvisOff = 0;
            jumpPrep = 0;
            landDrop = 0;
            landVel = 0;
            landRoll = 0;
            jumpLead = 1;
            pelvisYaw = 0;
            pelvisRoll = 0;
            spreadF = 0;
            thighSplit = 0;
            arm = 0;
            headTurn = 0;
            bank = 0;
            lean = 0;
            pelvisTilt = 0.025;
            posed = false;
            phase = 0;
            var i:int;
            var o:int;
            for (i = 0; i < 2; i++)
            {
                o = i * FOOT_STRIDE;
                restPoint(i, x, z, yaw, _v);
                feet[o + F_PX] = _v[0];
                feet[o + F_PZ] = _v[2];
                feet[o + F_PY] = Number(ground(owner, _v[0], _v[2]));
                feet[o + F_YAW] = yaw + sideOf(i) * GAIT_TOE_OUT;
                feet[o + F_SWING_YAW] = feet[o + F_YAW];
                feet[o + F_SWING] = 0;
                feet[o + F_W] = 0;
                feet[o + F_W0] = 0;
                feet[o + F_PITCH] = 0;
                feet[o + F_TOE] = 0;
                feet[o + F_STANCE] = 0;
                feet[o + F_CONTACT] = 1;
                plant(i, 0, false);
                feet[o + F_RX] = feet[o + F_AX] - x;
                feet[o + F_RY] = feet[o + F_AY] - feet[o + F_PY];
                feet[o + F_RZ] = feet[o + F_AZ] - z;
            }
            var hy:Number = standingHeight((feet[F_PY] + feet[FOOT_STRIDE + F_PY]) * 0.5);
            pelvisY = hy;
            basePelvisY = hy;
            standY = hy;
            placed = true;
            solve();
        }

        // Walk the body to ground position (x, z), turning towards `heading`.
        // ground(owner, x, z) gives the walking surface's height anywhere around.
        // `air` lifts the body off the ground (jumps). Set `updatePose` false for
        // hidden pedestrians: their gait and planted feet still advance, while
        // bone transforms wait until they are drawn.
        public function update(dt:Number, x:Number, z:Number, heading:Number, ground:Function, owner:Object = null,
                               air:Number = 0, updatePose:Boolean = true):void
        {
            var i:int;
            var o:int;
            var dx:Number = x - this.x;
            var dz:Number = z - this.z;
            if (!placed || dx * dx + dz * dz > 9)
            {
                reset(x, z, heading, ground, owner);
                return;
            }
            dt = Math.min(Math.max(dt, 1e-4), 0.1);
            time += dt;
            if (posed)
            {
                reset(x, z, yaw, ground, owner);
                return;
            }

            syncEase(dt);
            // Body velocity (smoothed), heading and how much walking & running
            // show; the body leans into turns
            var rvx:Number = (x - this.x) / dt;
            var rvz:Number = (z - this.z) / dt;
            vx += (rvx - vx) * _e10;
            vz += (rvz - vz) * _e10;
            tvx += (rvx - tvx) * _e03;
            tvz += (rvz - tvz) * _e03;
            this.x = x;
            this.z = z;
            speed = Math.sqrt(vx * vx + vz * vz);
            var yawErr:Number = wrap(heading - yaw);
            var yawStep:Number = clampAbs(yawErr, lerp(GAIT_TURN_RATE, GAIT_WALK_TURN_RATE, gait) * dt);
            yaw = wrap(yaw + yawStep);
            yawRate += ((yawStep / dt) - yawRate) * _e10;
            var headLead:Number = 0.6 * wrap(heading - yaw) + 0.16 * yawRate;
            headTurn += (clampAbs(headLead, 0.75) - headTurn) * _e15;
            bank += (clampAbs(-0.55 * speed * yawRate / 9.81, GAIT_MAX_BANK) - bank) * _e15;
            var fwdVel:Number = vx * Math.sin(yaw) + vz * Math.cos(yaw);
            var backTarget:Number = speed > 0.12 ? smooth(-0.08, -0.45, fwdVel / speed) : 0;
            back += (backTarget - back) * _e15;
            gait += (Math.min(1, speed / 0.9) - gait) * _e22;
            run += (smooth(2.0, 3.1, speed) - run) * _e22;
            sprint += (smooth(3.5, 8.2, speed) * run - sprint) * _e15;
            updateLean();

            var prepRaw:Number = air < -1e-4 ? clamp01(-air) : 0;
            air = Math.max(0, air);
            var airborne:Boolean = air > 0.005;
            if (airborne)
            {
                jumpPrep = 0;
                if (!wasAirborne)
                {
                    wasAirborne = true;
                    airVel = Math.max(air / dt, 4.8 * s);
                    var gndY:Number = Number(ground(owner, x, z));
                    var baseY:Number = gndY + air;
                    airPelvisOff = pelvisY - gndY - air * 0.25;
                    var sinY0:Number = Math.sin(yaw);
                    var cosY0:Number = Math.cos(yaw);
                    var zl0:Number = (feet[F_AX] - x) * sinY0 + (feet[F_AZ] - z) * cosY0
                        + (feet[F_SWING] != 0 ? 0.06 * s : 0);
                    var zr0:Number = (feet[FOOT_STRIDE + F_AX] - x) * sinY0 + (feet[FOOT_STRIDE + F_AZ] - z) * cosY0
                        + (feet[FOOT_STRIDE + F_SWING] != 0 ? 0.06 * s : 0);
                    jumpLead = zl0 >= zr0 ? 1 : -1;
                    for (i = 0; i < 2; i++)
                    {
                        o = i * FOOT_STRIDE;
                        feet[o + F_RX] = feet[o + F_AX] - x;
                        feet[o + F_RZ] = feet[o + F_AZ] - z;
                        feet[o + F_RY] = feet[o + F_AY] - baseY;
                    }
                }
                else
                {
                    airVel += (((air - prevAir) / dt) - airVel) * _e03;
                }
            }
            else if (wasAirborne)
            {
                wasAirborne = false;
                jumpPrep = 0;
                var fallSpeed:Number = Math.max(1.2 * s, -airVel);
                var impact:Number = clamp01(fallSpeed / (5.2 * s));
                var gndY2:Number = Number(ground(owner, x, z));
                var standH:Number = standingHeight(gndY2);
                standY = standH;
                var contDrop:Number = Math.max(0, standH - (gndY2 + airPelvisOff));
                landDrop = Math.max((0.03 + 0.016 * impact) * s, Math.min(0.085 * s, contDrop));
                basePelvisY = standH - lerp(0.004, 0.018, run) * s;
                pelvisY = basePelvisY - landDrop;
                landVel = lerp(3.15, 1.35, run) * impact * s;
                landRoll = (1 - 0.75 * run) * 0.3 * impact;
                airVel = 0;

                // Plant feet cleanly at touchdown: two-foot absorption when
                // standing, lead-foot strike + trail swing when moving
                var sinY1:Number = Math.sin(yaw);
                var cosY1:Number = Math.cos(yaw);
                var zl1:Number = (feet[F_AX] - x) * sinY1 + (feet[F_AZ] - z) * cosY1;
                var zr1:Number = (feet[FOOT_STRIDE + F_AX] - x) * sinY1 + (feet[FOOT_STRIDE + F_AZ] - z) * cosY1;
                var leadIdx:int = zl1 >= zr1 ? 0 : 1;
                var leadO:int = leadIdx * FOOT_STRIDE;
                var trailIdx:int = 1 - leadIdx;
                var trailO:int = trailIdx * FOOT_STRIDE;
                feet[leadO + F_SWING] = 0;
                feet[leadO + F_W0] = 0;
                feet[leadO + F_PX] = feet[leadO + F_AX];
                feet[leadO + F_PZ] = feet[leadO + F_AZ];
                feet[leadO + F_PY] = Number(ground(owner, feet[leadO + F_PX], feet[leadO + F_PZ]));
                phase = speed > 0.25 ? ((leadIdx * 0.5 + 0.04) % 1) : 0;
                var duty0:Number = lerp(GAIT_DUTY_WALK, lerp(GAIT_DUTY_RUN, 0.225, sprint), run);
                var trailLp:Number = (phase + (1 - leadIdx) * 0.5) % 1;
                if (speed > 0.25 && trailLp >= duty0)
                {
                    liftOff(trailIdx, x, z, (trailLp - duty0) / (1 - duty0));
                    feet[trailO + F_LGROUND] = Number(ground(owner, feet[trailO + F_AX], feet[trailO + F_AZ]));
                    feet[trailO + F_LY] = feet[trailO + F_LGROUND] + ANKLE_H * s;
                }
                else
                {
                    feet[trailO + F_SWING] = 0;
                    feet[trailO + F_W0] = 0;
                    feet[trailO + F_PX] = feet[trailO + F_AX];
                    feet[trailO + F_PZ] = feet[trailO + F_AZ];
                    feet[trailO + F_PY] = Number(ground(owner, feet[trailO + F_PX], feet[trailO + F_PZ]));
                }
            }
            else
            {
                jumpPrep = prepRaw > 0 ? prepRaw : jumpPrep * (1 - _e045);
            }
            prevAir = air;
            airBlend += ((airborne ? 1 : 0) - airBlend) * (airborne ? _e045 : _e10);
            if (!airborne && (landDrop > 1e-4 || Math.abs(landVel) > 1e-4))
            {
                var steps:int = dt > 0.025 ? 2 : 1;
                var hh:Number = dt / steps;
                var kk:int;
                for (kk = 0; kk < steps; kk++)
                {
                    var springAcc:Number = -210 * landDrop - 27 * landVel;
                    landVel += springAcc * hh;
                    landDrop = Math.max(0, Math.min(0.16 * s, landDrop + landVel * hh));
                }
                if (landDrop < 1e-4 && landVel <= 0)
                {
                    landDrop = 0;
                    landVel = 0;
                }
            }
            else if (airborne)
            {
                landDrop *= 1 - _e10;
                landVel = 0;
            }
            landRoll *= 1 - _e045;

            if (airborne) updateAirborne(dt, x, z, ground, owner, air);
            else updateGait(dt, x, z, heading, yawErr, ground, owner);
            if (updatePose) solve();
        }

        // Airborne (jumping): continuous velocity-clocked launch push -> soaring
        // apex tuck/leap -> downward landing reach
        private function updateAirborne(dt:Number, x:Number, z:Number, ground:Function, owner:Object, air:Number):void
        {
            var sc:Number = s;
            var sinY:Number = Math.sin(yaw);
            var cosY:Number = Math.cos(yaw);
            var groundY:Number = Number(ground(owner, x, z));
            var baseY:Number = groundY + air;

            var vyNorm:Number = clampAbs(airVel / (5.2 * sc), 1.25);
            // Linear-in-time arc progress: 0 at launch (+vy), 0.5 at apex (vy=0),
            // 1.0 approaching touchdown (-vy)
            var prog:Number = clamp01(0.5 - 0.5 * clampAbs(vyNorm, 1));
            var launchPush:Number = (1 - smooth(0, 0.26, prog)) * smooth(0.15, 0.75, vyNorm);
            var reachPhase:Number = smooth(0.5, 0.96, prog);
            var tuckBell:Number = Math.sin(Math.PI * smooth(0.03, 0.97, prog)) * smooth(0.04 * sc, 0.32 * sc, air);

            var moveJump:Number = smooth(0.3, 3.2, speed);
            var sprintJump:Number = sprint;
            var fwdSign:Number = 1 - 1.55 * back;
            var followXZ:Number = ease(dt, 0.05);
            var followY:Number = ease(dt, 0.04);
            var followPitch:Number = launchPush > 0.25 ? ease(dt, 0.02) : followXZ;

            var i:int;
            var o:int;
            for (i = 0; i < 2; i++)
            {
                o = i * FOOT_STRIDE;
                var side:Number = sideOf(i);
                var isLead:Boolean = side * jumpLead > 0;
                var lat:Number = side * GAIT_SPREAD * sc;

                // Standing jump: crisp plantarflexed toe push-off -> athletic
                // heel-back tuck -> forefoot landing reach
                var standZ:Number = ((-0.115 + 0.028 * side) * tuckBell + 0.025 * reachPhase) * sc;
                var standYf:Number = ANKLE_H * sc + (-0.035 * launchPush + 0.215 * tuckBell + 0.012 * reachPhase) * sc;
                var standPitch:Number = 0.62 * launchPush + 0.26 * tuckBell + 0.3 * reachPhase;

                // Moving / running jump: open diagonal split-leap -- rear leg
                // extends on push-off, sweeps back through apex, then cycles
                // under the hip on descent while the lead leg drives its knee
                // high then reaches out to land
                var moveZ:Number;
                var moveY:Number;
                var movePitch:Number;
                if (isLead)
                {
                    var driveZ:Number = (0.16 + 0.06 * sprintJump) * (1 - 0.3 * launchPush) * (1 - 0.35 * reachPhase)
                        + (0.27 + 0.07 * sprintJump) * reachPhase;
                    moveZ = driveZ * fwdSign * sc;
                    moveY = ANKLE_H * sc + (0.03 * launchPush + (0.24 + 0.06 * sprintJump) * tuckBell + 0.015 * reachPhase) * sc;
                    movePitch = 0.16 * launchPush + 0.1 * tuckBell + lerp(0.14, -0.1, sprintJump) * reachPhase;
                }
                else
                {
                    var sweepBack:Number = (0.34 + 0.13 * sprintJump) * (0.55 * launchPush + 0.9 * tuckBell);
                    var cycleUnder:Number = (0.13 + 0.04 * sprintJump) * reachPhase;
                    moveZ = -(sweepBack * (1 - 0.65 * reachPhase) + cycleUnder) * fwdSign * sc;
                    moveY = ANKLE_H * sc + (-0.04 * launchPush + (0.2 + 0.07 * sprintJump) * tuckBell + 0.065 * reachPhase) * sc;
                    movePitch = 0.68 * launchPush + 0.52 * tuckBell + 0.24 * reachPhase;
                }

                var localZ:Number = lerp(standZ, moveZ, moveJump);
                var targetRx:Number = cosY * lat + sinY * localZ;
                var targetRz:Number = -sinY * lat + cosY * localZ;
                var targetRy:Number = lerp(standYf, moveY, moveJump);
                var targetPitch:Number = lerp(standPitch, movePitch, moveJump);

                feet[o + F_SWING] = 0;
                feet[o + F_RX] += (targetRx - feet[o + F_RX]) * followXZ;
                feet[o + F_RZ] += (targetRz - feet[o + F_RZ]) * followXZ;
                feet[o + F_RY] += (targetRy - feet[o + F_RY]) * followY;

                feet[o + F_AX] = x + feet[o + F_RX];
                feet[o + F_AZ] = z + feet[o + F_RZ];
                var footGround:Number = Number(ground(owner, feet[o + F_AX], feet[o + F_AZ]));
                feet[o + F_PITCH] += (targetPitch - feet[o + F_PITCH]) * followPitch;
                var pitch:Number = feet[o + F_PITCH];
                var soleDepth:Number = (ANKLE_H * Math.cos(pitch)
                    + Math.max(0.208 * Math.sin(pitch), -0.088 * Math.sin(pitch))) * sc;
                feet[o + F_AY] = Math.max(footGround + soleDepth, baseY + feet[o + F_RY]);
                feet[o + F_PX] = feet[o + F_AX];
                feet[o + F_PZ] = feet[o + F_AZ];
                feet[o + F_PY] = footGround;
                feet[o + F_YAW] = yaw + side * GAIT_TOE_OUT;
                feet[o + F_SWING_YAW] = feet[o + F_YAW];
                feet[o + F_TOE] *= 1 - followXZ;
                feet[o + F_CONTACT] = 0;
                feet[o + F_STANCE] = 0;
            }

            standY = standingHeight(groundY);
            var standOff:Number = standingHeight(0);
            var targetPelvisOff:Number = standOff
                + (0.01 * launchPush - (0.036 + 0.016 * moveJump) * tuckBell - 0.028 * reachPhase) * sc;
            airPelvisOff += (targetPelvisOff - airPelvisOff) * followY;
            basePelvisY = standY;
            pelvisY = baseY + airPelvisOff;

            var targetTilt:Number = 0.025
                + (-0.025 * launchPush + (0.035 + 0.095 * moveJump) * tuckBell + 0.045 * reachPhase) * fwdSign;
            pelvisTilt += (targetTilt - pelvisTilt) * _e12;
            pelvisRoll *= 1 - _e15;
            pelvisYaw += (clampAbs(-0.11 * moveJump * jumpLead * tuckBell, 0.13) - pelvisYaw) * _e12;
            sway *= 1 - _e12;
        }

        // Standing weight shifts from leg to leg every few seconds (deterministic
        // per person)
        private function updateLean():void
        {
            if (time >= leanAt)
            {
                leanCount = leanCount + 1;
                var n:int = leanCount;
                var r:Number = prand(seed * 3.71 + n * 1.13);
                var sd:Number = leanTarget != 0 ? -signOf(leanTarget) : (r < 0.5 ? 1 : -1);
                leanTarget = r < 0.18 ? 0 : sd * (0.55 + 0.45 * prand(seed * 5.3 + n * 2.71));
                leanAt = time + lerp(IDLE_MIN_HOLD, IDLE_MAX_HOLD, prand(seed * 1.9 + n * 0.77));
            }
            lean += (leanTarget * (1 - gait) - lean) * _e35;
        }

        private function updateGait(dt:Number, x:Number, z:Number, heading:Number, yawErr:Number,
                                    ground:Function, owner:Object):void
        {
            var sc:Number = s;
            var g:Number = gait;
            var runN:Number = run;
            var sprintN:Number = sprint;
            var speedN:Number = speed;
            var sinY:Number = Math.sin(yaw);
            var cosY:Number = Math.cos(yaw);
            var duty:Number = lerp(GAIT_DUTY_WALK, lerp(GAIT_DUTY_RUN, 0.225, sprintN), runN);
            var turnSignal:Number = Math.max(Math.abs(yawErr), Math.abs(yawRate) * 0.35);
            var turning:Number = smooth(0.15, 1.2, turnSignal);   // how sharp a turn
            var settleSq:Number = (0.07 * sc) * (0.07 * sc);

            var i:int;
            var o:int;
            var oo:int;
            // Cadence: the walking gait cycle shortens with speed (step length
            // ~0.68 m at 1.45 m/s); running scales from ~1.45 Hz jogging to
            // ~2.1 Hz sprinting so ground contact sweep stays matched to leg
            // length while flight lengthens.
            var f:Number = 0;
            if (speedN > 0.08)
            {
                var walkF:Number = Math.pow(speedN, 0.48) / (1.12 * sc * stride);
                var runF:Number = (1.42 + 0.12 * Math.max(0, speedN - 2.4)) / Math.sqrt(sc);
                var turnQ:Number = GAIT_TURN_QUICKEN * (1 - 0.65 * runN);
                f = Math.max(GAIT_START_CADENCE, lerp(walkF, runF, runN)) * (1 + turnQ * turning);
            }
            else
            {
                var unsettled:Boolean = false;
                var anySwing:Boolean = false;
                var stopSettleSq:Number = (0.12 * sc) * (0.12 * sc);
                for (i = 0; i < 2; i++)
                {
                    o = i * FOOT_STRIDE;
                    restPoint(i, x, z, yaw, _v);
                    var fdx:Number = feet[o + F_PX] - _v[0];
                    var fdz:Number = feet[o + F_PZ] - _v[2];
                    var tolSq:Number = g > 0.05 ? stopSettleSq : settleSq;
                    if (feet[o + F_SWING] != 0) anySwing = true;
                    if (feet[o + F_SWING] != 0
                        || fdx * fdx + fdz * fdz > tolSq
                        || Math.abs(wrap(feet[o + F_YAW] - yaw - sideOf(i) * GAIT_TOE_OUT)) > 0.25) unsettled = true;
                }
                if (unsettled) f = anySwing ? GAIT_MIN_CADENCE * 1.25 : GAIT_MIN_CADENCE;
            }
            // turning on the spot in quick steps of ~45-60 degrees
            if (Math.abs(yawErr) > 0.12 || Math.abs(yawRate) > 0.35)
            {
                f = Math.max(f, GAIT_MIN_CADENCE * (1 + 0.6 * turning));
            }
            // Only hurry cadence when a planted foot is genuinely stranded
            // sideways or far out of reach round a corner
            var reach:Number = legLength() * 0.997;
            if (f > 0 && runN < 0.5)
            {
                for (i = 0; i < 2; i++)
                {
                    o = i * FOOT_STRIDE;
                    if (feet[o + F_SWING] != 0) continue;
                    var hx:Number = x + cosY * sideOf(i) * HIP_X * sc;
                    var hz:Number = z - sinY * sideOf(i) * HIP_X * sc;
                    var drop:Number = standY - (reachTop(feet[o + F_AX], feet[o + F_AY], feet[o + F_AZ], hx, hz, reach)
                        + (PELVIS_Y - HIP_Y) * sc);
                    f *= 1 + 1.5 * (1 - runN * 2) * smooth(0.14 * sc, 0.22 * sc, drop);
                }
            }

            // Advance the cycle: feet lift off when their phase passes the duty
            // factor, land when it wraps
            var prev:Number = phase;
            phase = (phase + f * dt) % 1;
            var tSwing:Number = f > 0 ? (1 - duty) / f : 0.4;
            var tStance:Number = f > 0 ? duty / f : 0.6;
            var turningInPlace:Boolean = Math.abs(yawErr) > 0.12 || Math.abs(yawRate) > 0.35;
            for (i = 0; i < 2; i++)
            {
                o = i * FOOT_STRIDE;
                var other:int = 1 - i;
                oo = other * FOOT_STRIDE;
                var lp0:Number = (prev + i * 0.5) % 1;
                var lp:Number = (phase + i * 0.5) % 1;
                if (f > 0 && feet[o + F_SWING] != 0 && lp < lp0)
                {
                    touchDown(i);
                }
                else if (f > 0 && feet[o + F_SWING] == 0 && lp >= duty && lp >= lp0)
                {
                    // When stopping, don't start an extra micro-step if this
                    // foot is already settled near rest
                    var needLift:Boolean = speedN > 0.14 || turningInPlace || feet[oo + F_SWING] != 0;
                    if (!needLift)
                    {
                        restPoint(i, x, z, yaw, _v);
                        var fdx2:Number = feet[o + F_PX] - _v[0];
                        var fdz2:Number = feet[o + F_PZ] - _v[2];
                        var stopSq2:Number = (0.15 * sc) * (0.15 * sc);
                        needLift = fdx2 * fdx2 + fdz2 * fdz2 > stopSq2
                            || Math.abs(wrap(feet[o + F_YAW] - yaw - sideOf(i) * GAIT_TOE_OUT)) > 0.25;
                    }
                    if (needLift) liftOff(i, x, z, 0);
                }
                if (feet[o + F_SWING] != 0)
                {
                    swingFoot(i, other, clamp01((lp - duty) / (1 - duty)), tSwing, tStance, x, z, heading, turning, ground, owner);
                }
                else
                {
                    stanceFoot(i, clamp01(lp / duty), x, z);
                }
            }

            // Pelvis: sways over the foot carrying the weight (or the leg the
            // person stands on), turns with the stride and drops on the side of
            // the swinging leg
            var idle:Number = 1 - g;
            var zl:Number = (feet[F_AX] - x) * sinY + (feet[F_AZ] - z) * cosY;
            var zr:Number = (feet[FOOT_STRIDE + F_AX] - x) * sinY + (feet[FOOT_STRIDE + F_AZ] - z) * cosY;
            var spreadNow:Number = (zl - zr) / sc;
            var latL:Number = (feet[F_AX] - x) * cosY - (feet[F_AZ] - z) * sinY;
            var latR:Number = (feet[FOOT_STRIDE + F_AX] - x) * cosY - (feet[FOOT_STRIDE + F_AZ] - z) * sinY;
            var cSum:Number = feet[F_CONTACT] + feet[FOOT_STRIDE + F_CONTACT];
            var weightLat:Number = cSum > 0.01
                ? (feet[F_CONTACT] * latL + feet[FOOT_STRIDE + F_CONTACT] * latR) / cSum : 0;
            var swayTarget:Number = weightLat * 0.4 * g * (1 - runN * 0.65) - bank * 0.45 * sc
                + (IDLE_SHIFT * lean + 0.004 * Math.sin(time * 0.7)) * sc * idle;
            sway += (swayTarget - sway) * _e12;
            var activeSplit:Number = thighSplit != 0 ? thighSplit : spreadNow;
            var targetPelvisYaw:Number = clampAbs(-0.13 * activeSplit * g, 0.14);
            pelvisYaw += (targetPelvisYaw - pelvisYaw) * _e07;
            var targetPelvisRoll:Number = 0.042 * g * (feet[F_CONTACT] - feet[FOOT_STRIDE + F_CONTACT]) * (1 - runN * 0.55)
                + IDLE_ROLL * lean * idle;
            pelvisRoll += (targetPelvisRoll - pelvisRoll) * _e10;
            var fwdLean:Number = 1 - 1.15 * back;
            var prepSquat:Number = smooth(0, 0.78, jumpPrep) * (1 - 0.55 * smooth(0.82, 1, jumpPrep));
            var prepPush:Number = smooth(0.76, 1, jumpPrep);
            var targetPelvisTilt:Number = 0.025 + (0.02 * g + (0.055 + 0.035 * sprintN) * runN) * fwdLean
                + 0.14 * prepSquat * (1 - 0.5 * runN);
            pelvisTilt += (targetPelvisTilt - pelvisTilt) * (jumpPrep > 0.01 ? _e045 : _e15);
            spreadF = spreadNow;
            var turnArm:Number = Math.sin(2 * Math.PI * phase) * 0.22
                * smooth(0.4, 2.2, Math.abs(yawRate)) * (1 - g);
            arm += (activeSplit + turnArm - arm) * _e045;
            setPelvisRotation();

            // Height: walking follows Contact -> Down (~13% phase) -> Passing ->
            // Up (~38% phase); running follows spring-mass mechanics (lowest at
            // mid-stance compression, highest in aerial flight).
            var stepWeights:Number = feet[F_CONTACT] + feet[FOOT_STRIDE + F_CONTACT];
            var footGround:Number = stepWeights > 0.01
                ? (feet[F_CONTACT] * feet[F_PY] + feet[FOOT_STRIDE + F_CONTACT] * feet[FOOT_STRIDE + F_PY]) / stepWeights
                : (feet[F_PY] + feet[FOOT_STRIDE + F_PY]) * 0.5;
            var groundAvg:Number = lerp(footGround, Number(ground(owner, x, z)), 0.35 * g + 0.35 * runN);
            standY += (standingHeight(groundAvg) - standY) * ease(dt, 0.085);
            var stepRatio:Number = f > 0 ? Math.min(1.2, speedN / (2 * f * 0.72 * sc)) : 0;
            var walkWave:Number = 0.5 + 0.5 * Math.cos(4 * Math.PI * (phase - 0.13));
            var walkDrop:Number = sc * g * GAIT_BOB * stepRatio * walkWave;
            var runWave:Number = 0.5 + 0.5 * Math.cos(4 * Math.PI * (phase - duty * 0.45));
            var runAmp:Number = lerp(0.036, 0.02, sprintN);
            var runBase:Number = lerp(0.014, 0.022, sprintN);
            var runDrop:Number = sc * (runBase + runAmp * runWave);
            var y:Number = standY - lerp(walkDrop, runDrop, runN) - IDLE_DROP * sc * Math.abs(lean) * idle;

            // ...never higher than the legs reach: planted feet hold the hips
            // down during support, releasing smoothly at push-off as the leg
            // enters aerial flight so trailing feet never yank the pelvis
            // downward mid-air.
            var lowest:Number = standY - GAIT_MAX_DROP * sc;
            var kk:Number = sc * (0.004 + 0.03 * Math.max(g, runN));
            var swingRelease:Number = 1.4 + 4.0 * runN;
            var landPrep:Number = lerp(0.55, 4.0, runN);
            var runAir:Number = runN * sc;
            for (i = 0; i < 2; i++)
            {
                o = i * FOOT_STRIDE;
                hipOffset(i, _v);
                var hx2:Number = x + cosY * sway + _v[0];
                var hz2:Number = z - sinY * sway + _v[2];
                if (feet[o + F_SWING] != 0)
                {
                    var w:Number = feet[o + F_W];
                    var tRem:Number = (1 - w) * tSwing;
                    var flightFree:Number = runAir * (0.18 + 0.25 * smooth(0, 0.1, w)) * (1 - 0.85 * smooth(0.9, 1, w));
                    var fromLiftOff:Number = reachTop(feet[o + F_AX], feet[o + F_AY], feet[o + F_AZ], hx2, hz2, reach)
                        + flightFree + swingRelease * sc * w * w;
                    var toLanding:Number = reachTop(feet[o + F_EX], feet[o + F_EY], feet[o + F_EZ],
                        hx2 + tvx * tRem, hz2 + tvz * tRem, reach) + flightFree + landPrep * sc * (1 - w) * (1 - w);
                    var swingFloor:Number = standingHeight(Math.min(feet[o + F_LGROUND], feet[o + F_TY]))
                        - GAIT_MAX_DROP * sc;
                    y = smin(y, Math.max(Math.min(lowest, swingFloor),
                        Math.min(fromLiftOff, toLanding) - _v[1]), kk);
                }
                else
                {
                    var stanceRelease:Number = (0.018 * g + 0.18 * runN) * sc * smooth(0.45, 1.0, 1 - feet[o + F_CONTACT])
                        + 0.03 * runN * sc * (1 - smooth(0, 0.28, feet[o + F_STANCE]));
                    var stanceFloor:Number = standingHeight(feet[o + F_PY]) - GAIT_MAX_DROP * sc;
                    y = smin(y, Math.max(Math.min(lowest, stanceFloor),
                        reachTop(feet[o + F_AX], feet[o + F_AY], feet[o + F_AZ], hx2, hz2, reach) + stanceRelease - _v[1]), kk);
                }
            }
            basePelvisY += (y - basePelvisY) * _e045;
            var prepDrop:Number = sc * lerp(0.115, 0.048, runN) * prepSquat - sc * 0.018 * prepPush;
            pelvisY = basePelvisY - landDrop - prepDrop;
        }

        private function touchDown(i:int):void
        {
            var o:int = i * FOOT_STRIDE;
            feet[o + F_SWING] = 0;
            feet[o + F_W0] = 0;
            feet[o + F_PX] = feet[o + F_TX];
            feet[o + F_PY] = feet[o + F_TY];
            feet[o + F_PZ] = feet[o + F_TZ];
            feet[o + F_YAW] = feet[o + F_TYAW];
        }

        private function liftOff(i:int, x:Number, z:Number, w0:Number):void
        {
            var o:int = i * FOOT_STRIDE;
            feet[o + F_SWING] = 1;
            feet[o + F_W0] = w0;
            feet[o + F_LX] = feet[o + F_AX];
            feet[o + F_LY] = feet[o + F_AY];
            feet[o + F_LZ] = feet[o + F_AZ];
            feet[o + F_RX] = feet[o + F_AX] - x;
            feet[o + F_RZ] = feet[o + F_AZ] - z;
            feet[o + F_LYAW] = feet[o + F_YAW];
            feet[o + F_LPITCH] = feet[o + F_PITCH];
            feet[o + F_LTOE] = feet[o + F_TOE];
            feet[o + F_LGROUND] = feet[o + F_PY];
        }

        // Stance (u: 0 contact .. 1 push-off): forward walks roll heel-to-toe
        // with early heel rise before opposite contact; runs cushion onto
        // midfoot and drive off the ball of the foot; backward steps roll
        // forefoot-to-heel
        private function stanceFoot(i:int, u:Number, x:Number, z:Number):void
        {
            var o:int = i * FOOT_STRIDE;
            var g:Number = gait;
            var runN:Number = run;
            var sprintN:Number = sprint;
            var stepScale:Number = smooth(0.15, 1.35, speed);
            var heelOff:Number = lerp(GAIT_HEEL_OFF_WALK, GAIT_HEEL_OFF_RUN, runN);
            var toeOff:Number = lerp(GAIT_TOE_OFF_WALK, GAIT_TOE_OFF_RUN, runN);
            var strikePitch:Number = GAIT_HEEL_STRIKE * g * (1 - runN * (0.52 + 0.36 * sprintN));
            var fPitch:Number = 0;
            if (u < GAIT_HEEL_ROLL)
            {
                var t:Number = 1 - u / GAIT_HEEL_ROLL;
                fPitch = strikePitch * t * t;
            }
            else if (u > heelOff)
            {
                var t2:Number = (u - heelOff) / (1 - heelOff);
                fPitch = toeOff * g * (0.45 + 0.55 * stepScale) * Math.pow(t2, lerp(1.22, 1.35, runN));
            }
            // Backward walk/jog: ball-of-foot touchdown (positive pitch) -> flat
            // -> slight heel rock (negative pitch)
            var bPitch:Number = 0;
            if (u < 0.26)
            {
                var t3:Number = 1 - u / 0.26;
                bPitch = 0.24 * g * (0.5 + 0.5 * stepScale) * t3 * t3;
            }
            else if (u > 0.72)
            {
                var t4:Number = (u - 0.72) / 0.28;
                bPitch = -0.08 * g * (1 - runN * 0.5) * t4 * t4;
            }
            var landCushion:Number = landRoll * (1 - smooth(0.35, 1.8, speed))
                + 0.36 * smooth(0.58, 1, jumpPrep) * (1 - 0.45 * runN);
            var pitch:Number = lerp(fPitch, bPitch, back) + landCushion;
            plant(i, pitch, pitch > 0);
            feet[o + F_RX] = feet[o + F_AX] - x;
            feet[o + F_RZ] = feet[o + F_AZ] - z;
            feet[o + F_TOE] = pitch > 0 ? -pitch : 0;
            feet[o + F_SWING_YAW] = feet[o + F_YAW];
            // running, a foot carries the body only until mid-stance; behind the
            // hips the leg drives push-off
            feet[o + F_CONTACT] = 1 - 0.75 * smooth(lerp(GAIT_HEEL_OFF_WALK, 0.32, runN), lerp(1, 0.65, runN), u)
                * Math.max(g, runN);
            feet[o + F_STANCE] = Math.sin(Math.PI * u);
        }

        // Swing (w: 0 toe-off .. 1 touchdown) carried smoothly in body-relative
        // space towards the future foothold on the path, folding the heel high
        // in running recovery, driving the front knee forward, and retracting
        // into contact
        private function swingFoot(i:int, other:int, rawW:Number, tSwing:Number, tStance:Number,
                                   x:Number, z:Number, heading:Number, turning:Number,
                                   ground:Function, owner:Object):void
        {
            var sc:Number = s;
            var o:int = i * FOOT_STRIDE;
            var oo:int = other * FOOT_STRIDE;
            var g:Number = gait;
            var runN:Number = run;
            var sprintN:Number = sprint;
            var w0:Number = feet[o + F_W0];
            var w:Number = w0 != 0 ? clamp01((rawW - w0) / Math.max(0.05, 1 - w0)) : rawW;
            feet[o + F_W] = w;
            feet[o + F_STANCE] = 0;
            var tRem:Number = (1 - rawW) * tSwing;
            var yawPred:Number = yaw + clampAbs(wrap(heading - yaw) + yawRate * tRem * 0.35,
                lerp(GAIT_TURN_RATE, GAIT_WALK_TURN_RATE, g) * tRem);
            var sn:Number = Math.sin(yawPred);
            var cs:Number = Math.cos(yawPred);
            var side:Number = sideOf(i);
            var lat:Number = side * GAIT_SPREAD * sc;
            var baseLead:Number = lerp(GAIT_LAND_LEAD_WALK, lerp(GAIT_LAND_LEAD_RUN, 0.37, sprintN), runN);
            var leadShare:Number = lerp(baseLead, 0.56, back) * (1 - GAIT_TURN_SHORTEN * turning);
            var leadTime:Number = tStance * leadShare;
            var tx:Number = x + tvx * (tRem + leadTime) + cs * lat;
            var tz:Number = z + tvz * (tRem + leadTime) - sn * lat;
            // left of the other foot for the left foot, right for the right (in
            // the body's predicted frame)
            var gap:Number = GAIT_FOOT_GAP * sc;
            var across:Number = ((tx - feet[oo + F_AX]) * cs - (tz - feet[oo + F_AZ]) * sn) * side;
            if (feet[oo + F_SWING] == 0 && across < gap)
            {
                tx += cs * side * (gap - across);
                tz -= sn * side * (gap - across);
            }
            feet[o + F_TX] = tx;
            feet[o + F_TZ] = tz;
            var ty:Number = Number(ground(owner, tx, tz));
            feet[o + F_TY] = ty;
            var tyaw:Number = yawPred + side * GAIT_TOE_OUT;
            feet[o + F_TYAW] = tyaw;

            var stepScale:Number = smooth(0.15, 1.35, speed);
            var fStrike:Number = GAIT_HEEL_STRIKE * g * (1 - runN * (0.52 + 0.36 * sprintN));
            var bStrike:Number = 0.22 * g * (0.5 + 0.5 * stepScale);
            var strike:Number = lerp(fStrike, bStrike, back);
            ankleAt(tx, ty, tz, tyaw, strike, strike > 0, sc, _v);
            feet[o + F_EX] = _v[0];
            feet[o + F_EY] = _v[1];
            feet[o + F_EZ] = _v[2];
            var ex:Number = _v[0];
            var ez:Number = _v[2];

            // Body-relative horizontal Hermite swing: brief toe-off
            // follow-through, energetic mid-swing knee drive, and active
            // terminal retraction (pawback) into touchdown without backward
            // mid-air skating or forward goose-stepping
            var futX:Number = x + tvx * tRem;
            var futZ:Number = z + tvz * tRem;
            var r1x:Number = ex - futX;
            var r1z:Number = ez - futZ;
            var rx0:Number = feet[o + F_RX];
            var rz0:Number = feet[o + F_RZ];
            var drx:Number = r1x - rx0;
            var drz:Number = r1z - rz0;
            var v0Scale:Number = lerp(0.26, 0.08, runN) * (1 - 0.65 * back);
            var m0x:Number = clampAbs(-vx * tSwing * v0Scale, Math.abs(drx) * 0.45 + 0.04 * sc);
            var m0z:Number = clampAbs(-vz * tSwing * v0Scale, Math.abs(drz) * 0.45 + 0.04 * sc);
            var m1Scale:Number = lerp(0.32, 0.58, runN) * (1 - 0.55 * back);
            var m1x:Number = clampAbs(-vx * tSwing * m1Scale, Math.abs(drx) * 1.05 + 0.04 * sc);
            var m1z:Number = clampAbs(-vz * tSwing * m1Scale, Math.abs(drz) * 1.05 + 0.04 * sc);
            var w2:Number = w * w;
            var w3:Number = w2 * w;
            var h00:Number = 2 * w3 - 3 * w2 + 1;
            var h10:Number = w3 - 2 * w2 + w;
            var h01:Number = -2 * w3 + 3 * w2;
            var h11:Number = w3 - w2;
            var ax:Number = x + h00 * rx0 + h10 * m0x + h01 * r1x + h11 * m1x;
            var az:Number = z + h00 * rz0 + h10 * m0z + h01 * r1z + h11 * m1z;
            feet[o + F_AX] = ax;
            feet[o + F_AZ] = az;

            // Vertical swing: walking lifts early via knee flexion and arcs
            // smoothly onto the heel at w=1; running folds the heel up in
            // recovery while ramping down through late swing so the foot opens
            // naturally towards the ground
            var lground:Number = feet[o + F_LGROUND];
            var stepDown:Boolean = ty < lground - 0.02;
            var walkEY:Number = stepDown ? smooth(0.36, 1, w) : smooth(0, 0.96, w);
            var eY:Number = lerp(walkEY, w2 * (3 - 2 * w), runN);
            var stepLen:Number = Math.sqrt(drx * drx + drz * drz);
            var liveRun:Number = smooth(1.8, 3.2, speed) * runN;
            var runClear:Number = lerp(0.18, 0.28, sprintN) * (1 - 0.45 * back) * sc;
            var stepChange:Number = Math.max(0, ty - lground) * 1.15 + Math.max(0, lground - ty) * 0.25;
            var walkClear:Number = (0.022 + 0.036 * Math.min(1, stepLen / (0.8 * sc))) * sc;
            var walkBump:Number = 0.72 * Math.sin(Math.PI * Math.pow(w, 0.72)) + 0.28 * Math.sin(Math.PI * w);
            var runBump:Number = Math.sin(Math.PI * Math.pow(w, 0.68)) * (1 - 0.22 * w2);
            feet[o + F_AY] = lerp(feet[o + F_LY], feet[o + F_EY], eY)
                + lerp(walkClear * walkBump, runClear * runBump, liveRun) + stepChange * Math.sin(Math.PI * w);

            // swing round the planted foot rather than through it
            var pass:Number = ((ax - feet[oo + F_AX]) * cs - (az - feet[oo + F_AZ]) * sn) * side;
            var along:Number = Math.abs((ax - feet[oo + F_AX]) * sn + (az - feet[oo + F_AZ]) * cs);
            if (feet[oo + F_SWING] == 0 && pass < gap)
            {
                var out:Number = (gap - pass) * Math.sin(Math.PI * w) * (1 - smooth(0.12 * sc, 0.3 * sc, along));
                ax += cs * side * out;
                az -= sn * side * out;
                feet[o + F_AX] = ax;
                feet[o + F_AZ] = az;
            }

            // Base swing foot pitch from push-off to touchdown (refined against
            // actual shin angle in solve())
            var midLift:Number = lerp(-0.12 * (1 - runN), 0.06, back) * g * Math.sin(Math.PI * w);
            var pitch:Number = feet[o + F_LPITCH] * (1 - smooth(0, 0.5, w)) + strike * smooth(0.55, 1, w) + midLift;
            feet[o + F_PITCH] = pitch;
            feet[o + F_TOE] = lerp(feet[o + F_LTOE], 0, smooth(0, 0.3, w));
            var eYaw:Number = w2 * (3 - 2 * w);
            feet[o + F_SWING_YAW] = feet[o + F_LYAW] + wrap(tyaw - feet[o + F_LYAW]) * eYaw;
            var solePitch:Number = Math.sin(pitch);
            var minAnkleY:Number = Number(ground(owner, ax, az)) + ANKLE_H * sc
                + Math.max(solePitch * 0.14 * sc, -solePitch * 0.08 * sc);
            if (feet[o + F_AY] < minAnkleY) feet[o + F_AY] = minAnkleY;
            feet[o + F_CONTACT] = Math.max(0.25 * (1 - smooth(0, 0.2, w)), smooth(0.82, 1, w));
        }

        private function setPelvisRotation():void
        {
            qY(_qPelvis, yaw + pelvisYaw);
            qZ(_q, pelvisRoll + bank);
            qmul4(_qPelvis, _qPelvis, _q);
            qX(_q, pelvisTilt);
            qmul4(_qPelvis, _qPelvis, _q);
        }

        // Hip joint relative to the pelvis joint (out[1] < 0: the hips are below it)
        private function hipOffset(i:int, out:Vector.<Number>):void
        {
            var j:Vector.<Number> = bind;
            var a:int = boneThigh(i) * 3;
            var b:int = BONE_PELVIS * 3;
            var sc:Number = s;
            _jt[0] = (j[a] - j[b]) * sc;
            _jt[1] = (j[a + 1] - j[b + 1]) * sc;
            _jt[2] = (j[a + 2] - j[b + 2]) * sc;
            vapplyQ(out, _jt, _qPelvis);
        }

        // Joint `child` of a bone rotated by q whose joint `parent` is at parentPos
        private function jointFrom(parent:int, child:int, q:Vector.<Number>, parentPos:Vector.<Number>,
                                   out:Vector.<Number>):void
        {
            var j:Vector.<Number> = bind;
            var a:int = child * 3;
            var b:int = parent * 3;
            _jt[0] = j[a] - j[b];
            _jt[1] = j[a + 1] - j[b + 1];
            _jt[2] = j[a + 2] - j[b + 2];
            vapplyQ(_jt, _jt, q);
            var sc:Number = s;
            out[0] = _jt[0] * sc + parentPos[0];
            out[1] = _jt[1] * sc + parentPos[1];
            out[2] = _jt[2] * sc + parentPos[2];
        }

        // One bone's quaternion q and its joint position p into the pose buffer
        private function writeBone(b:int, q:Vector.<Number>, p:Vector.<Number>):void
        {
            var sc:Number = s;
            var j:Vector.<Number> = bind;
            var k:int = b * 3;
            _v2[0] = j[k];
            _v2[1] = j[k + 1];
            _v2[2] = j[k + 2];
            vapplyQ(_v2, _v2, q);
            var o:int = b * 8;
            pose[o] = q[0];
            pose[o + 1] = q[1];
            pose[o + 2] = q[2];
            pose[o + 3] = q[3];
            pose[o + 4] = p[0] - _v2[0] * sc;
            pose[o + 5] = p[1] - _v2[1] * sc;
            pose[o + 6] = p[2] - _v2[2] * sc;
            pose[o + 7] = sc;
        }

        // Foot at `ankle` rotated by qFoot, toes bent by `toeBend` (+ down) at
        // the ball of the foot
        private function writeFoot(i:int, ankle:Vector.<Number>, qFoot:Vector.<Number>, toeBend:Number):void
        {
            writeBone(boneFoot(i), qFoot, ankle);
            jointFrom(boneFoot(i), boneToe(i), qFoot, ankle, _v);
            qX(_q, toeBend);
            qmul4(_q2, qFoot, _q);
            writeBone(boneToe(i), _q2, _v);
        }

        // Two-bone IK from `root` towards `target`, the middle joint bending
        // towards `pole`. Writes both bones (+Z towards `front`, keeping the
        // lower segment on the upper segment's hinge axis, then turned back by
        // the limb's bind-pose tilt about Z) and returns the end joint reached
        // (in _ankle).
        private function limb(upper:int, lower:int, root:Vector.<Number>, target:Vector.<Number>,
                              l1:Number, l2:Number, pole:Vector.<Number>, front:Vector.<Number>,
                              tilt:Number = 0, soft:Number = 0):Vector.<Number>
        {
            _dir[0] = target[0] - root[0];
            _dir[1] = target[1] - root[1];
            _dir[2] = target[2] - root[2];
            var length:Number = Math.sqrt(_dir[0] * _dir[0] + _dir[1] * _dir[1] + _dir[2] * _dir[2]);
            var dl:Number = length == 0 ? 1 : length;
            _dir[0] = _dir[0] / dl;
            _dir[1] = _dir[1] / dl;
            _dir[2] = _dir[2] / dl;
            var maxLen:Number = l1 + l2;
            var dist:Number;
            if (soft > 0)
            {
                var margin:Number = maxLen * soft;
                var freeL:Number = maxLen * (1 - soft * 1.15);
                dist = length <= freeL
                    ? length
                    : freeL + margin * (1 - Math.exp(-(length - freeL) / margin));
            }
            else
            {
                dist = Math.min(maxLen * 0.9999, length);
            }
            dist = Math.max(Math.abs(l1 - l2) + 1e-3, Math.min(maxLen * 0.9999, dist));
            var pd:Number = pole[0] * _dir[0] + pole[1] * _dir[1] + pole[2] * _dir[2];
            _bend[0] = pole[0] - _dir[0] * pd;
            _bend[1] = pole[1] - _dir[1] * pd;
            _bend[2] = pole[2] - _dir[2] * pd;
            if (vlenSq3(_bend) < 1e-8)
            {
                _bend[0] = Math.sin(yaw);
                _bend[1] = 0;
                _bend[2] = Math.cos(yaw);
            }
            vnorm3(_bend);
            var cosA:Number = (l1 * l1 + dist * dist - l2 * l2) / (2 * l1 * dist);
            var sinA:Number = l1 * Math.sqrt(Math.max(0, 1 - cosA * cosA));
            _knee[0] = root[0] + _dir[0] * (l1 * cosA) + _bend[0] * sinA;
            _knee[1] = root[1] + _dir[1] * (l1 * cosA) + _bend[1] * sinA;
            _knee[2] = root[2] + _dir[2] * (l1 * cosA) + _bend[2] * sinA;
            _ankle[0] = root[0] + _dir[0] * dist;
            _ankle[1] = root[1] + _dir[1] * dist;
            _ankle[2] = root[2] + _dir[2] * dist;
            _v2[0] = root[0] - _knee[0];
            _v2[1] = root[1] - _knee[1];
            _v2[2] = root[2] - _knee[2];
            basisQ(_qUpper, _v2, front);
            _ux[0] = _bx[0];
            _ux[1] = _bx[1];
            _ux[2] = _bx[2];
            if (tilt != 0)
            {
                qZ(_q, -tilt);
                qmul4(_qUpper, _qUpper, _q);
            }
            writeBone(upper, _qUpper, root);

            // Lower segment shares the upper segment's lateral hinge axis (_ux),
            // preventing 180-degree twist flips on high kicks
            _by[0] = _knee[0] - _ankle[0];
            _by[1] = _knee[1] - _ankle[1];
            _by[2] = _knee[2] - _ankle[2];
            vnorm3(_by);
            vcross3(_bz, _ux, _by);
            if (vlenSq3(_bz) < 1e-8)
            {
                _v2[0] = _knee[0] - _ankle[0];
                _v2[1] = _knee[1] - _ankle[1];
                _v2[2] = _knee[2] - _ankle[2];
                basisQ(_q2, _v2, front);
            }
            else
            {
                vnorm3(_bz);
                vcross3(_bx, _by, _bz);
                basisToQuat(_q2);
            }
            if (tilt != 0)
            {
                qZ(_q, -tilt);
                qmul4(_q2, _q2, _q);
            }
            writeBone(lower, _q2, _knee);
            return _ankle;
        }

        // Leg from the hip to the ankle target, knee towards the foot's heading,
        // with soft full-extension cushion
        private function solveLeg(i:int, hip:Vector.<Number>, ankleTarget:Vector.<Number>, footYaw:Number):Vector.<Number>
        {
            var sc:Number = s;
            var sy:Number = Math.sin(yaw);
            var cy:Number = Math.cos(yaw);
            _pole[0] = Math.sin(footYaw) + sy;
            _pole[1] = 0;
            _pole[2] = Math.cos(footYaw) + cy;
            _front[0] = Math.sin(footYaw) + _pole[0] * 0.5;
            _front[1] = _pole[1] * 0.5;
            _front[2] = Math.cos(footYaw) + _pole[2] * 0.5;
            return limb(boneThigh(i), boneShin(i), hip, ankleTarget, THIGH * sc, SHIN * sc, _pole, _front, 0, 0.012);
        }

        // Getting up off the ground, independent of the walking gait: `time`
        // into keyframe rows `keys` (PRONE_RISE's layout, an optional 14th
        // column the pelvis' way forward of where the hands & feet are given
        // from), the knees towards a fixed `kneePole` [out, up, forward] if
        // given
        private function solveRise(time:Number, groundY:Number, keys:Array, kneePole:Object):void
        {
            var sc:Number = s;
            var frame:int = 0;
            var count:int = keys.length;
            while (frame < count - 2 && time > Number((keys[frame + 1] as Array)[0])) frame++;
            var aa:Array = keys[frame] as Array;
            var bb:Array = keys[frame + 1] as Array;
            var t:Number = smooth(Number(aa[0]), Number(bb[0]), time);
            var n:int = aa.length;
            var k:int;
            for (k = 0; k < n; k++) _kv[k] = lerp(Number(aa[k]), Number(bb[k]), t);
            var pitch:Number = _kv[2];
            var footPitch:Number = _kv[12];
            var forward:Number = aa.length > 13 ? _kv[13] * sc : 0;
            var footClearance:Number = ANKLE_H * Math.cos(footPitch) + 0.208 * Math.sin(footPitch);
            qY(_qRoot, yaw);
            qX(_q, pitch);
            qmul4(_qPelvis, _qRoot, _q);
            _pelvis[0] = x + Math.sin(yaw) * forward;
            _pelvis[1] = groundY + _kv[1] * sc;
            _pelvis[2] = z + Math.cos(yaw) * forward;
            pelvisY = _pelvis[1];
            writeBone(BONE_PELVIS, _qPelvis, _pelvis);
            qX(_q, _kv[3]);
            qmul4(_qChest, _qRoot, _q);
            jointFrom(BONE_PELVIS, BONE_CHEST, _qPelvis, _pelvis, _chest);
            writeBone(BONE_CHEST, _qChest, _chest);
            qX(_q, _kv[4]);
            qmul4(_qa, _qRoot, _q);
            jointFrom(BONE_CHEST, BONE_HEAD, _qChest, _chest, _v);
            writeBone(BONE_HEAD, _qa, _v);
            _front[0] = 0;
            _front[1] = 0;
            _front[2] = 1;
            vapplyQ(_front, _front, _qChest);

            var i:int;
            for (i = 0; i < 2; i++)
            {
                var side:Number = sideOf(i);
                jointFrom(BONE_CHEST, boneUpperArm(i), _qChest, _chest, _shoulder);
                localPoint(_target, side * _kv[7], _kv[5], _kv[6], groundY);
                _pole[0] = side * 0.9;
                _pole[1] = 0.25;
                _pole[2] = -0.5;
                vapplyQ(_pole, _pole, _qRoot);
                limb(boneUpperArm(i), boneForearm(i), _shoulder, _target, UPPER_ARM * sc, (FOREARM + 0.07) * sc,
                    _pole, _front, side * ARM_BIND_ABDUCTION);

                jointFrom(BONE_PELVIS, boneThigh(i), _qPelvis, _pelvis, _hip);
                localPoint(_target, side * GAIT_SPREAD, Math.max(footClearance, _kv[8 + i * 2]), _kv[9 + i * 2], groundY);
                // Knees fold towards the chest, then tuck beneath the hips for
                // the rise. A little outward bend keeps the knees clear of the
                // pavement when the body is lying flat.
                if (kneePole != null)
                {
                    var kp:Array = kneePole as Array;
                    _pole[0] = side * Number(kp[0]);
                    _pole[1] = Number(kp[1]);
                    _pole[2] = Number(kp[2]);
                }
                else
                {
                    _pole[0] = side * 0.45 * Math.sin(pitch);
                    _pole[1] = -0.2 * Math.sin(pitch);
                    _pole[2] = Math.cos(pitch);
                }
                vapplyQ(_pole, _pole, _qRoot);
                var ankle:Vector.<Number> = limb(boneThigh(i), boneShin(i), _hip, _target, THIGH * sc, SHIN * sc,
                    _pole, _front);
                qX(_q, footPitch);
                qmul4(_qa, _qRoot, _q);
                writeFoot(i, ankle, _qa, 0);
            }
        }

        // ------------------------------------------------------------------ falls
        // The ragdoll takes over from the pose the person had, gives the bones
        // back from its points, and the person gets up from however it lies.

        // World positions of the ragdoll's 17 points (51 floats) as the bones
        // stand now
        public function ragdollPoints(out:Vector.<Number>):void
        {
            var a:Vector.<Number> = pose;
            var rb:Vector.<Number> = ragdollBindOf(female);
            var i:int;
            for (i = 0; i < RAGDOLL_COUNT; i++)
            {
                var o4:int = i * 4;
                var b:int = int(rb[o4]) * 8;
                var sc:Number = a[b + 7];
                if (sc == 0) sc = s;
                _q[0] = a[b];
                _q[1] = a[b + 1];
                _q[2] = a[b + 2];
                _q[3] = a[b + 3];
                _v[0] = rb[o4 + 1] * sc;
                _v[1] = rb[o4 + 2] * sc;
                _v[2] = rb[o4 + 3] * sc;
                vapplyQ(_v, _v, _q);
                out[i * 3] = _v[0] + a[b + 4];
                out[i * 3 + 1] = _v[1] + a[b + 5];
                out[i * 3 + 2] = _v[2] + a[b + 6];
            }
        }

        // ...and standing in the bind pose (for the ragdoll's segment lengths)
        public function ragdollBind(out:Vector.<Number>):void
        {
            var rb:Vector.<Number> = ragdollBindOf(female);
            var i:int;
            for (i = 0; i < RAGDOLL_COUNT; i++)
            {
                out[i * 3] = rb[i * 4 + 1] * s;
                out[i * 3 + 1] = rb[i * 4 + 2] * s;
                out[i * 3 + 2] = rb[i * 4 + 3] * s;
            }
        }

        // Bones from the ragdoll's points `x` (world positions, 17 x 3): each
        // bone's frame from the points it spans (its axis, turned by the limb's
        // bend or the frame it hangs from), against the same frame in the bind
        // pose
        public function fromRagdoll(x:Vector.<Number>):void
        {
            var sc:Number = s;
            var frames:Object = ragdollFrames(female);
            var fq:Vector.<Number> = null;
            // pelvis, from the hips & the spine
            ragPoint(x, R_HIP_L, _v);
            ragPoint(x, R_HIP_R, _v2);
            _hip[0] = (_v[0] + _v2[0]) * 0.5;
            _hip[1] = (_v[1] + _v2[1]) * 0.5;
            _hip[2] = (_v[2] + _v2[2]) * 0.5;
            _bx[0] = _v[0] - _v2[0];   // to its left
            _bx[1] = _v[1] - _v2[1];
            _bx[2] = _v[2] - _v2[2];
            ragPoint(x, R_SPINE, _chest);
            _by[0] = _chest[0] - _hip[0];
            _by[1] = _chest[1] - _hip[1];
            _by[2] = _chest[2] - _hip[2];
            vcross3(_fwd, _bx, _by);   // its front
            basisQ(_qPelvis, _by, _fwd);
            qmul4(_qPelvis, _qPelvis, frames["pelvis"] as Vector.<Number>);
            var pj:Vector.<Number> = frames["pelvisJoint"] as Vector.<Number>;
            _pelvis[0] = pj[0] * sc;
            _pelvis[1] = pj[1] * sc;
            _pelvis[2] = pj[2] * sc;
            vapplyQ(_pelvis, _pelvis, _qPelvis);
            _pelvis[0] = _pelvis[0] + _hip[0];
            _pelvis[1] = _pelvis[1] + _hip[1];
            _pelvis[2] = _pelvis[2] + _hip[2];
            writeBone(BONE_PELVIS, _qPelvis, _pelvis);

            // chest & head
            ragPoint(x, R_SHOULDER_L, _v);
            ragPoint(x, R_SHOULDER_R, _v2);
            _ux[0] = _v[0] - _v2[0];   // the shoulders' line, to the left
            _ux[1] = _v[1] - _v2[1];
            _ux[2] = _v[2] - _v2[2];
            ragPoint(x, R_NECK, _knee);
            _by[0] = _knee[0] - _chest[0];
            _by[1] = _knee[1] - _chest[1];
            _by[2] = _knee[2] - _chest[2];
            vcross3(_front, _ux, _by);
            basisQ(_qChest, _by, _front);
            qmul4(_qChest, _qChest, frames["chest"] as Vector.<Number>);
            writeBone(BONE_CHEST, _qChest, _chest);
            ragPoint(x, R_HEAD, _target);
            _by[0] = _target[0] - _knee[0];
            _by[1] = _target[1] - _knee[1];
            _by[2] = _target[2] - _knee[2];
            vcross3(_dir, _ux, _by);
            basisQ(_qa, _by, _dir);
            qmul4(_qa, _qa, frames["head"] as Vector.<Number>);
            writeBone(BONE_HEAD, _qa, _knee);

            // limbs: the upper bone faces the way the joint bends (the lower one
            // bends forward of an arm, behind a thigh), or the body's front
            // while it is straight; the lower bone turns about the upper one's
            // crosswise axis
            var i:int;
            var leg:int;
            for (i = 0; i < 2; i++)
            {
                for (leg = 0; leg < 2; leg++)
                {
                    var root:int = leg != 0 ? (i != 0 ? R_HIP_R : R_HIP_L) : (i != 0 ? R_SHOULDER_R : R_SHOULDER_L);
                    var mid:int = leg != 0 ? (i != 0 ? R_KNEE_R : R_KNEE_L) : (i != 0 ? R_ELBOW_R : R_ELBOW_L);
                    var end:int = leg != 0 ? (i != 0 ? R_ANKLE_R : R_ANKLE_L) : (i != 0 ? R_WRIST_R : R_WRIST_L);
                    var upper:int = leg != 0 ? boneThigh(i) : boneUpperArm(i);
                    var lower:int = leg != 0 ? boneShin(i) : boneForearm(i);
                    ragPoint(x, root, _ra);
                    ragPoint(x, mid, _rb);
                    ragPoint(x, end, _rc);
                    _rd[0] = _ra[0] - _rb[0];
                    _rd[1] = _ra[1] - _rb[1];
                    _rd[2] = _ra[2] - _rb[2];
                    var len:Number = Math.sqrt(_rd[0] * _rd[0] + _rd[1] * _rd[1] + _rd[2] * _rd[2]);
                    _bend[0] = _rc[0] - _rb[0];
                    _bend[1] = _rc[1] - _rb[1];
                    _bend[2] = _rc[2] - _rb[2];
                    var bd:Number = _bend[0] * _rd[0] + _bend[1] * _rd[1] + _bend[2] * _rd[2];
                    var ll:Number = len * len;
                    if (ll == 0) ll = 1;
                    _bend[0] = _bend[0] - _rd[0] * bd / ll;
                    _bend[1] = _bend[1] - _rd[1] * bd / ll;
                    _bend[2] = _bend[2] - _rd[2] * bd / ll;
                    if (leg != 0)
                    {
                        _bend[0] = -_bend[0];
                        _bend[1] = -_bend[1];
                        _bend[2] = -_bend[2];
                    }
                    var bodyX:Number;
                    var bodyY:Number;
                    var bodyZ:Number;
                    if (leg != 0)
                    {
                        bodyX = _fwd[0];
                        bodyY = _fwd[1];
                        bodyZ = _fwd[2];
                    }
                    else
                    {
                        bodyX = _front[0];
                        bodyY = _front[1];
                        bodyZ = _front[2];
                    }
                    var bl:Number = Math.sqrt(bodyX * bodyX + bodyY * bodyY + bodyZ * bodyZ);
                    if (bl == 0) bl = 1;
                    var bs:Number = (0.08 * len) / bl;
                    _bend[0] = _bend[0] + bodyX * bs;
                    _bend[1] = _bend[1] + bodyY * bs;
                    _bend[2] = _bend[2] + bodyZ * bs;
                    basisQ(_qUpper, _rd, _bend);
                    _pole[0] = 1;   // the upper bone's crosswise axis
                    _pole[1] = 0;
                    _pole[2] = 0;
                    vapplyQ(_pole, _pole, _qUpper);
                    if (leg != 0) fq = (frames["thigh"] as Array)[i] as Vector.<Number>;
                    else fq = (frames["upperArm"] as Array)[i] as Vector.<Number>;
                    qmul4(_qUpper, _qUpper, fq);
                    writeBone(upper, _qUpper, _ra);
                    _rd[0] = _rb[0] - _rc[0];
                    _rd[1] = _rb[1] - _rc[1];
                    _rd[2] = _rb[2] - _rc[2];
                    vcross3(_bend, _pole, _rd);
                    basisQ(_q2, _rd, _bend);
                    if (leg != 0) fq = (frames["shin"] as Array)[i] as Vector.<Number>;
                    else fq = (frames["forearm"] as Array)[i] as Vector.<Number>;
                    qmul4(_q2, _q2, fq);
                    writeBone(lower, _q2, _rb);
                    if (leg != 0)
                    {
                        // the foot from the ankle to the toes, square to the
                        // shin's crosswise axis
                        ragPoint(x, i != 0 ? R_TOE_R : R_TOE_L, _ra);
                        _dir[0] = _ra[0] - _rc[0];
                        _dir[1] = _ra[1] - _rc[1];
                        _dir[2] = _ra[2] - _rc[2];
                        vcross3(_bend, _dir, _pole);
                        basisQ(_qa, _bend, _dir);
                        qmul4(_qa, _qa, frames["foot"] as Vector.<Number>);
                        writeBone(boneFoot(i), _qa, _rc);
                        writeBone(boneToe(i), _qa, _ra);
                    }
                }
            }
            posed = true;
        }

        // Getting up off the ground where it lies at (x, z), facing `yaw` (head
        // first face down, feet first face up), `time` into `keys` (PRONE_RISE
        // or SUPINE_RISE)
        public function rise(time:Number, x:Number, z:Number, yaw:Number, groundY:Number, keys:Object):void
        {
            this.x = x;
            this.z = z;
            this.yaw = yaw;
            vx = 0;
            vz = 0;
            tvx = 0;
            tvz = 0;
            speed = 0;
            gait = 0;
            run = 0;
            sprint = 0;
            placed = true;
            posed = true;
            var poses:Array = keys["poses"] as Array;
            if (poses == null) poses = keys["keys"] as Array;
            if (poses == null) poses = keys as Array;
            solveRise(time, groundY, poses, keys["kneePole"]);
        }

        // Blend the bones towards pose `from` (a copy of an earlier pose) by w:
        // rotations and joint positions
        public function blendPose(from:Vector.<Number>, w:Number):void
        {
            var a:Vector.<Number> = pose;
            var j:Vector.<Number> = bind;
            var b:int;
            for (b = 0; b < BONE_COUNT; b++)
            {
                var o:int = b * 8;
                var k:int = b * 3;
                var sc:Number = a[o + 7];
                if (sc == 0) sc = s;
                _q[0] = a[o];
                _q[1] = a[o + 1];
                _q[2] = a[o + 2];
                _q[3] = a[o + 3];
                _q2[0] = from[o];
                _q2[1] = from[o + 1];
                _q2[2] = from[o + 2];
                _q2[3] = from[o + 3];
                _v[0] = j[k] * sc;
                _v[1] = j[k + 1] * sc;
                _v[2] = j[k + 2] * sc;
                vapplyQ(_v, _v, _q);
                _v[0] = _v[0] + a[o + 4];
                _v[1] = _v[1] + a[o + 5];
                _v[2] = _v[2] + a[o + 6];
                _knee[0] = j[k] * sc;
                _knee[1] = j[k + 1] * sc;
                _knee[2] = j[k + 2] * sc;
                vapplyQ(_knee, _knee, _q2);
                _knee[0] = _knee[0] + from[o + 4];
                _knee[1] = _knee[1] + from[o + 5];
                _knee[2] = _knee[2] + from[o + 6];
                _v[0] = _v[0] + (_knee[0] - _v[0]) * w;
                _v[1] = _v[1] + (_knee[1] - _v[1]) * w;
                _v[2] = _v[2] + (_knee[2] - _v[2]) * w;
                qslerp(_q, _q, _q2, w);
                writeBone(b, _q, _v);
            }
        }

        // Bones of the whole body from the feet, pelvis and gait state (world
        // space)
        public function solve():void
        {
            var sc:Number = s;
            var g:Number = gait;
            var runN:Number = run;
            var sprintN:Number = sprint;
            var airB:Number = airBlend;
            var sinY:Number = Math.sin(yaw);
            var cosY:Number = Math.cos(yaw);
            var idle:Number = (1 - g) * (1 - airB);
            var fwdLean:Number = 1 - 1.15 * back;
            setPelvisRotation();
            _pelvis[0] = x + cosY * sway;
            _pelvis[1] = pelvisY;
            _pelvis[2] = z - sinY * sway;
            writeBone(BONE_PELVIS, _qPelvis, _pelvis);

            // Solve legs first so actual world knee & ankle separation drives
            // zero-lag contralateral arm & chest motion
            var kneeSplit:Number = 0;
            var ankleSplit:Number = 0;
            var i:int;
            var o:int;
            for (i = 0; i < 2; i++)
            {
                o = i * FOOT_STRIDE;
                var footYaw:Number = feet[o + F_SWING] != 0 ? feet[o + F_SWING_YAW] : feet[o + F_YAW];
                jointFrom(BONE_PELVIS, boneThigh(i), _qPelvis, _pelvis, _hip);
                _target[0] = feet[o + F_AX];
                _target[1] = feet[o + F_AY];
                _target[2] = feet[o + F_AZ];
                var ankle:Vector.<Number> = solveLeg(i, _hip, _target, footYaw);
                var sign:Number = i == 0 ? 1 : -1;
                kneeSplit = kneeSplit + sign * ((_knee[0] - x) * sinY + (_knee[2] - z) * cosY);
                ankleSplit = ankleSplit + sign * ((ankle[0] - x) * sinY + (ankle[2] - z) * cosY);
                var pitch:Number = feet[o + F_PITCH];
                var toe:Number = feet[o + F_TOE];
                if (feet[o + F_SWING] != 0 || (wasAirborne && airB > 0.05))
                {
                    var shinFwd:Number = (_knee[0] - ankle[0]) * Math.sin(footYaw) + (_knee[2] - ankle[2]) * Math.cos(footYaw);
                    var shinPitch:Number = Math.atan2(shinFwd, _knee[1] - ankle[1]);
                    if (feet[o + F_SWING] != 0)
                    {
                        var w:Number = feet[o + F_W];
                        var followW:Number = Math.sin(Math.PI * w) * (0.5 + 0.5 * runN) * (1 - 0.55 * back);
                        var naturalPitch:Number = shinPitch * 0.9 + 0.12 * runN * (1 - back);
                        pitch = lerp(pitch, naturalPitch, followW);
                        pitch = Math.max(shinPitch - 0.42, Math.min(shinPitch + 0.6, pitch));
                    }
                    else
                    {
                        var airClear:Number = smooth(0.06 * sc, 0.22 * sc, ankle[1] - (feet[o + F_PY] + ANKLE_H * sc));
                        var airNatural:Number = Math.max(shinPitch - 0.36, Math.min(shinPitch + 0.68, pitch + shinPitch * 0.45));
                        pitch = lerp(pitch, airNatural, airB * airClear);
                    }
                }
                qY(_qa, footYaw);
                qX(_q, pitch);
                qmul4(_qa, _qa, _q);
                writeFoot(i, ankle, _qa, toe);
            }
            thighSplit = clampAbs(0.62 * (kneeSplit / (THIGH * sc)) + 0.38 * (ankleSplit / (0.62 * sc)), 1.35);

            // Chest counter-rotates against the pelvis and leans athletically
            // into the walk/run/landing; the head stays level
            var vyNorm:Number = clampAbs(airVel / (5.2 * sc), 1.25);
            var jumpProg:Number = clamp01(0.5 - 0.5 * clampAbs(vyNorm, 1));
            // rises briskly on launch, sweeps down through descent
            var ascentArc:Number = Math.sin(Math.PI * Math.pow(jumpProg, 0.54));
            var descendReach:Number = smooth(0.32, 0.92, jumpProg);
            var prepSquat:Number = smooth(0, 0.78, jumpPrep) * (1 - 0.55 * smooth(0.82, 1, jumpPrep));
            var prepBackswing:Number = Math.sin(Math.PI * smooth(0, 0.88, jumpPrep)) * (1 - 0.55 * runN);
            var prepDrive:Number = smooth(0.7, 1, jumpPrep) * (1 - 0.55 * runN);
            var landNorm:Number = landDrop / sc;
            var breathe:Number = Math.sin(time * 1.7) * 0.008 * idle;
            var chestLean:Number = 0.012 + (0.018 * g + (0.065 + 0.035 * sprintN) * runN) * fwdLean
                + 0.2 * prepSquat * (1 - 0.5 * runN) - 0.07 * airB * clamp01(vyNorm) + 1.15 * landNorm;
            qcopy4(_qChest, _qPelvis);
            qY(_q, -1.75 * pelvisYaw);
            qmul4(_qChest, _qChest, _q);
            qX(_q, chestLean + breathe);
            qmul4(_qChest, _qChest, _q);
            qZ(_q, -0.8 * pelvisRoll);
            qmul4(_qChest, _qChest, _q);
            jointFrom(BONE_PELVIS, BONE_CHEST, _qPelvis, _pelvis, _chest);
            writeBone(BONE_CHEST, _qChest, _chest);
            var look:Number = Math.sin(time * 0.37 + seed) * 0.22 * idle * idle;
            var headPitch:Number = 0.015 * idle - 0.02 * runN * (1 - back) - 0.16 * prepSquat
                - 0.04 * airB * clamp01(vyNorm) - 0.38 * landNorm;
            qY(_qa, yaw + headTurn + look);
            qX(_q, headPitch);
            qmul4(_qa, _qa, _q);
            jointFrom(BONE_CHEST, BONE_HEAD, _qChest, _chest, _v);
            writeBone(BONE_HEAD, _qa, _v);

            // Arms: relaxed symmetric pendulum in walk; energetic
            // "cheek-to-hip-pocket" pump in run; backswing -> upward punch ->
            // open downward sweep in jumps (or contralateral hurdle sail in
            // running jumps); soft counterweight on landing
            var armSignal:Number = lerp(arm, thighSplit, 0.65 * g);
            var armScale:Number = armSwing * Math.max(g, 0.35 * smooth(0.4, 2.2, Math.abs(yawRate)));
            var fwdRun:Number = runN * (1 - 0.6 * back);
            var moveJump:Number = smooth(0.75, 3.3, speed) * (1 - 0.45 * back);
            var backScale:Number = 1 - 0.42 * back;
            for (i = 0; i < 2; i++)
            {
                var side:Number = sideOf(i);
                var drive:Number = -side * armSignal * armScale;
                var posD:Number = 0.5 * (drive + Math.sqrt(drive * drive + 0.015));
                var negD:Number = posD - drive;
                var walkFlex:Number = drive * 0.46;
                var runFlex:Number = -0.03 + posD * (0.58 + 0.1 * sprintN) - negD * (0.64 + 0.12 * sprintN);
                var prepArmFlex:Number = (-0.52 * prepBackswing + 0.42 * prepDrive) * backScale;
                var landArmFlex:Number = landNorm * 0.78 * (1 - 0.65 * runN) * (1 - 0.5 * back);
                var groundFlex:Number = lerp(walkFlex, runFlex, fwdRun) + idle * 0.01 + prepArmFlex + landArmFlex;

                var oppLead:Number = -side * jumpLead;
                // Standing/walking jump: explosive upward punch on launch
                // (`prepDrive -> launchUp`), peaking early in ascent before
                // sweeping open and down beside the hips through apex and
                // descent (no horizontal mid-air hold!)
                var launchUp:Number = 1 - smooth(0.06, 0.56, jumpProg);
                var jumpStandFlex:Number = ((0.64 * launchUp + 0.16 * ascentArc) * (1 - descendReach)
                    - 0.18 * descendReach) * backScale;
                // Running jump: contralateral hurdle lift on ascent, smoothly
                // counter-swinging into landing stride on descent
                var jumpRunFlex:Number = oppLead > 0
                    ? lerp(0.88, 0.22, descendReach)
                    : lerp(-0.56, -0.14, descendReach);
                var airFlex:Number = lerp(jumpStandFlex, jumpRunFlex, moveJump);
                var flex:Number = lerp(groundFlex, airFlex, airB);

                var jumpAbd:Number = 0.14 + 0.2 * Math.sin(Math.PI * jumpProg)
                    + (oppLead < 0 ? 0.08 * moveJump : 0);
                var abduction:Number = 0.095 + (girth - 1) * 0.35 + runN * (0.06 + 0.03 * sprintN)
                    + back * runN * 0.05 + 0.1 * prepSquat + airB * jumpAbd + landNorm * 1.65;
                var crossIn:Number = -side * ((0.05 * g + (0.16 + 0.08 * sprintN) * fwdRun) * Math.min(1.1, posD) * (1 - airB)
                    + (0.1 * (1 - moveJump) + 0.18 * moveJump) * airB * Math.max(0, airFlex));
                jointFrom(BONE_CHEST, boneUpperArm(i), _qChest, _chest, _shoulder);
                qcopy4(_qUpper, _qChest);
                qZ(_q, side * (abduction - ARM_BIND_ABDUCTION));
                qmul4(_qUpper, _qUpper, _q);
                qY(_q, crossIn);
                qmul4(_qUpper, _qUpper, _q);
                qX(_q, -flex);
                qmul4(_qUpper, _qUpper, _q);
                writeBone(boneUpperArm(i), _qUpper, _shoulder);

                var walkElbow:Number = 0.14 * idle + 0.075 * g + 0.42 * posD;
                var runElbow:Number = (1.14 + 0.08 * sprintN) + posD * (0.38 + 0.1 * sprintN) - negD * 0.1;
                var prepElbow:Number = 0.42 * prepBackswing + 1.15 * prepDrive;
                var groundElbow:Number = lerp(walkElbow, runElbow, fwdRun) + prepElbow + landNorm * 1.95 * (1 - 0.65 * runN);
                var standAirElbow:Number = (1.28 * launchUp + 0.48 * ascentArc) * (1 - 0.8 * descendReach) + 0.2 * descendReach;
                var runAirElbow:Number = oppLead > 0 ? lerp(1.38, 1.1, descendReach) : lerp(0.95, 1.08, descendReach);
                var airElbow:Number = lerp(standAirElbow, runAirElbow, moveJump);
                var elbow:Number = lerp(groundElbow, airElbow, airB);
                jointFrom(boneUpperArm(i), boneForearm(i), _qUpper, _shoulder, _v);
                qX(_q, -elbow);
                qmul4(_q2, _qUpper, _q);
                writeBone(boneForearm(i), _q2, _v);
            }
        }

        // ------------------------------------------------------------- helpers

        // Standing foot placed at (x, z) heading yaw -> the ground point under
        // its ankle, out = [x, 0, z]
        private function restPoint(i:int, x:Number, z:Number, yaw:Number, out:Vector.<Number>):void
        {
            var d:Number = sideOf(i) * GAIT_SPREAD * s;
            out[0] = x + Math.cos(yaw) * d;
            out[1] = 0;
            out[2] = z - Math.sin(yaw) * d;
        }

        // Ankle of the planted foot, pitched by `pitch` about the heel or the
        // toe joint
        private function plant(i:int, pitch:Number, toePivot:Boolean):void
        {
            var o:int = i * FOOT_STRIDE;
            ankleAt(feet[o + F_PX], feet[o + F_PY], feet[o + F_PZ], feet[o + F_YAW], pitch, toePivot, s, _v);
            feet[o + F_AX] = _v[0];
            feet[o + F_AY] = _v[1];
            feet[o + F_AZ] = _v[2];
            feet[o + F_PITCH] = pitch;
        }

        // A point given in the person's frame (metres before scaling), on the
        // ground under it
        private function localPoint(out:Vector.<Number>, lx:Number, ly:Number, lz:Number, groundY:Number):void
        {
            var sc:Number = s;
            out[0] = lx * sc;
            out[1] = ly * sc;
            out[2] = lz * sc;
            vapplyQ(out, out, _qRoot);
            out[0] = out[0] + x;
            out[1] = out[1] + groundY;
            out[2] = out[2] + z;
        }

        private function ragPoint(x:Vector.<Number>, idx:int, out:Vector.<Number>):void
        {
            out[0] = x[idx * 3];
            out[1] = x[idx * 3 + 1];
            out[2] = x[idx * 3 + 2];
        }

        // ------------------------------------------------------------ statics

        // Ankle of a foot standing at ground point (px, py, pz) heading `yaw`,
        // pitched by `pitch` about `pivot` (heel or toe joint, from the ankle)
        // for a person of scale s
        private static function ankleAt(px:Number, py:Number, pz:Number, yaw:Number, pitch:Number,
                                        toePivot:Boolean, sc:Number, out:Vector.<Number>):void
        {
            var pyl:Number = (toePivot ? TOE_JOINT_Y : HEEL_Y) * sc;
            var pzl:Number = (toePivot ? TOE_JOINT_Z : HEEL_Z) * sc;
            var cp:Number = Math.cos(pitch);
            var sp:Number = Math.sin(pitch);
            var fwd:Number = pzl - pyl * sp - pzl * cp;
            out[0] = px + Math.sin(yaw) * fwd;
            out[1] = py + pyl + ANKLE_H * sc - pyl * cp + pzl * sp;
            out[2] = pz + Math.cos(yaw) * fwd;
        }

        // Highest a hip at (hx, hz) can be with a leg of length `reach` down to
        // the ankle at (ax, ay, az)
        private static function reachTop(ax:Number, ay:Number, az:Number, hx:Number, hz:Number, reach:Number):Number
        {
            var dx:Number = ax - hx;
            var dz:Number = az - hz;
            return ay + Math.sqrt(Math.max(0, reach * reach - (dx * dx + dz * dz)));
        }

        // Polynomial smooth minimum: blends two pelvis-height limits over k
        private static function smin(a:Number, b:Number, k:Number):Number
        {
            var h:Number = Math.max(k - Math.abs(a - b), 0) / k;
            return Math.min(a, b) - h * h * k * 0.25;
        }

        private static function wrap(a:Number):Number
        {
            return a - Math.round(a / (Math.PI * 2)) * Math.PI * 2;
        }

        private static function clamp01(v:Number):Number
        {
            return v < 0 ? 0 : (v > 1 ? 1 : v);
        }

        private static function clampAbs(v:Number, m:Number):Number
        {
            return v < -m ? -m : (v > m ? m : v);
        }

        private static function smooth(e0:Number, e1:Number, v:Number):Number
        {
            var t:Number = clamp01((v - e0) / (e1 - e0));
            return t * t * (3 - 2 * t);
        }

        private static function lerp(a:Number, b:Number, t:Number):Number
        {
            return a + (b - a) * t;
        }

        // share of the way a first-order lag covers in dt
        private static function ease(dt:Number, tau:Number):Number
        {
            return 1 - Math.exp(-dt / tau);
        }

        private static function syncEase(dt:Number):void
        {
            if (dt == _easeDt) return;
            _easeDt = dt;
            _e03 = ease(dt, 0.03);
            _e045 = ease(dt, 0.045);
            _e07 = ease(dt, GAIT_ARM_LAG);
            _e10 = ease(dt, 0.1);
            _e12 = ease(dt, 0.12);
            _e15 = ease(dt, 0.15);
            _e22 = ease(dt, 0.22);
            _e35 = ease(dt, 0.35);
        }

        private static function signOf(v:Number):Number
        {
            return v < 0 ? -1 : (v > 0 ? 1 : 0);
        }

        // A hash in [0, 1) of a seed (random.js prand; the reference passes no
        // z or k here, so the two extra terms are zero)
        private static function prand(x:Number):Number
        {
            var sn:Number = Math.sin(x * 12.9898) * 43758.5453;
            return sn - Math.floor(sn);
        }

        // Limb bone indices of side i (0 left, 1 right): thighs/shins/feet/toes
        // are 4 apart, upper arms/forearms 2 apart
        private static function boneUpperArm(i:int):int
        {
            return BONE_UPPER_ARM_L + i * 2;
        }

        private static function boneForearm(i:int):int
        {
            return BONE_FOREARM_L + i * 2;
        }

        private static function boneThigh(i:int):int
        {
            return BONE_THIGH_L + i * 4;
        }

        private static function boneShin(i:int):int
        {
            return BONE_SHIN_L + i * 4;
        }

        private static function boneFoot(i:int):int
        {
            return BONE_FOOT_L + i * 4;
        }

        private static function boneToe(i:int):int
        {
            return BONE_TOE_L + i * 4;
        }

        // left (+X), right (-X)
        private static function sideOf(i:int):Number
        {
            return i == 0 ? 1 : -1;
        }

        // ------------------------------------------------------ skeleton bind

        private static function bindOf(female:Boolean):Vector.<Number>
        {
            if (_bindM == null)
            {
                _bindM = bindJoints(false);
                _bindF = bindJoints(true);
            }
            return female ? _bindF : _bindM;
        }

        // Bind pose joints, metres, a 1.75 m person at the origin facing +Z:
        // [x, y, z] per bone, flat (BONE_COUNT * 3 numbers)
        private static function bindJoints(female:Boolean):Vector.<Number>
        {
            var sx:Number = female ? 0.165 : 0.185;
            var sy:Number = female ? 1.415 : 1.43;
            var sz:Number = -0.015;
            var ax:Number = Math.sin(ARM_BIND_ABDUCTION) * UPPER_ARM;
            var ay:Number = -Math.cos(ARM_BIND_ABDUCTION) * UPPER_ARM;
            var j:Vector.<Number> = new Vector.<Number>(BONE_COUNT * 3, true);
            j[BONE_PELVIS * 3] = 0;
            j[BONE_PELVIS * 3 + 1] = PELVIS_Y;
            j[BONE_PELVIS * 3 + 2] = 0;
            j[BONE_CHEST * 3] = 0;
            j[BONE_CHEST * 3 + 1] = 1.12;
            j[BONE_CHEST * 3 + 2] = -0.01;
            j[BONE_HEAD * 3] = 0;
            j[BONE_HEAD * 3 + 1] = 1.52;
            j[BONE_HEAD * 3 + 2] = -0.012;
            var k:int;
            for (k = 0; k < 2; k++)
            {
                var side:Number = sideOf(k);
                var ua:int = boneUpperArm(k) * 3;
                var fa:int = boneForearm(k) * 3;
                var th:int = boneThigh(k) * 3;
                var sh:int = boneShin(k) * 3;
                var ft:int = boneFoot(k) * 3;
                var tb:int = boneToe(k) * 3;
                j[ua] = side * sx;
                j[ua + 1] = sy;
                j[ua + 2] = sz;
                j[fa] = side * (sx + ax);
                j[fa + 1] = sy + ay;
                j[fa + 2] = sz;
                j[th] = side * HIP_X;
                j[th + 1] = HIP_Y;
                j[th + 2] = 0;
                j[sh] = side * HIP_X;
                j[sh + 1] = ANKLE_H + SHIN;
                j[sh + 2] = 0;
                j[ft] = side * HIP_X;
                j[ft + 1] = ANKLE_H;
                j[ft + 2] = 0;
                j[tb] = side * HIP_X;
                j[tb + 1] = 0.02;
                j[tb + 2] = 0.135;
            }
            return j;
        }

        // The ragdoll's 17 points on the bones they move with, in the bind pose:
        // [bone, x, y, z] per point (joints, but for the head's centre and the
        // wrists)
        private static function ragdollBindOf(female:Boolean):Vector.<Number>
        {
            if (_bindPtsM == null)
            {
                _bindPtsM = ragdollBindPoints(false);
                _bindPtsF = ragdollBindPoints(true);
            }
            return female ? _bindPtsF : _bindPtsM;
        }

        private static function ragdollBindPoints(female:Boolean):Vector.<Number>
        {
            var j:Vector.<Number> = bindOf(female);
            var out:Vector.<Number> = new Vector.<Number>(RAGDOLL_COUNT * 4, true);
            rbAtJoint(out, R_HIP_L, BONE_THIGH_L, j, BONE_THIGH_L);
            rbAtJoint(out, R_HIP_R, BONE_THIGH_R, j, BONE_THIGH_R);
            rbAtJoint(out, R_SPINE, BONE_CHEST, j, BONE_CHEST);
            rbAtJoint(out, R_NECK, BONE_HEAD, j, BONE_HEAD);
            rbSet(out, R_HEAD, BONE_HEAD, 0, 1.63, 0);
            var sa:Number = Math.sin(ARM_BIND_ABDUCTION);
            var ca:Number = Math.cos(ARM_BIND_ABDUCTION);
            var k:int;
            for (k = 0; k < 2; k++)
            {
                var side:Number = sideOf(k);
                var fb:int = boneForearm(k);
                var ex:Number = j[fb * 3];
                var ey:Number = j[fb * 3 + 1];
                var ez:Number = j[fb * 3 + 2];
                var wx:Number = ex + side * sa * FOREARM;
                var wy:Number = ey - ca * FOREARM;
                if (k == 0)
                {
                    rbAtJoint(out, R_SHOULDER_L, boneUpperArm(0), j, boneUpperArm(0));
                    rbAtJoint(out, R_ELBOW_L, fb, j, fb);
                    rbSet(out, R_WRIST_L, fb, wx, wy, ez);
                    rbAtJoint(out, R_KNEE_L, boneShin(0), j, boneShin(0));
                    rbAtJoint(out, R_ANKLE_L, boneFoot(0), j, boneFoot(0));
                    rbAtJoint(out, R_TOE_L, boneToe(0), j, boneToe(0));
                }
                else
                {
                    rbAtJoint(out, R_SHOULDER_R, boneUpperArm(1), j, boneUpperArm(1));
                    rbAtJoint(out, R_ELBOW_R, fb, j, fb);
                    rbSet(out, R_WRIST_R, fb, wx, wy, ez);
                    rbAtJoint(out, R_KNEE_R, boneShin(1), j, boneShin(1));
                    rbAtJoint(out, R_ANKLE_R, boneFoot(1), j, boneFoot(1));
                    rbAtJoint(out, R_TOE_R, boneToe(1), j, boneToe(1));
                }
            }
            return out;
        }

        private static function rbAtJoint(out:Vector.<Number>, idx:int, bone:int, j:Vector.<Number>, jointBone:int):void
        {
            out[idx * 4] = bone;
            out[idx * 4 + 1] = j[jointBone * 3];
            out[idx * 4 + 2] = j[jointBone * 3 + 1];
            out[idx * 4 + 3] = j[jointBone * 3 + 2];
        }

        private static function rbSet(out:Vector.<Number>, idx:int, bone:int, px:Number, py:Number, pz:Number):void
        {
            out[idx * 4] = bone;
            out[idx * 4 + 1] = px;
            out[idx * 4 + 2] = py;
            out[idx * 4 + 3] = pz;
        }

        // The bind pose's bone frames as fromRagdoll() makes them (inverted, to
        // take them out of the frames it finds), and the pelvis joint from the
        // hips' midpoint
        private static function ragdollFrames(female:Boolean):Object
        {
            if (female)
            {
                if (_ragFramesF == null) _ragFramesF = buildRagdollFrames(true);
                return _ragFramesF;
            }
            if (_ragFramesM == null) _ragFramesM = buildRagdollFrames(false);
            return _ragFramesM;
        }

        private static function buildRagdollFrames(f:Boolean):Object
        {
            var pts:Vector.<Number> = ragdollBindOf(f);
            // the 17 points' bind positions, in metres
            var p:Vector.<Number> = new Vector.<Number>(RAGDOLL_COUNT * 3, true);
            var i:int;
            for (i = 0; i < RAGDOLL_COUNT; i++)
            {
                p[i * 3] = pts[i * 4 + 1];
                p[i * 3 + 1] = pts[i * 4 + 2];
                p[i * 3 + 2] = pts[i * 4 + 3];
            }
            var hip:Vector.<Number> = new Vector.<Number>(3, true);
            var up:Vector.<Number> = new Vector.<Number>(3, true);
            var fr:Vector.<Number> = new Vector.<Number>(3, true);
            var across:Vector.<Number> = new Vector.<Number>(3, true);
            var down:Vector.<Number> = new Vector.<Number>(3, true);
            var front:Vector.<Number> = new Vector.<Number>(3, true);
            front[0] = 0;
            front[1] = 0;
            front[2] = 1;
            var out:Object = {};

            hip[0] = (p[R_HIP_L * 3] + p[R_HIP_R * 3]) * 0.5;
            hip[1] = (p[R_HIP_L * 3 + 1] + p[R_HIP_R * 3 + 1]) * 0.5;
            hip[2] = (p[R_HIP_L * 3 + 2] + p[R_HIP_R * 3 + 2]) * 0.5;
            // spine up and the hips' line
            fr[0] = p[R_HIP_L * 3] - p[R_HIP_R * 3];
            fr[1] = p[R_HIP_L * 3 + 1] - p[R_HIP_R * 3 + 1];
            fr[2] = p[R_HIP_L * 3 + 2] - p[R_HIP_R * 3 + 2];
            up[0] = p[R_SPINE * 3] - hip[0];
            up[1] = p[R_SPINE * 3 + 1] - hip[1];
            up[2] = p[R_SPINE * 3 + 2] - hip[2];
            vcross3(down, fr, up);
            out["pelvis"] = frameInv(up, down);
            // the pelvis joint, from the hips' midpoint
            var jb:Vector.<Number> = bindOf(f);
            var pj:Vector.<Number> = new Vector.<Number>(3, true);
            pj[0] = jb[BONE_PELVIS * 3] - hip[0];
            pj[1] = jb[BONE_PELVIS * 3 + 1] - hip[1];
            pj[2] = jb[BONE_PELVIS * 3 + 2] - hip[2];
            out["pelvisJoint"] = pj;

            // shoulders' line, chest up, head up
            bindDelta(p, R_SHOULDER_L, R_SHOULDER_R, across);
            bindDelta(p, R_NECK, R_SPINE, up);
            vcross3(fr, across, up);
            out["chest"] = frameInv(up, fr);
            bindDelta(p, R_HEAD, R_NECK, up);
            vcross3(fr, across, up);
            out["head"] = frameInv(up, fr);

            var upperArm:Array = [];
            var forearm:Array = [];
            var thigh:Array = [];
            var shin:Array = [];
            var leg:int;
            for (i = 0; i < 2; i++)
            {
                for (leg = 0; leg < 2; leg++)
                {
                    var r0:int = leg != 0 ? (i != 0 ? R_HIP_R : R_HIP_L) : (i != 0 ? R_SHOULDER_R : R_SHOULDER_L);
                    var m0:int = leg != 0 ? (i != 0 ? R_KNEE_R : R_KNEE_L) : (i != 0 ? R_ELBOW_R : R_ELBOW_L);
                    var e0:int = leg != 0 ? (i != 0 ? R_ANKLE_R : R_ANKLE_L) : (i != 0 ? R_WRIST_R : R_WRIST_L);
                    bindDelta(p, r0, m0, up);
                    var qUp:Vector.<Number> = frameOf(up, front);
                    across[0] = 1;
                    across[1] = 0;
                    across[2] = 0;
                    vapplyQ(across, across, qUp);
                    bindDelta(p, m0, e0, down);
                    vcross3(fr, across, down);
                    var qUpInv:Vector.<Number> = new Vector.<Number>(4, true);
                    qcopy4(qUpInv, qUp);
                    qUpInv[0] = -qUpInv[0];
                    qUpInv[1] = -qUpInv[1];
                    qUpInv[2] = -qUpInv[2];
                    var qLoInv:Vector.<Number> = frameInv(down, fr);
                    if (leg != 0)
                    {
                        thigh[i] = qUpInv;
                        shin[i] = qLoInv;
                    }
                    else
                    {
                        upperArm[i] = qUpInv;
                        forearm[i] = qLoInv;
                    }
                    if (leg != 0 && i == 0)
                    {
                        // the left foot: from the ankle to the toes
                        bindDelta(p, R_TOE_L, R_ANKLE_L, up);
                        vcross3(fr, up, across);
                        out["foot"] = frameInv(fr, up);
                    }
                }
            }
            out["upperArm"] = upperArm;
            out["forearm"] = forearm;
            out["thigh"] = thigh;
            out["shin"] = shin;
            return out;
        }

        private static function bindDelta(p:Vector.<Number>, a:int, b:int, out:Vector.<Number>):void
        {
            out[0] = p[a * 3] - p[b * 3];
            out[1] = p[a * 3 + 1] - p[b * 3 + 1];
            out[2] = p[a * 3 + 2] - p[b * 3 + 2];
        }

        // basis(up, front) as a fresh quaternion
        private static function frameOf(up:Vector.<Number>, front:Vector.<Number>):Vector.<Number>
        {
            var q:Vector.<Number> = new Vector.<Number>(4, true);
            basisQ(q, up, front);
            return q;
        }

        // ... and its inverse (the conjugate, for unit quaternions)
        private static function frameInv(up:Vector.<Number>, front:Vector.<Number>):Vector.<Number>
        {
            var q:Vector.<Number> = frameOf(up, front);
            q[0] = -q[0];
            q[1] = -q[1];
            q[2] = -q[2];
            return q;
        }

        // ------------------------------------------------------------- bike riding

        // Reference pedestrians.js:2609-2656 (PersonRig.ride): the pose while riding
        // the batch-25 player bicycle. `root` (the reference bike frame Object3D)
        // is replaced by the frame world pose: position (bx, by, bz) and the frame
        // quaternion qY(heading) * qZ(lean) — the same transform PlayerRender puts
        // on every bike part. Frame dimensions are the reference bikeFrame
        // (controllers.js:778-784: seat (0,0.98,-0.28), bars (0,0.98,0.4),
        // gripHalf 0.22, bracket (0,0.34,-0.145), crankLength 0.17).
        // Also records the head pose (for the helmet box the renderer draws).
        public var headPosition:Vector.<Number> = new Vector.<Number>(3, true);
        public var headQuaternion:Vector.<Number> = new Vector.<Number>(4, true);

        public function ride(bx:Number, by:Number, bz:Number, heading:Number, lean:Number, crank:Number):void
        {
            var sc:Number = s;
            var qRoot:Vector.<Number> = _qRoot;
            qY(qRoot, heading);
            qZ(_qa, lean);
            qmul4(qRoot, qRoot, _qa);
            qnormalize(qRoot);
            gait = 0;
            run = 0;

            // Pelvis on the saddle, leaning forward; chest further forward, head up looking ahead
            qX(_qPelvis, 0.42);
            qmul4(_qPelvis, qRoot, _qPelvis);
            _pelvis[0] = 0;
            _pelvis[1] = 0.98 + 0.055 * sc;
            _pelvis[2] = -0.28 + 0.03;
            vapplyQ(_pelvis, _pelvis, qRoot);
            _pelvis[0] = _pelvis[0] + bx;
            _pelvis[1] = _pelvis[1] + by;
            _pelvis[2] = _pelvis[2] + bz;
            writeBone(BONE_PELVIS, _qPelvis, _pelvis);
            qX(_q, 0.2);
            qmul4(_qChest, _qPelvis, _q);
            jointFrom(BONE_PELVIS, BONE_CHEST, _qPelvis, _pelvis, _chest);
            writeBone(BONE_CHEST, _qChest, _chest);
            qX(_q, -0.12);
            qmul4(_qa, qRoot, _q);
            jointFrom(BONE_CHEST, BONE_HEAD, _qChest, _chest, _v);
            writeBone(BONE_HEAD, _qa, _v);
            headPosition[0] = _v[0];
            headPosition[1] = _v[1];
            headPosition[2] = _v[2];
            headQuaternion[0] = _qa[0];
            headQuaternion[1] = _qa[1];
            headQuaternion[2] = _qa[2];
            headQuaternion[3] = _qa[3];

            // Hands on the grips (elbows out & down), feet on the pedals (knees over the feet)
            _fwd[0] = 0;
            _fwd[1] = 0;
            _fwd[2] = 1;
            vapplyQ(_fwd, _fwd, qRoot);
            yaw = Math.atan2(_fwd[0], _fwd[2]);
            var i:int;
            for (i = 0; i < 2; i++)
            {
                var side:Number = i == 0 ? 1 : -1;
                var ua:int = BONE_UPPER_ARM_L + i * 2;
                var fa:int = BONE_FOREARM_L + i * 2;
                var th:int = BONE_THIGH_L + i * 4;
                jointFrom(BONE_CHEST, ua, _qChest, _chest, _shoulder);
                _target[0] = side * 0.22;
                _target[1] = 0.98 + 0.02;
                _target[2] = 0.4 - 0.07;
                vapplyQ(_target, _target, qRoot);
                _target[0] = _target[0] + bx;
                _target[1] = _target[1] + by;
                _target[2] = _target[2] + bz;
                _pole[0] = side * 0.6;
                _pole[1] = -1;
                _pole[2] = -0.4;
                vapplyQ(_pole, _pole, qRoot);
                limb(ua, fa, _shoulder, _target, UPPER_ARM * sc, (FOREARM + 0.07) * sc, _pole, _fwd, side * ARM_BIND_ABDUCTION);

                // pedals go round bottom, back, top, front as `crank` grows (pedalling forwards)
                var a:Number = crank + (i == 0 ? 0 : Math.PI);
                var footPitch:Number = 0.16 + 0.16 * Math.cos(a) - 0.1 * Math.sin(a);
                qX(_q2, footPitch);
                // ball of the foot on the pedal: ankle = pedal - R * (ball offset from the ankle)
                // TOE_JOINT = (0, 0.02 - ANKLE_H, 0.135)
                _v2[0] = 0;
                _v2[1] = (0.02 - ANKLE_H) * sc - 0.012;
                _v2[2] = 0.135 * sc * 0.85;
                vapplyQ(_v2, _v2, _q2);
                _target[0] = side * 0.1 - _v2[0];
                _target[1] = 0.34 - Math.cos(a) * 0.17 - _v2[1];
                _target[2] = -0.145 - Math.sin(a) * 0.17 - _v2[2];
                vapplyQ(_target, _target, qRoot);
                _target[0] = _target[0] + bx;
                _target[1] = _target[1] + by;
                _target[2] = _target[2] + bz;
                jointFrom(BONE_PELVIS, th, _qPelvis, _pelvis, _hip);
                var ankle:Vector.<Number> = solveLeg(i, _hip, _target, yaw);
                qX(_q, footPitch);
                qmul4(_qa, qRoot, _q);
                writeFoot(i, ankle, _qa, 0);
            }
        }

        // --------------------------------------------------- appearance (seeded)

        /**
         * A person's look, worked out once from the seed and packed into the 3
         * appearance vec4s of the pose buffer (other files' shaders only unpack
         * the colours each body part needs):
         *   0: skin, hair, top, shirt colours;
         *   1: trousers, accent (tie, stripes or print), shoe upper, sole colours;
         *   2: hem height, bare-leg height (-1: covered legs), outfit code, flags
         */
        public static function personAppearance(seed:Number, female:Boolean):Vector.<Number>
        {
            var f:int = female ? 1 : 0;
            var topRoll:Number = prand(seed + 89);
            var top:int = topRoll < 0.24 ? TOP_TEE : (topRoll < 0.46 ? TOP_KNIT : (topRoll < 0.7 ? TOP_ZIP : TOP_TAILORED));
            var tee:Boolean = top == TOP_TEE;
            var knit:Boolean = top == TOP_KNIT;
            var tailored:Boolean = top == TOP_TAILORED;
            var shorts:Boolean = tee && prand(seed + 97) < 0.38;
            var jeans:Boolean = !shorts && prand(seed + 53) < (tailored ? 0.18 : 0.5);
            var beard:int = f != 0 ? 0 : (prand(seed + 13) < 0.15 ? 2 : (prand(seed + 13) < 0.34 ? 1 : 0));
            var glasses:int = prand(seed + 37) < 0.1 ? 1 : 0;
            var detail:int = tailored
                ? (f == 0 && prand(seed + 43) < 0.6 ? 1 : 0)
                : (tee ? (prand(seed + 59) < 0.2 ? 2 : (prand(seed + 59) < 0.42 ? 3 : 0)) : 0);
            var code:Number = top + 4 * (jeans ? 1 : (shorts ? 2 : 0)) + 16 * (beard + 3 * glasses)
                + 96 * detail + 384 * f;
            var sneaker:Boolean = prand(seed + 5) >= 0.4;
            var flags:Number = (sneaker ? 1 : 0) + (f == 0 && prand(seed + 41) < 0.08 ? 2 : 0)
                + (prand(seed + 19) >= 0.84 ? 4 : 0) + (prand(seed + 7) >= 0.62 ? 8 : 0);
            var topHex:int = tee
                ? pick(TEE_COLORS, prand(seed + 29))
                : (knit ? pick(KNIT_COLORS, prand(seed + 29))
                        : pick(f != 0 ? COAT_COLORS_F : COAT_COLORS, prand(seed + 29)));
            var legsHex:int = shorts
                ? pick(SHORTS_COLORS, prand(seed + 47))
                : (jeans ? pick(DENIM_COLORS, prand(seed + 47))
                         : pick(f != 0 ? LEG_COLORS_F : LEG_COLORS, prand(seed + 47)));
            var accentHex:int = tee ? pick(ACCENT_COLORS, prand(seed + 31)) : pick(TIE_COLORS, prand(seed + 43));
            var upperHex:int = sneaker
                ? (prand(seed + 31) >= 0.55 ? 0xc8c3b8 : 0x252b32)
                : pick(LEATHER_COLORS, prand(seed + 23));
            // Jackets end at the hips; T-shirts are tucked in (over a belt) or
            // hang loose; sweaters end at the waistband
            var hemY:Number = tee
                ? (prand(seed + 61) >= 0.62 ? 0.99 : 0.905)
                : (knit ? 0.9 + prand(seed + 61) * 0.03
                        : (f != 0 ? 0.88 : 0.955) + ((f != 0 ? 0.12 : 0.045) * prand(seed + 61)));
            // Shorts end a hand above the knee
            var bareBelow:Number = shorts ? 0.53 + prand(seed + 97) * 0.1 : -1;
            var out:Vector.<Number> = new Vector.<Number>(12, true);
            out[0] = packColor(pick(SKIN_COLORS, prand(seed + 17)));
            out[1] = packColor(pick(HAIR_COLORS, prand(seed + 3)));
            out[2] = packColor(topHex);
            out[3] = packColor(pick(SHIRT_COLORS, prand(seed + 71)));
            out[4] = packColor(legsHex);
            out[5] = packColor(accentHex);
            out[6] = packColor(upperHex);
            out[7] = packColor(sneaker ? 0xd5d1c8 : 0x191816);
            out[8] = hemY;
            out[9] = bareBelow;
            out[10] = code;
            out[11] = flags;
            return out;
        }

        private static function pick(pal:Array, t:Number):int
        {
            var k:int = int(Math.floor(t * pal.length));
            var last:int = pal.length - 1;
            if (k < 0) k = 0;
            if (k > last) k = last;
            return int(pal[k]);
        }

        private static function srgbToLinear(c:Number):Number
        {
            return c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
        }

        // A colour in one float, exact in fp32: 8 bits per channel of the
        // square root of its linear value (fine steps in the darks), red lowest
        private static function packColorPart(hex:int, shift:int):int
        {
            var v:Number = ((hex >> shift) & 255) / 255;
            return int(Math.round(Math.sqrt(srgbToLinear(v)) * 255));
        }

        private static function packColor(hex:int):Number
        {
            return packColorPart(hex, 16) + packColorPart(hex, 8) * 256 + packColorPart(hex, 0) * 65536;
        }

        // -------------------------------------------------- vector / quat math

        private static function vcopy3(o:Vector.<Number>, a:Vector.<Number>):void
        {
            o[0] = a[0];
            o[1] = a[1];
            o[2] = a[2];
        }

        // divide by the length (or by 1 at zero length, as THREE does)
        private static function vnorm3(o:Vector.<Number>):void
        {
            var l:Number = Math.sqrt(o[0] * o[0] + o[1] * o[1] + o[2] * o[2]);
            if (l > 0)
            {
                o[0] = o[0] / l;
                o[1] = o[1] / l;
                o[2] = o[2] / l;
            }
        }

        private static function vlenSq3(a:Vector.<Number>):Number
        {
            return a[0] * a[0] + a[1] * a[1] + a[2] * a[2];
        }

        private static function vcross3(o:Vector.<Number>, a:Vector.<Number>, b:Vector.<Number>):void
        {
            var ax:Number = a[0];
            var ay:Number = a[1];
            var az:Number = a[2];
            var bx:Number = b[0];
            var by:Number = b[1];
            var bz:Number = b[2];
            o[0] = ay * bz - az * by;
            o[1] = az * bx - ax * bz;
            o[2] = ax * by - ay * bx;
        }

        // v rotated by the unit quaternion q
        private static function vapplyQ(o:Vector.<Number>, v:Vector.<Number>, q:Vector.<Number>):void
        {
            var vx:Number = v[0];
            var vy:Number = v[1];
            var vz:Number = v[2];
            var qx:Number = q[0];
            var qy:Number = q[1];
            var qz:Number = q[2];
            var qw:Number = q[3];
            var tx:Number = 2 * (qy * vz - qz * vy);
            var ty:Number = 2 * (qz * vx - qx * vz);
            var tz:Number = 2 * (qx * vy - qy * vx);
            o[0] = vx + qw * tx + qy * tz - qz * ty;
            o[1] = vy + qw * ty + qz * tx - qx * tz;
            o[2] = vz + qw * tz + qx * ty - qy * tx;
        }

        private static function qset4(o:Vector.<Number>, qx:Number, qy:Number, qz:Number, qw:Number):void
        {
            o[0] = qx;
            o[1] = qy;
            o[2] = qz;
            o[3] = qw;
        }

        private static function qcopy4(o:Vector.<Number>, a:Vector.<Number>):void
        {
            o[0] = a[0];
            o[1] = a[1];
            o[2] = a[2];
            o[3] = a[3];
        }

        // o = a * b (safe when o aliases a or b)
        private static function qmul4(o:Vector.<Number>, a:Vector.<Number>, b:Vector.<Number>):void
        {
            var ax:Number = a[0];
            var ay:Number = a[1];
            var az:Number = a[2];
            var aw:Number = a[3];
            var bx:Number = b[0];
            var by:Number = b[1];
            var bz:Number = b[2];
            var bw:Number = b[3];
            o[0] = ax * bw + aw * bx + ay * bz - az * by;
            o[1] = ay * bw + aw * by + az * bx - ax * bz;
            o[2] = az * bw + aw * bz + ax * by - ay * bx;
            o[3] = aw * bw - ax * bx - ay * by - az * bz;
        }

        private static function qX(o:Vector.<Number>, a:Number):void
        {
            var h:Number = a * 0.5;
            o[0] = Math.sin(h);
            o[1] = 0;
            o[2] = 0;
            o[3] = Math.cos(h);
        }

        private static function qY(o:Vector.<Number>, a:Number):void
        {
            var h:Number = a * 0.5;
            o[0] = 0;
            o[1] = Math.sin(h);
            o[2] = 0;
            o[3] = Math.cos(h);
        }

        private static function qZ(o:Vector.<Number>, a:Number):void
        {
            var h:Number = a * 0.5;
            o[0] = 0;
            o[1] = 0;
            o[2] = Math.sin(h);
            o[3] = Math.cos(h);
        }

        private static function qnormalize(o:Vector.<Number>):void
        {
            var l:Number = Math.sqrt(o[0] * o[0] + o[1] * o[1] + o[2] * o[2] + o[3] * o[3]);
            if (l == 0) l = 1;
            o[0] = o[0] / l;
            o[1] = o[1] / l;
            o[2] = o[2] / l;
            o[3] = o[3] / l;
        }

        // Spherical interpolation, the shortest way round (THREE's slerp)
        private static function qslerp(o:Vector.<Number>, a:Vector.<Number>, b:Vector.<Number>, t:Number):void
        {
            if (t == 0)
            {
                qcopy4(o, a);
                return;
            }
            if (t == 1)
            {
                qcopy4(o, b);
                return;
            }
            var ax:Number = a[0];
            var ay:Number = a[1];
            var az:Number = a[2];
            var aw:Number = a[3];
            var bx:Number = b[0];
            var by:Number = b[1];
            var bz:Number = b[2];
            var bw:Number = b[3];
            var cosHalf:Number = aw * bw + ax * bx + ay * by + az * bz;
            if (cosHalf < 0)
            {
                bx = -bx;
                by = -by;
                bz = -bz;
                bw = -bw;
                cosHalf = -cosHalf;
            }
            if (cosHalf >= 1.0)
            {
                qset4(o, ax, ay, az, aw);
                return;
            }
            var sqrSin:Number = 1.0 - cosHalf * cosHalf;
            if (sqrSin <= 2.220446049250313e-16)
            {
                var s2:Number = 1 - t;
                qset4(o, s2 * ax + t * bx, s2 * ay + t * by, s2 * az + t * bz, s2 * aw + t * bw);
                qnormalize(o);
                return;
            }
            var sinHalf:Number = Math.sqrt(sqrSin);
            var halfTheta:Number = Math.atan2(sinHalf, cosHalf);
            var ratioA:Number = Math.sin((1 - t) * halfTheta) / sinHalf;
            var ratioB:Number = Math.sin(t * halfTheta) / sinHalf;
            qset4(o, ax * ratioA + bx * ratioB, ay * ratioA + by * ratioB,
                az * ratioA + bz * ratioB, aw * ratioA + bw * ratioB);
        }

        // Quaternion of the rotation matrix whose columns are _bx, _by, _bz
        // (THREE's Quaternion.setFromRotationMatrix)
        private static function basisToQuat(o:Vector.<Number>):void
        {
            var m11:Number = _bx[0];
            var m12:Number = _by[0];
            var m13:Number = _bz[0];
            var m21:Number = _bx[1];
            var m22:Number = _by[1];
            var m23:Number = _bz[1];
            var m31:Number = _bx[2];
            var m32:Number = _by[2];
            var m33:Number = _bz[2];
            var trace:Number = m11 + m22 + m33;
            var s:Number;
            if (trace > 0)
            {
                s = 0.5 / Math.sqrt(trace + 1.0);
                qset4(o, (m32 - m23) * s, (m13 - m31) * s, (m21 - m12) * s, 0.25 / s);
            }
            else if (m11 > m22 && m11 > m33)
            {
                s = 2.0 * Math.sqrt(1.0 + m11 - m22 - m33);
                qset4(o, 0.25 * s, (m12 + m21) / s, (m13 + m31) / s, (m32 - m23) / s);
            }
            else if (m22 > m33)
            {
                s = 2.0 * Math.sqrt(1.0 + m22 - m11 - m33);
                qset4(o, (m12 + m21) / s, 0.25 * s, (m23 + m32) / s, (m13 - m31) / s);
            }
            else
            {
                s = 2.0 * Math.sqrt(1.0 + m33 - m11 - m22);
                qset4(o, (m13 + m31) / s, (m23 + m32) / s, 0.25 * s, (m21 - m12) / s);
            }
        }

        // Bone rotation whose +Y points `up` (from the child joint to this one)
        // and +Z towards `front`
        private static function basisQ(o:Vector.<Number>, up:Vector.<Number>, front:Vector.<Number>):void
        {
            vcopy3(_by, up);
            vnorm3(_by);
            var d:Number = front[0] * _by[0] + front[1] * _by[1] + front[2] * _by[2];
            _bz[0] = front[0] - _by[0] * d;
            _bz[1] = front[1] - _by[1] * d;
            _bz[2] = front[2] - _by[2] * d;
            if (vlenSq3(_bz) < 1e-8)
            {
                if (Math.abs(_by[2]) < 0.9)
                {
                    _bz[0] = -_by[0] * _by[2];
                    _bz[1] = -_by[1] * _by[2];
                    _bz[2] = 1 - _by[2] * _by[2];
                }
                else
                {
                    _bz[0] = -_by[0] * _by[1];
                    _bz[1] = 1 - _by[1] * _by[1];
                    _bz[2] = -_by[2] * _by[1];
                }
            }
            vnorm3(_bz);
            vcross3(_bx, _by, _bz);
            basisToQuat(o);
        }

        // --------------------------------------------------------------- rises
        // Getting up after a fall. Face down: a moment lying prone, a push-up,
        // one knee under the body and a staggered rise. Face up: sitting up,
        // hands pushing behind, knees drawn up, then rolling forward over the
        // feet and standing (plus the pelvis' way forward of the hands & feet,
        // with the knees pointing forward and up throughout).

        // s blending from the pose it fell in
        public static const RISE_BLEND:Number = 0.4;

        public static const PRONE_RISE_DURATION:Number = 1.78;
        public static const PRONE_RISE_FORWARD:Number = 0;
        public static const SUPINE_RISE_DURATION:Number = 2.65;
        public static const SUPINE_RISE_FORWARD:Number = 0.45;

        // Keyframe rows: time, pelvis height/pitch, chest/head pitch, hand
        // height/forward/spread, left and right ankle height/forward, foot
        // pitch (, pelvis forward of where the hands & feet are given from).
        // Positions are metres in the way it faces, before height scaling.
        private static const PRONE_ROWS:Array = [
            [0, 0.135, 1.49, 1.45, 1.10, 0.08, 0.60, 0.32, 0.16, -0.80, 0.19, -0.76, 1.4],
            [0.43, 0.135, 1.49, 1.45, 1.10, 0.08, 0.60, 0.32, 0.16, -0.80, 0.19, -0.76, 1.4],
            [0.83, 0.40, 1.10, 1.00, 0.25, 0.11, 0.57, 0.30, 0.10, -0.44, 0.12, -0.50, 0.9],
            [1.18, 0.65, 0.55, 0.60, 0.10, 0.62, 0.40, 0.27, 0.08, 0.15, 0.12, -0.35, 0.3],
            [1.48, 0.83, 0.20, 0.30, 0.08, 0.80, 0.20, 0.25, 0.08, 0.03, 0.08, -0.03, 0],
            [1.78, 0.957, 0.035, 0.05, 0.05, 0.82, 0.03, 0.23, 0.08, 0, 0.08, 0, 0]
        ];

        private static const SUPINE_ROWS:Array = [
            [0, 0.11, -1.5, -1.52, -1.4, 0.05, -0.08, 0.3, 0.08, 0.86, 0.08, 0.84, -1.2, 0],
            [0.4, 0.11, -1.5, -1.52, -1.4, 0.05, -0.08, 0.3, 0.08, 0.86, 0.08, 0.84, -1.2, 0],
            [0.85, 0.12, -1.15, -0.95, -0.55, 0.05, -0.26, 0.3, 0.08, 0.56, 0.08, 0.6, -0.35, 0],
            [1.3, 0.13, -0.3, -0.05, 0.1, 0.05, -0.2, 0.3, 0.08, 0.44, 0.08, 0.46, 0, 0],
            [1.75, 0.42, 0.75, 0.95, 0.6, 0.07, 0.42, 0.28, 0.08, 0.44, 0.08, 0.46, 0, 0.28],
            [2.2, 0.74, 0.42, 0.48, 0.25, 0.6, 0.5, 0.27, 0.08, 0.44, 0.08, 0.46, 0, 0.42],
            [2.65, 0.957, 0.035, 0.05, 0.05, 0.82, 0.48, 0.23, 0.08, 0.45, 0.08, 0.45, 0, 0.45]
        ];

        // Each table is one Object: {poses: rows, keys: the same rows (either
        // name works), kneePole: [out, up, forward] or null, duration: the last
        // row's time, forward: metres the pelvis stands up ahead of where the
        // body lay, before scaling}. Pass the whole table to rise().
        public static const PRONE_RISE:Object = {
            poses: PRONE_ROWS,
            keys: PRONE_ROWS,
            kneePole: null,
            duration: 1.78,
            forward: 0
        };

        public static const SUPINE_RISE:Object = {
            poses: SUPINE_ROWS,
            keys: SUPINE_ROWS,
            kneePole: [0.15, 0.5, 1],
            duration: 2.65,
            forward: 0.45
        };
    }
}
