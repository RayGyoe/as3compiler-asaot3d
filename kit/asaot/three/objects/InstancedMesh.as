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
//     one diagnostic and skips the object, and the same for the AGAL shadow pass.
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
// NOT IMPLEMENTED (registered): raycast (three-api-design.md §19.7), and
// castShadow on the AGAL shadow pass (skipped with a diagnostic; the native
// shadow pass -- what nyc-m36 uses -- draws its own casters).
package asaot.three.objects
{
    import asaot.three.core.BufferAttribute;
    import asaot.three.core.BufferGeometry;
    import asaot.three.core.InstancedBufferAttribute;
    import asaot.three.core.InstancedBufferGeometry;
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
