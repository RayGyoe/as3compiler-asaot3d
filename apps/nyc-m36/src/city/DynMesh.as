// DynMesh -- a fixed-capacity mesh whose vertices are REWRITTEN every frame.
//
// The kit re-uploads a vertex buffer whenever a BufferAttribute's version
// changes (AGALRenderer's per-mesh resources cache), so an animated batch only
// has to overwrite the float arrays and bump `needsUpdate`. Two consequences
// shape this class:
//
//   1. the vertex and index COUNT never changes -- the index buffer is built
//      once, in the constructor, and never touched again. That is why capacity
//      is fixed and slots that are not in use must be collapsed to a degenerate
//      (all-zero) box rather than simply "not emitted".
//   2. everything is written by INDEX into pre-sized vectors. No push(), no
//      allocation, no garbage: 45 cars are 45 slots every frame, and the only
//      per-frame cost is 24 vertices * 45 boxes of float writes.
//
// Winding: the six face corner orders in UNIT_FACES are CCW seen from outside
// the box (verified against cross products, see the table's comments) so the
// city's single-sided materials cull correctly.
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

        private var _pos:Vector.<Number>;
        private var _nrm:Vector.<Number>;
        private var _uv:Vector.<Number>;
        private var _posAttr:BufferAttribute;
        private var _nrmAttr:BufferAttribute;
        private var _cursor:int = 0;
        // High-water mark of slots written, so commit() only has to blank the tail
        // that no writer touched. Two writers use two different conventions (append
        // in order, or scatter by slot index), and both have to end up with the same
        // "unused slots are degenerate" invariant.
        private var _used:int = 0;

        public function DynMesh(slots:int, material:Material, name:String)
        {
            this.slots = slots;
            var verts:int = slots * VERTS_PER_BOX;
            _pos = new Vector.<Number>(verts * 3, true);
            _nrm = new Vector.<Number>(verts * 3, true);
            _uv = new Vector.<Number>(verts * 2, true);

            var indices:Vector.<Number> = new Vector.<Number>(slots * INDICES_PER_BOX, true);
            var s:int;
            var f:int;
            var w:int = 0;
            for (s = 0; s < slots; s++)
            {
                var base:int = s * VERTS_PER_BOX;
                for (f = 0; f < 6; f++)
                {
                    var b:int = base + f * 4;
                    indices[w] = b;
                    indices[w + 1] = b + 1;
                    indices[w + 2] = b + 2;
                    indices[w + 3] = b;
                    indices[w + 4] = b + 2;
                    indices[w + 5] = b + 3;
                    w += 6;
                }
            }

            _posAttr = new BufferAttribute(_pos, 3);
            _nrmAttr = new BufferAttribute(_nrm, 3);
            var uvAttr:BufferAttribute = new BufferAttribute(_uv, 2);
            // uv is authored once and never changes, so it keeps version 0 and is
            // uploaded exactly once.
            var i:int;
            for (i = 0; i < verts; i++)
            {
                _uv[i * 2] = 0;
                _uv[i * 2 + 1] = 0;
            }

            var geo:BufferGeometry = new BufferGeometry();
            geo.setAttribute("position", _posAttr);
            geo.setAttribute("normal", _nrmAttr);
            geo.setAttribute("uv", uvAttr);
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
            var hx:Number = sx * 0.5;
            var hy:Number = sy * 0.5;
            var hz:Number = sz * 0.5;
            var c:Number = Math.cos(yaw);
            var s:Number = Math.sin(yaw);

            var vbase:int = slot * VERTS_PER_BOX;
            var f:int;
            var k:int;
            for (f = 0; f < 6; f++)
            {
                var o:int = f * 15;
                var lnx:Number = UNIT_FACES[o];
                var lny:Number = UNIT_FACES[o + 1];
                var lnz:Number = UNIT_FACES[o + 2];
                var nx:Number = lnx * c + lnz * s;
                var nz:Number = -lnx * s + lnz * c;
                for (k = 0; k < 4; k++)
                {
                    var p:int = o + 3 + k * 3;
                    var lx:Number = UNIT_FACES[p] * hx;
                    var ly:Number = UNIT_FACES[p + 1] * hy;
                    var lz:Number = UNIT_FACES[p + 2] * hz;
                    var vi:int = (vbase + f * 4 + k) * 3;
                    _pos[vi] = cx + lx * c + lz * s;
                    _pos[vi + 1] = cy + ly;
                    _pos[vi + 2] = cz - lx * s + lz * c;
                    _nrm[vi] = nx;
                    _nrm[vi + 1] = lny;
                    _nrm[vi + 2] = nz;
                }
            }
        }

        // Collapse the slots nobody wrote this frame to zero-area boxes and publish.
        public function commit():void
        {
            var i:int;
            var from:int = _used * VERTS_PER_BOX * 3;
            var to:int = _pos.length;
            for (i = from; i < to; i++)
            {
                _pos[i] = 0;
                _nrm[i] = 0;
            }
            _posAttr.needsUpdate = true;
            _nrmAttr.needsUpdate = true;
        }
    }
}
