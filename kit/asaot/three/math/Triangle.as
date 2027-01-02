// asaot.three.math.Triangle -- static + instance triangle helpers.
//
// Borrows src/math/Triangle.js (r187): the static helpers getNormal (`:66`),
// getBarycoord (`:94`), containsPoint (`:136`) and isFrontFacing (`:223`), plus
// the instance half M14 needed later: the (a, b, c) constructor, getArea
// (`:321`), getMidpoint (`:336`) and containsPoint (`:405`). The rest of the
// instance surface (set/clone/copy/getNormal/getPlane/getInterpolation/
// getInterpolatedAttribute/isFrontFacing/equals/intersectsBox -- D97) is still
// NOT ported: M14 picking and the geometry probe only exercise the ported set,
// and claiming an API we never exercise is worse than not having it.
//
// All static helpers are allocation-free apart from module-level scratch, so
// Mesh.raycast can call them once per candidate triangle without growing the
// arena (AGENTS.md memory rule). The instance forms delegate to the same math
// on this.a/this.b/this.c, so they add no state beyond the three corners.
package asaot.three.math
{
    public class Triangle
    {
        private static var _v0:Vector3 = new Vector3();
        private static var _v1:Vector3 = new Vector3();
        private static var _v2:Vector3 = new Vector3();
        private static var _v3:Vector3 = new Vector3();

        public var a:Vector3;
        public var b:Vector3;
        public var c:Vector3;

        // Triangle.js:47 -- `constructor(a = new Vector3(), b, c)`; AS3 cannot
        // default a parameter to `new Vector3()`, so null means "zero vector".
        public function Triangle(a:Vector3 = null, b:Vector3 = null, c:Vector3 = null)
        {
            this.a = a != null ? a : new Vector3();
            this.b = b != null ? b : new Vector3();
            this.c = c != null ? c : new Vector3();
        }

        // Triangle.js:66 -- normal of (a-b) x (c-b). A degenerate triangle has no
        // normal and yields (0,0,0) rather than a NaN unit vector.
        public static function getNormal(a:Vector3, b:Vector3, c:Vector3, target:Vector3):Vector3
        {
            target.subVectors(c, b);
            Triangle._v0.subVectors(a, b);
            target.cross(Triangle._v0);

            var lenSq:Number = target.lengthSq();
            if (lenSq > 0) return target.multiplyScalar(1 / Math.sqrt(lenSq));
            return target.set(0, 0, 0);
        }

        // Triangle.js:94 -- barycentric weights of `point` w.r.t. the triangle,
        // stored as (1-u-v, v, u). Returns null for a collinear/singular triangle
        // (denominator exactly 0), which is the same "no valid coordinates" answer
        // three.js gives.
        public static function getBarycoord(point:Vector3, a:Vector3, b:Vector3, c:Vector3,
                                            target:Vector3):Vector3
        {
            Triangle._v0.subVectors(c, a);
            Triangle._v1.subVectors(b, a);
            Triangle._v2.subVectors(point, a);

            var dot00:Number = Triangle._v0.dot(Triangle._v0);
            var dot01:Number = Triangle._v0.dot(Triangle._v1);
            var dot02:Number = Triangle._v0.dot(Triangle._v2);
            var dot11:Number = Triangle._v1.dot(Triangle._v1);
            var dot12:Number = Triangle._v1.dot(Triangle._v2);

            var denom:Number = dot00 * dot11 - dot01 * dot01;
            if (denom == 0)
            {
                target.set(0, 0, 0);
                return null;
            }

            var invDenom:Number = 1 / denom;
            var u:Number = (dot11 * dot02 - dot01 * dot12) * invDenom;
            var v:Number = (dot00 * dot12 - dot01 * dot02) * invDenom;
            return target.set(1 - u - v, v, u);
        }

        // Triangle.js:136 -- point inside the triangle (barycentric weights all
        // >= 0 and x + y <= 1). A degenerate triangle contains nothing.
        public static function containsPoint(point:Vector3, a:Vector3, b:Vector3, c:Vector3):Boolean
        {
            if (getBarycoord(point, a, b, c, Triangle._v3) == null) return false;
            return Triangle._v3.x >= 0 && Triangle._v3.y >= 0 && (Triangle._v3.x + Triangle._v3.y) <= 1;
        }

        // Triangle.js:223 -- strictly front facing w.r.t. `direction`.
        public static function isFrontFacing(a:Vector3, b:Vector3, c:Vector3, direction:Vector3):Boolean
        {
            Triangle._v0.subVectors(c, b);
            Triangle._v1.subVectors(a, b);
            return Triangle._v0.cross(Triangle._v1).dot(direction) < 0;
        }

        // ---- instance surface (three.js Triangle.js) ----

        // Triangle.js:321 -- half the length of (c-b) x (a-b).
        public function getArea():Number
        {
            Triangle._v0.subVectors(this.c, this.b);
            Triangle._v1.subVectors(this.a, this.b);
            return Triangle._v0.cross(Triangle._v1).length() * 0.5;
        }

        // Triangle.js:336 -- centroid of the three corners.
        public function getMidpoint(target:Vector3):Vector3
        {
            return target.addVectors(this.a, this.b).add(this.c).multiplyScalar(1 / 3);
        }

        // Triangle.js:405.
        public function containsPoint(point:Vector3):Boolean
        {
            return Triangle.containsPoint(point, this.a, this.b, this.c);
        }
    }
}
