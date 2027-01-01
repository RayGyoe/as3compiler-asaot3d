// CameraPlanes -- shared CPU 6-plane frustum extraction + AABB test for GbCustom
// meshes (NycDeferred.collectFrustumDisabled disables automatic frustumCulled on
// every G-buffer mesh, so batch-44 chunks cull themselves on the CPU).
package city
{
    public class CameraPlanes
    {
        public static var scratch:Array = [new Array(4), new Array(4), new Array(4), new Array(4), new Array(4), new Array(4)];

        public static function compute(cam, out:Array):Array
        {
            if (cam == null || cam.projectionMatrix == null || cam.matrixWorldInverse == null) return null;
            var pm:Vector.<Number> = cam.projectionMatrix.elements as Vector.<Number>;
            var vm:Vector.<Number> = cam.matrixWorldInverse.elements as Vector.<Number>;
            if (pm == null || vm == null || pm.length < 16 || vm.length < 16) return null;
            // mvp = projection * view (column-major elements).
            var m:Array = new Array(16);
            for (var col:int = 0; col < 4; col++) {
                for (var row:int = 0; row < 4; row++) {
                    m[col * 4 + row] = pm[row] * vm[col * 4] + pm[4 + row] * vm[col * 4 + 1] +
                                       pm[8 + row] * vm[col * 4 + 2] + pm[12 + row] * vm[col * 4 + 3];
                }
            }
            // Gribb-Hartmann planes (row i +- row 3), normalized.
            setPlane(out[0], m[3] + m[0], m[7] + m[4], m[11] + m[8], m[15] + m[12]);   // left
            setPlane(out[1], m[3] - m[0], m[7] - m[4], m[11] - m[8], m[15] - m[12]);   // right
            setPlane(out[2], m[3] + m[1], m[7] + m[5], m[11] + m[9], m[15] + m[13]);   // bottom
            setPlane(out[3], m[3] - m[1], m[7] - m[5], m[11] - m[9], m[15] - m[13]);   // top
            setPlane(out[4], m[3] + m[2], m[7] + m[6], m[11] + m[10], m[15] + m[14]);  // near (or far for GL z=-1..1: m[2] row)
            setPlane(out[5], m[3] - m[2], m[7] - m[6], m[11] - m[10], m[15] - m[14]);  // far
            return out;
        }

        private static function setPlane(p:Array, a:Number, b:Number, c:Number, d:Number):void
        {
            var len:Number = Math.sqrt(a * a + b * b + c * c);
            if (len < 1e-12) { p[0] = 0; p[1] = 0; p[2] = 0; p[3] = 1; return; }
            p[0] = a / len; p[1] = b / len; p[2] = c / len; p[3] = d / len;
        }

        public static function boxIn(pls:Array, x0:Number, y0:Number, z0:Number, x1:Number, y1:Number, z1:Number):Boolean
        {
            if (pls == null) return true;
            for (var i:int = 0; i < 6; i++) {
                var p:Array = pls[i] as Array;
                var a:Number = Number(p[0]), b:Number = Number(p[1]), c:Number = Number(p[2]);
                var px:Number = a >= 0 ? x1 : x0;
                var py:Number = b >= 0 ? y1 : y0;
                var pz:Number = c >= 0 ? z1 : z0;
                if (a * px + b * py + c * pz + Number(p[3]) < 0) return false;
            }
            return true;
        }

        public static function boxDistanceXZ(x0:Number, z0:Number, x1:Number, z1:Number, cx:Number, cz:Number):Number
        {
            var dx:Number = cx < x0 ? x0 - cx : (cx > x1 ? cx - x1 : 0);
            var dz:Number = cz < z0 ? z0 - cz : (cz > z1 ? cz - z1 : 0);
            return Math.sqrt(dx * dx + dz * dz);
        }
    }
}
