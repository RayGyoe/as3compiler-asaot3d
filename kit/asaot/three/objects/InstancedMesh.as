// asaot.three.objects.InstancedMesh -- N draws of one geometry with per-instance data.
//
// Borrows src/objects/InstancedMesh.js (r187): a Mesh whose geometry carries
// per-instance attributes, `count` instances, `setMatrixAt` / `getMatrixAt`,
// optional `instanceColor` + `setColorAt` / `getColorAt`, and frustumCulled =
// false (three.js sets it in the InstancedMesh constructor -- the base geometry's
// bounding sphere says nothing about where the instances are).
//
// WHERE IT CAN BE DRAWN (three-api-design.md §46, D253–D255):
//   * native channel (NativeShaderRenderer + ShaderMaterial): real GPU
//     instancing. Every per-instance attribute has divisor = 1; the seam binds
//     it by name with a step rate of 1 and draws `count` (or the geometry's
//     instanceCount cap) instances through Context3DNative.drawTrianglesInstanced.
//   * AGAL path / AIR: Stage3D has no instancing API. AGALRenderer does NOT draw
//     the base geometry once (that would be a silently wrong picture): it prints
//     one diagnostic and skips the object. The AGAL SHADOW pass is different:
//     Batch 17 expands the caster into one depth draw per instance (CPU
//     expansion), so castShadow works on AIR too -- at one draw per instance.
//
// DIVERGENCE (D253): the per-instance matrix is FOUR vec4 column attributes,
// `instanceMatrix0` .. `instanceMatrix3`, not one itemSize-16 attribute. The
// engine's widest vertex-stream format is FLOAT_4 (Context3DVertexBufferFormat)
// and the seam binds one stream per attribute, so a mat4 is carried as its four
// columns (three.js Matrix4.elements is column-major). A shader writes
//
//   in vec4 instanceMatrix0; in vec4 instanceMatrix1;
//   in vec4 instanceMatrix2; in vec4 instanceMatrix3;
//   mat4 instanceMatrix = mat4(instanceMatrix0, instanceMatrix1, instanceMatrix2, instanceMatrix3);
//
// There is no `instanceMatrix` property to set `needsUpdate` on: every
// `setMatrixAt` bumps the version of the four columns it touched, so the seam
// re-uploads on the next draw without any manual dirty flag.
//
// PICKING (Batch 17, three-api-design.md §19.7): raycast walks every instance
// through Mesh._raycastLocal and stamps Intersection.instanceId (three.js
// InstancedMesh.js:149).
package asaot.three.objects
{
    import asaot.three.core.BufferAttribute;
    import asaot.three.core.BufferGeometry;
    import asaot.three.core.InstancedBufferAttribute;
    import asaot.three.core.InstancedBufferGeometry;
    import asaot.three.core.Intersection;
    import asaot.three.core.Raycaster;
    import asaot.three.core.Sphere;
    import asaot.three.materials.Material;
    import asaot.three.math.Color;
    import asaot.three.math.Matrix4;

    public class InstancedMesh extends Mesh
    {
        public var isInstancedMesh:Boolean = true;

        // Instance count (three.js InstancedMesh.count). Fixed at construction
        // (D255): the per-instance attribute arrays are sized here. Writing count
        // would otherwise look like it shrank the batch while drawing the same
        // number of instances -- refuse loudly and point at the supported way.
        private var _count:int = 0;

        public function get count():int { return _count; }

        public function set count(value:int):void
        {
            throw new ArgumentError("InstancedMesh.count is fixed at construction (" + _count +
                ", tried to set " + value + "); use InstancedBufferGeometry.instanceCount to cap the draw");
        }

        // The per-instance matrix, stored as its four columns (D253). Each is an
        // InstancedBufferAttribute of itemSize 4 on the geometry, under these names.
        public var instanceMatrix0:InstancedBufferAttribute;
        public var instanceMatrix1:InstancedBufferAttribute;
        public var instanceMatrix2:InstancedBufferAttribute;
        public var instanceMatrix3:InstancedBufferAttribute;

        // Optional per-instance RGB (itemSize 3, attribute "instanceColor"), created
        // by the first setColorAt.
        public var instanceColor:InstancedBufferAttribute = null;

        // Picking scratch (Batch 17): the instance matrix and its world product,
        // plus the per-instance bounding sphere copy.
        private var _pickInstance:Matrix4 = new Matrix4();
        private var _pickInstanceWorld:Matrix4 = new Matrix4();
        private var _pickInstanceSphere:Sphere = new Sphere();

        public function InstancedMesh(geometry:BufferGeometry = null, material:Material = null, count:int = 0)
        {
            super(_wrap(geometry), material);
            if (count <= 0)
            {
                throw new ArgumentError("InstancedMesh: count must be > 0 (got " + count + ")");
            }
            this._count = count;
            this.frustumCulled = false;

            var ig:InstancedBufferGeometry = InstancedBufferGeometry(this.geometry);
            this.instanceMatrix0 = new InstancedBufferAttribute(new Vector.<Number>(count * 4, true), 4);
            this.instanceMatrix1 = new InstancedBufferAttribute(new Vector.<Number>(count * 4, true), 4);
            this.instanceMatrix2 = new InstancedBufferAttribute(new Vector.<Number>(count * 4, true), 4);
            this.instanceMatrix3 = new InstancedBufferAttribute(new Vector.<Number>(count * 4, true), 4);
            ig.setAttribute("instanceMatrix0", this.instanceMatrix0);
            ig.setAttribute("instanceMatrix1", this.instanceMatrix1);
            ig.setAttribute("instanceMatrix2", this.instanceMatrix2);
            ig.setAttribute("instanceMatrix3", this.instanceMatrix3);

            // Every instance starts at the identity (three.js InstancedMesh ctor).
            var a0:Vector.<Number> = this.instanceMatrix0.array;
            var a1:Vector.<Number> = this.instanceMatrix1.array;
            var a2:Vector.<Number> = this.instanceMatrix2.array;
            var a3:Vector.<Number> = this.instanceMatrix3.array;
            for (var i:int = 0; i < count; i++)
            {
                var o:int = i * 4;
                a0[o] = 1; a0[o + 1] = 0; a0[o + 2] = 0; a0[o + 3] = 0;
                a1[o] = 0; a1[o + 1] = 1; a1[o + 2] = 0; a1[o + 3] = 0;
                a2[o] = 0; a2[o + 1] = 0; a2[o + 2] = 1; a2[o + 3] = 0;
                a3[o] = 0; a3[o + 1] = 0; a3[o + 2] = 0; a3[o + 3] = 1;
            }
        }

        // A fresh InstancedBufferGeometry holding the base geometry's attributes by
        // reference (per-vertex data is shared; the instanced wrapper owns the
        // per-instance attributes it adds, so two InstancedMeshes built from the
        // same PlaneGeometry do not fight over one attribute list).
        private static function _wrap(base:BufferGeometry):InstancedBufferGeometry
        {
            var ig:InstancedBufferGeometry = new InstancedBufferGeometry();
            if (base == null) return ig;
            var names:Vector.<String> = base.attributeNames;
            for (var i:int = 0; i < names.length; i++)
            {
                ig.setAttribute(names[i], base.getAttribute(names[i]));
            }
            var idx:BufferAttribute = base.getIndex();
            if (idx != null) ig.setIndex(idx);
            ig.name = base.name;
            return ig;
        }

        private function _checkIndex(i:int, who:String):void
        {
            if (i < 0 || i >= this.count)
            {
                throw new ArgumentError("InstancedMesh." + who + ": index " + i +
                    " is out of range (count " + this.count + ")");
            }
        }

        // matrix.elements is column-major (Matrix4), so column k is elements[k*4 .. k*4+3].
        public function setMatrixAt(index:int, matrix:Matrix4):void
        {
            this._checkIndex(index, "setMatrixAt");
            var e:Vector.<Number> = matrix.elements;
            var o:int = index * 4;
            var a0:Vector.<Number> = this.instanceMatrix0.array;
            var a1:Vector.<Number> = this.instanceMatrix1.array;
            var a2:Vector.<Number> = this.instanceMatrix2.array;
            var a3:Vector.<Number> = this.instanceMatrix3.array;
            a0[o] = e[0]; a0[o + 1] = e[1]; a0[o + 2] = e[2]; a0[o + 3] = e[3];
            a1[o] = e[4]; a1[o + 1] = e[5]; a1[o + 2] = e[6]; a1[o + 3] = e[7];
            a2[o] = e[8]; a2[o + 1] = e[9]; a2[o + 2] = e[10]; a2[o + 3] = e[11];
            a3[o] = e[12]; a3[o + 1] = e[13]; a3[o + 2] = e[14]; a3[o + 3] = e[15];
            this.instanceMatrix0.needsUpdate = true;
            this.instanceMatrix1.needsUpdate = true;
            this.instanceMatrix2.needsUpdate = true;
            this.instanceMatrix3.needsUpdate = true;
        }

        public function getMatrixAt(index:int, matrix:Matrix4):void
        {
            this._checkIndex(index, "getMatrixAt");
            var e:Vector.<Number> = matrix.elements;
            var o:int = index * 4;
            var a0:Vector.<Number> = this.instanceMatrix0.array;
            var a1:Vector.<Number> = this.instanceMatrix1.array;
            var a2:Vector.<Number> = this.instanceMatrix2.array;
            var a3:Vector.<Number> = this.instanceMatrix3.array;
            e[0] = a0[o]; e[1] = a0[o + 1]; e[2] = a0[o + 2]; e[3] = a0[o + 3];
            e[4] = a1[o]; e[5] = a1[o + 1]; e[6] = a1[o + 2]; e[7] = a1[o + 3];
            e[8] = a2[o]; e[9] = a2[o + 1]; e[10] = a2[o + 2]; e[11] = a2[o + 3];
            e[12] = a3[o]; e[13] = a3[o + 1]; e[14] = a3[o + 2]; e[15] = a3[o + 3];
        }

        // Creates the "instanceColor" attribute on first use and attaches it to the
        // geometry (NativeShaderRenderer binds a custom attribute by NAME).
        public function setColorAt(index:int, color:Color):void
        {
            this._checkIndex(index, "setColorAt");
            if (this.instanceColor == null)
            {
                this.instanceColor = new InstancedBufferAttribute(new Vector.<Number>(this.count * 3, true), 3);
                InstancedBufferGeometry(this.geometry).setAttribute("instanceColor", this.instanceColor);
            }
            var o:int = index * 3;
            this.instanceColor.array[o] = color.r;
            this.instanceColor.array[o + 1] = color.g;
            this.instanceColor.array[o + 2] = color.b;
            this.instanceColor.needsUpdate = true;
        }

        // Batch 17 (§19.7): per-instance picking. three.js runs the base
        // geometry's raycast for each instance with the instance matrix folded
        // into the world matrix and sets intersection.instanceId. Mesh.raycast
        // used to run once on the wrapper (one un-transformed instance-0 copy at
        // the mesh's own matrix) -- silently wrong as soon as instances moved.
        override public function raycast(raycaster:Raycaster, intersects:Vector.<Intersection>):Boolean
        {
            var geometry:BufferGeometry = this.geometry;
            var material:Material = this.material;
            if (geometry == null || material == null) return true;
            var position:BufferAttribute = geometry.getAttribute("position");
            if (position == null) return true;

            if (geometry.boundingSphere == null) geometry.computeBoundingSphere();
            var sphere:Sphere = geometry.boundingSphere;
            this._pickRay.copy(raycaster.ray).recast(raycaster.near);
            var reach:Number = raycaster.far - raycaster.near;

            var n:int = this._count;
            for (var i:int = 0; i < n; i++)
            {
                this.getMatrixAt(i, this._pickInstance);
                this._pickInstanceWorld.multiplyMatrices(this.matrixWorld, this._pickInstance);

                // Same bounding-sphere reject as Mesh.raycast, per instance: a
                // missed instance costs no triangle work.
                if (sphere != null && !sphere.isEmpty())
                {
                    this._pickInstanceSphere.copy(sphere);
                    this._pickInstanceSphere.applyMatrix4(this._pickInstanceWorld);
                    if (!this._pickInstanceSphere.containsPoint(this._pickRay.origin))
                    {
                        if (this._pickRay.intersectSphere(this._pickInstanceSphere, this._pickHitAt) == null) continue;
                        if (this._pickRay.origin.distanceToSquared(this._pickHitAt) > reach * reach) continue;
                    }
                }

                this._pickWorldMatrix = this._pickInstanceWorld;
                this._pickInstanceId = i;
                this._raycastLocal(raycaster, intersects);
            }

            this._pickWorldMatrix = null;
            this._pickInstanceId = -1;
            return true;
        }

        public function getColorAt(index:int, color:Color):void
        {
            this._checkIndex(index, "getColorAt");
            if (this.instanceColor == null)
            {
                throw new ArgumentError("InstancedMesh.getColorAt: no instanceColor (call setColorAt first)");
            }
            var o:int = index * 3;
            color.r = this.instanceColor.array[o];
            color.g = this.instanceColor.array[o + 1];
            color.b = this.instanceColor.array[o + 2];
        }
    }
}
