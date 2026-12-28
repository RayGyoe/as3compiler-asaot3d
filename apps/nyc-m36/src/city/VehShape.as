// VehShape -- the box a batch-23 vehicle presents to the batch-24 ragdoll.
//
// The reference's vehicleShape() samples the car mesh into a height field (8 cm
// cells) with an outline table; ours is a box with the real BODY_SPECS numbers
// (front / rear end, half width, roof height, wheelbase / track / tyre radius and
// width). The ragdoll only calls the methods below, so a per-body height field
// can replace this later without touching Ragdoll.as.
package city
{
    public class VehShape
    {
        public var reach:Number = 0;
        public var zFront:Number = 0;
        public var zRear:Number = 0;
        public var xHalf:Number = 0;
        public var top:Number = 0;

        // four wheels, mover-local: x = +-wheelX, z = +-wheelZ, radius wheelR, half width wheelW
        private var _wheelX:Number = 0;
        private var _wheelZ:Number = 0;
        private var _wheelR:Number = 0;
        private var _wheelW:Number = 0;

        public function VehShape(front:Number, rear:Number, halfWidth:Number, topY:Number,
                                 wheelZ:Number, wheelX:Number, wheelR:Number, wheelW:Number)
        {
            zFront = front;
            zRear = rear;
            xHalf = halfWidth;
            top = topY;
            _wheelZ = wheelZ;
            _wheelX = wheelX;
            _wheelR = wheelR;
            _wheelW = wheelW;
            var mz:Number = front > -rear ? front : -rear;
            if (halfWidth > mz) mz = halfWidth;
            reach = Math.sqrt(halfWidth * halfWidth + mz * mz);
            if (reach < mz) reach = mz;
        }

        public function halfAt(z:Number):Number
        {
            return xHalf;
        }

        public function frontAt(x:Number):Number
        {
            return zFront;
        }

        public function rearAt(x:Number):Number
        {
            return zRear;
        }

        public function topAt(x:Number, z:Number):Number
        {
            return top;
        }

        public function bottomAt(x:Number):Number
        {
            return 0;
        }

        public function normalAt(x:Number, z:Number, out:Vector.<Number>):void
        {
            out[0] = 0;
            out[1] = 1;
            out[2] = 0;
        }

        public function inside(x:Number, y:Number, z:Number, r:Number):Boolean
        {
            if (x <= -xHalf - r || x >= xHalf + r) return false;
            if (z <= zRear - r || z >= zFront + r) return false;
            return y < top + r && y > -r;
        }

        public function underWheel(x:Number, z:Number, r:Number):Boolean
        {
            if (_wheelR <= 0) return false;
            var ax:Number = x < 0 ? -x : x;
            var az:Number = z < 0 ? -z : z;
            return (ax - _wheelX) < _wheelW + r && (ax - _wheelX) > -_wheelW - r
                && (az - _wheelZ) < _wheelR * 0.6 + r && (az - _wheelZ) > -_wheelR * 0.6 - r;
        }
    }
}
