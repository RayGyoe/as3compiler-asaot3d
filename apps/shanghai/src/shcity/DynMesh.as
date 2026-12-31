// DynMesh -- a fixed-capacity batch of yaw-rotated unit shapes, drawn INSTANCED.
//
// WHAT IT IS NOW (E6 instancing, 阶段 497). It used to bake every box into a
// per-vertex array (24 vertices x 3 floats of position + normal, rewritten in
// full every frame by Traffic and Crowd) and re-upload the whole array three
// times a frame (base, shadow and reflection passes). Measured on nyc-m36 that
// was ~4.5 ms/frame of pure memcpy plus ~4 ms of CPU box construction.
//
// Now the GEOMETRY is one small unit shape (a 24-vertex box by default; a
// trapezoid prism or an 8-sided cylinder on request) that never changes, and
// the per-frame data is one row per instance:
//
//   iXform = (cx, cy, cz, yaw)      iSize = (sx, sy, sz, 0)
//
// Both are ordinary BufferAttributes with `divisor = 1` (one row per instance;
// see BufferAttribute and NativeShaderRenderer), bound to streams 3 and 4 of an
// INSTANCED vertex shader (CityNative.VS_INSTANCED) that scales the unit shape
// by iSize and rotates it by yaw before the model-view transform. A frame of the
// whole fleet is ~2100 rows x 2 attributes instead of ~50k vertices x 2, and
// nothing recomputes a rotated corner on the CPU.
//
// WHY SHAPES (P0-B, 观感缺口第五批之后): with instancing the per-frame cost is
// the number of INSTANCES, not the vertex count, so a car can have a proper
// silhouette -- a trapezoid glasshouse with a raked windshield (SHAPE_TAPER)
// and round wheels (SHAPE_CYL_X) -- for the price of a few more small draws.
//
// The public API is deliberately unchanged (reset / box / boxAt / commit), so
// Traffic and Crowd kept their slot conventions: the slot index, the semantics
// of a slot and the "unused slots are degenerate" rule are the same. A slot
// nobody wrote collapses to a zero-area shape (size 0) so it rasterises
// nothing.
package shcity
{
    import asaot.three.core.BufferAttribute;
    import asaot.three.core.BufferGeometry;
    import asaot.three.materials.Material;
    import asaot.three.objects.Mesh;

    public class DynMesh
    {
        public static const VERTS_PER_BOX:int = 24;
        public static const INDICES_PER_BOX:int = 36;

        // Unit shapes a batch can repeat (see unitGeometry).
        public static const SHAPE_BOX:int = 0;     // unit cube, +-0.5
        public static const SHAPE_TAPER:int = 1;   // trapezoid prism: top narrower in x and shorter in z
        public static const SHAPE_CYL_X:int = 2;   // 8-sided prism along x (a wheel / axle)
        public static const SHAPE_HULL:int = 3;    // pointed-bow ship hull (bow toward local +Z)
        public static const SHAPE_CYL_Y:int = 4;   // 8-sided vertical cylinder along Y (poles/funnels)
        public static const SHAPE_CONE:int = 5;    // 8-sided cone along Y (umbrella canopies)
        public static const SHAPE_QUAD:int = 6;    // XY unit quad facing +Z (camera-facing sprites)
        public static const SHAPE_PLANE_XZ:int = 7; // XZ horizontal quad facing +Y (wakes / road pools)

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

        // One row per slot: cx, cy, cz, yaw | sx, sy, sz, 0 | r, g, b, a.
        private var _xform:Vector.<Number>;
        private var _size:Vector.<Number>;
        // Batch 23: per-instance tint (iColor @5, divisor 1). Values may exceed 1:
        // the unlit batches use it as an emissive multiplier for lamp brightness.
        private var _tint:Vector.<Number>;
        private var _xAttr:BufferAttribute;
        private var _sAttr:BufferAttribute;
        private var _cAttr:BufferAttribute;
        // Batch 24: per-instance quaternion (iRot @6, xyzw), identity by default.
        private var _rot:Vector.<Number>;
        private var _rAttr:BufferAttribute;
        private var _cursor:int = 0;
        // High-water mark of slots written, so commit() only has to blank the tail
        // that no writer touched. Two writers use two different conventions (append
        // in order, or scatter by slot index), and both have to end up with the same
        // "unused slots are degenerate" invariant.
        private var _used:int = 0;

        // shape defaults to SHAPE_BOX. The default expression is evaluated in the
        // DECLARING scope (as3compiler stage 498), so the class constant resolves
        // here; it used to be a bare 0 because the caller used to be the scope.
        public function DynMesh(slots:int, material:Material, name:String, shape:int = SHAPE_BOX)
        {
            this.slots = slots;
            _xform = new Vector.<Number>(slots * 4, true);
            _size = new Vector.<Number>(slots * 4, true);
            _tint = new Vector.<Number>(slots * 4, true);
            var ti:int;
            for (ti = 0; ti < slots; ti++)
            {
                _tint[ti * 4] = 1;
                _tint[ti * 4 + 1] = 1;
                _tint[ti * 4 + 2] = 1;
                _tint[ti * 4 + 3] = 1;
            }

            var unit:Object = unitGeometry(shape);
            var pos:Vector.<Number> = unit["pos"] as Vector.<Number>;
            var nrm:Vector.<Number> = unit["nrm"] as Vector.<Number>;
            var uv:Vector.<Number> = unit["uv"] as Vector.<Number>;
            var indices:Vector.<Number> = unit["idx"] as Vector.<Number>;

            _xAttr = new BufferAttribute(_xform, 4);
            _xAttr.divisor = 1;
            _sAttr = new BufferAttribute(_size, 4);
            _sAttr.divisor = 1;
            _cAttr = new BufferAttribute(_tint, 4);
            _cAttr.divisor = 1;
            _rot = new Vector.<Number>(slots * 4, true);
            for (ti = 0; ti < slots; ti++)
            {
                _rot[ti * 4 + 3] = 1;
            }
            _rAttr = new BufferAttribute(_rot, 4);
            _rAttr.divisor = 1;

            var geo:BufferGeometry = new BufferGeometry();
            geo.setAttribute("position", new BufferAttribute(pos, 3));
            geo.setAttribute("normal", new BufferAttribute(nrm, 3));
            geo.setAttribute("uv", new BufferAttribute(uv, 2));
            geo.setAttribute("iXform", _xAttr);
            geo.setAttribute("iSize", _sAttr);
            geo.setAttribute("iColor", _cAttr);
            geo.setAttribute("iRot", _rAttr);
            geo.setIndex(new BufferAttribute(indices, 1));

            mesh = new Mesh(geo, material);
            mesh.name = name;
            mesh.castShadow = true;
            mesh.receiveShadow = false;
            // The batch's bounds change every frame and cover the whole street
            // grid: culling it per-frame would cost more than drawing it.
            mesh.frustumCulled = false;
        }

        // Per-instance tint for slot i: (r, g, b) in linear RGB, a ignored by the
        // shaders. Untouched slots stay white.
        public function colorAt(i:int, r:Number, g:Number, b:Number):void
        {
            var o:int = i * 4;
            _tint[o] = r;
            _tint[o + 1] = g;
            _tint[o + 2] = b;
            _tint[o + 3] = 1;
        }

        public function reset():void
        {
            _cursor = 0;
            _used = 0;
        }

        // Batch 25: how many slots this frame wrote. commit() blanks the rest, and
        // callers hide a batch whose count is 0 so the empty draw call disappears.
        public function usedCount():int
        {
            return _used;
        }

        // Write one yaw-rotated shape into the next slot.
        public function box(cx:Number, cy:Number, cz:Number,
                            sx:Number, sy:Number, sz:Number, yaw:Number):void
        {
            if (_cursor >= slots) return;
            boxAt(_cursor, cx, cy, cz, sx, sy, sz, yaw);
            _cursor++;
        }

        // Write one yaw-rotated shape into a NAMED slot. Needed when several meshes
        // have to stay index-aligned with each other (a car's body mesh and the
        // shared cabin mesh are written by palette group, not in fleet order).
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
            _rot[i] = 0;
            _rot[i + 1] = 0;
            _rot[i + 2] = 0;
            _rot[i + 3] = 1;
        }

        // Batch 24: a fully oriented box (quaternion xyzw) in a NAMED slot. Used by
        // PedRender (skinned body parts); boxAt keeps the identity quaternion.
        public function partAt(slot:int, cx:Number, cy:Number, cz:Number,
                               sx:Number, sy:Number, sz:Number,
                               qx:Number, qy:Number, qz:Number, qw:Number):void
        {
            if (slot < 0 || slot >= slots) return;
            if (slot + 1 > _used) _used = slot + 1;
            var i:int = slot * 4;
            _xform[i] = cx;
            _xform[i + 1] = cy;
            _xform[i + 2] = cz;
            _xform[i + 3] = 0;
            _size[i] = sx;
            _size[i + 1] = sy;
            _size[i + 2] = sz;
            _size[i + 3] = 0;
            _rot[i] = qx;
            _rot[i + 1] = qy;
            _rot[i + 2] = qz;
            _rot[i + 3] = qw;
        }

        // Append one oriented part at the frame cursor (pair with reset() at frame
        // start). pushColor tints the part just pushed.
        public function pushPart(cx:Number, cy:Number, cz:Number,
                                 sx:Number, sy:Number, sz:Number,
                                 qx:Number, qy:Number, qz:Number, qw:Number):void
        {
            if (_cursor >= slots) return;
            partAt(_cursor, cx, cy, cz, sx, sy, sz, qx, qy, qz, qw);
            _cursor++;
        }

        public function pushColor(r:Number, g:Number, b:Number):void
        {
            if (_cursor <= 0) return;
            colorAt(_cursor - 1, r, g, b);
        }

        public function get cursor():int { return _cursor; }

        // Euler orientation (Ry(yaw) * Rx(pitch) * Rz(roll)) without allocating.
        public function pushE(cx:Number, cy:Number, cz:Number,
                              sx:Number, sy:Number, sz:Number,
                              yaw:Number, pitch:Number = 0, roll:Number = 0):void
        {
            var hy:Number = yaw * 0.5, hp:Number = pitch * 0.5, hr:Number = roll * 0.5;
            var cy1:Number = Math.cos(hy), sy1:Number = Math.sin(hy);
            var cp:Number = Math.cos(hp), sp:Number = Math.sin(hp);
            var cr:Number = Math.cos(hr), sr:Number = Math.sin(hr);
            var x12:Number = cy1 * sp, y12:Number = sy1 * cp, z12:Number = -sy1 * sp, w12:Number = cy1 * cp;
            pushPart(cx, cy, cz, sx, sy, sz,
                     x12 * cr + y12 * sr, y12 * cr - x12 * sr, w12 * sr + z12 * cr, w12 * cr - z12 * sr);
        }

        // Thin textured panel whose local +Z face carries the readable bitmap:
        // (nx,nz) is the outward surface normal, `width` runs horizontally across
        // the surface (local X), `height` vertically (local Y), `thick` into it.
        public function pushFace(cx:Number, cy:Number, cz:Number,
                                 width:Number, height:Number, thick:Number,
                                 nx:Number, nz:Number):void
        {
            var yaw:Number = Math.atan2(nx, nz);
            pushE(cx, cy, cz, width, height, thick, yaw, 0, 0);
        }

        // Collapse the slots nobody wrote this frame to zero-size shapes and publish
        // the two instance streams.
        public function commit():void
        {
            var to:int = slots * 4;
            var i:int;
            for (i = _used * 4; i < to; i++) _size[i] = 0;
            // Hide batches with no active parts this frame so they cost 0 draw calls
            // (main pass and mirror reflection pass both respect mesh.visible).
            mesh.visible = (_used > 0);
            _xAttr.needsUpdate = true;
            _sAttr.needsUpdate = true;
            // Batch 23: the per-instance tint is rewritten every frame (paint, roof,
            // wheels, lamps), so it re-uploads with the transforms.
            _cAttr.needsUpdate = true;
            _rAttr.needsUpdate = true;
        }

        // ------------------------------------------------------------ unit shapes

        // A unit shape is a list of quads (4 corners, CCW from outside) and, for
        // curved ends, triangles; emitGeometry turns them into unshared vertices
        // with a face normal each (cross product, so nothing depends on a table).
        private static function unitGeometry(shape:int):Object
        {
            var quads:Array = [];
            var tris:Array = [];
            var k:int;
            if (shape == SHAPE_HULL) return emitHull();
            if (shape == SHAPE_CYL_Y) return emitCylY();
            if (shape == SHAPE_CONE) return emitConeY();
            if (shape == SHAPE_QUAD)
            {
                return emitGeometry([
                    [-0.5, -0.5, 0,  0.5, -0.5, 0,  0.5, 0.5, 0,  -0.5, 0.5, 0]
                ], [], 1.0);
            }
            if (shape == SHAPE_PLANE_XZ)
            {
                // v runs from z=+0.5 (v=0) toward z=-0.5 (v=1); u along +X.
                return emitGeometry([
                    [-0.5, 0, 0.5,  0.5, 0, 0.5,  0.5, 0, -0.5,  -0.5, 0, -0.5]
                ], [], 1.0);
            }
            if (shape == SHAPE_TAPER)
            {
                // Trapezoid prism: the base is the full +-0.5 square, the top is
                // 0.78 wide in x and 0.62 long in z, so every side face slopes --
                // that is the raked windshield / rear window and the tumblehome of
                // a car cabin. Faces keep the box's corner order (CCW from outside).
                var tx:Number = 0.39;
                var tz:Number = 0.31;
                quads = [
                    [0.5, -0.5, -0.5,  tx, 0.5, -tz,  tx, 0.5, tz,  0.5, -0.5, 0.5],        // +X
                    [-0.5, -0.5, 0.5,  -tx, 0.5, tz,  -tx, 0.5, -tz,  -0.5, -0.5, -0.5],    // -X
                    [-tx, 0.5, tz,  tx, 0.5, tz,  tx, 0.5, -tz,  -tx, 0.5, -tz],            // +Y
                    [-0.5, -0.5, -0.5,  0.5, -0.5, -0.5,  0.5, -0.5, 0.5,  -0.5, -0.5, 0.5], // -Y
                    [-0.5, -0.5, 0.5,  0.5, -0.5, 0.5,  tx, 0.5, tz,  -tx, 0.5, tz],        // +Z
                    [0.5, -0.5, -0.5,  -0.5, -0.5, -0.5,  -tx, 0.5, -tz,  tx, 0.5, -tz]     // -Z
                ];
            }
            else if (shape == SHAPE_CYL_X)
            {
                // WHEELS are the one shape where vertex count matters: 4200
                // instances x 2 passes a frame. The generic quad path would emit
                // 80 unshared vertices per instance (8 side quads x 4 + 16 cap
                // triangles x 3) -- 336k vertex shader invocations per pass. This
                // builder SHARES the two rings of 8 rim vertices and both cap
                // centres: 18 vertices per instance, smooth radial side normals,
                // flat cap normals (see emitCylinderX).
                return emitCylinderX();
            }
            else
            {
                // Box: the six faces of UNIT_FACES (corners are +-1 there; the emit
                // step scales them to the unit box's +-0.5).
                for (k = 0; k < 6; k++)
                {
                    var o:int = k * 15;
                    quads.push([
                        UNIT_FACES[o + 3], UNIT_FACES[o + 4], UNIT_FACES[o + 5],
                        UNIT_FACES[o + 6], UNIT_FACES[o + 7], UNIT_FACES[o + 8],
                        UNIT_FACES[o + 9], UNIT_FACES[o + 10], UNIT_FACES[o + 11],
                        UNIT_FACES[o + 12], UNIT_FACES[o + 13], UNIT_FACES[o + 14]
                    ]);
                }
                return emitGeometry(quads, tris, 0.5);
            }
            return emitGeometry(quads, tris, 1.0);
        }

        // Indexed 8-sided prism along x (SHAPE_CYL_X): 18 vertices, 32 triangles.
        // Vertex k is the rim at x = -0.5, vertex n+k the rim at x = +0.5; the last
        // two vertices are the cap centres. Side normals are radial (smooth), cap
        // normals are +-x (flat), so the silhouette shades like a wheel without
        // paying for a quad per face.
        // Indexed 8-sided prism along x with proper tread & alloy-cap UVs: side
        // quads carry u = angle fraction, v = axle position; the end-cap discs carry
        // radial disc UVs so a hubAlloy spoke texture lands on the outer cap face.
        private static function emitCylinderX():Object
        {
            var n:int = 12;
            var r:Number = 0.5;
            var vCount:int = n * 4 + (n + 1) * 2;
            var pos:Vector.<Number> = new Vector.<Number>(vCount * 3, true);
            var nrm:Vector.<Number> = new Vector.<Number>(vCount * 3, true);
            var uv:Vector.<Number> = new Vector.<Number>(vCount * 2, true);
            var idx:Vector.<Number> = new Vector.<Number>(n * 12, true);
            var v:int = 0, w:int = 0, k:int;
            for (k = 0; k < n; k++)
            {
                var a0:Number = k * Math.PI * 2 / n;
                var a1:Number = (k + 1) * Math.PI * 2 / n;
                var u0:Number = k / n, u1:Number = (k + 1) / n;
                setUvVert(pos, nrm, uv, v,     -0.5, Math.cos(a0) * r, Math.sin(a0) * r, 0, Math.cos(a0), Math.sin(a0), u0, 0);
                setUvVert(pos, nrm, uv, v + 1, -0.5, Math.cos(a1) * r, Math.sin(a1) * r, 0, Math.cos(a1), Math.sin(a1), u1, 0);
                setUvVert(pos, nrm, uv, v + 2,  0.5, Math.cos(a1) * r, Math.sin(a1) * r, 0, Math.cos(a1), Math.sin(a1), u1, 1);
                setUvVert(pos, nrm, uv, v + 3,  0.5, Math.cos(a0) * r, Math.sin(a0) * r, 0, Math.cos(a0), Math.sin(a0), u0, 1);
                idx[w] = v; idx[w + 1] = v + 1; idx[w + 2] = v + 2;
                idx[w + 3] = v; idx[w + 4] = v + 2; idx[w + 5] = v + 3;
                w += 6;
                v += 4;
            }
            for (var side:int = 0; side < 2; side++)
            {
                var x:Number = side == 0 ? -0.5 : 0.5;
                var nx:Number = side == 0 ? -1 : 1;
                var base:int = v;
                setUvVert(pos, nrm, uv, v, x, 0, 0, nx, 0, 0, 0.5, 0.5);
                v++;
                for (k = 0; k < n; k++)
                {
                    var a:Number = k * Math.PI * 2 / n;
                    setUvVert(pos, nrm, uv, v, x, Math.cos(a) * r, Math.sin(a) * r, nx, 0, 0,
                              0.5 + Math.cos(a) * 0.5, 0.5 + Math.sin(a) * 0.5);
                    v++;
                }
                for (k = 0; k < n; k++)
                {
                    var k1:int = (k + 1) % n;
                    if (side == 1) { idx[w] = base; idx[w + 1] = base + 1 + k; idx[w + 2] = base + 1 + k1; }
                    else { idx[w] = base; idx[w + 1] = base + 1 + k1; idx[w + 2] = base + 1 + k; }
                    w += 3;
                }
            }
            return { pos: pos, nrm: nrm, uv: uv, idx: idx, verts: vCount };
        }

        // Pointed-bow ship hull, unit length 1 along Z (bow toward +Z), width 1 in X,
        // height 1 in Y. Raked bow stem (bottom z=0.42, top z=0.50), flat transom
        // stern at z=-0.5. Quads verified outward-facing at build time.
        private static function emitHull():Object
        {
            var quads:Array = [
                [-0.5, -0.5, -0.5, -0.5, 0.5, -0.5, 0.5, 0.5, -0.5, 0.5, -0.5, -0.5],
                [-0.5, -0.5, -0.5, -0.5, -0.5, 0.14, -0.5, 0.5, 0.14, -0.5, 0.5, -0.5],
                [-0.5, -0.5, 0.14, -0.02, -0.5, 0.42, -0.02, 0.5, 0.5, -0.5, 0.5, 0.14],
                [0.5, -0.5, 0.14, 0.5, -0.5, -0.5, 0.5, 0.5, -0.5, 0.5, 0.5, 0.14],
                [0.02, -0.5, 0.42, 0.5, -0.5, 0.14, 0.5, 0.5, 0.14, 0.02, 0.5, 0.5],
                [-0.02, -0.5, 0.42, 0.02, -0.5, 0.42, 0.02, 0.5, 0.5, -0.02, 0.5, 0.5],
                [-0.5, 0.5, 0.14, 0.5, 0.5, 0.14, 0.5, 0.5, -0.5, -0.5, 0.5, -0.5],
                [-0.02, 0.5, 0.5, 0.02, 0.5, 0.5, 0.5, 0.5, 0.14, -0.5, 0.5, 0.14],
                [-0.5, -0.5, -0.5, 0.5, -0.5, -0.5, 0.5, -0.5, 0.14, -0.5, -0.5, 0.14],
                [-0.02, -0.5, 0.42, -0.5, -0.5, 0.14, 0.5, -0.5, 0.14, 0.02, -0.5, 0.42]
            ];
            return emitGeometry(quads, [], 1.0);
        }

        // 8-sided vertical cylinder along Y (y in +-0.5, radius 0.5) for funnels,
        // masts, flagpoles, rotor masts, with clean side and cap UVs.
        private static function emitCylY():Object
        {
            var n:int = 16;
            var r:Number = 0.5;
            var vCount:int = n * 4 + (n + 1) * 2;
            var pos:Vector.<Number> = new Vector.<Number>(vCount * 3, true);
            var nrm:Vector.<Number> = new Vector.<Number>(vCount * 3, true);
            var uv:Vector.<Number> = new Vector.<Number>(vCount * 2, true);
            var idx:Vector.<Number> = new Vector.<Number>(n * 12, true);
            var v:int = 0, w:int = 0, k:int;
            for (k = 0; k < n; k++)
            {
                var a0:Number = k * Math.PI * 2 / n, a1:Number = (k + 1) * Math.PI * 2 / n;
                var u0:Number = k / n, u1:Number = (k + 1) / n;
                var am:Number = (a0 + a1) * 0.5;
                var nx:Number = Math.cos(am), nz:Number = Math.sin(am);
                setUvVert(pos, nrm, uv, v,     Math.cos(a1) * r, -0.5, Math.sin(a1) * r, nx, 0, nz, u1, 0);
                setUvVert(pos, nrm, uv, v + 1, Math.cos(a0) * r, -0.5, Math.sin(a0) * r, nx, 0, nz, u0, 0);
                setUvVert(pos, nrm, uv, v + 2, Math.cos(a0) * r,  0.5, Math.sin(a0) * r, nx, 0, nz, u0, 1);
                setUvVert(pos, nrm, uv, v + 3, Math.cos(a1) * r,  0.5, Math.sin(a1) * r, nx, 0, nz, u1, 1);
                idx[w] = v; idx[w + 1] = v + 1; idx[w + 2] = v + 2;
                idx[w + 3] = v; idx[w + 4] = v + 2; idx[w + 5] = v + 3;
                w += 6;
                v += 4;
            }
            for (var side:int = 0; side < 2; side++)
            {
                var y:Number = side == 0 ? -0.5 : 0.5;
                var ny:Number = side == 0 ? -1 : 1;
                var base:int = v;
                setUvVert(pos, nrm, uv, v, 0, y, 0, 0, ny, 0, 0.5, 0.5);
                v++;
                for (k = 0; k < n; k++)
                {
                    var a:Number = k * Math.PI * 2 / n;
                    setUvVert(pos, nrm, uv, v, Math.cos(a) * r, y, Math.sin(a) * r, 0, ny, 0,
                              0.5 + Math.cos(a) * 0.5, 0.5 + Math.sin(a) * 0.5);
                    v++;
                }
                for (k = 0; k < n; k++)
                {
                    var k1:int = (k + 1) % n;
                    if (side == 0) { idx[w] = base; idx[w + 1] = base + 1 + k; idx[w + 2] = base + 1 + k1; }
                    else { idx[w] = base; idx[w + 1] = base + 1 + k1; idx[w + 2] = base + 1 + k; }
                    w += 3;
                }
            }
            return { pos: pos, nrm: nrm, uv: uv, idx: idx, verts: vCount };
        }

        // 8-sided cone along Y: base (radius 0.5) at y=-0.5, apex at y=+0.5.
        private static function emitConeY():Object
        {
            var n:int = 8;
            var r:Number = 0.5;
            var vCount:int = n * 3 + (n + 1);
            var pos:Vector.<Number> = new Vector.<Number>(vCount * 3, true);
            var nrm:Vector.<Number> = new Vector.<Number>(vCount * 3, true);
            var uv:Vector.<Number> = new Vector.<Number>(vCount * 2, true);
            var idx:Vector.<Number> = new Vector.<Number>(n * 6, true);
            var v:int = 0, w:int = 0, k:int;
            for (k = 0; k < n; k++)
            {
                var a0:Number = k * Math.PI * 2 / n, a1:Number = (k + 1) * Math.PI * 2 / n;
                var am:Number = (a0 + a1) * 0.5;
                var nx:Number = Math.cos(am) * 0.707, nz:Number = Math.sin(am) * 0.707;
                setUvVert(pos, nrm, uv, v,     0, 0.5, 0, nx, 0.707, nz, (k + 0.5) / n, 1);
                setUvVert(pos, nrm, uv, v + 1, Math.cos(a1) * r, -0.5, Math.sin(a1) * r, nx, 0.707, nz, (k + 1) / n, 0);
                setUvVert(pos, nrm, uv, v + 2, Math.cos(a0) * r, -0.5, Math.sin(a0) * r, nx, 0.707, nz, k / n, 0);
                idx[w] = v; idx[w + 1] = v + 1; idx[w + 2] = v + 2;
                w += 3;
                v += 3;
            }
            var base:int = v;
            setUvVert(pos, nrm, uv, v, 0, -0.5, 0, 0, -1, 0, 0.5, 0.5);
            v++;
            for (k = 0; k < n; k++)
            {
                var a:Number = k * Math.PI * 2 / n;
                setUvVert(pos, nrm, uv, v, Math.cos(a) * r, -0.5, Math.sin(a) * r, 0, -1, 0,
                          0.5 + Math.cos(a) * 0.5, 0.5 + Math.sin(a) * 0.5);
                v++;
            }
            for (k = 0; k < n; k++)
            {
                var k1:int = (k + 1) % n;
                idx[w] = base; idx[w + 1] = base + 1 + k; idx[w + 2] = base + 1 + k1;
                w += 3;
            }
            return { pos: pos, nrm: nrm, uv: uv, idx: idx, verts: vCount };
        }

        private static function setUvVert(pos:Vector.<Number>, nrm:Vector.<Number>, uv:Vector.<Number>,
                                          v:int, x:Number, y:Number, z:Number,
                                          nx:Number, ny:Number, nz:Number,
                                          u:Number, vv:Number):void
        {
            setVert(pos, nrm, v, x, y, z, nx, ny, nz);
            uv[v * 2] = u; uv[v * 2 + 1] = vv;
        }

        private static function emitGeometry(quads:Array, tris:Array, scale:Number):Object
        {
            var vCount:int = quads.length * 4 + tris.length * 3;
            var pos:Vector.<Number> = new Vector.<Number>(vCount * 3, true);
            var nrm:Vector.<Number> = new Vector.<Number>(vCount * 3, true);
            var uv:Vector.<Number> = new Vector.<Number>(vCount * 2, true);
            var idx:Vector.<Number> = new Vector.<Number>(quads.length * 6 + tris.length * 3, true);
            var v:int = 0;
            var w:int = 0;
            var i:int;
            var k:int;
            for (i = 0; i < quads.length; i++)
            {
                var q:Array = quads[i] as Array;
                var x0:Number = Number(q[0]) * scale, y0:Number = Number(q[1]) * scale, z0:Number = Number(q[2]) * scale;
                var x1:Number = Number(q[3]) * scale, y1:Number = Number(q[4]) * scale, z1:Number = Number(q[5]) * scale;
                var x2:Number = Number(q[6]) * scale, y2:Number = Number(q[7]) * scale, z2:Number = Number(q[8]) * scale;
                var x3:Number = Number(q[9]) * scale, y3:Number = Number(q[10]) * scale, z3:Number = Number(q[11]) * scale;
                var ax:Number = x1 - x0, ay:Number = y1 - y0, az:Number = z1 - z0;
                var bx:Number = x2 - x0, by:Number = y2 - y0, bz:Number = z2 - z0;
                var nx:Number = ay * bz - az * by;
                var ny:Number = az * bx - ax * bz;
                var nz:Number = ax * by - ay * bx;
                var nl:Number = Math.sqrt(nx * nx + ny * ny + nz * nz);
                if (nl > 1e-12) { nx /= nl; ny /= nl; nz /= nl; }
                setVert(pos, nrm, v, x0, y0, z0, nx, ny, nz);
                setVert(pos, nrm, v + 1, x1, y1, z1, nx, ny, nz);
                setVert(pos, nrm, v + 2, x2, y2, z2, nx, ny, nz);
                setVert(pos, nrm, v + 3, x3, y3, z3, nx, ny, nz);
                // Per-face 0..1 UVs: u along q0->q1, v along q0->q3. Projection
                // (not a simple 0/1 assignment) keeps non-rectangular quads in
                // the tapered / cylinder shapes inside the 0..1 face square.
                var ue1x:Number = x1 - x0, ue1y:Number = y1 - y0, ue1z:Number = z1 - z0;
                var ue3x:Number = x3 - x0, ue3y:Number = y3 - y0, ue3z:Number = z3 - z0;
                var ul1:Number = ue1x * ue1x + ue1y * ue1y + ue1z * ue1z;
                var ul3:Number = ue3x * ue3x + ue3y * ue3y + ue3z * ue3z;
                if (ul1 < 1e-12) ul1 = 1;
                if (ul3 < 1e-12) ul3 = 1;
                var uvb:int = v * 2;
                if (Math.abs(nx) > 0.9)
                {
                    // +/-X faces: swap so u runs along z and v runs up y.
                    uv[uvb] = 1; uv[uvb + 1] = 0;
                    uv[uvb + 2] = 1; uv[uvb + 3] = 1;
                    uv[uvb + 4] = 0; uv[uvb + 5] = 1;
                    uv[uvb + 6] = 0; uv[uvb + 7] = 0;
                }
                else
                {
                    uv[uvb] = 0; uv[uvb + 1] = 0;
                    uv[uvb + 2] = 1; uv[uvb + 3] = 0;
                    uv[uvb + 4] = ((x2 - x0) * ue1x + (y2 - y0) * ue1y + (z2 - z0) * ue1z) / ul1;
                    uv[uvb + 5] = ((x2 - x0) * ue3x + (y2 - y0) * ue3y + (z2 - z0) * ue3z) / ul3;
                    uv[uvb + 6] = 0;
                    uv[uvb + 7] = ((x3 - x0) * ue3x + (y3 - y0) * ue3y + (z3 - z0) * ue3z) / ul3;
                }
                idx[w] = v; idx[w + 1] = v + 1; idx[w + 2] = v + 2;
                idx[w + 3] = v; idx[w + 4] = v + 2; idx[w + 5] = v + 3;
                v += 4;
                w += 6;
            }
            for (i = 0; i < tris.length; i++)
            {
                var t:Array = tris[i] as Array;
                var tx0:Number = Number(t[0]) * scale, ty0:Number = Number(t[1]) * scale, tz0:Number = Number(t[2]) * scale;
                var tx1:Number = Number(t[3]) * scale, ty1:Number = Number(t[4]) * scale, tz1:Number = Number(t[5]) * scale;
                var tx2:Number = Number(t[6]) * scale, ty2:Number = Number(t[7]) * scale, tz2:Number = Number(t[8]) * scale;
                var cax:Number = tx1 - tx0, cay:Number = ty1 - ty0, caz:Number = tz1 - tz0;
                var cbx:Number = tx2 - tx0, cby:Number = ty2 - ty0, cbz:Number = tz2 - tz0;
                var cnx:Number = cay * cbz - caz * cby;
                var cny:Number = caz * cbx - cax * cbz;
                var cnz:Number = cax * cby - cay * cbx;
                var cnl:Number = Math.sqrt(cnx * cnx + cny * cny + cnz * cnz);
                if (cnl > 1e-12) { cnx /= cnl; cny /= cnl; cnz /= cnl; }
                setVert(pos, nrm, v, tx0, ty0, tz0, cnx, cny, cnz);
                setVert(pos, nrm, v + 1, tx1, ty1, tz1, cnx, cny, cnz);
                setVert(pos, nrm, v + 2, tx2, ty2, tz2, cnx, cny, cnz);
                uv[v * 2] = 0; uv[v * 2 + 1] = 0;
                uv[(v + 1) * 2] = 1; uv[(v + 1) * 2 + 1] = 0;
                uv[(v + 2) * 2] = 1; uv[(v + 2) * 2 + 1] = 1;
                idx[w] = v; idx[w + 1] = v + 1; idx[w + 2] = v + 2;
                v += 3;
                w += 3;
            }
            return { pos: pos, nrm: nrm, uv: uv, idx: idx, verts: vCount };
        }

        private static function setVert(pos:Vector.<Number>, nrm:Vector.<Number>, v:int,
                                        x:Number, y:Number, z:Number,
                                        nx:Number, ny:Number, nz:Number):void
        {
            var p:int = v * 3;
            pos[p] = x; pos[p + 1] = y; pos[p + 2] = z;
            nrm[p] = nx; nrm[p + 1] = ny; nrm[p + 2] = nz;
        }
    }
}
