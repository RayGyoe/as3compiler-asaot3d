package city
{
    // Batch 46 port of slop-newyork@3c90d3d js/pedestrians.js PersonRig (lines 586-2090).
    // 17 bones, motion-captured upper body mixed with athletic gait (gait.js GaitParams), footstep planting,
    // airborne jump/land, acts/gaze, fromRagdoll / rise / blendPose, ride and sit.
    //
    // Pose layout: 144 floats per person = 17 bones * 8 floats (quaternion xyzw, then t = p - qrot(q, bind*b)*s xyz, s),
    // followed by appearance at [136..143] = [topPacked, legsPacked, 0, 0, max(topTone,MIN_TONE), max(legsTone,MIN_TONE), 0, 0].
    // Module-level scratch variables mirror the reference's shared scratch pool so intermediate _bx/_q2 aliases
    // behave identically to the reference implementation.
    public class PedRig
    {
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
        public static const BONE_HAND_L:int = 15;
        public static const BONE_HAND_R:int = 16;
        public static const BONE_COUNT:int = 17;
        public static const APPEARANCE:int = 34;
        public static const STRIDE:int = 36;

        private static const THIGH:Number = 0.42;
        private static const SHIN:Number = 0.42;
        private static const ANKLE_H:Number = 0.08;
        private static const HIP_X:Number = 0.09;
        private static const UPPER_ARM:Number = 0.3;
        private static const FOREARM:Number = 0.255;
        private static const ARM_BIND_ABDUCTION:Number = 0.14;
        private static const PELVIS_Y:Number = 0.96;
        private static const HIP_Y:Number = ANKLE_H + SHIN + THIGH;
        private static const SIDES_L:Vector.<Number> = Vector.<Number>([1, -1]);

        // GAIT
        private static const G_DUTY_WALK:Number = 0.6, G_DUTY_RUN:Number = 0.35, G_MIN_CADENCE:Number = 1.05, G_START_CADENCE:Number = 0.74;
        private static const G_TURN_RATE:Number = 3.4, G_WALK_TURN_RATE:Number = 7, G_SPREAD:Number = 0.074, G_TOE_OUT:Number = 0.08;
        private static const G_HEEL_STRIKE:Number = -0.28, G_TOE_OFF_WALK:Number = 0.72, G_TOE_OFF_RUN:Number = 0.98, G_HEEL_ROLL:Number = 0.14;
        private static const G_HEEL_OFF_WALK:Number = 0.44, G_HEEL_OFF_RUN:Number = 0.34, G_LAND_LEAD_WALK:Number = 0.36, G_LAND_LEAD_RUN:Number = 0.35;
        private static const G_BOB:Number = 0.025, G_MAX_DROP:Number = 0.12, G_ARM_LAG:Number = 0.06;
        private static const G_TURN_QUICKEN:Number = 0.4, G_TURN_SHORTEN:Number = 0.45, G_FOOT_GAP:Number = 0.1, G_MAX_BANK:Number = 0.1;
        private static const G_PUSH:Number = 0.035, G_MAX_PUSH:Number = 0.17;

        private static const IDLE_SHIFT:Number = 0.045, IDLE_ROLL:Number = 0.055, IDLE_DROP:Number = 0.008, IDLE_MIN_HOLD:Number = 3.5, IDLE_MAX_HOLD:Number = 11;

        public static const ACT_NONE:int = 0, ACT_TEXT:int = 1, ACT_CUP:int = 2, ACT_CALL:int = 3, ACT_TALK:int = 4, ACT_LISTEN:int = 5;
        private static const ACT_CLIP_NAMES:Array = [null, "phone_text", "drink", "phone_talk", "talk", "listen"];
        private static const PROP_NONE:int = 0, PROP_PHONE:int = 1, PROP_CUP:int = 2;
        public static const MIN_TONE:Number = 0.045;

        private static const CLIP_CHEST:int = 0, CLIP_HEAD:int = 1, CLIP_UPPER_ARM:int = 2, CLIP_FOREARM:int = 4, CLIP_HAND:int = 6, CLIP_COUNT:int = 8;

        private static const TOP_COLORS:Array = [0xd8d5cc, 0x26262a, 0x8b8e94, 0x2b3651, 0x5c6849, 0x8a3234, 0x8fa6c2, 0xc9b58f, 0x5a2f2f, 0x31463a, 0x8f7253, 0x5b5f66];
        private static const TOP_COLORS_F:Array = [0xe0dbd2, 0x2a282c, 0x7a2630, 0xb89a72, 0x2e3e5c, 0xc9c1b2, 0x5b6b4a, 0x8c5a7a, 0xb0745c, 0x7f9aa8, 0xa8483e, 0x4d4a55];
        private static const LEG_COLORS:Array = [0x2a2c33, 0x34435c, 0x51473d, 0x7c7160, 0x3c3c3e, 0x5f7088, 0x9b8c6f, 0x4a4f40];

        public static const RISE_BLEND:Number = 0.4;
        public static const PRONE_RISE_DURATION:Number = 1.78;
        public static const PRONE_RISE_FORWARD:Number = 0;
        public static const SUPINE_RISE_DURATION:Number = 2.65;
        public static const SUPINE_RISE_FORWARD:Number = 0.45;

        public static function get PRONE_RISE():Object { return PeopleAssets.proneRise; }
        public static function get SUPINE_RISE():Object { return PeopleAssets.supineRise; }

        // Shared module-level scratch (reference names, deliberately shared to match intermediate scratch state)
        private static const _q:Q4 = new Q4(), _q2:Q4 = new Q4(), _qa:Q4 = new Q4(), _qPelvis:Q4 = new Q4(), _qChest:Q4 = new Q4(), _qUpper:Q4 = new Q4(), _qRoot:Q4 = new Q4(), _qHand:Q4 = new Q4();
        private static const _v:V3 = new V3(), _v2:V3 = new V3(), _dir:V3 = new V3(), _pelvis:V3 = new V3(), _chest:V3 = new V3(), _shoulder:V3 = new V3();
        private static const _hip:V3 = new V3(), _knee:V3 = new V3(), _ankle:V3 = new V3(), _target:V3 = new V3(), _pole:V3 = new V3(), _bend:V3 = new V3();
        private static const _front:V3 = new V3(), _fwd:V3 = new V3(), _bx:V3 = new V3(), _by:V3 = new V3(), _bz:V3 = new V3(), _ux:V3 = new V3();
        private static const _ra:V3 = new V3(), _rb:V3 = new V3(), _rc:V3 = new V3(), _rd:V3 = new V3(), _rootPos:V3 = new V3();
        private static const AX:V3 = new V3(1, 0, 0), AY:V3 = new V3(0, 1, 0), AZ:V3 = new V3(0, 0, 1);
        private static const HEEL:V3 = new V3(0, -ANKLE_H, -0.07);
        private static const TOE_JOINT:V3 = new V3(0, 0.02 - ANKLE_H, 0.135);
        private static var _body:Vector.<Number> = new Vector.<Number>(32, true);
        private static var _stride:Vector.<Number> = new Vector.<Number>(32, true);
        private static var _easeDt:Number = -1;
        private static var _e015:Number = 0, _e03:Number = 0, _e045:Number = 0, _e07:Number = 0, _e10:Number = 0, _e12:Number = 0, _e15:Number = 0, _e22:Number = 0, _e35:Number = 0;

        // bindJoints cache (female 0 / 1): Vector.<V3> of 17 joints
        private static var _bindCache:Array = [null, null];
        // ragdoll bind points [bone, x, y, z] per point index 0..16, and computed inverse bind frames
        private static var _ragdollBindPts:Array = [null, null];
        private static var _ragdollFramesCache:Array = [null, null];

        public var jump:Number;
        public var exertion:Number = 0;
        public var breath:Number = 0;
        public var seed:Number;
        public var s:Number;
        public var female:int;
        public var armSwing:Number;
        public var stride:Number;
        public var slouch:Number;
        public var hips:Number;
        public var bind:Vector.<V3>;
        public var placed:Boolean = false;
        public var x:Number = 0, z:Number = 0, yaw:Number = 0, vx:Number = 0, vz:Number = 0, tvx:Number = 0, tvz:Number = 0, speed:Number = 0;
        public var gait:Number = 0, run:Number = 0, sprint:Number = 0, phase:Number = 0;
        public var pelvisY:Number = 0, basePelvisY:Number = 0, standY:Number = 0;
        public var pelvisYaw:Number = 0, pelvisRoll:Number = 0, pelvisTilt:Number = 0.035, sway:Number = 0, spreadF:Number = 0;
        public var pelvisTurn:Vector.<Number> = Vector.<Number>([0, 0, 0, 1]);
        public var thighSplit:Number = 0, arm:Number = 0, yawRate:Number = 0, back:Number = 0;
        public var strider:GaitParams = null;
        public var flex:Vector.<Number> = Vector.<Number>([0, 0]);
        public var elbow:Vector.<Number> = Vector.<Number>([0, 0]);
        public var own:Number = 0, striding:Number = 0, push:Number = 0, forward:Number = 0;
        public var wasAirborne:Boolean = false, airBlend:Number = 0, prevAir:Number = 0, airVel:Number = 0, airPelvisOff:Number = 0;
        public var jumpPrep:Number = 0, jumpLead:Number = 1, landDrop:Number = 0, landVel:Number = 0, landRoll:Number = 0;
        public var headTurn:Number = 0, bank:Number = 0, lean:Number = 0, leanTarget:Number = 0, leanCount:int = 0;
        public var time:Number, leanAt:Number;
        public var act:int = ACT_NONE, actNext:int = ACT_NONE, actBlend:Number = 0, actAt:Number = 0, actCount:int = 0;
        public var gazeYaw:Number = 0, gazePitch:Number = 0, lookYaw:Number = 0, lookPitch:Number = 0, gazeAt:Number = 0, gazeCount:int = 0;
        public var talking:Number = -1;
        public var waiting:Boolean = false;
        public var posed:Boolean = false;
        public var feet:Vector.<PedFoot> = new Vector.<PedFoot>(2, true);
        public var pose:Vector.<Number> = new Vector.<Number>(STRIDE * 4, true);
        public var extras:Boolean = false;
        public var who:int = 0, prop:int = 0, holding:int = 0;
        public var headPosition:V3 = new V3();
        public var headQuaternion:Q4 = new Q4();
        // Compatibility fields exposed for callers that previously read old PedRig fields
        public var hair:Number = 0.2, girth:Number = 1;

        public function PedRig(seed:Number = 0, scale:Number = 1, female:Boolean = false, armSwing:Number = 1, stride:Number = 1,
                               extras:Boolean = false, slouch:Number = 0, hips:Number = 1, athletic:Boolean = false, jumpSpeed:Number = 5.2, model:String = null)
        {
            this.jump = jumpSpeed * scale;
            this.seed = seed;
            this.s = scale;
            this.female = female ? 1 : 0;
            this.armSwing = armSwing;
            this.stride = stride;
            this.slouch = slouch;
            this.hips = hips;
            this.bind = getBindJoints(this.female);
            this.time = seed * 7.3;
            this.leanAt = this.time + IDLE_MIN_HOLD * prand(seed + 0.5);
            feet[0] = new PedFoot(1);
            feet[1] = new PedFoot(-1);
            this.extras = extras;

            var whoIdx:int = personAppearanceWho(seed, this.female, model);
            var tones:Array = PeopleAssets.tones != null ? PeopleAssets.tones : null;
            var topTone:Number = 0.1, legsTone:Number = 0.05;
            if (tones != null && tones[whoIdx] != null) {
                topTone = Number((tones[whoIdx] as Array)[0]);
                legsTone = Number((tones[whoIdx] as Array)[1]);
            }
            var lane29:Number = prand(seed + 29);
            var dyed:Boolean = !model && lane29 < 0.75;
            var lane31:Number = prand(seed + 31), lane47:Number = prand(seed + 47), lane107:Number = prand(seed + 107);
            var topPal:Array = female ? TOP_COLORS_F : TOP_COLORS;
            var topCol:Number = Math.min(topPal.length - 1, Math.floor(lane31 * topPal.length));
            var legCol:Number = Math.min(LEG_COLORS.length - 1, Math.floor(lane47 * LEG_COLORS.length));
            var topPacked:Number = (dyed && topTone > MIN_TONE) ? packColor(topPal[topCol] as int) : -1;
            var legsPacked:Number = (dyed && legsTone > MIN_TONE) ? packColor(LEG_COLORS[legCol] as int) : -1;
            var propVal:int = (extras ? lane107 : 1) < 0.24 ? PROP_PHONE : (extras ? lane107 : 1) < 0.33 ? PROP_CUP : PROP_NONE;

            pose[136] = topPacked; pose[137] = legsPacked; pose[138] = 0; pose[139] = 0;
            pose[140] = Math.max(topTone, MIN_TONE); pose[141] = Math.max(legsTone, MIN_TONE); pose[142] = 0; pose[143] = 0;
            this.who = whoIdx;
            this.prop = propVal;
            this.holding = (propVal == PROP_CUP) ? PROP_CUP : PROP_NONE;
            // hair roll retained for legacy callers (hair density proxy from seed)
            this.hair = prand(seed + 89);
        }

        public static function getMotion(fem:int):Object { return PeopleAssets.motionFor(fem); }
        private function getIdleClip():Object
        {
            var mo:Object = PeopleAssets.motionFor(female);
            return (prand(seed + 5.7) < 0.3) ? mo['idle_look_around'] : mo['idle'];
        }
        private function getMotionMap():Object { return PeopleAssets.motionFor(female); }

        private static function personAppearanceWho(seed:Number, female:int, model:String):int
        {
            var lane17:Number = prand(seed + 17);
            if (model != null && model != "") {
                var names:Array = PeopleAssets.modelNames;
                if (names != null) for (var k:int = 0; k < names.length; k++) if (String(names[k]) == model) return k;
            }
            // First 15 scanned models are female (verified from people-nyp1 header: indices 0..14 female=1, 15..31 female=0)
            var countF:int = 15, countM:int = 17;
            if (female != 0) {
                var idxF:int = Math.min(countF - 1, Math.floor(lane17 * countF));
                return idxF;
            } else {
                var idxM:int = Math.min(countM - 1, Math.floor(lane17 * countM));
                return 15 + idxM;
            }
        }

        private static function packColor(hex:int):Number
        {
            var r:Number = srgbToLinear(((hex >> 16) & 255) / 255);
            var g:Number = srgbToLinear(((hex >> 8) & 255) / 255);
            var b:Number = srgbToLinear((hex & 255) / 255);
            return Math.round(Math.sqrt(r) * 255) + Math.round(Math.sqrt(g) * 255) * 256 + Math.round(Math.sqrt(b) * 255) * 65536;
        }
        private static function srgbToLinear(c:Number):Number
        {
            return c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
        }
        public static function unpackTopR(topPacked:Number):Number { return unpackCh(topPacked, 0); }
        public static function unpackTopG(topPacked:Number):Number { return unpackCh(topPacked, 1); }
        public static function unpackTopB(topPacked:Number):Number { return unpackCh(topPacked, 2); }
        private static function unpackCh(f:Number, ch:int):Number
        {
            if (f < 0) return -1;
            var b:int = int(Math.floor(f / 65536));
            var rg:Number = f - b * 65536;
            var g:int = int(Math.floor(rg / 256));
            var r:int = int(Math.floor(rg - g * 256));
            var c:Number = ch == 0 ? r : (ch == 1 ? g : b);
            c /= 255;
            return c * c;
        }

        public static function getBindJoints(female:int):Vector.<V3>
        {
            if (_bindCache[female] != null) return _bindCache[female] as Vector.<V3>;
            var j:Vector.<V3> = new Vector.<V3>(17, true);
            var shX:Number = female != 0 ? 0.18 : 0.2, shY:Number = female != 0 ? 1.415 : 1.43, shZ:Number = -0.015;
            var ax:Number = Math.sin(ARM_BIND_ABDUCTION) * UPPER_ARM, ay:Number = -Math.cos(ARM_BIND_ABDUCTION) * UPPER_ARM;
            j[0] = new V3(0, PELVIS_Y, 0);
            j[1] = new V3(0, 1.12, -0.01);
            j[2] = new V3(0, 1.52, -0.012);
            var sides:Array = [1, -1];
            for (var k:int = 0; k < 2; k++) {
                var side:Number = sides[k];
                var ua:int = k == 0 ? BONE_UPPER_ARM_L : BONE_UPPER_ARM_R;
                var fa:int = k == 0 ? BONE_FOREARM_L : BONE_FOREARM_R;
                var ha:int = k == 0 ? BONE_HAND_L : BONE_HAND_R;
                var th:int = k == 0 ? BONE_THIGH_L : BONE_THIGH_R;
                var sn:int = k == 0 ? BONE_SHIN_L : BONE_SHIN_R;
                var ft:int = k == 0 ? BONE_FOOT_L : BONE_FOOT_R;
                var to:int = k == 0 ? BONE_TOE_L : BONE_TOE_R;
                j[ua] = new V3(side * shX, shY, shZ);
                j[fa] = new V3(side * (shX + ax), shY + ay, shZ);
                j[ha] = new V3(side * (shX + ax * (1 + FOREARM / UPPER_ARM)), shY + ay * (1 + FOREARM / UPPER_ARM), shZ);
                j[th] = new V3(side * HIP_X, HIP_Y, 0);
                j[sn] = new V3(side * HIP_X, ANKLE_H + SHIN, 0);
                j[ft] = new V3(side * HIP_X, ANKLE_H, 0);
                j[to] = new V3(side * HIP_X, 0.02, 0.135);
            }
            _bindCache[female] = j;
            return j;
        }

        // LIMB index helpers matching reference LIMB tables
        private static function bThigh(i:int):int { return i == 0 ? BONE_THIGH_L : BONE_THIGH_R; }
        private static function bShin(i:int):int { return i == 0 ? BONE_SHIN_L : BONE_SHIN_R; }
        private static function bFoot(i:int):int { return i == 0 ? BONE_FOOT_L : BONE_FOOT_R; }
        private static function bToe(i:int):int { return i == 0 ? BONE_TOE_L : BONE_TOE_R; }
        private static function bUpperArm(i:int):int { return i == 0 ? BONE_UPPER_ARM_L : BONE_UPPER_ARM_R; }
        private static function bForearm(i:int):int { return i == 0 ? BONE_FOREARM_L : BONE_FOREARM_R; }
        private static function bHand(i:int):int { return i == 0 ? BONE_HAND_L : BONE_HAND_R; }

        public function get legLength():Number { return (THIGH + SHIN) * s; }

        public function standingHeight(y:Number):Number
        {
            return y + ANKLE_H * s + legLength * 0.997 + (PELVIS_Y - HIP_Y) * s;
        }

        private static function qX(out:Q4, a:Number):Q4 { return out.setFromAxisAngle(AX, a); }
        private static function qY(out:Q4, a:Number):Q4 { return out.setFromAxisAngle(AY, a); }
        private static function qZ(out:Q4, a:Number):Q4 { return out.setFromAxisAngle(AZ, a); }
        private static function wrap(a:Number):Number { return (a > -Math.PI && a < Math.PI) ? a : a - Math.round(a / (Math.PI * 2)) * Math.PI * 2; }
        private static function clamp01(x:Number):Number { return x < 0 ? 0 : (x > 1 ? 1 : x); }
        private static function clampAbs(x:Number, m:Number):Number { return x < -m ? -m : (x > m ? m : x); }
        private static function smooth(e0:Number, e1:Number, x:Number):Number { var t:Number = clamp01((x - e0) / (e1 - e0)); return t * t * (3 - 2 * t); }
        private static function lerp(a:Number, b:Number, t:Number):Number { return a + (b - a) * t; }
        private static function ease(dt:Number, tau:Number):Number { return 1 - Math.exp(-dt / tau); }
        private static function prand(x:Number):Number { var sn:Number = Math.sin(x * 12.9898) * 43758.5453; return sn - Math.floor(sn); }
        private static function breathRate(ex:Number):Number { return 0.27 + 0.45 * ex; }

        private static function syncEase(dt:Number):void
        {
            if (dt == _easeDt) return;
            _easeDt = dt;
            _e015 = ease(dt, 0.015); _e03 = ease(dt, 0.03); _e045 = ease(dt, 0.045); _e07 = ease(dt, G_ARM_LAG);
            _e10 = ease(dt, 0.1); _e12 = ease(dt, 0.12); _e15 = ease(dt, 0.15); _e22 = ease(dt, 0.22); _e35 = ease(dt, 0.35);
        }

        private static function smin(a:Number, b:Number, k:Number):Number
        {
            var h:Number = Math.max(k - Math.abs(a - b), 0) / k;
            return Math.min(a, b) - h * h * k * 0.25;
        }
        private static function reachTop(ax:Number, ay:Number, az:Number, hx:Number, hz:Number, reach:Number):Number
        {
            var dx:Number = ax - hx, dz:Number = az - hz;
            return ay + Math.sqrt(Math.max(0, reach * reach - (dx * dx + dz * dz)));
        }
        private static function ankleAt(px:Number, py:Number, pz:Number, yaw:Number, pitch:Number, pivot:V3, s:Number, out:V3):V3
        {
            var pyl:Number = pivot.y * s, pzl:Number = pivot.z * s;
            var cp:Number = Math.cos(pitch), sp:Number = Math.sin(pitch);
            var forward:Number = pzl - pyl * sp - pzl * cp;
            return out.set(px + Math.sin(yaw) * forward, py + pyl + ANKLE_H * s - pyl * cp + pzl * sp, pz + Math.cos(yaw) * forward);
        }

        private static function mixClip(clip:Object, at:Number, share:Number, first:int = 0, last:int = 7, step:int = 1):void
        {
            if (clip == null || share == 0) return;
            var frames:int = int(clip['frames']);
            var d:Vector.<Number> = clip['data'] as Vector.<Number>;
            var f:Number = at * (frames - 1);
            var i:int = Math.min(frames - 2, Math.floor(f));
            var t:Number = f - i;
            var from:int = i * CLIP_COUNT * 4, size:int = CLIP_COUNT * 4;
            for (var j:int = first; j <= last; j += step) {
                for (var o:int = j * 4, end:int = o + 4; o < end; o++) {
                    var v:Number = d[from + o];
                    _body[o] += (v + (d[from + size + o] - v) * t - _body[o]) * share;
                }
            }
        }
        private static function getJoint(j:int, out:Q4):Q4
        {
            return out.set(_body[j * 4], _body[j * 4 + 1], _body[j * 4 + 2], _body[j * 4 + 3]).normalize();
        }
        private static function blendQ(q:Q4, to:Q4, t:Number):Q4
        {
            var k:Number = (q.x * to.x + q.y * to.y + q.z * to.z + q.w * to.w < 0) ? -t : t, u:Number = 1 - t;
            return q.set(q.x * u + to.x * k, q.y * u + to.y * k, q.z * u + to.z * k, q.w * u + to.w * k).normalize();
        }
        private static function backAndForth(clip:Object, time:Number):Number
        {
            var len:Number = Number(clip['length']);
            return 1 - Math.abs(((time / len) % 2) - 1);
        }

        public function reset(x:Number, z:Number, yaw:Number, ground:Function, owner:Object = null):void
        {
            this.x = x; this.z = z; this.yaw = yaw;
            vx = vz = tvx = tvz = speed = 0;
            gait = run = sprint = sway = 0;
            striding = push = forward = 0;
            wasAirborne = false;
            yawRate = back = airBlend = prevAir = airVel = airPelvisOff = jumpPrep = 0;
            landDrop = landVel = landRoll = 0;
            jumpLead = 1;
            pelvisYaw = pelvisRoll = spreadF = thighSplit = arm = headTurn = bank = lean = 0;
            pelvisTilt = 0.025;
            posed = false;
            phase = 0;
            for (var i:int = 0; i < 2; i++) {
                var foot:PedFoot = feet[i];
                restPoint(foot, x, z, yaw, _v);
                foot.px = _v.x; foot.pz = _v.z;
                foot.py = Number(ground(owner, _v.x, _v.z));
                foot.yaw = foot.swingYaw = yaw + foot.side * G_TOE_OUT;
                foot.swing = false;
                foot.w = foot.w0 = foot.pitch = foot.toe = foot.stance = 0;
                foot.contact = 1;
                plant(foot, 0, HEEL);
                foot.rx = foot.ax - x; foot.ry = foot.ay - foot.py; foot.rz = foot.az - z;
            }
            pelvisY = basePelvisY = standY = standingHeight((feet[0].py + feet[1].py) * 0.5);
            placed = true;
            solve();
        }

        private function restPoint(foot:PedFoot, x:Number, z:Number, yaw:Number, out:V3):V3
        {
            var d:Number = foot.side * G_SPREAD * s;
            return out.set(x + Math.cos(yaw) * d, 0, z - Math.sin(yaw) * d);
        }
        private function plant(foot:PedFoot, pitch:Number, pivot:V3):void
        {
            ankleAt(foot.px, foot.py, foot.pz, foot.yaw, pitch, pivot, s, _v);
            foot.ax = _v.x; foot.ay = _v.y; foot.az = _v.z; foot.pitch = pitch;
        }

        public function update(dt:Number, x:Number, z:Number, heading:Number, ground:Function, owner:Object = null, air:Number = 0, updatePose:Boolean = true):void
        {
            var dx:Number = x - this.x, dz:Number = z - this.z;
            if (!placed || dx * dx + dz * dz > 9) {
                reset(x, z, heading, ground, owner);
                return;
            }
            dt = Math.min(Math.max(dt, 1e-4), 0.1);
            time += dt;
            breath = (breath + dt * Math.PI * 2 * breathRate(exertion)) % (Math.PI * 2);
            if (posed) {
                reset(x, z, this.yaw, ground, owner);
                return;
            }
            syncEase(dt);
            var rvx:Number = (x - this.x) / dt, rvz:Number = (z - this.z) / dt;
            vx += (rvx - vx) * _e10; vz += (rvz - vz) * _e10;
            tvx += (rvx - tvx) * _e03; tvz += (rvz - tvz) * _e03;
            this.x = x; this.z = z;
            var spd:Number = speed = Math.sqrt(vx * vx + vz * vz);
            var yawErr:Number = wrap(heading - this.yaw);
            var yawStep:Number = clampAbs(yawErr, lerp(G_TURN_RATE, G_WALK_TURN_RATE, gait) * dt);
            yaw = wrap(yaw + yawStep);
            yawRate += ((yawStep / dt) - yawRate) * _e10;
            var headLead:Number = 0.6 * wrap(heading - yaw) + 0.16 * yawRate;
            headTurn += (clampAbs(headLead, 0.75) - headTurn) * _e15;
            bank += (clampAbs(-0.55 * spd * yawRate / 9.81, G_MAX_BANK) - bank) * _e15;
            var fwdVel:Number = vx * Math.sin(yaw) + vz * Math.cos(yaw);
            var backTarget:Number = spd > 0.12 ? smooth(-0.08, -0.45, fwdVel / spd) : 0;
            back += (backTarget - back) * _e15;
            if (strider != null && gait < 0.12 && spd > 0.12 && backTarget < 0.5 && !feet[0].swing && !feet[1].swing && !wasAirborne) {
                var b0:Number = (feet[0].ax - x) * vx + (feet[0].az - z) * vz;
                var b1:Number = (feet[1].ax - x) * vx + (feet[1].az - z) * vz;
                phase = (duty() - 0.01 + (b0 <= b1 ? 0 : 0.5)) % 1;
            }
            gait += (Math.min(1, spd / 0.9) - gait) * (strider != null ? _e10 : _e22);
            run += (smooth(2.0, 3.1, spd) - run) * _e22;
            sprint += (smooth(3.5, 8.2, spd) * run - sprint) * _e15;
            if (strider != null) {
                striding = gait * (1 - back);
                strider.setSpeed(spd / s);
                var forward0:Number = forward + (fwdVel - forward) * _e12;
                var pushed:Number = clampAbs(((forward0 - forward) / dt) * G_PUSH, G_MAX_PUSH);
                forward = forward0;
                push += (pushed - push) * _e15;
            }
            updateLean();
            if (extras) updateAttention(dt, air);

            var prepRaw:Number = air < -1e-4 ? clamp01(-air) : 0;
            air = Math.max(0, air);
            var airborne:Boolean = air > 0.005;
            if (airborne) {
                jumpPrep = 0;
                if (!wasAirborne) {
                    wasAirborne = true;
                    airVel = Math.max(air / dt, 0.92 * jump);
                    var gndY:Number = Number(ground(owner, x, z));
                    var baseY:Number = gndY + air;
                    airPelvisOff = pelvisY - gndY - air * 0.25;
                    var sinYa:Number = Math.sin(yaw), cosYa:Number = Math.cos(yaw);
                    var zl0:Number = (feet[0].ax - x) * sinYa + (feet[0].az - z) * cosYa + (feet[0].swing ? 0.06 * s : 0);
                    var zr0:Number = (feet[1].ax - x) * sinYa + (feet[1].az - z) * cosYa + (feet[1].swing ? 0.06 * s : 0);
                    jumpLead = zl0 >= zr0 ? 1 : -1;
                    for (var fa:int = 0; fa < 2; fa++) {
                        var f0:PedFoot = feet[fa];
                        f0.rx = f0.ax - x; f0.rz = f0.az - z; f0.ry = f0.ay - baseY;
                    }
                } else {
                    airVel += (((air - prevAir) / dt) - airVel) * _e03;
                }
            } else if (wasAirborne) {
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
                var sinY2:Number = Math.sin(yaw), cosY2:Number = Math.cos(yaw);
                var zl:Number = (feet[0].ax - x) * sinY2 + (feet[0].az - z) * cosY2;
                var zr:Number = (feet[1].ax - x) * sinY2 + (feet[1].az - z) * cosY2;
                var leadIdx:int = zl >= zr ? 0 : 1;
                var leadFoot:PedFoot = feet[leadIdx], trailFoot:PedFoot = feet[1 - leadIdx];
                leadFoot.swing = false; leadFoot.w0 = 0; leadFoot.px = leadFoot.ax; leadFoot.pz = leadFoot.az;
                leadFoot.py = Number(ground(owner, leadFoot.px, leadFoot.pz));
                phase = spd > 0.25 ? (leadIdx * 0.5 + 0.04) % 1 : 0;
                var dutyL:Number = duty();
                var trailLp:Number = (phase + (1 - leadIdx) * 0.5) % 1;
                if (spd > 0.25 && trailLp >= dutyL) {
                    liftOff(trailFoot, x, z, (trailLp - dutyL) / (1 - dutyL));
                    trailFoot.lground = Number(ground(owner, trailFoot.ax, trailFoot.az));
                    trailFoot.ly = trailFoot.lground + ANKLE_H * s;
                } else {
                    trailFoot.swing = false; trailFoot.w0 = 0; trailFoot.px = trailFoot.ax; trailFoot.pz = trailFoot.az;
                    trailFoot.py = Number(ground(owner, trailFoot.px, trailFoot.pz));
                }
            } else {
                jumpPrep = prepRaw > 0 ? prepRaw : jumpPrep * (1 - _e045);
            }
            prevAir = air;
            airBlend += ((airborne ? 1 : 0) - airBlend) * (airborne ? _e045 : _e10);
            if (!airborne && (landDrop > 1e-4 || Math.abs(landVel) > 1e-4)) {
                var steps:int = dt > 0.025 ? 2 : 1, h:Number = dt / steps;
                for (var k:int = 0; k < steps; k++) {
                    var springAcc:Number = -210 * landDrop - 27 * landVel;
                    landVel += springAcc * h;
                    landDrop = Math.max(0, Math.min(0.16 * s, landDrop + landVel * h));
                }
                if (landDrop < 1e-4 && landVel <= 0) landDrop = landVel = 0;
            } else if (airborne) {
                landDrop *= 1 - _e10;
                landVel = 0;
            }
            landRoll *= 1 - _e045;
            if (airborne) updateAirborne(dt, x, z, ground, owner, air);
            else updateGait(dt, x, z, heading, yawErr, ground, owner);
            if (updatePose) solve();
        }

        private function updateAirborne(dt:Number, x:Number, z:Number, ground:Function, owner:Object, air:Number):void
        {
            var sinY:Number = Math.sin(yaw), cosY:Number = Math.cos(yaw);
            var groundY:Number = Number(ground(owner, x, z)), baseY:Number = groundY + air;
            var vyNorm:Number = clampAbs(airVel / jump, 1.25);
            var prog:Number = clamp01(0.5 - 0.5 * clampAbs(vyNorm, 1));
            var launchPush:Number = (1 - smooth(0, 0.26, prog)) * smooth(0.15, 0.75, vyNorm);
            var reachPhase:Number = smooth(0.5, 0.96, prog);
            var tuckBell:Number = Math.sin(Math.PI * smooth(0.03, 0.97, prog)) * smooth(0.04 * s, 0.32 * s, air);
            var moveJump:Number = smooth(0.3, 3.2, speed), sprintJump:Number = sprint, fwdSign:Number = 1 - 1.55 * back;
            var followXZ:Number = ease(dt, 0.05), followY:Number = ease(dt, 0.04);
            var followPitch:Number = launchPush > 0.25 ? ease(dt, 0.02) : followXZ;
            for (var i:int = 0; i < 2; i++) {
                var foot:PedFoot = feet[i];
                var footSign:Number = i == 0 ? 1 : -1;
                var isLead:Boolean = footSign * jumpLead > 0;
                var lat:Number = foot.side * G_SPREAD * s;
                var standZ:Number = ((-0.115 + 0.028 * footSign) * tuckBell + 0.025 * reachPhase) * s;
                var standY:Number = ANKLE_H * s + (-0.035 * launchPush + 0.215 * tuckBell + 0.012 * reachPhase) * s;
                var standPitch:Number = 0.62 * launchPush + 0.26 * tuckBell + 0.3 * reachPhase;
                var moveZ:Number = 0, moveY:Number = 0, movePitch:Number = 0;
                if (isLead) {
                    var driveZ:Number = (0.16 + 0.06 * sprintJump) * (1 - 0.3 * launchPush) * (1 - 0.35 * reachPhase) + (0.27 + 0.07 * sprintJump) * reachPhase;
                    moveZ = driveZ * fwdSign * s;
                    moveY = ANKLE_H * s + (0.03 * launchPush + (0.24 + 0.06 * sprintJump) * tuckBell + 0.015 * reachPhase) * s;
                    movePitch = 0.16 * launchPush + 0.1 * tuckBell + lerp(0.14, -0.1, sprintJump) * reachPhase;
                } else {
                    var sweepBack:Number = (0.34 + 0.13 * sprintJump) * (0.55 * launchPush + 0.9 * tuckBell);
                    var cycleUnder:Number = (0.13 + 0.04 * sprintJump) * reachPhase;
                    moveZ = -(sweepBack * (1 - 0.65 * reachPhase) + cycleUnder) * fwdSign * s;
                    moveY = ANKLE_H * s + (-0.04 * launchPush + (0.2 + 0.07 * sprintJump) * tuckBell + 0.065 * reachPhase) * s;
                    movePitch = 0.68 * launchPush + 0.52 * tuckBell + 0.24 * reachPhase;
                }
                var localZ:Number = lerp(standZ, moveZ, moveJump);
                var targetRx:Number = cosY * lat + sinY * localZ;
                var targetRz:Number = -sinY * lat + cosY * localZ;
                var targetRy:Number = lerp(standY, moveY, moveJump);
                var targetPitch:Number = lerp(standPitch, movePitch, moveJump);
                foot.swing = false;
                foot.rx += (targetRx - foot.rx) * followXZ;
                foot.rz += (targetRz - foot.rz) * followXZ;
                foot.ry += (targetRy - foot.ry) * followY;
                foot.ax = x + foot.rx; foot.az = z + foot.rz;
                var footGround:Number = Number(ground(owner, foot.ax, foot.az));
                foot.pitch += (targetPitch - foot.pitch) * followPitch;
                var soleDepth:Number = (ANKLE_H * Math.cos(foot.pitch) + Math.max(0.208 * Math.sin(foot.pitch), -0.088 * Math.sin(foot.pitch))) * s;
                foot.ay = Math.max(footGround + soleDepth, baseY + foot.ry);
                foot.px = foot.ax; foot.pz = foot.az; foot.py = footGround;
                foot.yaw = foot.swingYaw = yaw + foot.side * G_TOE_OUT;
                foot.toe *= 1 - followXZ;
                foot.contact = foot.stance = 0;
            }
            standY = standingHeight(groundY);
            var standOff:Number = standingHeight(0);
            var targetPelvisOff:Number = standOff + (0.01 * launchPush - (0.036 + 0.016 * moveJump) * tuckBell - 0.028 * reachPhase) * s;
            airPelvisOff += (targetPelvisOff - airPelvisOff) * followY;
            basePelvisY = standY;
            pelvisY = baseY + airPelvisOff;
            var targetTilt:Number = 0.025 + (-0.025 * launchPush + (0.035 + 0.095 * moveJump) * tuckBell + 0.045 * reachPhase) * fwdSign;
            pelvisTilt += (targetTilt - pelvisTilt) * _e12;
            pelvisRoll *= 1 - _e15;
            pelvisYaw += (clampAbs(-0.11 * moveJump * jumpLead * tuckBell, 0.13) - pelvisYaw) * _e12;
            sway *= 1 - _e12;
        }

        private function updateLean():void
        {
            if (time >= leanAt) {
                var n:int = ++leanCount;
                var r:Number = prand(seed * 3.71 + n * 1.13);
                var side:Number = leanTarget != 0 ? -(leanTarget < 0 ? -1 : 1) : (r < 0.5 ? 1 : -1);
                leanTarget = r < 0.18 ? 0 : side * (0.55 + 0.45 * prand(seed * 5.3 + n * 2.71));
                leanAt = time + lerp(IDLE_MIN_HOLD, IDLE_MAX_HOLD, prand(seed * 1.9 + n * 0.77));
            }
            lean += (leanTarget * (1 - gait) - lean) * _e35;
        }

        private function updateAttention(dt:Number, air:Number):void
        {
            var idle:Number = 1 - gait;
            if (time >= actAt) {
                var n:int = ++actCount;
                var r:Number = prand(seed * 2.33 + n * 1.71);
                var next:int = ACT_NONE;
                if (prop == PROP_CUP) next = ACT_CUP;
                else if (prop == PROP_PHONE) next = r < (waiting || idle > 0.5 ? 0.6 : 0.34) ? ACT_TEXT : (r > 0.82 ? ACT_CALL : ACT_NONE);
                actNext = next;
                actAt = time + 6 + 14 * prand(seed * 1.37 + n * 2.9);
            }
            var wanted:int = actNext;
            if (talking >= 0) wanted = prop == PROP_CUP ? ACT_CUP : (talking > 0.5 ? ACT_TALK : ACT_LISTEN);
            var free:Boolean = run > 0.15 || air != 0 || airBlend > 0.05;
            if (act != wanted && actBlend < 0.06) act = wanted;
            var target:Number = (!free && act == wanted && act != ACT_NONE) ? 1 : 0;
            actBlend += (target - actBlend) * _e22;
            if (prop == PROP_PHONE) holding = ((act == ACT_TEXT || act == ACT_CALL) && actBlend > 0.35) ? PROP_PHONE : PROP_NONE;

            if (time >= gazeAt) {
                var n2:int = ++gazeCount;
                var r2:Number = prand(seed * 4.19 + n2 * 0.83);
                var side2:Number = 2 * prand(seed * 2.71 + n2 * 1.93) - 1;
                var reach:Number = waiting ? 0.95 : lerp(0.34, 0.65, idle);
                gazeYaw = r2 < 0.42 ? side2 * 0.08 : side2 * reach;
                gazePitch = 0.03 + 0.13 * prand(seed * 1.13 + n2 * 3.1) * (r2 < 0.7 ? 1 : -0.5);
                gazeAt = time + (r2 < 0.42 ? 1.6 : 0.7) + 2.4 * prand(seed * 0.57 + n2 * 1.31);
            }
            var yawL:Number = gazeYaw, pitchL:Number = gazePitch;
            if (talking >= 0) {
                yawL *= talking > 0.5 ? 0.45 : 0.12;
                pitchL = 0.03 + (talking > 0.5 ? 0.04 * Math.sin(time * 4.1 + seed) : 0.07 * Math.max(0, Math.sin(time * 7)) * Math.max(0, Math.sin(time * 0.9 + seed)));
            } else if (act == ACT_TEXT) {
                var up:Number = prand(seed * 3.3 + gazeCount) < 0.25 ? 1 : 0;
                yawL *= 0.4 * up;
                pitchL = -0.3 * up;
            }
            lookYaw += (yawL - lookYaw) * _e15;
            lookPitch += (pitchL - lookPitch) * _e15;
        }

        public function duty():Number
        {
            var d:Number = lerp(G_DUTY_WALK, lerp(G_DUTY_RUN, 0.225, sprint), run);
            return striding > 0 ? lerp(d, strider.duty, striding) : d;
        }

        private function updateGait(dt:Number, x:Number, z:Number, heading:Number, yawErr:Number, ground:Function, owner:Object):void
        {
            var g:Number = gait, runN:Number = run, sprintN:Number = sprint, spd:Number = speed;
            var sinY:Number = Math.sin(yaw), cosY:Number = Math.cos(yaw);
            var dutyV:Number = duty(), stridingV:Number = striding;
            var turnSignal:Number = Math.max(Math.abs(yawErr), Math.abs(yawRate) * 0.35);
            var turning:Number = smooth(0.15, 1.2, turnSignal);
            var settleSq:Number = (0.07 * s) * (0.07 * s);
            var f:Number = 0;
            if (spd > 0.08) {
                var walkF:Number = Math.pow(spd, 0.48) / (1.12 * s * stride);
                var runF:Number = (1.42 + 0.12 * Math.max(0, spd - 2.4)) / Math.sqrt(s);
                var turnQ:Number = G_TURN_QUICKEN * (1 - 0.65 * runN);
                f = Math.max(G_START_CADENCE, lerp(walkF, runF, runN));
                if (stridingV > 0) f = lerp(f, strider.cadence / Math.sqrt(s), stridingV);
                f *= 1 + turnQ * turning;
            } else {
                var unsettled:Boolean = false, anySwing:Boolean = false;
                var stopSettleSq:Number = (0.12 * s) * (0.12 * s);
                for (var fi:int = 0; fi < 2; fi++) {
                    var foot0:PedFoot = feet[fi];
                    restPoint(foot0, x, z, yaw, _v);
                    var fdx:Number = foot0.px - _v.x, fdz:Number = foot0.pz - _v.z;
                    var tolSq:Number = gait > 0.05 ? stopSettleSq : settleSq;
                    if (foot0.swing) anySwing = true;
                    if (foot0.swing || fdx * fdx + fdz * fdz > tolSq || Math.abs(wrap(foot0.yaw - yaw - foot0.side * G_TOE_OUT)) > 0.25) unsettled = true;
                }
                if (unsettled) f = anySwing ? G_MIN_CADENCE * 1.25 : G_MIN_CADENCE;
            }
            if (Math.abs(yawErr) > 0.12 || Math.abs(yawRate) > 0.35) f = Math.max(f, G_MIN_CADENCE * (1 + 0.6 * turning));
            var reach:Number = legLength * 0.997;
            if (f > 0 && runN < 0.5) {
                for (var fj:int = 0; fj < 2; fj++) {
                    var foot1:PedFoot = feet[fj];
                    if (foot1.swing) continue;
                    var hx:Number = x + cosY * foot1.side * HIP_X * s, hz:Number = z - sinY * foot1.side * HIP_X * s;
                    var dropR:Number = standY - (reachTop(foot1.ax, foot1.ay, foot1.az, hx, hz, reach) + (PELVIS_Y - HIP_Y) * s);
                    f *= 1 + 1.5 * (1 - runN * 2) * (strider != null ? smooth(0.05 * s, 0.12 * s, dropR) : smooth(0.14 * s, 0.22 * s, dropR));
                }
            }
            var prev:Number = phase;
            phase = (phase + f * dt) % 1;
            var tSwing:Number = f > 0 ? (1 - dutyV) / f : 0.4, tStance:Number = f > 0 ? dutyV / f : 0.6;
            var turningInPlace:Boolean = Math.abs(yawErr) > 0.12 || Math.abs(yawRate) > 0.35;
            for (var i:int = 0; i < 2; i++) {
                var foot:PedFoot = feet[i], other:PedFoot = feet[1 - i];
                var lp0:Number = (prev + i * 0.5) % 1, lp:Number = (phase + i * 0.5) % 1;
                if (f > 0 && foot.swing && lp < lp0) touchDown(foot);
                else if (f > 0 && !foot.swing && lp >= dutyV && lp >= lp0) {
                    var needLift:Boolean = spd > 0.14 || turningInPlace || other.swing;
                    if (!needLift) {
                        restPoint(foot, x, z, yaw, _v);
                        var fdx2:Number = foot.px - _v.x, fdz2:Number = foot.pz - _v.z;
                        var stopSettleSq2:Number = (0.15 * s) * (0.15 * s);
                        needLift = fdx2 * fdx2 + fdz2 * fdz2 > stopSettleSq2 || Math.abs(wrap(foot.yaw - yaw - foot.side * G_TOE_OUT)) > 0.25;
                    }
                    if (needLift) liftOff(foot, x, z, 0);
                }
                if (foot.swing) swingFoot(foot, other, clamp01((lp - dutyV) / (1 - dutyV)), tSwing, tStance, x, z, heading, turning, ground, owner);
                else stanceFoot(foot, clamp01(lp / dutyV), x, z, lp);
            }
            var left:PedFoot = feet[0], right:PedFoot = feet[1];
            var idle:Number = 1 - g;
            var zl:Number = (left.ax - x) * sinY + (left.az - z) * cosY, zr:Number = (right.ax - x) * sinY + (right.az - z) * cosY;
            var spreadF0:Number = (zl - zr) / s;
            var latL:Number = (left.ax - x) * cosY - (left.az - z) * sinY, latR:Number = (right.ax - x) * cosY - (right.az - z) * sinY;
            var cSum:Number = left.contact + right.contact;
            var weightLat:Number = cSum > 0.01 ? (left.contact * latL + right.contact * latR) / cSum : 0;
            var swayTarget:Number = weightLat * 0.4 * g * (1 - runN * 0.65) - bank * 0.45 * s + (IDLE_SHIFT * lean + 0.004 * Math.sin(time * 0.7)) * s * idle;
            sway += (swayTarget - sway) * _e12;
            var activeSplit:Number = thighSplit || spreadF0;
            var targetPelvisYaw:Number = clampAbs(-0.13 * activeSplit * g * hips, 0.17);
            pelvisYaw += (targetPelvisYaw - pelvisYaw) * _e07;
            var targetPelvisRoll:Number = 0.042 * hips * g * (left.contact - right.contact) * (1 - runN * 0.55) + IDLE_ROLL * lean * idle;
            pelvisRoll += (targetPelvisRoll - pelvisRoll) * _e10;
            var fwdLean:Number = 1 - 1.15 * back;
            var prepSquat:Number = smooth(0, 0.78, jumpPrep) * (1 - 0.55 * smooth(0.82, 1, jumpPrep));
            var prepPush:Number = smooth(0.76, 1, jumpPrep);
            var targetPelvisTilt:Number = 0.025 + (0.02 * g + (0.055 + 0.035 * sprintN) * runN) * fwdLean + 0.14 * prepSquat * (1 - 0.5 * runN);
            pelvisTilt += (targetPelvisTilt - pelvisTilt) * (jumpPrep > 0.01 ? _e045 : _e15);
            spreadF = spreadF0;
            var turnArm:Number = Math.sin(2 * Math.PI * phase) * 0.22 * smooth(0.4, 2.2, Math.abs(yawRate)) * (1 - g);
            arm += (activeSplit + turnArm - arm) * _e045;
            var body:Vector.<Number> = stridingV > 0 ? strider.readBody(phase) : null;
            if (body != null) {
                sway += (body[0] * s - bank * 0.45 * s - sway) * stridingV;
                var pt:Vector.<Number> = strider.readPelvis(phase);
                pelvisTurn[0] = pt[0]; pelvisTurn[1] = pt[1]; pelvisTurn[2] = pt[2]; pelvisTurn[3] = pt[3];
            }
            setPelvisRotation();
            var stepWeights:Number = left.contact + right.contact;
            var footGround:Number = stepWeights > 0.01 ? (left.contact * left.py + right.contact * right.py) / stepWeights : (left.py + right.py) * 0.5;
            var groundAvg:Number = lerp(footGround, Number(ground(owner, x, z)), 0.35 * g + 0.35 * runN);
            standY += (standingHeight(groundAvg) - standY) * ease(dt, 0.085);
            var stepRatio:Number = f > 0 ? Math.min(1.2, spd / (2 * f * 0.72 * s)) : 0;
            var walkWave:Number = 0.5 + 0.5 * Math.cos(4 * Math.PI * (phase - 0.13));
            var walkDrop:Number = s * g * G_BOB * stepRatio * walkWave;
            var runWave:Number = 0.5 + 0.5 * Math.cos(4 * Math.PI * (phase - dutyV * 0.45));
            var runAmp:Number = lerp(0.036, 0.02, sprintN), runBase:Number = lerp(0.014, 0.022, sprintN);
            var runDrop:Number = s * (runBase + runAmp * runWave);
            var drop:Number = lerp(walkDrop, runDrop, runN);
            if (body != null) drop = lerp(drop, -body[1] * s, stridingV);
            var y:Number = standY - drop - IDLE_DROP * s * Math.abs(lean) * idle;
            var lowest:Number = standY - G_MAX_DROP * s;
            var k:Number = s * (0.004 + 0.03 * Math.max(g, runN));
            var swingRelease:Number = 1.4 + 4.0 * runN, landPrep:Number = lerp(0.55, 4.0, runN), runAir:Number = runN * s;
            for (var j:int = 0; j < 2; j++) {
                var foot2:PedFoot = feet[j];
                hipOffset(j, _v);
                var hx2:Number = x + cosY * sway + _v.x, hz2:Number = z - sinY * sway + _v.z;
                if (foot2.swing) {
                    var w:Number = foot2.w, tRem:Number = (1 - w) * tSwing;
                    var flightFree:Number = runAir * (0.18 + 0.25 * smooth(0, 0.1, w)) * (1 - 0.85 * smooth(0.9, 1, w));
                    var fromLiftOff:Number = reachTop(foot2.ax, foot2.ay, foot2.az, hx2, hz2, reach) + flightFree + swingRelease * s * w * w;
                    var toLanding:Number = reachTop(foot2.ex, foot2.ey, foot2.ez, hx2 + tvx * tRem, hz2 + tvz * tRem, reach) + flightFree + landPrep * s * (1 - w) * (1 - w);
                    var swingFloor:Number = standingHeight(Math.min(foot2.lground, foot2.ty)) - G_MAX_DROP * s;
                    y = smin(y, Math.max(Math.min(lowest, swingFloor), Math.min(fromLiftOff, toLanding) - _v.y), k);
                } else {
                    var stanceRelease:Number = (0.018 * g + 0.18 * runN) * s * smooth(0.45, 1.0, 1 - foot2.contact) + 0.03 * runN * s * (1 - smooth(0, 0.28, foot2.stance));
                    var stanceFloor:Number = standingHeight(foot2.py) - G_MAX_DROP * s;
                    y = smin(y, Math.max(Math.min(lowest, stanceFloor), reachTop(foot2.ax, foot2.ay, foot2.az, hx2, hz2, reach) + stanceRelease - _v.y), k);
                }
            }
            basePelvisY += (y - basePelvisY) * lerp(_e045, _e015, stridingV);
            var prepDrop:Number = s * lerp(0.115, 0.048, runN) * prepSquat - s * 0.018 * prepPush;
            pelvisY = basePelvisY - landDrop - prepDrop;
        }

        private function touchDown(foot:PedFoot):void
        {
            foot.swing = false; foot.w0 = 0; foot.px = foot.tx; foot.py = foot.ty; foot.pz = foot.tz; foot.yaw = foot.tyaw;
        }
        private function liftOff(foot:PedFoot, x:Number, z:Number, w0:Number = 0):void
        {
            foot.swing = true; foot.w0 = w0;
            foot.lx = foot.ax; foot.ly = foot.ay; foot.lz = foot.az;
            foot.rx = foot.ax - x; foot.rz = foot.az - z;
            foot.lyaw = foot.yaw; foot.lpitch = foot.pitch; foot.ltoe = foot.toe; foot.lground = foot.py;
        }

        private function stanceFoot(foot:PedFoot, u:Number, x:Number, z:Number, phase:Number = 0):void
        {
            var g:Number = gait, runN:Number = run, sprintN:Number = sprint;
            var stepScale:Number = smooth(0.15, 1.35, speed);
            var heelOff:Number = lerp(G_HEEL_OFF_WALK, G_HEEL_OFF_RUN, runN), toeOff:Number = lerp(G_TOE_OFF_WALK, G_TOE_OFF_RUN, runN);
            var strikePitch:Number = G_HEEL_STRIKE * g * (1 - runN * (0.52 + 0.36 * sprintN));
            var fPitch:Number = 0;
            if (u < G_HEEL_ROLL) { var t:Number = 1 - u / G_HEEL_ROLL; fPitch = strikePitch * t * t; }
            else if (u > heelOff) { var t2:Number = (u - heelOff) / (1 - heelOff); fPitch = toeOff * g * (0.45 + 0.55 * stepScale) * Math.pow(t2, lerp(1.22, 1.35, runN)); }
            var bPitch:Number = 0;
            if (u < 0.26) { var t3:Number = 1 - u / 0.26; bPitch = 0.24 * g * (0.5 + 0.5 * stepScale) * t3 * t3; }
            else if (u > 0.72) { var t4:Number = (u - 0.72) / 0.28; bPitch = -0.08 * g * (1 - runN * 0.5) * t4 * t4; }
            var landCushion:Number = landRoll * (1 - smooth(0.35, 1.8, speed)) + 0.36 * smooth(0.58, 1, jumpPrep) * (1 - 0.45 * runN);
            var pitch:Number = lerp(fPitch, bPitch, back);
            if (striding > 0) pitch = lerp(pitch, strider.readFoot(phase)[3], striding);
            pitch += landCushion;
            plant(foot, pitch, pitch > 0 ? TOE_JOINT : HEEL);
            foot.rx = foot.ax - x; foot.rz = foot.az - z;
            foot.toe = pitch > 0 ? -pitch : 0;
            foot.swingYaw = foot.yaw;
            foot.contact = 1 - 0.75 * smooth(lerp(G_HEEL_OFF_WALK, 0.32, runN), lerp(1, 0.65, runN), u) * Math.max(g, runN);
            foot.stance = Math.sin(Math.PI * u);
        }

        private function swingFoot(foot:PedFoot, other:PedFoot, rawW:Number, tSwing:Number, tStance:Number, x:Number, z:Number, heading:Number, turning:Number, ground:Function, owner:Object):void
        {
            var g:Number = gait, runN:Number = run, sprintN:Number = sprint;
            var w:Number = foot.w0 != 0 ? clamp01((rawW - foot.w0) / Math.max(0.05, 1 - foot.w0)) : rawW;
            foot.w = w; foot.stance = 0;
            var tRem:Number = (1 - rawW) * tSwing;
            var yawPred:Number = yaw + clampAbs(wrap(heading - yaw) + yawRate * tRem * 0.35, lerp(G_TURN_RATE, G_WALK_TURN_RATE, g) * tRem);
            var sn:Number = Math.sin(yawPred), cs:Number = Math.cos(yawPred);
            var lat:Number = foot.side * G_SPREAD * s;
            var baseLead:Number = lerp(G_LAND_LEAD_WALK, lerp(G_LAND_LEAD_RUN, 0.37, sprintN), runN);
            var leadShare:Number = lerp(baseLead, 0.56, back) * (1 - G_TURN_SHORTEN * turning);
            var leadTime:Number = tStance * leadShare;
            foot.tx = x + tvx * (tRem + leadTime) + cs * lat;
            foot.tz = z + tvz * (tRem + leadTime) - sn * lat;
            var stridingV:Number = striding;
            if (stridingV > 0) {
                var landing:Vector.<Number> = strider.readFoot(0);
                ankleAt(0, 0, 0, 0, landing[3], landing[3] > 0 ? TOE_JOINT : HEEL, 1, _v);
                var ahead:Number = (landing[2] - _v.z) * (1 - G_TURN_SHORTEN * turning) * s;
                var out0:Number = landing[0] * foot.side * s;
                foot.tx = lerp(foot.tx, x + tvx * tRem + sn * ahead + cs * out0, stridingV);
                foot.tz = lerp(foot.tz, z + tvz * tRem + cs * ahead - sn * out0, stridingV);
            }
            var gap:Number = lerp(G_FOOT_GAP, 0.06, stridingV * smooth(2, 2.6, speed)) * s;
            var across:Number = ((foot.tx - other.ax) * cs - (foot.tz - other.az) * sn) * foot.side;
            if (!other.swing && across < gap) { foot.tx += cs * foot.side * (gap - across); foot.tz -= sn * foot.side * (gap - across); }
            foot.ty = Number(ground(owner, foot.tx, foot.tz));
            foot.tyaw = yawPred + foot.side * G_TOE_OUT;
            var stepScale:Number = smooth(0.15, 1.35, speed);
            var fStrike:Number = G_HEEL_STRIKE * g * (1 - runN * (0.52 + 0.36 * sprintN)), bStrike:Number = 0.22 * g * (0.5 + 0.5 * stepScale);
            var strike:Number = lerp(fStrike, bStrike, back);
            if (stridingV > 0) strike = lerp(strike, strider.readFoot(0)[3], stridingV);
            ankleAt(foot.tx, foot.ty, foot.tz, foot.tyaw, strike, strike > 0 ? TOE_JOINT : HEEL, s, _v);
            foot.ex = _v.x; foot.ey = _v.y; foot.ez = _v.z;

            var futX:Number = x + tvx * tRem, futZ:Number = z + tvz * tRem;
            var r1x:Number = foot.ex - futX, r1z:Number = foot.ez - futZ;
            var drx:Number = r1x - foot.rx, drz:Number = r1z - foot.rz;
            var v0Scale:Number = lerp(0.26, 0.08, runN) * (1 - 0.65 * back);
            var m0x:Number = clampAbs(-vx * tSwing * v0Scale, Math.abs(drx) * 0.45 + 0.04 * s), m0z:Number = clampAbs(-vz * tSwing * v0Scale, Math.abs(drz) * 0.45 + 0.04 * s);
            var m1Scale:Number = lerp(0.32, 0.58, runN) * (1 - 0.55 * back);
            var m1x:Number = clampAbs(-vx * tSwing * m1Scale, Math.abs(drx) * 1.05 + 0.04 * s), m1z:Number = clampAbs(-vz * tSwing * m1Scale, Math.abs(drz) * 1.05 + 0.04 * s);
            var sinY:Number = Math.sin(yaw), cosY:Number = Math.cos(yaw);
            var w2:Number = w * w, w3:Number = w2 * w;
            var h00:Number = 2 * w3 - 3 * w2 + 1, h10:Number = w3 - 2 * w2 + w, h01:Number = -2 * w3 + 3 * w2, h11:Number = w3 - w2;
            foot.ax = x + h00 * foot.rx + h10 * m0x + h01 * r1x + h11 * m1x;
            foot.az = z + h00 * foot.rz + h10 * m0z + h01 * r1z + h11 * m1z;

            var stepDown:Boolean = foot.ty < foot.lground - 0.02;
            var walkEY:Number = stepDown ? smooth(0.36, 1, w) : smooth(0, 0.96, w);
            var eY:Number = lerp(walkEY, w2 * (3 - 2 * w), runN);
            var stepLen:Number = Math.sqrt(drx * drx + drz * drz);
            var liveRun:Number = smooth(1.8, 3.2, speed) * runN;
            var runClear:Number = lerp(0.18, 0.28, sprintN) * (1 - 0.45 * back) * s;
            var stepChange:Number = Math.max(0, foot.ty - foot.lground) * 1.15 + Math.max(0, foot.lground - foot.ty) * 0.25;
            var walkClear:Number = (0.022 + 0.036 * Math.min(1, stepLen / (0.8 * s))) * s;
            var walkBump:Number = 0.72 * Math.sin(Math.PI * Math.pow(w, 0.72)) + 0.28 * Math.sin(Math.PI * w);
            var runBump:Number = liveRun > 0 ? Math.sin(Math.PI * Math.pow(w, 0.68)) * (1 - 0.22 * w2) : 0;
            foot.ay = lerp(foot.ly, foot.ey, eY) + lerp(walkClear * walkBump, runClear * runBump, liveRun) + stepChange * Math.sin(Math.PI * w);

            var hasStep:Boolean = false, stepPitch:Number = 0;
            if (stridingV > 0) {
                var off:Number = 1 - (1 - duty()) * (1 - foot.w0);
                var stepA:Vector.<Number> = strider.readFoot(off);
                var x0:Number = stepA[0] * foot.side, y0:Number = stepA[1], z0:Number = stepA[2], pitch0:Number = stepA[3];
                var stepB:Vector.<Number> = strider.readFoot(1);
                var x1:Number = stepB[0] * foot.side, y1:Number = stepB[1], z1:Number = stepB[2];
                var stepC:Vector.<Number> = strider.readFoot(1 - (1 - duty()) * (1 - rawW));
                var e:Number = w2 * (3 - 2 * w), sx:Number = stepC[0] * foot.side, sz:Number = stepC[2], sp3:Number = stepC[3];
                hasStep = true; stepPitch = sp3;
                var flat:Number = ANKLE_H * s;
                var across0:Number = foot.rx * cosY - foot.rz * sinY - x0 * s, along0:Number = foot.rx * sinY + foot.rz * cosY - z0 * s;
                var across1:Number = r1x * cs - r1z * sn - x1 * s, along1:Number = r1x * sn + r1z * cs - z1 * s;
                var acrossV:Number = sx * s + lerp(across0, across1, e), alongV:Number = sz * s + lerp(along0, along1, e);
                var height:Number = stepC[1] * s + lerp(foot.ly - y0 * s - flat, foot.ey - y1 * s - flat, eY) + flat + stepChange * Math.sin(Math.PI * w);
                foot.ax = lerp(foot.ax, x + acrossV * cosY + alongV * sinY, stridingV);
                foot.az = lerp(foot.az, z - acrossV * sinY + alongV * cosY, stridingV);
                foot.ay = lerp(foot.ay, height, stridingV);
                foot.pitchOff = foot.lpitch - pitch0;
            }
            var pass:Number = ((foot.ax - other.ax) * cs - (foot.az - other.az) * sn) * foot.side;
            var alongM:Number = Math.abs((foot.ax - other.ax) * sn + (foot.az - other.az) * cs);
            if (!other.swing && pass < gap) {
                var outV:Number = (gap - pass) * Math.sin(Math.PI * w) * (1 - smooth(0.12 * s, 0.3 * s, alongM));
                foot.ax += cs * foot.side * outV; foot.az -= sn * foot.side * outV;
            }
            var midLift:Number = lerp(-0.12 * (1 - runN), 0.06, back) * g * Math.sin(Math.PI * w);
            foot.pitch = foot.lpitch * (1 - smooth(0, 0.5, w)) + strike * smooth(0.55, 1, w) + midLift;
            foot.toe = lerp(foot.ltoe, 0, smooth(0, 0.3, w));
            if (hasStep) foot.pitch = lerp(foot.pitch, stepPitch + foot.pitchOff * (1 - smooth(0, 0.4, w)), stridingV);
            var eYaw:Number = w2 * (3 - 2 * w);
            foot.swingYaw = foot.lyaw + wrap(foot.tyaw - foot.lyaw) * eYaw;
            var solePitch:Number = Math.sin(foot.pitch);
            var clearance:Number = ANKLE_H * s + Math.max(solePitch * 0.14 * s, -solePitch * 0.08 * s);
            if (hasStep && solePitch > 0) clearance = lerp(clearance, (ANKLE_H * Math.cos(foot.pitch) + 0.135 * solePitch + 0.073 * Math.max(0, Math.sin(foot.pitch + foot.toe))) * s, stridingV);
            var minAnkleY:Number = Number(ground(owner, foot.ax, foot.az)) + clearance;
            if (foot.ay < minAnkleY) foot.ay = minAnkleY;
            foot.contact = Math.max(0.25 * (1 - smooth(0, 0.2, w)), smooth(0.82, 1, w));
        }

        private function setPelvisRotation():void
        {
            qY(_qPelvis, yaw + pelvisYaw);
            _qPelvis.multiply(qZ(_q, pelvisRoll + bank)).multiply(qX(_q, pelvisTilt));
            var stridingV:Number = striding * (1 - airBlend);
            if (stridingV > 0) {
                _q2.set(pelvisTurn[0], pelvisTurn[1], pelvisTurn[2], pelvisTurn[3]).normalize().premultiply(qX(_q, push)).premultiply(qZ(_q, bank)).premultiply(qY(_q, yaw));
                blendQ(_qPelvis, _q2, stridingV);
            }
        }

        private function hipOffset(i:int, out:V3):V3
        {
            return out.copy(bind[bThigh(i)]).sub(bind[BONE_PELVIS]).multiplyScalar(s).applyQuaternion(_qPelvis);
        }
        private function jointFrom(parent:int, child:int, q:Q4, parentPos:V3, out:V3):V3
        {
            var px:Number = parentPos.x, py:Number = parentPos.y, pz:Number = parentPos.z;
            var cx:Number = bind[child].x - bind[parent].x, cy:Number = bind[child].y - bind[parent].y, cz:Number = bind[child].z - bind[parent].z;
            // apply quaternion q to (cx,cy,cz)*s
            var vx:Number = cx * s, vy:Number = cy * s, vz:Number = cz * s;
            var qx:Number = q.x, qy:Number = q.y, qz:Number = q.z, qw:Number = q.w;
            var tx:Number = 2 * (qy * vz - qz * vy), ty:Number = 2 * (qz * vx - qx * vz), tz:Number = 2 * (qx * vy - qy * vx);
            out.x = px + vx + qw * tx + (qy * tz - qz * ty);
            out.y = py + vy + qw * ty + (qz * tx - qx * tz);
            out.z = pz + vz + qw * tz + (qx * ty - qy * tx);
            return out;
        }

        private function writeBone(b:int, q:Q4, p:V3):void
        {
            var bp:V3 = bind[b];
            // _v2 = qrot(q, bind[b]) * s
            var qx:Number = q.x, qy:Number = q.y, qz:Number = q.z, qw:Number = q.w;
            var vx:Number = bp.x * s, vy:Number = bp.y * s, vz:Number = bp.z * s;
            var tx:Number = 2 * (qy * vz - qz * vy), ty:Number = 2 * (qz * vx - qx * vz), tz:Number = 2 * (qx * vy - qy * vx);
            var ox:Number = vx + qw * tx + (qy * tz - qz * ty), oy:Number = vy + qw * ty + (qz * tx - qx * tz), oz:Number = vz + qw * tz + (qx * ty - qy * tx);
            var o:int = b * 8, a:Vector.<Number> = pose;
            a[o] = q.x; a[o + 1] = q.y; a[o + 2] = q.z; a[o + 3] = q.w;
            a[o + 4] = p.x - ox; a[o + 5] = p.y - oy; a[o + 6] = p.z - oz; a[o + 7] = s;
        }
        private function writeHand(forearm:int, q:Q4, elbowP:V3):void
        {
            var hand:int = forearm == BONE_FOREARM_L ? BONE_HAND_L : BONE_HAND_R;
            writeBone(hand, q, jointFrom(forearm, hand, q, elbowP, _ra));
        }
        private function writeFoot(i:int, ankleP:V3, qFoot:Q4, toeBend:Number):void
        {
            writeBone(bFoot(i), qFoot, ankleP);
            jointFrom(bFoot(i), bToe(i), qFoot, ankleP, _v);
            _q2.copy(qFoot).multiply(qX(_q, toeBend));
            writeBone(bToe(i), _q2, _v);
        }

        private function basis(up:V3, front:V3, out:Q4):Q4
        {
            _by.copy(up).normalize();
            _bz.copy(front).addScaledVector(_by, -front.dot(_by));
            if (_bz.lengthSq() < 1e-8) {
                if (Math.abs(_by.z) < 0.9) _bz.set(0, 0, 1).addScaledVector(_by, -_by.z);
                else _bz.set(0, 1, 0).addScaledVector(_by, -_by.y);
            }
            _bz.normalize();
            _bx.crossVectors(_by, _bz);
            return out.setFromBasis(_bx, _by, _bz);
        }

        private function limb(upper:int, lower:int, root:V3, target:V3, l1:Number, l2:Number, pole:V3, front:V3, tilt:Number = 0, soft:Number = 0):V3
        {
            _dir.subVectors(target, root);
            var lengthV:Number = _dir.length();
            _dir.divideScalar(lengthV || 1);
            var maxLen:Number = l1 + l2;
            var dist:Number;
            if (soft > 0) {
                var margin:Number = maxLen * soft, free:Number = maxLen * (1 - soft * 1.15);
                dist = lengthV <= free ? lengthV : free + margin * (1 - Math.exp(-(lengthV - free) / margin));
            } else dist = Math.min(maxLen * 0.9999, lengthV);
            dist = Math.max(Math.abs(l1 - l2) + 1e-3, Math.min(maxLen * 0.9999, dist));
            _bend.copy(pole).addScaledVector(_dir, -pole.dot(_dir));
            if (_bend.lengthSq() < 1e-8) _bend.set(Math.sin(yaw), 0, Math.cos(yaw));
            _bend.normalize();
            var cosA:Number = (l1 * l1 + dist * dist - l2 * l2) / (2 * l1 * dist);
            _knee.copy(root).addScaledVector(_dir, l1 * cosA).addScaledVector(_bend, l1 * Math.sqrt(Math.max(0, 1 - cosA * cosA)));
            _ankle.copy(root).addScaledVector(_dir, dist);
            basis(_v2.subVectors(root, _knee), front, _qUpper);
            _ux.copy(_bx);
            if (tilt != 0) _qUpper.multiply(qZ(_q, -tilt));
            writeBone(upper, _qUpper, root);
            _by.subVectors(_knee, _ankle).normalize();
            _bz.crossVectors(_ux, _by);
            if (_bz.lengthSq() < 1e-8) basis(_v2.subVectors(_knee, _ankle), front, _q2);
            else {
                _bz.normalize();
                _bx.crossVectors(_by, _bz);
                _q2.setFromBasis(_bx, _by, _bz);
            }
            if (tilt != 0) _q2.multiply(qZ(_q, -tilt));
            writeBone(lower, _q2, _knee);
            if (lower < BONE_THIGH_L) writeHand(lower, _q2, _knee);
            return _ankle;
        }

        private function solveLeg(i:int, hipP:V3, ankleTarget:V3, footYaw:Number):V3
        {
            _pole.set(Math.sin(footYaw) + Math.sin(yaw), 0, Math.cos(footYaw) + Math.cos(yaw));
            _front.set(Math.sin(footYaw), 0, Math.cos(footYaw)).addScaledVector(_pole, 0.5);
            return limb(bThigh(i), bShin(i), hipP, ankleTarget, THIGH * s, SHIN * s, _pole, _front, 0, 0.012);
        }

        private function solveRise(time:Number, groundY:Number, keys:Vector.<Vector.<Number>>, kneePole:Vector.<Number>):void
        {
            var frame:int = 0;
            while (frame < keys.length - 2 && time > keys[frame + 1][0]) frame++;
            var a:Vector.<Number> = keys[frame], b:Vector.<Number> = keys[frame + 1];
            var t:Number = smooth(a[0], b[0], time);
            var pitch:Number = lerp(a[2], b[2], t), footPitch:Number = lerp(a[12], b[12], t);
            var forward:Number = a.length > 13 ? lerp(a[13], b[13], t) * s : 0;
            var footClearance:Number = ANKLE_H * Math.cos(footPitch) + 0.208 * Math.sin(footPitch);
            qY(_qRoot, yaw);
            _qPelvis.copy(_qRoot).multiply(qX(_q, pitch));
            _pelvis.set(x + Math.sin(yaw) * forward, groundY + lerp(a[1], b[1], t) * s, z + Math.cos(yaw) * forward);
            pelvisY = _pelvis.y;
            writeBone(BONE_PELVIS, _qPelvis, _pelvis);
            _qChest.copy(_qRoot).multiply(qX(_q, lerp(a[3], b[3], t)));
            writeBone(BONE_CHEST, _qChest, jointFrom(BONE_PELVIS, BONE_CHEST, _qPelvis, _pelvis, _chest));
            _qa.copy(_qRoot).multiply(qX(_q, lerp(a[4], b[4], t)));
            writeBone(BONE_HEAD, _qa, jointFrom(BONE_CHEST, BONE_HEAD, _qChest, _chest, _v));
            _front.set(0, 0, 1).applyQuaternion(_qChest);
            for (var i:int = 0; i < 2; i++) {
                var side:Number = SIDES_L[i];
                jointFrom(BONE_CHEST, bUpperArm(i), _qChest, _chest, _shoulder);
                _target.set(side * lerp(a[7], b[7], t), lerp(a[5], b[5], t), lerp(a[6], b[6], t)).multiplyScalar(s).applyQuaternion(_qRoot);
                _target.x += x; _target.y += groundY; _target.z += z;
                _pole.set(side * 0.9, 0.25, -0.5).applyQuaternion(_qRoot);
                limb(bUpperArm(i), bForearm(i), _shoulder, _target, UPPER_ARM * s, (FOREARM + 0.07) * s, _pole, _front, side * ARM_BIND_ABDUCTION);
                jointFrom(BONE_PELVIS, bThigh(i), _qPelvis, _pelvis, _hip);
                var lx:Number = side * G_SPREAD, ly:Number = Math.max(footClearance, lerp(a[8 + i * 2], b[8 + i * 2], t)), lz:Number = lerp(a[9 + i * 2], b[9 + i * 2], t);
                _target.set(lx, ly, lz).multiplyScalar(s).applyQuaternion(_qRoot);
                _target.x += x; _target.y += groundY; _target.z += z;
                if (kneePole != null) _pole.set(side * kneePole[0], kneePole[1], kneePole[2]).applyQuaternion(_qRoot);
                else _pole.set(side * 0.45 * Math.sin(pitch), -0.2 * Math.sin(pitch), Math.cos(pitch)).applyQuaternion(_qRoot);
                var ankleP:V3 = limb(bThigh(i), bShin(i), _hip, _target, THIGH * s, SHIN * s, _pole, _front);
                writeFoot(i, ankleP, _qa.copy(_qRoot).multiply(qX(_q, footPitch)), 0);
            }
        }

        public function ragdollPoints(out:Vector.<Number>):Vector.<Number>
        {
            var a:Vector.<Number> = pose, points:Array = ragdollBindPoints(female);
            for (var i:int = 0; i < points.length; i++) {
                var rp:Array = points[i] as Array;
                var b:int = int(rp[0]), o:int = b * 8, sc:Number = a[o + 7] || s;
                _q.set(a[o], a[o + 1], a[o + 2], a[o + 3]);
                _v.set(Number(rp[1]) * sc, Number(rp[2]) * sc, Number(rp[3]) * sc).applyQuaternion(_q);
                out[i * 3] = _v.x + a[o + 4]; out[i * 3 + 1] = _v.y + a[o + 5]; out[i * 3 + 2] = _v.z + a[o + 6];
            }
            return out;
        }
        public function ragdollBind(out:Vector.<Number>):Vector.<Number>
        {
            var points:Array = ragdollBindPoints(female);
            for (var i:int = 0; i < points.length; i++) {
                var rp:Array = points[i] as Array;
                out[i * 3] = Number(rp[1]) * s; out[i * 3 + 1] = Number(rp[2]) * s; out[i * 3 + 2] = Number(rp[3]) * s;
            }
            return out;
        }

        private static function ragdollBindPoints(fem:int):Array
        {
            if (_ragdollBindPts[fem] != null) return _ragdollBindPts[fem] as Array;
            var j:Vector.<V3> = getBindJoints(fem);
            // RAGDOLL_INDEX: HIP_L:0, HIP_R:1, SPINE:2, NECK:3, HEAD:4, SHOULDER_L:5, SHOULDER_R:6, ELBOW_L:7, ELBOW_R:8,
            // WRIST_L:9, WRIST_R:10, KNEE_L:11, KNEE_R:12, ANKLE_L:13, ANKLE_R:14, TOE_L:15, TOE_R:16
            var out:Array = new Array(17);
            out[0] = [bThigh(0), j[bThigh(0)].x, j[bThigh(0)].y, j[bThigh(0)].z];
            out[1] = [bThigh(1), j[bThigh(1)].x, j[bThigh(1)].y, j[bThigh(1)].z];
            out[2] = [BONE_CHEST, j[BONE_CHEST].x, j[BONE_CHEST].y, j[BONE_CHEST].z];
            out[3] = [BONE_HEAD, j[BONE_HEAD].x, j[BONE_HEAD].y, j[BONE_HEAD].z];
            out[4] = [BONE_HEAD, 0, 1.63, 0];
            var sideX:Array = [1, -1];
            for (var k:int = 0; k < 2; k++) {
                var side:Number = sideX[k];
                var fa:int = k == 0 ? BONE_FOREARM_L : BONE_FOREARM_R;
                var el: V3 = j[fa];
                out[5 + k] = [bUpperArm(k), j[bUpperArm(k)].x, j[bUpperArm(k)].y, j[bUpperArm(k)].z];
                out[7 + k] = [fa, el.x, el.y, el.z];
                out[9 + k] = [fa, el.x + side * Math.sin(ARM_BIND_ABDUCTION) * FOREARM, el.y - Math.cos(ARM_BIND_ABDUCTION) * FOREARM, el.z];
                out[11 + k] = [bShin(k), j[bShin(k)].x, j[bShin(k)].y, j[bShin(k)].z];
                out[13 + k] = [bFoot(k), j[bFoot(k)].x, j[bFoot(k)].y, j[bFoot(k)].z];
                out[15 + k] = [bToe(k), j[bToe(k)].x, j[bToe(k)].y, j[bToe(k)].z];
            }
            _ragdollBindPts[fem] = out;
            return out;
        }

        private static function ragdollFrames(fem:int):Object
        {
            if (_ragdollFramesCache[fem] != null) return _ragdollFramesCache[fem];
            var p:Array = ragdollBindPoints(fem);
            var pv:Vector.<V3> = new Vector.<V3>(17, true);
            for (var i:int = 0; i < 17; i++) pv[i] = new V3(Number((p[i] as Array)[1]), Number((p[i] as Array)[2]), Number((p[i] as Array)[3]));
            var hip:V3 = new V3().addVectors(pv[0], pv[1]).multiplyScalar(0.5);
            var spineUp:V3 = new V3().subVectors(pv[2], hip);
            var frontPel:V3 = new V3().crossVectors(new V3().subVectors(pv[0], pv[1]), spineUp);
            var pelvisQ:Q4 = basisFrame(spineUp, frontPel);
            var shoulders:V3 = new V3().subVectors(pv[5], pv[6]);
            var chestUp:V3 = new V3().subVectors(pv[3], pv[2]);
            var headUp:V3 = new V3().subVectors(pv[4], pv[3]);
            var chestQ:Q4 = basisFrame(chestUp, new V3().crossVectors(shoulders, chestUp));
            var headQ:Q4 = basisFrame(headUp, new V3().crossVectors(shoulders, headUp));
            var out:Object = {
                pelvis: pelvisQ.invert(),
                pelvisJoint: new V3().copy(getBindJoints(fem)[BONE_PELVIS]).sub(hip),
                chest: chestQ.invert(),
                head: headQ.invert(),
                upperArm: [null, null], forearm: [null, null], thigh: [null, null], shin: [null, null], foot: null
            };
            var front:V3 = new V3(0, 0, 1);
            for (var side:int = 0; side < 2; side++) {
                var rootIdx:int = side == 0 ? 5 : 6;
                var midIdx:int = side == 0 ? 7 : 12;
                var endIdx:int = side == 0 ? 9 : 14;
                var rootL:int = side == 0 ? 0 : 1;
                var midL:int = side == 0 ? 11 : 12;
                var endL:int = side == 0 ? 13 : 14;
                // Arm
                var qA:Q4 = basisFrame(new V3().subVectors(pv[rootIdx], pv[midIdx]), front);
                var acrossA:V3 = new V3(1, 0, 0).applyQuaternion(qA);
                var downA:V3 = new V3().subVectors(pv[midIdx], pv[endIdx]);
                (out['upperArm'] as Array)[side] = qA.invert();
                (out['forearm'] as Array)[side] = basisFrame(downA, new V3().crossVectors(acrossA, downA)).invert();
                // Leg
                var qL:Q4 = basisFrame(new V3().subVectors(pv[rootL], pv[midL]), front);
                var acrossL:V3 = new V3(1, 0, 0).applyQuaternion(qL);
                var downL:V3 = new V3().subVectors(pv[midL], pv[endL]);
                (out['thigh'] as Array)[side] = qL.invert();
                (out['shin'] as Array)[side] = basisFrame(downL, new V3().crossVectors(acrossL, downL)).invert();
                if (side == 0) {
                    var footDir:V3 = new V3().subVectors(pv[15], pv[13]);
                    out['foot'] = basisFrame(new V3().crossVectors(footDir, acrossL), footDir).invert();
                }
            }
            _ragdollFramesCache[fem] = out;
            return out;
        }
        private static function basisFrame(up:V3, front:V3):Q4
        {
            var by:V3 = up.clone().normalize();
            var bz:V3 = front.clone().addScaledVector(by, -front.dot(by));
            if (bz.lengthSq() < 1e-8) {
                if (Math.abs(by.z) < 0.9) bz.set(0, 0, 1).addScaledVector(by, -by.z);
                else bz.set(0, 1, 0).addScaledVector(by, -by.y);
            }
            bz.normalize();
            var bx:V3 = new V3().crossVectors(by, bz);
            return new Q4().setFromBasis(bx, by, bz);
        }

        public function fromRagdoll(x:Vector.<Number>):void
        {
            var frames:Object = ragdollFrames(female);
            // R indices
            // pelvis
            ptOf(x, 0, _v); ptOf(x, 1, _v2);
            _hip.addVectors(_v, _v2).multiplyScalar(0.5);
            _bx.subVectors(_v, _v2);
            ptOf(x, 2, _chest);
            _by.subVectors(_chest, _hip);
            _fwd.crossVectors(_bx, _by);
            basis(_by, _fwd, _qPelvis).multiply(frames['pelvis'] as Q4);
            _pelvis.copy(frames['pelvisJoint'] as V3).multiplyScalar(s).applyQuaternion(_qPelvis).add(_hip);
            writeBone(BONE_PELVIS, _qPelvis, _pelvis);
            // chest & head
            ptOf(x, 5, _v); ptOf(x, 6, _v2);
            _ux.subVectors(_v, _v2);
            ptOf(x, 3, _knee);
            _by.subVectors(_knee, _chest);
            _front.crossVectors(_ux, _by);
            basis(_by, _front, _qChest).multiply(frames['chest'] as Q4);
            writeBone(BONE_CHEST, _qChest, _chest);
            ptOf(x, 4, _target);
            _by.subVectors(_target, _knee);
            _dir.crossVectors(_ux, _by);
            basis(_by, _dir, _qa).multiply(frames['head'] as Q4);
            writeBone(BONE_HEAD, _qa, _knee);
            // limbs
            for (var i:int = 0; i < 2; i++) {
                for (var leg:int = 0; leg < 2; leg++) {
                    var rootIdx:int = leg ? (i ? 1 : 0) : (i ? 6 : 5);
                    var midIdx:int = leg ? (i ? 12 : 11) : (i ? 8 : 7);
                    var endIdx:int = leg ? (i ? 14 : 13) : (i ? 10 : 9);
                    var upper:int = leg ? bThigh(i) : bUpperArm(i);
                    var lower:int = leg ? bShin(i) : bForearm(i);
                    ptOf(x, rootIdx, _ra); ptOf(x, midIdx, _rb); ptOf(x, endIdx, _rc);
                    _rd.subVectors(_ra, _rb);
                    var len:Number = _rd.length();
                    _bend.subVectors(_rc, _rb);
                    _bend.addScaledVector(_rd, -_bend.dot(_rd) / (len * len || 1));
                    if (leg) _bend.negate();
                    var bodyV:V3 = leg ? _fwd : _front;
                    _bend.addScaledVector(bodyV, (0.08 * len) / (bodyV.length() || 1));
                    basis(_rd, _bend, _qUpper);
                    _pole.set(1, 0, 0).applyQuaternion(_qUpper);
                    _qUpper.multiply(leg ? (frames['thigh'] as Array)[i] as Q4 : (frames['upperArm'] as Array)[i] as Q4);
                    writeBone(upper, _qUpper, _ra);
                    _rd.subVectors(_rb, _rc);
                    _bend.crossVectors(_pole, _rd);
                    basis(_rd, _bend, _q2).multiply(leg ? (frames['shin'] as Array)[i] as Q4 : (frames['forearm'] as Array)[i] as Q4);
                    writeBone(lower, _q2, _rb);
                    if (!leg) writeHand(lower, _q2, _rb);
                    if (leg) {
                        ptOf(x, i ? 16 : 15, _ra);
                        _dir.subVectors(_ra, _rc);
                        _bend.crossVectors(_dir, _pole);
                        basis(_bend, _dir, _qa).multiply(frames['foot'] as Q4);
                        writeBone(bFoot(i), _qa, _rc);
                        writeBone(bToe(i), _qa, _ra);
                    }
                }
            }
            posed = true;
        }
        private static function ptOf(x:Vector.<Number>, i:int, out:V3):V3 { return out.set(x[i * 3], x[i * 3 + 1], x[i * 3 + 2]); }

        public function rise(time:Number, x:Number, z:Number, yaw:Number, groundY:Number, keys:Object):void
        {
            this.x = x; this.z = z; this.yaw = yaw;
            vx = vz = tvx = tvz = speed = gait = run = sprint = 0;
            placed = true; posed = true;
            solveRise(time, groundY, keys['poses'] as Vector.<Vector.<Number>>, keys['kneePole'] as Vector.<Number>);
        }

        public function blendPose(from:Vector.<Number>, w:Number):void
        {
            var a:Vector.<Number> = pose;
            for (var b:int = 0; b < BONE_COUNT; b++) {
                var o:int = b * 8, sc:Number = a[o + 7] || s;
                _q.set(a[o], a[o + 1], a[o + 2], a[o + 3]);
                _q2.set(from[o], from[o + 1], from[o + 2], from[o + 3]);
                _v.copy(bind[b]).multiplyScalar(sc).applyQuaternion(_q).add(_v2.set(a[o + 4], a[o + 5], a[o + 6]));
                _knee.copy(bind[b]).multiplyScalar(sc).applyQuaternion(_q2).add(_v2.set(from[o + 4], from[o + 5], from[o + 6]));
                _v.lerp(_knee, w);
                _q.slerp(_q2, w);
                writeBone(b, _q, _v);
            }
        }

        public function eyes(out:V3):V3
        {
            var o:int = BONE_HEAD * 8, a:Vector.<Number> = pose;
            _q.set(a[o], a[o + 1], a[o + 2], a[o + 3]);
            return out.set(0, 1.68 * s, 0.09 * s).applyQuaternion(_q).add(_v.set(a[o + 4], a[o + 5], a[o + 6]));
        }

        public function solve():void
        {
            var g:Number = gait, runN:Number = run, sprintN:Number = sprint, airB:Number = airBlend;
            var yawV:Number = yaw, sinY:Number = Math.sin(yawV), cosY:Number = Math.cos(yawV);
            var idle:Number = (1 - g) * (1 - airB), fwdLean:Number = 1 - 1.15 * back;
            setPelvisRotation();
            var stridingV:Number = striding * (1 - airB);
            _pelvis.set(x + cosY * sway, pelvisY, z - sinY * sway);
            writeBone(BONE_PELVIS, _qPelvis, _pelvis);

            var kneeSplit:Number = 0, ankleSplit:Number = 0;
            for (var i:int = 0; i < 2; i++) {
                var foot:PedFoot = feet[i];
                var footYaw:Number = foot.swing ? foot.swingYaw : foot.yaw;
                jointFrom(BONE_PELVIS, bThigh(i), _qPelvis, _pelvis, _hip);
                var ankleP:V3 = solveLeg(i, _hip, _target.set(foot.ax, foot.ay, foot.az), footYaw);
                var signN:Number = i == 0 ? 1 : -1;
                kneeSplit += signN * ((_knee.x - x) * sinY + (_knee.z - z) * cosY);
                ankleSplit += signN * ((ankleP.x - x) * sinY + (ankleP.z - z) * cosY);
                var pitch:Number = foot.pitch, toe:Number = foot.toe;
                if (foot.swing || (wasAirborne && airB > 0.05)) {
                    var shinFwd:Number = (_knee.x - ankleP.x) * Math.sin(footYaw) + (_knee.z - ankleP.z) * Math.cos(footYaw);
                    var shinPitch:Number = Math.atan2(shinFwd, _knee.y - ankleP.y);
                    if (foot.swing) {
                        var w:Number = foot.w;
                        var followW:Number = Math.sin(Math.PI * w) * (0.5 + 0.5 * runN) * (1 - 0.55 * back) * (1 - stridingV);
                        var naturalPitch:Number = shinPitch * 0.9 + 0.12 * runN * (1 - back);
                        pitch = lerp(pitch, naturalPitch, followW);
                        pitch = Math.max(shinPitch - 0.42, Math.min(shinPitch + 0.6, pitch));
                    } else {
                        var airClear:Number = smooth(0.06 * s, 0.22 * s, ankleP.y - (foot.py + ANKLE_H * s));
                        var airNatural:Number = Math.max(shinPitch - 0.36, Math.min(shinPitch + 0.68, pitch + shinPitch * 0.45));
                        pitch = lerp(pitch, airNatural, airB * airClear);
                    }
                }
                writeFoot(i, ankleP, qY(_qa, footYaw).multiply(qX(_q, pitch)), toe);
            }
            thighSplit = clampAbs(0.62 * (kneeSplit / (THIGH * s)) + 0.38 * (ankleSplit / (0.62 * s)), 1.35);

            var vyNorm:Number = clampAbs(airVel / jump, 1.25);
            var jumpProg:Number = clamp01(0.5 - 0.5 * clampAbs(vyNorm, 1));
            var ascentArc:Number = Math.sin(Math.PI * Math.pow(jumpProg, 0.54));
            var descendReach:Number = smooth(0.32, 0.92, jumpProg);
            var prepSquat:Number = smooth(0, 0.78, jumpPrep) * (1 - 0.55 * smooth(0.82, 1, jumpPrep));
            var prepBackswing:Number = Math.sin(Math.PI * smooth(0, 0.88, jumpPrep)) * (1 - 0.55 * runN);
            var prepDrive:Number = smooth(0.7, 1, jumpPrep) * (1 - 0.55 * runN);
            var landNorm:Number = landDrop / s;
            var motion:Object = getMotionMap();
            var ownV:Number = clamp01(Math.max(runN * 1.15 * (1 - stridingV), Math.max(airB, Math.max(back * g, Math.max(2.2 * prepSquat, 14 * landNorm)))));
            var ownComputed:Number = ownV;
            if (strider != null) ownComputed = own = own + (ownV - own) * _e045;
            var idleClip:Object = getIdleClip();
            if (ownComputed < 1) {
                var clipTime:Number = time + seed * 31.7, idleAt:Number = backAndForth(idleClip, clipTime);
                mixClip(idleClip, idleAt, 1);
                if (stridingV > 0) {
                    strider.readUpperBody(phase, armSwing, 0.05 * Math.sin(time * 0.83) * Math.sin(time * 0.31), _stride);
                    for (var k:int = 0; k < 32; k++) _body[k] += (_stride[k] - _body[k]) * g;
                } else if (g > 0.005) {
                    mixClip(motion['walk'], phase, g, 0, CLIP_UPPER_ARM - 1);
                    mixClip(motion['walk'], phase, g * armSwing, CLIP_UPPER_ARM, CLIP_UPPER_ARM + 1);
                    mixClip(motion['walk'], phase, g, CLIP_UPPER_ARM + 2);
                }
                if (actBlend > 0.003 && act > 0 && ACT_CLIP_NAMES[act] != null) {
                    var actClip:Object = motion[ACT_CLIP_NAMES[act]];
                    if (actClip != null) {
                        var at:Number = backAndForth(actClip, clipTime);
                        var share:Number = actBlend * actBlend * (3 - 2 * actBlend);
                        mixClip(actClip, at, share * (1 - 0.7 * g), CLIP_CHEST, CLIP_CHEST);
                        mixClip(actClip, at, share, CLIP_HEAD, CLIP_HEAD);
                        if (act == ACT_CUP || act == ACT_CALL) mixClip(actClip, at, share, CLIP_UPPER_ARM + 1, CLIP_HAND + 1, 2);
                        else mixClip(actClip, at, share, CLIP_UPPER_ARM);
                    }
                }
            }

            var breathe:Number = Math.sin(time * 1.7) * 0.008 * idle;
            var heave:Number = exertion * (0.5 + 0.5 * idle) * 0.045 * -Math.cos(breath);
            var chestLean:Number = 0.012 + (0.018 * g + (0.065 + 0.035 * sprintN) * runN) * fwdLean + 0.2 * prepSquat * (1 - 0.5 * runN)
                - 0.07 * airB * clamp01(vyNorm) + 1.15 * landNorm + slouch * (1 - runN);
            if (ownComputed < 1) {
                getJoint(CLIP_CHEST, _qChest).premultiply(qY(_q, yawV));
                if (push != 0) _qChest.premultiply(_q.setFromAxisAngle(_v.set(cosY, 0, -sinY), push * 1.3));
                if (bank != 0) _qChest.premultiply(_q.setFromAxisAngle(_v.set(sinY, 0, cosY), bank));
                if (exertion > 0.02) _qChest.multiply(qX(_q, 0.1 * exertion * idle - heave));
                if (slouch != 0) _qChest.multiply(qX(_q, slouch));
            }
            if (ownComputed > 0) {
                _qa.copy(_qPelvis).multiply(qY(_q, -1.75 * pelvisYaw)).multiply(qX(_q, chestLean + breathe)).multiply(qZ(_q, -0.8 * pelvisRoll));
                if (ownComputed < 1) blendQ(_qChest, _qa, ownComputed);
                else _qChest.copy(_qa);
            }
            writeBone(BONE_CHEST, _qChest, jointFrom(BONE_PELVIS, BONE_CHEST, _qPelvis, _pelvis, _chest));
            var look:Number = extras ? lookYaw * (1 - airB) : Math.sin(time * 0.37 + seed) * 0.22 * idle * idle;
            var headPitch:Number = lookPitch + 0.015 * idle - 0.02 * runN * (1 - back) * (1 - stridingV) - 0.16 * prepSquat - 0.04 * airB * clamp01(vyNorm) - 0.38 * landNorm;
            qY(_qa, yawV + headTurn + look).multiply(qX(_q, headPitch));
            if (ownComputed < 1) _qa.multiply(blendQ(getJoint(CLIP_HEAD, _q2), _q.identity(), ownComputed));
            writeBone(BONE_HEAD, _qa, jointFrom(BONE_CHEST, BONE_HEAD, _qChest, _chest, _v));

            var armSignal:Number = lerp(arm, thighSplit, 0.65 * g);
            var armScale:Number = armSwing * Math.max(g, 0.35 * smooth(0.4, 2.2, Math.abs(yawRate)));
            var fwdRun:Number = runN * (1 - 0.6 * back);
            var moveJump:Number = smooth(0.75, 3.3, speed) * (1 - 0.45 * back);
            var backScale:Number = 1 - 0.42 * back;
            for (var i2:int = 0; i2 < 2; i2++) {
                var side:Number = SIDES_L[i2];
                if (ownComputed < 1) {
                    getJoint(CLIP_UPPER_ARM + i2, _qUpper);
                    getJoint(CLIP_FOREARM + i2, _q2);
                    getJoint(CLIP_HAND + i2, _qHand);
                }
                if (ownComputed > 0) {
                    var drive:Number = -side * armSignal * armScale;
                    var posD:Number = 0.5 * (drive + Math.sqrt(drive * drive + 0.015)), negD:Number = posD - drive;
                    var walkFlex:Number = drive * 0.46;
                    var runFlex:Number = -0.03 + posD * (0.58 + 0.1 * sprintN) - negD * (0.64 + 0.12 * sprintN);
                    var prepArmFlex:Number = (-0.52 * prepBackswing + 0.42 * prepDrive) * backScale;
                    var landArmFlex:Number = landNorm * 0.78 * (1 - 0.65 * runN) * (1 - 0.5 * back);
                    var groundFlex:Number = lerp(walkFlex, runFlex, fwdRun) + idle * 0.01 + prepArmFlex + landArmFlex;
                    var oppLead:Number = -side * jumpLead;
                    var launchUp:Number = 1 - smooth(0.06, 0.56, jumpProg);
                    var jumpStandFlex:Number = ((0.64 * launchUp + 0.16 * ascentArc) * (1 - descendReach) - 0.18 * descendReach) * backScale;
                    var jumpRunFlex:Number = oppLead > 0 ? lerp(0.88, 0.22, descendReach) : lerp(-0.56, -0.14, descendReach);
                    var airFlex:Number = lerp(jumpStandFlex, jumpRunFlex, moveJump);
                    var flexV:Number = lerp(groundFlex, airFlex, airB);
                    var jumpAbd:Number = 0.14 + 0.2 * Math.sin(Math.PI * jumpProg) + (oppLead < 0 ? 0.08 * moveJump : 0);
                    var abduction:Number = 0.095 + runN * (0.06 + 0.03 * sprintN) + back * runN * 0.05 + 0.1 * prepSquat + airB * jumpAbd + landNorm * 1.65;
                    var crossIn:Number = -side * ((0.05 * g + (0.16 + 0.08 * sprintN) * fwdRun) * Math.min(1.1, posD) * (1 - airB)
                        + (0.1 * (1 - moveJump) + 0.18 * moveJump) * airB * Math.max(0, airFlex));
                    var walkElbow:Number = 0.16 * idle + 0.2 * g + 0.44 * posD;
                    var runElbow:Number = (1.14 + 0.08 * sprintN) + posD * (0.38 + 0.1 * sprintN) - negD * 0.1;
                    var prepElbow:Number = 0.42 * prepBackswing + 1.15 * prepDrive;
                    var groundElbow:Number = lerp(walkElbow, runElbow, fwdRun) + prepElbow + landNorm * 1.95 * (1 - 0.65 * runN);
                    var standAirElbow:Number = (1.28 * launchUp + 0.48 * ascentArc) * (1 - 0.8 * descendReach) + 0.2 * descendReach;
                    var runAirElbow:Number = oppLead > 0 ? lerp(1.38, 1.1, descendReach) : lerp(0.95, 1.08, descendReach);
                    var airElbow:Number = lerp(standAirElbow, runAirElbow, moveJump);
                    var elbowV:Number = lerp(groundElbow, airElbow, airB);
                    if (strider != null) {
                        elbowV = elbow[i2] = elbow[i2] + (elbowV - elbow[i2]) * _e045;
                        flexV = flex[i2] = flex[i2] + (flexV - flex[i2]) * _e045;
                    }
                    qZ(_qa, side * (abduction - ARM_BIND_ABDUCTION)).multiply(qY(_q, crossIn)).multiply(qX(_q, -flexV));
                    if (ownComputed < 1) {
                        blendQ(_qUpper, _qa, ownComputed);
                        blendQ(_q2, qX(_q, -elbowV), ownComputed);
                        blendQ(_qHand, _q.identity(), ownComputed);
                    } else {
                        _qUpper.copy(_qa);
                        qX(_q2, -elbowV);
                        _qHand.identity();
                    }
                }
                jointFrom(BONE_CHEST, bUpperArm(i2), _qChest, _chest, _shoulder);
                _qUpper.premultiply(_qChest);
                writeBone(bUpperArm(i2), _qUpper, _shoulder);
                jointFrom(bUpperArm(i2), bForearm(i2), _qUpper, _shoulder, _v);
                _q2.premultiply(_qUpper);
                writeBone(bForearm(i2), _q2, _v);
                jointFrom(bForearm(i2), bHand(i2), _q2, _v, _ra);
                writeBone(bHand(i2), _qHand.premultiply(_q2), _ra);
            }
        }

        // root frame (pos + world quaternion). steering: {px, py, pz, ax, ay, az} in bike space, optional.
        public function ride(rootPos:V3, rootQuat:Q4, crank:Number, seatY:Number, seatZ:Number, barsY:Number, barsZ:Number,
                             gripHalf:Number, bracketY:Number, bracketZ:Number, crankLength:Number,
                             steerPx:Number, steerPy:Number, steerPz:Number, steerAx:Number, steerAy:Number, steerAz:Number, steer:Number = 0):void
        {
            gait = 0; run = 0;
            _qRoot.copy(rootQuat); _rootPos.copy(rootPos);
            qX(_qPelvis, 0.42).premultiply(_qRoot);
            _pelvis.set(0, seatY + 0.055 * s, seatZ + 0.03).applyQuaternion(_qRoot).add(_rootPos);
            writeBone(BONE_PELVIS, _qPelvis, _pelvis);
            _qChest.copy(_qPelvis).multiply(qX(_q, 0.2));
            writeBone(BONE_CHEST, _qChest, jointFrom(BONE_PELVIS, BONE_CHEST, _qPelvis, _pelvis, _chest));
            _fwd.set(0, 0, 1).applyQuaternion(_qRoot);
            var lean:Number = Math.asin(Math.max(-1, Math.min(1, _v.set(1, 0, 0).applyQuaternion(_qRoot).y)));
            _qa.setFromAxisAngle(_fwd, -lean * 0.75).multiply(_qRoot).multiply(qY(_q, Math.max(-0.35, Math.min(0.35, steer * 0.4 - lean * 0.5)))).multiply(qX(_q, -0.12));
            jointFrom(BONE_CHEST, BONE_HEAD, _qChest, _chest, _v);
            writeBone(BONE_HEAD, _qa, _v);
            headPosition.copy(_v); headQuaternion.copy(_qa);

            _fwd.set(0, 0, 1).applyQuaternion(_qRoot);
            yaw = Math.atan2(_fwd.x, _fwd.z);
            var steerAxis:V3 = new V3(steerAx, steerAy, steerAz), steerPoint:V3 = new V3(steerPx, steerPy, steerPz);
            for (var i:int = 0; i < 2; i++) {
                var side:Number = SIDES_L[i];
                jointFrom(BONE_CHEST, bUpperArm(i), _qChest, _chest, _shoulder);
                _target.set(side * gripHalf, barsY + 0.02, barsZ - 0.07);
                if (steer != 0) _target.sub(steerPoint).applyAxisAngle(steerAxis, steer).add(steerPoint);
                _target.applyQuaternion(_qRoot).add(_rootPos);
                _pole.set(side * 0.6, -1, -0.4).applyQuaternion(_qRoot);
                limb(bUpperArm(i), bForearm(i), _shoulder, _target, UPPER_ARM * s, (FOREARM + 0.07) * s, _pole, _fwd, side * ARM_BIND_ABDUCTION);
                jointFrom(bForearm(i), bHand(i), _q2, _knee, _ra);
                writeBone(bHand(i), _q2.multiply(qY(_q, -side * 1.3)).multiply(qX(_q, 0.25)), _ra);

                var a:Number = crank + (i == 0 ? 0 : Math.PI);
                var footPitch:Number = 0.16 + 0.16 * Math.cos(a) - 0.1 * Math.sin(a);
                qX(_q2, footPitch);
                _v2.set(0, TOE_JOINT.y * s - 0.012, TOE_JOINT.z * s * 0.85).applyQuaternion(_q2);
                _target.set(side * 0.1, bracketY - Math.cos(a) * crankLength, bracketZ - Math.sin(a) * crankLength).sub(_v2);
                _target.applyQuaternion(_qRoot).add(_rootPos);
                jointFrom(BONE_PELVIS, bThigh(i), _qPelvis, _pelvis, _hip);
                var ankleP:V3 = solveLeg(i, _hip, _target, yaw);
                writeFoot(i, ankleP, _qa.copy(_qRoot).multiply(qX(_q, footPitch)), 0);
            }
        }

        // Convenience overload matching reference option object style (root = {pos:V3, quat:Q4}, opts:Object)
        public function rideObj(root:Object, crank:Number, opts:Object, steer:Number = 0):void
        {
            var rp:V3 = root['pos'] as V3, rq:Q4 = root['quat'] as Q4;
            var seat:Object = opts['seat'], bars:Object = opts['bars'], bracket:Object = opts['bracket'], steering:Object = opts['steering'];
            var sp:Object = steering['point'], sa:Object = steering['axis'];
            var gx:Number = opts['gripHalf'] != null ? Number(opts['gripHalf']) : 0.22;
            var cl:Number = opts['crankLength'] != null ? Number(opts['crankLength']) : 0.17;
            ride(rp, rq, crank, Number(seat['y']), Number(seat['z']), Number(bars['y']), Number(bars['z']), gx, Number(bracket['y']), Number(bracket['z']), cl,
                 Number(sp['x']), Number(sp['y']), Number(sp['z']), Number(sa['x']), Number(sa['y']), Number(sa['z']), steer);
        }

        public function sit(rootPos:V3, rootQuat:Q4, seatX:Number, seatY:Number, seatZ:Number,
                            hlx:Number, hly:Number, hlz:Number, hrx:Number, hry:Number, hrz:Number,
                            flx:Number, fly:Number, flz:Number, frx:Number, fry:Number, frz:Number,
                            footPitch:Number = 0, lookYaw:Number = 0, lookPitch:Number = 0.06, recline:Number = 0.16):void
        {
            gait = 0; run = 0;
            _qRoot.copy(rootQuat); _rootPos.copy(rootPos);
            qX(_qPelvis, -recline).premultiply(_qRoot);
            _pelvis.set(seatX, seatY + 0.1 * s, seatZ).applyQuaternion(_qRoot).add(_rootPos);
            writeBone(BONE_PELVIS, _qPelvis, _pelvis);
            _qChest.copy(_qPelvis).multiply(qX(_q, recline * 0.55));
            writeBone(BONE_CHEST, _qChest, jointFrom(BONE_PELVIS, BONE_CHEST, _qPelvis, _pelvis, _chest));
            _qa.copy(_qRoot).multiply(qY(_q, lookYaw)).multiply(qX(_q, lookPitch));
            jointFrom(BONE_CHEST, BONE_HEAD, _qChest, _chest, _v);
            writeBone(BONE_HEAD, _qa, _v);
            headPosition.copy(_v); headQuaternion.copy(_qa);
            _fwd.set(0, 0, 1).applyQuaternion(_qRoot);
            yaw = Math.atan2(_fwd.x, _fwd.z);
            for (var i:int = 0; i < 2; i++) {
                var side:Number = SIDES_L[i];
                jointFrom(BONE_CHEST, bUpperArm(i), _qChest, _chest, _shoulder);
                _target.set(i == 0 ? hlx : hrx, i == 0 ? hly : hry, i == 0 ? hlz : hrz).applyQuaternion(_qRoot).add(_rootPos);
                _pole.set(side * 0.35, -1, -0.5).applyQuaternion(_qRoot);
                limb(bUpperArm(i), bForearm(i), _shoulder, _target, UPPER_ARM * s, (FOREARM + 0.07) * s, _pole, _fwd, side * ARM_BIND_ABDUCTION);
                jointFrom(bForearm(i), bHand(i), _q2, _knee, _ra);
                writeBone(bHand(i), _q2.multiply(qY(_q, -side * 1.3)).multiply(qX(_q, 0.25)), _ra);

                _target.set(i == 0 ? flx : frx, i == 0 ? fly : fry, i == 0 ? flz : frz).applyQuaternion(_qRoot).add(_rootPos);
                jointFrom(BONE_PELVIS, bThigh(i), _qPelvis, _pelvis, _hip);
                _pole.set(0, 1, 0.25).applyQuaternion(_qRoot);
                _front.copy(_pole);
                var ankleP:V3 = limb(bThigh(i), bShin(i), _hip, _target, THIGH * s, SHIN * s, _pole, _front, 0, 0.012);
                writeFoot(i, ankleP, _qa.copy(_qRoot).multiply(qX(_q, footPitch)), 0);
            }
        }
    }
}
