package city
{
    // Port of slop-newyork@3c90d3d js/gait.js `Gait` (athletic walk/run/sprint curve model).
    // Curves are evaluated at double precision (reference stores angles in Float32Array; difference < 1e-7 rad).
    public class GaitParams
    {
        private static const TAU:Number = Math.PI * 2;
        private static const DEG:Number = Math.PI / 180;
        private static const THIGH_L:Number = 0.42, SHIN_L:Number = 0.42;
        private static const KEYS:Array = [0, 0.2, 0.5, 0.8, 1, 1.15, 1.35, 1.55, 1.75, 1.9];

        private static const WALK_FORM:Object = {
            yaw: 0.075, roll: 0.045, tilt: 0.045, sway: 0.018, low: 0.022, bounce: 0.017,
            chestYaw: 0.075, chestTilt: 0.03, arm: 0.34, armMean: 0.02, elbow: 0.32, elbowSwing: 0.16, out: 0.09, inward: 0.1
        };
        private static const RUN_FORM:Object = {
            yaw: 0.1, roll: 0.06, tilt: 0.12, sway: 0.008, low: 0.045, bounce: 0.036,
            chestYaw: 0.15, chestTilt: 0.14, arm: 0.56, armMean: -0.26, elbow: 1.6, elbowSwing: 0.14, out: 0.17, inward: 0.42
        };
        private static const SPRINT_FORM:Object = {
            yaw: 0.13, roll: 0.06, tilt: 0.17, sway: 0.005, low: 0.06, bounce: 0.027,
            chestYaw: 0.2, chestTilt: 0.22, arm: 0.86, armMean: -0.14, elbow: 1.58, elbowSwing: 0.28, out: 0.15, inward: 0.36
        };
        private static const WALK_C:Object = {
            thigh: [24, 19, 2, -15, -10, 2, 15, 24, 27, 25],
            knee: [4, 17, 8, 8, 36, 52, 60, 42, 14, 3],
            foot: [-18, 0, 0, 16, 58, 56, 40, 14, -13, -21]
        };
        private static const RUN_C:Object = {
            thigh: [32, 27, 6, -16, -24, -20, 6, 34, 42, 36],
            knee: [14, 32, 40, 24, 16, 45, 88, 92, 50, 20],
            foot: [-8, 0, 4, 30, 58, 70, 78, 50, 6, -8]
        };
        private static const SPRINT_C:Object = {
            thigh: [36, 30, 6, -18, -28, -22, 14, 50, 58, 46],
            knee: [22, 34, 36, 22, 16, 58, 112, 108, 60, 26],
            foot: [2, 4, 8, 36, 62, 80, 98, 60, 8, 0]
        };
        private static const FORM_KEYS:Array = ['yaw', 'roll', 'tilt', 'sway', 'low', 'bounce', 'chestYaw', 'chestTilt', 'arm', 'armMean', 'elbow', 'elbowSwing', 'out', 'inward'];
        private static const SIZE_KEYS:Array = ['yaw', 'roll', 'sway', 'bounce', 'chestYaw', 'arm'];

        public var cadence:Number = 1;
        public var duty:Number = 0.6;
        public var reach:Number = 1;
        public var speed:Number = -1;
        private var _thigh:Vector.<Number> = new Vector.<Number>(10, true);
        private var _knee:Vector.<Number> = new Vector.<Number>(10, true);
        private var _foot:Vector.<Number> = new Vector.<Number>(10, true);
        public var form:Object = {};
        public var body:Vector.<Number> = new Vector.<Number>(2, true);
        public var foot:Vector.<Number> = new Vector.<Number>(4, true);

        public function GaitParams()
        {
            for (var k:int = 0; k < FORM_KEYS.length; k++) form[FORM_KEYS[k]] = WALK_FORM[FORM_KEYS[k]];
        }

        private static function ramp(from:Number, to:Number, x:Number):Number
        {
            var t:Number = Math.min(1, Math.max(0, (x - from) / (to - from)));
            return t * t * (3 - 2 * t);
        }

        public function setSpeed(speed:Number):void
        {
            if (speed == this.speed) return;
            this.speed = speed;
            var running:Number = ramp(1.9, 2.6, speed);
            var sprinting:Number = Math.max(0, Math.min(1.15, (speed - 4) / 3));
            var over:Number = Math.max(0, speed - 2.5);
            cadence = lerpN(0.95 * Math.sqrt(Math.max(0.1, speed) / 1.4), 1.32 + 0.03 * over + 0.015 * over * over, running);
            duty = lerpN(Math.max(0.55, 0.66 - 0.045 * speed), 0.4 * Math.pow(2.5 / Math.max(2.5, speed), 0.6), running);
            var size:Number = lerpN(lerpN(0.45, 1, Math.min(1, speed / 1.4)), lerpN(0.78, 1, ramp(2, 4, speed)), running);
            reach = size;
            for (var i:int = 0; i < 10; i++)
            {
                _thigh[i] = mixCurve(WALK_C['thigh'][i], RUN_C['thigh'][i], SPRINT_C['thigh'][i], running, sprinting) * DEG * size;
                _knee[i] = mixCurve(WALK_C['knee'][i], RUN_C['knee'][i], SPRINT_C['knee'][i], running, sprinting) * DEG * size;
                _foot[i] = mixCurve(WALK_C['foot'][i], RUN_C['foot'][i], SPRINT_C['foot'][i], running, sprinting) * DEG * size;
            }
            for (var k:int = 0; k < FORM_KEYS.length; k++)
            {
                var name:String = FORM_KEYS[k];
                form[name] = lerpN(Number(WALK_FORM[name]), lerpN(Number(RUN_FORM[name]), Number(SPRINT_FORM[name]), sprinting), running);
            }
            for (var j:int = 0; j < SIZE_KEYS.length; j++)
            {
                var sk:String = SIZE_KEYS[j];
                form[sk] = Number(form[sk]) * size;
            }
        }

        private static function mixCurve(a:Number, b:Number, c:Number, running:Number, sprinting:Number):Number
        {
            return lerpN(a, lerpN(b, c, sprinting), running);
        }
        private static function lerpN(a:Number, b:Number, t:Number):Number { return a + (b - a) * t; }

        private function angleArr(name:String):Vector.<Number>
        {
            if (name == 'thigh') return _thigh;
            if (name == 'knee') return _knee;
            return _foot;
        }

        private function keyWhen(i:int, n:int):Number
        {
            var k:Number = KEYS[((i + n) % n + n) % n];
            return (k < 1 ? k * duty : duty + (k - 1) * (1 - duty)) + Math.floor(i / n);
        }
        private function keyAt(v:Vector.<Number>, k:int):Number
        {
            var n:int = 10;
            return v[((k + n) % n + n) % n];
        }
        private function slope(v:Vector.<Number>, k:int):Number
        {
            var before:Number = (keyAt(v, k) - keyAt(v, k - 1)) / (keyWhen(k, 10) - keyWhen(k - 1, 10));
            var after:Number = (keyAt(v, k + 1) - keyAt(v, k)) / (keyWhen(k + 1, 10) - keyWhen(k, 10));
            return before * after <= 0 ? 0 : (2 * before * after) / (before + after);
        }

        public function angle(name:String, phase:Number):Number
        {
            var v:Vector.<Number> = angleArr(name);
            var n:int = 10;
            var p:Number = phase - Math.floor(phase);
            var i:int = n - 1;
            while (keyWhen(i, n) > p) i--;
            var t0:Number = keyWhen(i, n), t1:Number = keyWhen(i + 1, n), h:Number = t1 - t0, t:Number = (p - t0) / h;
            var a:Number = keyAt(v, i), b:Number = keyAt(v, i + 1);
            var t2:Number = t * t, t3:Number = t2 * t;
            return a * (2 * t3 - 3 * t2 + 1) + b * (3 * t2 - 2 * t3) + h * (slope(v, i) * (t3 - 2 * t2 + t) + slope(v, i + 1) * (t3 - t2));
        }

        public function readBody(phase:Number):Vector.<Number>
        {
            var sway:Number = form['sway'], low:Number = form['low'], bounce:Number = form['bounce'];
            var running:Number = ramp(1.9, 2.6, this.speed);
            var lowest:Number = lerpN(0.08, duty * 0.48, running);
            body[0] = sway * Math.cos(TAU * (phase - duty * 0.5));
            body[1] = -low * reach - bounce * Math.cos(2 * TAU * (phase - lowest));
            return body;
        }

        public function readFoot(phase:Number, right:Boolean = false):Vector.<Number>
        {
            var thigh:Number = angle('thigh', phase), shin:Number = thigh - angle('knee', phase);
            var drop:Number = readBody(right ? phase + 0.5 : phase)[1];
            foot[0] = lerpN(0.075, 0.035, ramp(1.9, 3.2, this.speed));
            foot[1] = THIGH_L + SHIN_L + drop - THIGH_L * Math.cos(thigh) - SHIN_L * Math.cos(shin);
            foot[2] = THIGH_L * Math.sin(thigh) + SHIN_L * Math.sin(shin);
            foot[3] = angle('foot', phase);
            return foot;
        }

        private static function qMul(ax:Number, ay:Number, az:Number, aw:Number, bx:Number, by:Number, bz:Number, bw:Number, out:Vector.<Number>):Vector.<Number>
        {
            out[0] = aw * bx + ax * bw + ay * bz - az * by;
            out[1] = aw * by - ax * bz + ay * bw + az * bx;
            out[2] = aw * bz + ax * by - ay * bx + az * bw;
            out[3] = aw * bw - ax * bx - ay * by - az * bz;
            return out;
        }
        private static function about(axis:int, angle:Number, out:Vector.<Number>):Vector.<Number>
        {
            out[0] = 0; out[1] = 0; out[2] = 0; out[3] = Math.cos(angle / 2);
            out[axis] = Math.sin(angle / 2);
            return out;
        }
        private static function turned(yaw:Number, roll:Number, tilt:Number, out:Vector.<Number>, t1:Vector.<Number>, t2:Vector.<Number>):Vector.<Number>
        {
            about(1, yaw, t1);
            about(2, roll, t2);
            qMul(t1[0], t1[1], t1[2], t1[3], t2[0], t2[1], t2[2], t2[3], _rTmp);
            about(0, tilt, t2);
            return qMul(_rTmp[0], _rTmp[1], _rTmp[2], _rTmp[3], t2[0], t2[1], t2[2], t2[3], out);
        }

        public function readPelvis(phase:Number):Vector.<Number>
        {
            var yaw:Number = form['yaw'], roll:Number = form['roll'], tilt:Number = form['tilt'];
            return turned(-yaw * Math.cos(TAU * phase), roll * Math.cos(TAU * (phase - duty * 0.4)), tilt, _pelvisOut, _t1, _t2);
        }

        private static var _t1:Vector.<Number> = new Vector.<Number>(4, true);
        private static var _t2:Vector.<Number> = new Vector.<Number>(4, true);
        private static var _t3:Vector.<Number> = new Vector.<Number>(4, true);
        private static var _t4:Vector.<Number> = new Vector.<Number>(4, true);
        private static var _t5:Vector.<Number> = new Vector.<Number>(4, true);
        private static var _rTmp:Vector.<Number> = new Vector.<Number>(4, true);
        private static var _rA:Vector.<Number> = new Vector.<Number>(4, true);
        private static var _rB:Vector.<Number> = new Vector.<Number>(4, true);
        private var _pelvisOut:Vector.<Number> = new Vector.<Number>(4, true);

        private static function putQ(out:Vector.<Number>, slot:int, q:Vector.<Number>):void
        {
            var s:Number = q[3] < 0 ? -1 : 1;
            out[slot * 4] = q[0] * s; out[slot * 4 + 1] = q[1] * s; out[slot * 4 + 2] = q[2] * s; out[slot * 4 + 3] = q[3] * s;
        }

        public function readUpperBody(phase:Number, swing:Number, vary:Number, out:Vector.<Number>):Vector.<Number>
        {
            var f:Object = form;
            var beat:Number = Math.cos(TAU * phase - 0.12), nod:Number = Math.cos(2 * TAU * (phase - duty * 0.55));
            var chestYaw:Number = Number(f['chestYaw']) * beat;
            turned(chestYaw, -0.35 * Number(f['roll']) * Math.cos(TAU * (phase - duty * 0.4)), Number(f['chestTilt']) + 0.6 * Number(f['bounce']) * nod, _rA, _t1, _t2);
            putQ(out, 0, _rA);
            turned(chestYaw * 0.12, 0, 0.02 + 0.012 * nod, _rA, _t1, _t2);
            putQ(out, 1, _rA);
            for (var i:int = 0; i < 2; i++)
            {
                var side:Number = i ? -1 : 1;
                var beatHere:Number = -side * Math.cos(TAU * phase - 0.2), lag:Number = -side * Math.cos(TAU * phase - 0.55);
                var drive:Number = beatHere + 0.08 * Math.cos(2 * TAU * phase - 0.4);
                var flex:Number = Number(f['armMean']) + Number(f['arm']) * swing * (1 + side * vary) * drive;
                var ahead:Number = 0.5 + 0.5 * beatHere;
                about(2, side * (Number(f['out']) - 0.14 + 0.05 * Number(f['arm']) * (1 - ahead)), _t1);
                about(1, -side * Number(f['inward']) * (0.45 + 0.55 * ahead), _t2);
                qMul(_t1[0], _t1[1], _t1[2], _t1[3], _t2[0], _t2[1], _t2[2], _t2[3], _rB);
                about(0, -flex, _t3);
                qMul(_rB[0], _rB[1], _rB[2], _rB[3], _t3[0], _t3[1], _t3[2], _t3[3], _t4);
                putQ(out, 2 + i, _t4);
                about(0, -(Number(f['elbow']) + Number(f['elbowSwing']) * lag), _t4);
                putQ(out, 4 + i, _t4);
                about(0, -0.12 - 0.05 * lag, _t1);
                about(2, -side * 0.06, _t2);
                qMul(_t1[0], _t1[1], _t1[2], _t1[3], _t2[0], _t2[1], _t2[2], _t2[3], _t5);
                putQ(out, 6 + i, _t5);
            }
            return out;
        }
    }
}
