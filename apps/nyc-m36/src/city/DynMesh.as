// DynMesh -- a fixed-capacity batch of yaw-rotated boxes, drawn INSTANCED.
//
// WHAT IT IS NOW (E6 instancing, 阶段 497). It used to bake every box into a
// per-vertex array (24 vertices x 3 floats of position + normal, rewritten in
// full every frame by Traffic and Crowd) and re-upload the whole array three
// times a frame (base, shadow and reflection passes). Measured on nyc-m36 that
// was ~4.5 ms/frame of pure memcpy plus ~4 ms of CPU box construction.
//
// Now the GEOMETRY is a single unit box (24 vertices, 36 indices) that never
// changes, and the per-frame data is one row per box:
//
//   iXform = (cx, cy, cz, yaw)      iSize = (sx, sy, sz, 0)
//
// Both are ordinary BufferAttributes with `divisor = 1` (one row per instance;
// see BufferAttribute and NativeShaderRenderer), bound to streams 3 and 4 of an
// INSTANCED vertex shader (CityNative.VS_INSTANCED) that scales the unit box by
// iSize and rotates it by iYaw before the model-view transform. A frame of the
// whole fleet is ~2100 rows x 2 attributes instead of ~50k vertices x 2, and
// nothing recomputes a rotated corner on the CPU.
//
// The public API is deliberately unchanged (reset / box / boxAt / commit), so
// Traffic and Crowd did not have to move a single line: the slot index, the
// semantics of a slot and the "unused slots are degenerate" rule are the same.
// A slot nobody wrote collapses to a zero-area box (size 0) so it rasterises
// nothing.
package city
{
    import asaot.three.core.BufferAttribute;
    import asaot.three.core.BufferGeometry;
    import asaot.three.materials.Material;
    import asaot.three.objects.Mesh;

    public class DynMesh
    {
        public static const VERTS_PER_BOX:int = 24;
        public static const INDICES_PER_BOX:int = 36;

        // face block = normal(3) + four corners(4*3), unit cube, CCW from outside.
        private static const UNIT_FACES:Array = [
            // +X: seen from +X, go y-,z- -> y+,z- -> y+,z+ -> y-,z+
            1, 0, 0, 1, -1, -1, 1, 1, -1, 1, 1, 1, 1, -1, 1,
            // -X
            -1, 0, 0, -1, -1, 1, -1, 1, 1, -1, 1, -1, -1, -1, -1,
            // +Y (roof): counter-clockwise from above
            0, 1, 0, -1, 1, 1, 1, 1, 1, 1, 1, -1, -1, 1, -1,
            // -Y
            0, -1, 0, -1, -1, -1, 1, -1, -1, 1, -1, 1, -1, -1, 1,
            // +Z
            0, 0, 1, -1, -1, 1, 1, -1, 1, 1, 1, 1, -1, 1, 1,
            // -Z
            0, 0, -1, 1, -1, -1, -1, -1, -1, -1, 1, -1, 1, 1, -1
        ];

        public var mesh:Mesh;
        public var slots:int;

        // One row per slot: cx, cy, cz, yaw | sx, sy, sz, 0.
        private var _xform:Vector.<Number>;
        private var _size:Vector.<Number>;
        private var _xAttr:BufferAttribute;
        private var _sAttr:BufferAttribute;
        private var _cursor:int = 0;
        // High-water mark of slots written, so commit() only has to blank the tail
        // that no writer touched. Two writers use two different conventions (append
        // in order, or scatter by slot index), and both have to end up with the same
        // "unused slots are degenerate" invariant.
        private var _used:int = 0;
        // Instances drawn = capacity. Unused rows are collapsed to size 0 (a
        // zero-area box), the same rule the old per-vertex batch used for blank
        // slots: fixed instance count, nothing to resize on the GPU.
        private var _instances:int;

        public function DynMesh(slots:int, material:Material, name:String)
        {
            this.slots = slots;
            _instances = slots;
            _xform = new Vector.<Number>(slots * 4, true);
            _size = new Vector.<Number>(slots * 4, true);

            var verts:int = VERTS_PER_BOX;
            var pos:Vector.<Number> = new Vector.<Number>(verts * 3, true);
            var nrm:Vector.<Number> = new Vector.<Number>(verts * 3, true);
            var uv:Vector.<Number> = new Vector.<Number>(verts * 2, true);
            var f:int;
            var k:int;
            for (f = 0; f < 6; f++)
            {
                var o:int = f * 15;
                for (k = 0; k < 4; k++)
                {
                    var p:int = o + 3 + k * 3;
                    var vi:int = (f * 4 + k) * 3;
                    pos[vi] = UNIT_FACES[p] * 0.5;
                    pos[vi + 1] = UNIT_FACES[p + 1] * 0.5;
                    pos[vi + 2] = UNIT_FACES[p + 2] * 0.5;
                    nrm[vi] = UNIT_FACES[o];
                    nrm[vi + 1] = UNIT_FACES[o + 1];
                    nrm[vi + 2] = UNIT_FACES[o + 2];
                }
            }

            var indices:Vector.<Number> = new Vector.<Number>(INDICES_PER_BOX, true);
            var w:int = 0;
            for (f = 0; f < 6; f++)
            {
                var b:int = f * 4;
                indices[w] = b;
                indices[w + 1] = b + 1;
                indices[w + 2] = b + 2;
                indices[w + 3] = b;
                indices[w + 4] = b + 2;
                indices[w + 5] = b + 3;
                w += 6;
            }

            _xAttr = new BufferAttribute(_xform, 4);
            _xAttr.divisor = 1;
            _sAttr = new BufferAttribute(_size, 4);
            _sAttr.divisor = 1;

            var geo:BufferGeometry = new BufferGeometry();
            geo.setAttribute("position", new BufferAttribute(pos, 3));
            geo.setAttribute("normal", new BufferAttribute(nrm, 3));
            geo.setAttribute("uv", new BufferAttribute(uv, 2));
            geo.setAttribute("iXform", _xAttr);
            geo.setAttribute("iSize", _sAttr);
            geo.setIndex(new BufferAttribute(indices, 1));

            mesh = new Mesh(geo, material);
            mesh.name = name;
            mesh.castShadow = true;
            mesh.receiveShadow = false;
            // The batch's bounds change every frame and cover the whole street
            // grid: culling it per-frame would cost more than drawing it.
            mesh.frustumCulled = false;
        }

        public function reset():void
        {
            _cursor = 0;
            _used = 0;
        }

        // Write one yaw-rotated box into the next slot.
        public function box(cx:Number, cy:Number, cz:Number,
                            sx:Number, sy:Number, sz:Number, yaw:Number):void
        {
            if (_cursor >= slots) return;
            boxAt(_cursor, cx, cy, cz, sx, sy, sz, yaw);
            _cursor++;
        }

        // Write one yaw-rotated box into a NAMED slot. Needed when several meshes
        // have to stay index-aligned with each other (a car's body mesh and the
        // shared glass mesh are written by palette group, not in fleet order).
        public function boxAt(slot:int, cx:Number, cy:Number, cz:Number,
                              sx:Number, sy:Number, sz:Number, yaw:Number):void
        {
            if (slot < 0 || slot >= slots) return;
            if (slot + 1 > _used) _used = slot + 1;
            var i:int = slot * 4;
            _xform[i] = cx;
            _xform[i + 1] = cy;
            _xform[i + 2] = cz;
            _xform[i + 3] = yaw;
            _size[i] = sx;
            _size[i + 1] = sy;
            _size[i + 2] = sz;
            _size[i + 3] = 0;
        }

        // Collapse the slots nobody wrote this frame to zero-size boxes and publish
        // the two instance streams.
        public function commit():void
        {
            var to:int = slots * 4;
            var i:int;
            for (i = _used * 4; i < to; i++) _size[i] = 0;
            _xAttr.needsUpdate = true;
            _sAttr.needsUpdate = true;
        }
    }
}
