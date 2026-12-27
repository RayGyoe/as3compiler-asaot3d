// asaot.three.core.InstancedBufferGeometry -- BufferGeometry plus an instance count.
//
// Borrows src/core/InstancedBufferGeometry.js (r187). Only the one field differs
// in shape: three.js defaults `instanceCount` to Infinity ("draw as many as the
// per-instance attributes hold"), ours uses 0 for that meaning because an AS3
// int cannot hold Infinity. A positive value caps the draw at that many
// instances (NativeShaderRenderer takes min(per-instance attribute count,
// instanceCount)); it never raises the count above what the attributes hold.
package asaot.three.core
{
    public class InstancedBufferGeometry extends BufferGeometry
    {
        // 0 = derive the instance count from the per-instance attributes;
        // > 0 = cap the draw at this many instances.
        public var instanceCount:int = 0;

        public function InstancedBufferGeometry()
        {
            super();
        }
    }
}
