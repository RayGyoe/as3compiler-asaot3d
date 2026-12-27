// asaot.three.core.InstancedBufferAttribute -- per-instance attribute buffer, three.js style.
//
// Borrows src/core/InstancedBufferAttribute.js (r187): a BufferAttribute whose
// rows advance once per INSTANCE rather than once per vertex. The engine side
// already supports it -- E6 per-stream step rate (s3d_set_vertex_divisor /
// Context3DNative.setVertexDivisor / drawTrianglesInstanced, as3compiler stage
// 497, three-api-design.md §44) -- and the seam (NativeShaderRenderer) reads
// `BufferAttribute.divisor` and uses `count` as the instance count. This class
// is the public kit shape for that role; before it existed the only caller was
// nyc-m36 building seam buffers by hand.
//
// DIVERGENCES (three-api-design.md §46, D253):
//   - meshPerAttribute must be 1. D3D12 FL 11_0 (the floor across our three
//     arms) only steps a stream by 0 or 1 row per instance; a value of 2 would
//     have to be emulated with an extra attribute and is refused outright here
//     rather than silently stepped by 1.
//   - The step rate lives on Context3D (`setVertexDivisor(slot, 0|1)`); the
//     native channel is the only one that installs it. The AGAL path (and
//     AIR/adl) cannot instance a draw -- AGALRenderer refuses an InstancedMesh
//     with a standard material instead of drawing one instance (see
//     InstancedMesh).
package asaot.three.core
{
    public class InstancedBufferAttribute extends BufferAttribute
    {
        // three.js field name; always 1 here (see DIVERGENCES).
        public var meshPerAttribute:int = 1;

        public function InstancedBufferAttribute(array:Vector.<Number>, itemSize:int,
                                                 normalized:Boolean = false, meshPerAttribute:int = 1)
        {
            super(array, itemSize, normalized);
            if (meshPerAttribute != 1)
            {
                throw new ArgumentError("InstancedBufferAttribute: meshPerAttribute " + meshPerAttribute +
                    " is not supported (only 1). D3D12 FL 11_0 steps a vertex stream by 0 or 1 row per instance.");
            }
            this.meshPerAttribute = 1;
            this.divisor = 1;
        }

        // A copied instance attribute stays an instance attribute (BufferAttribute.copy
        // does not touch `divisor`).
        override public function copy(source:BufferAttribute):BufferAttribute
        {
            super.copy(source);
            this.divisor = 1;
            this.meshPerAttribute = 1;
            return this;
        }

        override public function clone():BufferAttribute
        {
            return new InstancedBufferAttribute(new Vector.<Number>(), this.itemSize, this.normalized).copy(this);
        }
    }
}
