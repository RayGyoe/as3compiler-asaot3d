package city
{
public class Q4
    {
        public var x:Number = 0;
        public var y:Number = 0;
        public var z:Number = 0;
        public var w:Number = 1;

        public function Q4(x:Number = 0, y:Number = 0, z:Number = 0, w:Number = 1)
        {
            this.x = x; this.y = y; this.z = z; this.w = w;
        }

        public function set(x:Number, y:Number, z:Number, w:Number):Q4 { this.x = x; this.y = y; this.z = z; this.w = w; return this; }
        public function identity():Q4 { x = 0; y = 0; z = 0; w = 1; return this; }
        public function copy(q:Q4):Q4 { x = q.x; y = q.y; z = q.z; w = q.w; return this; }
        public function clone():Q4 { return new Q4(x, y, z, w); }
        public function dot(q:Q4):Number { return x * q.x + y * q.y + z * q.z + w * q.w; }
        public function lengthSq():Number { return x * x + y * y + z * z + w * w; }
        public function length():Number { return Math.sqrt(lengthSq()); }
        public function normalize():Q4
        {
            var l:Number = length();
            if (l == 0) return identity();
            l = 1 / l;
            x *= l; y *= l; z *= l; w *= l;
            return this;
        }
        // three.js invert() is conjugate() (assumes unit quaternion)
        public function invert():Q4 { x = -x; y = -y; z = -z; return this; }
        public function conjugate():Q4 { return invert(); }
        public function multiply(q:Q4):Q4 { return multiplyQuaternions(this, q); }
        public function premultiply(q:Q4):Q4 { return multiplyQuaternions(q, this); }
        public function multiplyQuaternions(a:Q4, b:Q4):Q4
        {
            var qax:Number = a.x, qay:Number = a.y, qaz:Number = a.z, qaw:Number = a.w;
            var qbx:Number = b.x, qby:Number = b.y, qbz:Number = b.z, qbw:Number = b.w;
            x = qax * qbw + qaw * qbx + qay * qbz - qaz * qby;
            y = qay * qbw + qaw * qby + qaz * qbx - qax * qbz;
            z = qaz * qbw + qaw * qbz + qax * qby - qay * qbx;
            w = qaw * qbw - qax * qbx - qay * qby - qaz * qbz;
            return this;
        }
        public function setFromAxisAngle(axis:V3, angle:Number):Q4
        {
            var h:Number = angle * 0.5, s:Number = Math.sin(h);
            x = axis.x * s; y = axis.y * s; z = axis.z * s; w = Math.cos(h);
            return this;
        }
        // Orthonormal basis (columns bx, by, bz) -> quaternion, matching three.js makeBasis + setFromRotationMatrix
        public function setFromBasis(bx:V3, by:V3, bz:V3):Q4
        {
            var m11:Number = bx.x, m12:Number = by.x, m13:Number = bz.x;
            var m21:Number = bx.y, m22:Number = by.y, m23:Number = bz.y;
            var m31:Number = bx.z, m32:Number = by.z, m33:Number = bz.z;
            var trace:Number = m11 + m22 + m33;
            if (trace > 0)
            {
                var s:Number = 0.5 / Math.sqrt(trace + 1);
                w = 0.25 / s;
                x = (m32 - m23) * s; y = (m13 - m31) * s; z = (m21 - m12) * s;
            }
            else if (m11 > m22 && m11 > m33)
            {
                s = 2 * Math.sqrt(1 + m11 - m22 - m33);
                w = (m32 - m23) / s;
                x = 0.25 * s; y = (m12 + m21) / s; z = (m13 + m31) / s;
            }
            else if (m22 > m33)
            {
                s = 2 * Math.sqrt(1 + m22 - m11 - m33);
                w = (m13 - m31) / s;
                x = (m12 + m21) / s; y = 0.25 * s; z = (m23 + m32) / s;
            }
            else
            {
                s = 2 * Math.sqrt(1 + m33 - m11 - m22);
                w = (m21 - m12) / s;
                x = (m13 + m31) / s; y = (m23 + m32) / s; z = 0.25 * s;
            }
            return this;
        }
        public function slerp(qb:Q4, t:Number):Q4
        {
            if (t == 0) return this;
            if (t == 1) return copy(qb);
            var x1:Number = x, y1:Number = y, z1:Number = z, w1:Number = w;
            var x2:Number = qb.x, y2:Number = qb.y, z2:Number = qb.z, w2:Number = qb.w;
            var cosHalfTheta:Number = w1 * w2 + x1 * x2 + y1 * y2 + z1 * z2;
            if (cosHalfTheta < 0)
            {
                w2 = -w2; x2 = -x2; y2 = -y2; z2 = -z2;
                cosHalfTheta = -cosHalfTheta;
            }
            if (cosHalfTheta >= 1.0)
            {
                x = x1; y = y1; z = z1; w = w1;
                return this;
            }
            var sqrSinHalfTheta:Number = 1.0 - cosHalfTheta * cosHalfTheta;
            if (sqrSinHalfTheta <= Number.MIN_VALUE)
            {
                var s0:Number = 1 - t;
                x = s0 * x1 + t * x2; y = s0 * y1 + t * y2; z = s0 * z1 + t * z2; w = s0 * w1 + t * w2;
                return normalize();
            }
            var sinHalfTheta:Number = Math.sqrt(sqrSinHalfTheta);
            var halfTheta:Number = Math.atan2(sinHalfTheta, cosHalfTheta);
            var ratioA:Number = Math.sin((1 - t) * halfTheta) / sinHalfTheta;
            var ratioB:Number = Math.sin(t * halfTheta) / sinHalfTheta;
            x = x1 * ratioA + x2 * ratioB;
            y = y1 * ratioA + y2 * ratioB;
            z = z1 * ratioA + z2 * ratioB;
            w = w1 * ratioA + w2 * ratioB;
            return this;
        }
        public function slerpArr(arr:Vector.<Number>, off:int, t:Number):void
        {
            var q:Q4 = new Q4(arr[off], arr[off + 1], arr[off + 2], arr[off + 3]);
            slerp(q, t);
            arr[off] = x; arr[off + 1] = y; arr[off + 2] = z; arr[off + 3] = w;
        }
    }
}
