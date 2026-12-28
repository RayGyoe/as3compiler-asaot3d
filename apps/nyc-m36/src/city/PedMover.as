// PedMover / VehShape -- the "mover" record the batch-24 ragdoll collides with.
//
// Port of ragdoll.js createMover / moverLocal / moverWorld / moverVelocity /
// pushOutOfMover, with one deliberate substitution: the reference's vehicleShape()
// raycasts the real car mesh into an 8 cm height field so a body can drape over
// a bonnet and a roof sign. Our vehicles are DynMesh boxes (batch 23), so VehShape
// is their box: half length, half width, roof height and the four wheel positions
// from TrafficRender's BODY_SPECS. Everything the ragdoll asks of a shape goes
// through the same methods, so a future height-field shape is a drop-in.
// Recorded in apps/nyc-m36/docs/threejs-gap.md §4.
package city
{
    public class PedMover
    {
        // [x, z, radius, halfWidth] per wheel (m, mover-local; x across, z forward)
        public var x:Number = 0;
        public var y:Number = 0;
        public var z:Number = 0;
        public var heading:Number = 0;
        public var vx:Number = 0;
        public var vz:Number = 0;
        public var yawRate:Number = 0;
        public var pitch:Number = 0;
        public var roll:Number = 0;
        public var dt:Number = 1 / 60;
        public var shape:VehShape = null;
        public var mass:Number = 1600;
        public var jx:Number = 0;
        public var jy:Number = 0;
        public var jz:Number = 0;
        public var ref:Object = null;
        public var wheelHits:int = 0;
        public var knocks:Boolean = true;

        // Set by pushOut(): the point was under a wheel on the latest call.
        public static var wheelHit:Boolean = false;

        public function PedMover()
        {
        }

        // Point (px, py, pz) in mover m's frame as it was at fraction a of this
        // frame (x across to its left, y up, z forward); out = [x, y, z].
        public static function local(m:PedMover, a:Number, px:Number, py:Number, pz:Number, out:Vector.<Number>):void
        {
            var back:Number = (1 - a) * m.dt;
            var heading:Number = m.heading - m.yawRate * back;
            var sn:Number = Math.sin(heading);
            var cs:Number = Math.cos(heading);
            var dx:Number = px - (m.x - m.vx * back);
            var dz:Number = pz - (m.z - m.vz * back);
            var dy:Number = py - m.y;
            var lx:Number = dx * cs - dz * sn;
            var lz:Number = dx * sn + dz * cs;
            var ly:Number = dy;
            // undo the chassis' pitch (about x) and roll (about z)
            if (m.pitch != 0)
            {
                var c:Number = Math.cos(m.pitch);
                var s:Number = Math.sin(m.pitch);
                var y2:Number = ly * c + lz * s;
                var z2:Number = -ly * s + lz * c;
                ly = y2;
                lz = z2;
            }
            if (m.roll != 0)
            {
                var c2:Number = Math.cos(m.roll);
                var s2:Number = Math.sin(m.roll);
                var x2:Number = lx * c2 + ly * s2;
                var y3:Number = -lx * s2 + ly * c2;
                lx = x2;
                ly = y3;
            }
            out[0] = lx;
            out[1] = ly;
            out[2] = lz;
        }

        // Local direction to world (yaw only: the chassis' tilt is small).
        public static function world(m:PedMover, lx:Number, ly:Number, lz:Number, out:Vector.<Number>):void
        {
            var sn:Number = Math.sin(m.heading);
            var cs:Number = Math.cos(m.heading);
            out[0] = lx * cs + lz * sn;
            out[1] = ly;
            out[2] = -lx * sn + lz * cs;
        }

        public static function velocity(m:PedMover, px:Number, pz:Number, out:Vector.<Number>, o:int):void
        {
            out[o] = m.vx + m.yawRate * (pz - m.z);
            out[o + 1] = 0;
            out[o + 2] = m.vz - m.yawRate * (px - m.x);
        }

        private static var _a:Vector.<Number> = new Vector.<Number>(3, true);
        private static var _b:Vector.<Number> = new Vector.<Number>(3, true);
        private static var _n3:Vector.<Number> = new Vector.<Number>(3, true);

        // Push the point x[o..o+2] (radius r, at (px, py, pz) a substep ago) out of
        // mover m; the contact normal goes to n[no..no+2]. Returns true on contact.
        public static function pushOut(m:PedMover, a0:Number, a1:Number, px:Number, py:Number, pz:Number,
                                       x:Vector.<Number>, o:int, r:Number, n:Vector.<Number>, no:int):Boolean
        {
            var shape:VehShape = m.shape;
            local(m, a1, x[o], x[o + 1], x[o + 2], _a);
            var nowX:Number = _a[0];
            var nowY:Number = _a[1];
            var nowZ:Number = _a[2];
            if (!shape.inside(nowX, nowY, nowZ, r))
            {
                // under a wheel: it rides over whatever lies there
                wheelHit = nowY < 0.35 && shape.underWheel(nowX, nowZ, r);
                return false;
            }
            local(m, a0, px, py, pz, _b);
            var wasX:Number = _b[0];
            var wasY:Number = _b[1];
            var wasZ:Number = _b[2];
            var lx:Number = nowX;
            var ly:Number = nowY;
            var lz:Number = nowZ;
            var half:Number = shape.halfAt(lz) + r;
            var front:Number = shape.frontAt(lx) + r;
            var rear:Number = shape.rearAt(lx) - r;
            var top:Number = shape.topAt(lx, lz) + r;
            // where it came in: over the top, or through a side, the front or the rear
            var face:int;
            if (wasY >= shape.topAt(wasX, wasZ) + r - 0.03) face = 0;
            else if (wasZ > shape.frontAt(wasX) + r - 0.02) face = 1;
            else if (wasZ < shape.rearAt(wasX) - r + 0.02) face = 2;
            else if (Math.abs(wasX) > shape.halfAt(wasZ) + r - 0.02) face = wasX > 0 ? 3 : 4;
            else
            {
                var d0:Number = top - ly;
                var d1:Number = front - lz;
                var d2:Number = lz - rear;
                var d3:Number = half - lx;
                var d4:Number = lx + half;
                face = 1;
                var best:Number = d1;
                if (d2 < best) { best = d2; face = 2; }
                if (d3 < best) { best = d3; face = 3; }
                if (d4 < best) { best = d4; face = 4; }
                var lim:Number = best < 0.15 ? best : 0.15;
                if (d0 < lim) { face = 0; best = d0; }
            }
            var nx:Number = 0;
            var ny:Number = 0;
            var nz:Number = 0;
            if (face == 0 && top > shape.topAt(wasX, wasZ) + r + 0.12)
            {
                var ddx:Number = lx - wasX;
                var ddz:Number = lz - wasZ;
                var dl:Number = Math.sqrt(ddx * ddx + ddz * ddz);
                if (dl < 1e-6) dl = 1;
                lx = wasX;
                lz = wasZ;
                var ty:Number = shape.topAt(lx, lz) + r;
                if (ty > ly) ly = ty;
                nx = -ddx / dl;
                nz = -ddz / dl;
            }
            else if (face == 0)
            {
                ly = top;
                shape.normalAt(lx, lz, _n3);
                nx = _n3[0];
                ny = _n3[1];
                nz = _n3[2];
            }
            else if (face == 1) { lz = front; nz = 1; }
            else if (face == 2) { lz = rear; nz = -1; }
            else if (face == 3) { lx = half; nx = 1; }
            else { lx = -half; nx = -1; }
            // back to world (with the chassis' roll and pitch, at the end of the substep)
            var wx:Number = lx;
            var wy:Number = ly;
            var wz:Number = lz;
            if (m.roll != 0)
            {
                var cr:Number = Math.cos(m.roll);
                var sr:Number = Math.sin(m.roll);
                var x2:Number = wx * cr - wy * sr;
                var y2:Number = wx * sr + wy * cr;
                wx = x2;
                wy = y2;
            }
            if (m.pitch != 0)
            {
                var cp:Number = Math.cos(m.pitch);
                var sp:Number = Math.sin(m.pitch);
                var y3:Number = wy * cp - wz * sp;
                var z3:Number = wy * sp + wz * cp;
                wy = y3;
                wz = z3;
            }
            var back:Number = (1 - a1) * m.dt;
            var heading:Number = m.heading - m.yawRate * back;
            var sn:Number = Math.sin(heading);
            var cs:Number = Math.cos(heading);
            x[o] = m.x - m.vx * back + wx * cs + wz * sn;
            x[o + 1] = m.y + wy;
            x[o + 2] = m.z - m.vz * back - wx * sn + wz * cs;
            world(m, nx, ny, nz, _n3);
            n[no] = _n3[0];
            n[no + 1] = _n3[1];
            n[no + 2] = _n3[2];
            return true;
        }
    }
}
