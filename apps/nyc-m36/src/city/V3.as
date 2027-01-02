package city
{
public class V3
    {
        public var x:Number = 0;
        public var y:Number = 0;
        public var z:Number = 0;

        public function V3(x:Number = 0, y:Number = 0, z:Number = 0)
        {
            this.x = x; this.y = y; this.z = z;
        }

        public function set(x:Number, y:Number, z:Number):V3 { this.x = x; this.y = y; this.z = z; return this; }
        public function copy(v:V3):V3 { x = v.x; y = v.y; z = v.z; return this; }
        public function clone():V3 { return new V3(x, y, z); }
        public function fromArray(a:Vector.<Number>, off:int = 0):V3 { x = a[off]; y = a[off + 1]; z = a[off + 2]; return this; }
        public function add(v:V3):V3 { x += v.x; y += v.y; z += v.z; return this; }
        public function addVectors(a:V3, b:V3):V3 { x = a.x + b.x; y = a.y + b.y; z = a.z + b.z; return this; }
        public function addScaledVector(v:V3, s:Number):V3 { x += v.x * s; y += v.y * s; z += v.z * s; return this; }
        public function sub(v:V3):V3 { x -= v.x; y -= v.y; z -= v.z; return this; }
        public function subVectors(a:V3, b:V3):V3 { x = a.x - b.x; y = a.y - b.y; z = a.z - b.z; return this; }
        public function multiplyScalar(s:Number):V3 { x *= s; y *= s; z *= s; return this; }
        public function divideScalar(s:Number):V3 { return multiplyScalar(1 / s); }
        public function lengthSq():Number { return x * x + y * y + z * z; }
        public function length():Number { return Math.sqrt(x * x + y * y + z * z); }
        public function normalize():V3 { return divideScalar(length() || 1); }
        public function dot(v:V3):Number { return x * v.x + y * v.y + z * v.z; }
        public function cross(v:V3):V3 { return crossVectors(this, v); }
        public function crossVectors(a:V3, b:V3):V3
        {
            var ax:Number = a.x, ay:Number = a.y, az:Number = a.z;
            var bx:Number = b.x, by:Number = b.y, bz:Number = b.z;
            x = ay * bz - az * by; y = az * bx - ax * bz; z = ax * by - ay * bx;
            return this;
        }
        public function negate():V3 { x = -x; y = -y; z = -z; return this; }
        public function lerp(v:V3, t:Number):V3
        {
            x += (v.x - x) * t; y += (v.y - y) * t; z += (v.z - z) * t;
            return this;
        }
        public function applyQuaternion(q:Q4):V3
        {
            var qx:Number = q.x, qy:Number = q.y, qz:Number = q.z, qw:Number = q.w;
            var vx:Number = x, vy:Number = y, vz:Number = z;
            // t = 2 * cross(q.xyz, v)
            var tx:Number = 2 * (qy * vz - qz * vy);
            var ty:Number = 2 * (qz * vx - qx * vz);
            var tz:Number = 2 * (qx * vy - qy * vx);
            // v + q.w * t + cross(q.xyz, t)
            x = vx + qw * tx + (qy * tz - qz * ty);
            y = vy + qw * ty + (qz * tx - qx * tz);
            z = vz + qw * tz + (qx * ty - qy * tx);
            return this;
        }
        public function applyAxisAngle(axis:V3, angle:Number):V3
        {
            var h:Number = angle / 2, s:Number = Math.sin(h);
            var qx:Number = axis.x * s, qy:Number = axis.y * s, qz:Number = axis.z * s, qw:Number = Math.cos(h);
            var vx:Number = x, vy:Number = y, vz:Number = z;
            var tx:Number = 2 * (qy * vz - qz * vy), ty:Number = 2 * (qz * vx - qx * vz), tz:Number = 2 * (qx * vy - qy * vx);
            x = vx + qw * tx + (qy * tz - qz * ty);
            y = vy + qw * ty + (qz * tx - qx * tz);
            z = vz + qw * tz + (qx * ty - qy * tx);
            return this;
        }
    }
}
