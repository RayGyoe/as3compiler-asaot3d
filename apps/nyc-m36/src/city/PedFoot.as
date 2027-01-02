package city
{
public class PedFoot
    {
        public var side:int;
        public var swing:Boolean = false;
        public var px:Number = 0, py:Number = 0, pz:Number = 0, yaw:Number = 0;
        public var ax:Number = 0, ay:Number = 0, az:Number = 0, pitch:Number = 0, toe:Number = 0, swingYaw:Number = 0, contact:Number = 1, stance:Number = 0;
        public var w:Number = 0, w0:Number = 0, lx:Number = 0, ly:Number = 0, lz:Number = 0, rx:Number = 0, ry:Number = 0, rz:Number = 0, lyaw:Number = 0, lpitch:Number = 0, ltoe:Number = 0, lground:Number = 0;
        public var tx:Number = 0, ty:Number = 0, tz:Number = 0, tyaw:Number = 0, ex:Number = 0, ey:Number = 0, ez:Number = 0, pitchOff:Number = 0;

        public function PedFoot(side:int) { this.side = side; }
        public function copyFrom(f:PedFoot):void
        {
            side = f.side; swing = f.swing;
            px = f.px; py = f.py; pz = f.pz; yaw = f.yaw;
            ax = f.ax; ay = f.ay; az = f.az; pitch = f.pitch; toe = f.toe; swingYaw = f.swingYaw; contact = f.contact; stance = f.stance;
            w = f.w; w0 = f.w0; lx = f.lx; ly = f.ly; lz = f.lz; rx = f.rx; ry = f.ry; rz = f.rz; lyaw = f.lyaw; lpitch = f.lpitch; ltoe = f.ltoe; lground = f.lground;
            tx = f.tx; ty = f.ty; tz = f.tz; tyaw = f.tyaw; ex = f.ex; ey = f.ey; ez = f.ez; pitchOff = f.pitchOff;
        }
    }

    // Frame (position + world quaternion) standing in for an Object3D's matrixWorld decompose in ride()/sit()
    public class RigFrame
    {
        public var pos:V3 = new V3();
        public var quat:Q4 = new Q4();
        public function RigFrame(x:Number = 0, y:Number = 0, z:Number = 0, qx:Number = 0, qy:Number = 0, qz:Number = 0, qw:Number = 1)
        {
            pos.set(x, y, z);
            quat.set(qx, qy, qz, qw).normalize();
        }
        public function setEuler(x:Number, y:Number, z:Number, rx:Number, ry:Number, rz:Number):void
        {
            pos.set(x, y, z);
            // three.js Euler order 'YXZ' or 'XYZ': apply Q = Qy * Qz or Qx*Qy*Qz per requested order; callers pass explicit
        }
    }
}
